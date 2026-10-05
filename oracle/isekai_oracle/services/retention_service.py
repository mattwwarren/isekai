"""Operator-run retention prune for the per-actor credit rows of non-player bodies (#210).

Crediting is symmetric across actor kinds (D-MANA), so every hostile and NPC
body earns ``vital_credit`` rows (D-VITALS) and an ``actor_progress`` row
exactly as a player does. Credit rows for non-player bodies are stored but not
applied to those bodies today -- the game applies vitals frames to
``PlayerActor`` bodies only -- so deleting an idle one changes no gameplay
input. The rule matters if a later change applies NPC vitals (D-NPC). Player
rows are never touched: D-DEATH's decay reads them, and only a player's own
death prunes that ledger.

**What is deleted.** Only the ``vital_credit`` and ``actor_progress`` rows of
an actor whose id starts with ``enemy:`` or ``npc:``. Membership is positive:
every other id -- ``player:``, the ``actor:<instance_id>`` fallback, a bare
``persona:`` string, anything with no colon -- is reported under
``skipped_by_prefix`` and never deleted. A new id shape needs its own clause
here; a delete is never by exclusion.

**What makes an actor idle.** Every liveness timestamp the oracle keeps for it
is older than the cutoff: the newest ``updated_at`` over its ``vital_credit``
rows, its ``actor_progress`` row, its ``verb_proficiency`` rows and its
``actor_event_window`` row. One recent touch in any of the four keeps all of
the actor's rows. ``verb_proficiency`` and ``actor_event_window`` are read for
liveness only and are never deleted. An actor with no row in the two deleted
tables has nothing to delete, so it is neither counted, listed nor skipped.

**Locks.** An apply locks ``actor_progress`` (rank 1 in ``db/LOCK_ORDER.md``)
then ``vital_credit`` (rank 2), one sorted ``FOR UPDATE`` each, deleting after
each lock; the two liveness-only tables are read by plain unlocked selects.
The stale set is a subquery, never a Python list of ids, so the statement
stays under asyncpg's bind-parameter ceiling however many actors it covers,
and it is monotone under the first delete. A row of a 30-day-idle actor
touched inside the millisecond between the count and the delete is an
accepted race for an operator-run command; run ``--apply`` with no live game
session.

**Audit trail.** The report lists the stale actors with each one's liveness
maximum and the table that supplied it. An apply hands that report to
``PruneOptions.before_delete`` before the first lock, then logs one
``actor_credit_pruned_actor`` line per actor from that pre-delete list after
the commit; the deleted ``rowcount``s in the summary line are the true figure.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Callable
from dataclasses import dataclass, replace
from datetime import datetime, timedelta
from enum import StrEnum
from typing import Any, cast

from sqlalchemy import (
    ColumnElement,
    CursorResult,
    Integer,
    Select,
    String,
    Subquery,
    and_,
    delete,
    func,
    literal_column,
    not_,
    or_,
    select,
    union,
    union_all,
)
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain.social import ENEMY_ACTOR_PREFIX, NPC_ACTOR_PREFIX
from isekai_oracle.models.activity_log import ActivityAction, ActivityLog
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit, VitalKind

LOGGER = logging.getLogger(__name__)

DEFAULT_OLDER_THAN_DAYS = 30
MIN_OLDER_THAN_DAYS = 1
MAX_OLDER_THAN_DAYS = 36_500
DEFAULT_LIST_LIMIT = 200
PRUNABLE_ACTOR_PREFIXES = (ENEMY_ACTOR_PREFIX, NPC_ACTOR_PREFIX)
NO_PREFIX = "(none)"
"""The ``skipped_by_prefix`` key for an id with no colon at all."""
RETENTION_AUDIT_RESOURCE_TYPE = "actor_credit_retention"


class LivenessSource(StrEnum):
    """The per-actor tables that can supply a retention liveness timestamp."""

    ACTOR_PROGRESS = "actor_progress"
    VITAL_CREDIT = "vital_credit"
    VERB_PROFICIENCY = "verb_proficiency"
    ACTOR_EVENT_WINDOW = "actor_event_window"


# Inline SQL literals, not bind parameters: the prefix expression appears in
# both SELECT and GROUP BY, and two distinct ``$n`` placeholders would not
# compare equal there. The same goes for the per-table labels inside the
# liveness union, where asyncpg would otherwise have to infer a type.
_PREFIX_PATTERN = literal_column("'^[^:]*:'", String)
_NO_PREFIX_LITERAL = literal_column(f"'{NO_PREFIX}'", String)


@dataclass(frozen=True, slots=True)
class StaleActor:
    """One actor the prune deletes (or would): its id, its liveness maximum, and the table that supplied it."""

    actor: str
    last_touched: datetime
    source: LivenessSource


@dataclass(frozen=True, slots=True)
class PruneReport:
    """What one prune matched before deleting anything, and on an apply what it deleted.

    ``stale_actors`` is the first ``PruneOptions.list_limit`` of ``actors``,
    ordered by id; it is truncated exactly when ``len(stale_actors) < actors``.
    The two per-table counts and ``skipped_by_prefix`` are read before any
    delete. ``skipped_by_prefix`` counts distinct idle actors, not rows, keyed
    by the id up to and including its first colon (``NO_PREFIX`` for none),
    and is not zero-filled: only surprises appear in it. The deleted counts
    are ``None`` on a dry run and on the pre-delete report ``before_delete``
    receives.
    """

    older_than_days: int
    cutoff: datetime
    dry_run: bool
    actors: int
    stale_actors: tuple[StaleActor, ...]
    actor_progress_by_prefix: dict[str, int]
    vital_credit_by_prefix_kind: dict[tuple[str, VitalKind], int]
    skipped_by_prefix: dict[str, int]
    deleted_actor_progress: int | None = None
    deleted_vital_credit: int | None = None


@dataclass(frozen=True, slots=True)
class PruneOptions:
    """How much of the stale list to report (``None``: all of it), and a hook run before an apply deletes."""

    list_limit: int | None = DEFAULT_LIST_LIMIT
    before_delete: Callable[[PruneReport], None] | None = None


_DEFAULT_OPTIONS = PruneOptions()


@dataclass(frozen=True, slots=True)
class _StaleSet:
    """Each actor's liveness maximum, and the two filters over it: deletable, and idle but skipped."""

    latest: Subquery
    deletable: ColumnElement[bool]
    skipped: ColumnElement[bool]

    def actors(self) -> Select[tuple[Any]]:
        return select(self.latest.c.actor).where(self.deletable)


@dataclass(frozen=True, slots=True)
class _Counts:
    actors: int
    actor_progress_by_prefix: dict[str, int]
    vital_credit_by_prefix_kind: dict[tuple[str, VitalKind], int]
    skipped_by_prefix: dict[str, int]


def _prefix(actor: ColumnElement[str]) -> ColumnElement[str]:
    """The id up to and including its first colon, or ``NO_PREFIX``, in SQL."""
    return func.coalesce(func.substring(actor, _PREFIX_PATTERN), _NO_PREFIX_LITERAL, type_=String).label("prefix")


def _stale_set(cutoff: datetime) -> _StaleSet:
    """Build the per-actor liveness maximum over the four tables, and the filters the prune reads it through.

    ``prio`` breaks a tie between equal maxima in ``db/LOCK_ORDER.md`` order,
    so the reported source table is deterministic; it never decides which
    actors are stale.
    """
    sources = (
        (LivenessSource.ACTOR_PROGRESS, col(ActorProgress.actor), col(ActorProgress.updated_at)),
        (LivenessSource.VITAL_CREDIT, col(VitalCredit.actor), col(VitalCredit.updated_at)),
        (LivenessSource.VERB_PROFICIENCY, col(VerbProficiency.actor), col(VerbProficiency.updated_at)),
        (LivenessSource.ACTOR_EVENT_WINDOW, col(ActorEventWindow.actor), col(ActorEventWindow.updated_at)),
    )
    liveness = union_all(
        *(
            select(
                actor.label("actor"),
                touched.label("touched"),
                literal_column(f"'{source.value}'", String).label("source"),
                literal_column(str(prio), Integer).label("prio"),
            )
            for prio, (source, actor, touched) in enumerate(sources, start=1)
        )
    ).subquery("liveness")
    latest = (
        select(liveness.c.actor, liveness.c.touched, liveness.c.source)
        .distinct(liveness.c.actor)
        .order_by(liveness.c.actor, liveness.c.touched.desc(), liveness.c.prio)
        .subquery("latest")
    )
    owns_target_rows = latest.c.actor.in_(union(select(col(VitalCredit.actor)), select(col(ActorProgress.actor))))
    idle = and_(latest.c.touched < cutoff, owns_target_rows)
    prunable = or_(*(latest.c.actor.startswith(prefix, autoescape=True) for prefix in PRUNABLE_ACTOR_PREFIXES))
    return _StaleSet(latest=latest, deletable=and_(idle, prunable), skipped=and_(idle, not_(prunable)))


async def _count_matched(session: AsyncSession, stale: _StaleSet) -> _Counts:
    """Count the stale actors, their rows per prefix (and per kind), and the idle actors skipped, per prefix."""
    actors = await session.execute(select(func.count()).select_from(stale.latest).where(stale.deletable))

    progress_prefix = _prefix(col(ActorProgress.actor))
    progress_rows = await session.execute(
        select(progress_prefix, func.count())
        .where(col(ActorProgress.actor).in_(stale.actors()))
        .group_by(progress_prefix)
    )
    progress = dict.fromkeys(PRUNABLE_ACTOR_PREFIXES, 0)
    progress.update({str(prefix): int(count) for prefix, count in progress_rows})

    vital_prefix = _prefix(col(VitalCredit.actor))
    vital_rows = await session.execute(
        select(vital_prefix, col(VitalCredit.kind), func.count())
        .where(col(VitalCredit.actor).in_(stale.actors()))
        .group_by(vital_prefix, col(VitalCredit.kind))
    )
    vitals = {(prefix, kind): 0 for prefix in PRUNABLE_ACTOR_PREFIXES for kind in VitalKind}
    vitals.update({(str(prefix), VitalKind(kind)): int(count) for prefix, kind, count in vital_rows})

    skipped_prefix = _prefix(stale.latest.c.actor)
    skipped_rows = await session.execute(
        select(skipped_prefix, func.count()).select_from(stale.latest).where(stale.skipped).group_by(skipped_prefix)
    )
    return _Counts(
        actors=int(actors.scalar_one()),
        actor_progress_by_prefix=progress,
        vital_credit_by_prefix_kind=vitals,
        skipped_by_prefix={str(prefix): int(count) for prefix, count in skipped_rows},
    )


async def _list_stale(session: AsyncSession, stale: _StaleSet, limit: int | None) -> tuple[StaleActor, ...]:
    """The stale actors ordered by id, the first ``limit`` of them, or all when ``limit`` is ``None``."""
    statement = (
        select(stale.latest.c.actor, stale.latest.c.touched, stale.latest.c.source)
        .where(stale.deletable)
        .order_by(stale.latest.c.actor)
    )
    if limit is not None:
        statement = statement.limit(limit)
    rows = await session.execute(statement)
    return tuple(
        StaleActor(actor=actor, last_touched=touched, source=LivenessSource(source)) for actor, touched, source in rows
    )


async def _target_row_counts(
    session: AsyncSession, stale: _StaleSet, actors: tuple[StaleActor, ...]
) -> dict[str, tuple[int, int]]:
    """Count the two rows affected for each actor before the delete transaction begins."""
    progress_rows = await session.execute(
        select(col(ActorProgress.actor), func.count())
        .where(col(ActorProgress.actor).in_(stale.actors()))
        .group_by(col(ActorProgress.actor))
    )
    vital_rows = await session.execute(
        select(col(VitalCredit.actor), func.count())
        .where(col(VitalCredit.actor).in_(stale.actors()))
        .group_by(col(VitalCredit.actor))
    )
    progress = {actor: int(count) for actor, count in progress_rows}
    vitals = {actor: int(count) for actor, count in vital_rows}
    return {actor.actor: (progress.get(actor.actor, 0), vitals.get(actor.actor, 0)) for actor in actors}


async def _write_audit(
    session: AsyncSession,
    actors: tuple[StaleActor, ...],
    cutoff: datetime,
    row_counts: dict[str, tuple[int, int]],
) -> None:
    """Append and flush one durable audit row per actor before any irreversible delete."""
    operator_identity = get_logging_context().get("user_id") or "operator"
    for stale in actors:
        session.add(
            ActivityLog(
                action=ActivityAction.DELETE,
                resource_type=RETENTION_AUDIT_RESOURCE_TYPE,
                details={
                    "operator_identity": operator_identity,
                    "actor": stale.actor,
                    "cutoff": cutoff.isoformat(),
                    "last_touched": stale.last_touched.isoformat(),
                    "source": stale.source.value,
                    "actor_progress_rows": row_counts[stale.actor][0],
                    "vital_credit_rows": row_counts[stale.actor][1],
                },
            )
        )
    # A failed flush raises before the first lock or delete, so the prune fails closed.
    await session.flush()  # type: ignore[attr-defined]


async def _lock_and_delete(session: AsyncSession, stale: _StaleSet) -> tuple[int, int]:
    """Lock then delete ``actor_progress``, then ``vital_credit``, per ``db/LOCK_ORDER.md``; no commit."""
    progress_actor = col(ActorProgress.actor)
    await session.execute(
        select(progress_actor)
        .where(progress_actor.in_(stale.actors()))
        .order_by(progress_actor)
        .with_for_update(of=ActorProgress)
    )
    progress = await session.execute(
        delete(ActorProgress).where(progress_actor.in_(stale.actors())).execution_options(synchronize_session=False)
    )

    vital_actor, vital_kind = col(VitalCredit.actor), col(VitalCredit.kind)
    await session.execute(
        select(vital_actor, vital_kind)
        .where(vital_actor.in_(stale.actors()))
        .order_by(vital_actor, vital_kind)
        .with_for_update(of=VitalCredit)
    )
    vitals = await session.execute(
        delete(VitalCredit).where(vital_actor.in_(stale.actors())).execution_options(synchronize_session=False)
    )
    return cast("CursorResult[Any]", progress).rowcount, cast("CursorResult[Any]", vitals).rowcount


def _report(
    older_than_days: int, cutoff: datetime, counts: _Counts, listed: tuple[StaleActor, ...], *, dry_run: bool
) -> PruneReport:
    return PruneReport(
        older_than_days=older_than_days,
        cutoff=cutoff,
        dry_run=dry_run,
        actors=counts.actors,
        stale_actors=listed,
        actor_progress_by_prefix=counts.actor_progress_by_prefix,
        vital_credit_by_prefix_kind=counts.vital_credit_by_prefix_kind,
        skipped_by_prefix=counts.skipped_by_prefix,
    )


def _summary_fields(report: PruneReport) -> dict[str, object]:
    return {
        "older_than_days": report.older_than_days,
        "cutoff": report.cutoff.isoformat(),
        "actors": report.actors,
        "skipped_by_prefix": report.skipped_by_prefix,
    }


def _log_previewed(report: PruneReport) -> None:
    """The dry run's one line. The counts are in the message too: ``configure_logging`` prints no ``extra``."""
    LOGGER.info(
        "actor_credit_prune_previewed older_than_days=%s cutoff=%s actors=%s skipped_by_prefix=%s",
        report.older_than_days,
        report.cutoff.isoformat(),
        report.actors,
        json.dumps(report.skipped_by_prefix, sort_keys=True),
        extra={**get_logging_context(), **_summary_fields(report)},
    )


def _log_applied(report: PruneReport, deleted_actors: tuple[StaleActor, ...]) -> None:
    """One line per deleted actor (from the pre-delete list, unbounded by the listing), then the summary."""
    for stale in deleted_actors:
        LOGGER.info(
            "actor_credit_pruned_actor actor=%s last_touched=%s source=%s",
            stale.actor,
            stale.last_touched.isoformat(),
            stale.source.value,
            extra={
                **get_logging_context(),
                "actor": stale.actor,
                "last_touched": stale.last_touched.isoformat(),
                "source": stale.source.value,
            },
        )
    LOGGER.info(
        "actor_credit_pruned older_than_days=%s cutoff=%s actors=%s deleted_actor_progress=%s "
        "deleted_vital_credit=%s skipped_by_prefix=%s",
        report.older_than_days,
        report.cutoff.isoformat(),
        report.actors,
        report.deleted_actor_progress,
        report.deleted_vital_credit,
        json.dumps(report.skipped_by_prefix, sort_keys=True),
        extra={
            **get_logging_context(),
            **_summary_fields(report),
            "deleted_actor_progress": report.deleted_actor_progress,
            "deleted_vital_credit": report.deleted_vital_credit,
        },
    )


async def prune_stale_actors(
    session: AsyncSession,
    *,
    older_than_days: int,
    now: datetime,
    dry_run: bool = True,
    options: PruneOptions = _DEFAULT_OPTIONS,
) -> PruneReport:
    """Report, and unless ``dry_run`` delete, the credit rows of ``enemy:``/``npc:`` actors idle ``older_than_days``.

    Dry run by default, so no caller deletes by omission. ``now`` is injected
    (the CLI passes the wall clock); the cutoff is ``now - older_than_days``
    and an actor is stale only when its liveness maximum is strictly older.
    A dry run issues no write and takes no lock. An apply reads the whole
    stale list, calls ``options.before_delete`` with the pre-delete report,
    locks and deletes, commits once, then logs.

    Raises:
        ValueError: ``older_than_days`` is outside
            ``[MIN_OLDER_THAN_DAYS, MAX_OLDER_THAN_DAYS]``, or
            ``options.list_limit`` is below 1.
    """
    if not MIN_OLDER_THAN_DAYS <= older_than_days <= MAX_OLDER_THAN_DAYS:
        msg = f"older_than_days must be between {MIN_OLDER_THAN_DAYS} and {MAX_OLDER_THAN_DAYS}, got {older_than_days}"
        raise ValueError(msg)
    if options.list_limit is not None and options.list_limit < 1:
        msg = f"list_limit must be at least 1, or None for no bound, got {options.list_limit}"
        raise ValueError(msg)

    cutoff = now - timedelta(days=older_than_days)
    stale = _stale_set(cutoff)
    counts = await _count_matched(session, stale)

    if dry_run:
        listed = await _list_stale(session, stale, options.list_limit)
        report = _report(older_than_days, cutoff, counts, listed, dry_run=True)
        _log_previewed(report)
        return report

    everyone = await _list_stale(session, stale, None)
    listed = everyone if options.list_limit is None else everyone[: options.list_limit]
    pending = _report(older_than_days, cutoff, counts, listed, dry_run=False)
    if options.before_delete is not None:
        options.before_delete(pending)

    await _write_audit(session, everyone, cutoff, await _target_row_counts(session, stale, everyone))
    deleted_progress, deleted_vitals = await _lock_and_delete(session, stale)
    await session.commit()

    report = replace(pending, deleted_actor_progress=deleted_progress, deleted_vital_credit=deleted_vitals)
    _log_applied(report, everyone)
    return report
