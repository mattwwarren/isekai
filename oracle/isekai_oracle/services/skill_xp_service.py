"""Skill XP fills from new patterns: accrue it from banked crossings, and report it (RFC 0017 A2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. Every number is a starting
value, tuning. Two jobs, each with one definition:

``accrue_banked`` is called by ``link_service._bank_crossings`` only after
``crossing_bank_service.bank_crossings`` has committed, so the bank is durable
before any of this runs, and nothing here can abort it or ``ingest_events``. It
is best-effort, in ``skill_pair_service.record_pairs``'s shape: it stages inside
a SAVEPOINT (``begin_nested``), commits through ``_commit_accrual``, and on a
failure logs ``skill_xp_accrual_failed`` and skips the batch's XP. A staging
failure is unwound by the savepoint alone (it deliberately does not call
``session.rollback()``, which would expire every instance in the link's
connection-lived session); only a failed commit rolls back. A skipped, bounded,
poisoned or failed accrual loses that crossing's XP, accepted: nothing re-derives
it from the bank rows. Skill XP can never exceed the bank, because it is staged
only for entries whose bank commit already succeeded, and each banked row yields
at most one gain.

Only a player (``body_service.has_body``) accrues; the boss's banked crossings
earn nothing. A body's XP lives in its open run's ``Run.skill_xp`` keyed by
actor, folded by ``domain/skill_xp_track.py``: a new motif or a strictly stronger
score earns ``skill_xp_earned(floor)``, a repeat earns nothing. No open run (or
an ambiguous one) means no XP, logged ``skill_xp_skipped_no_open_run``. An
unreadable stored state is never overwritten: that body's crossings are skipped
and logged (``malformed_state``), so the state stays frozen until the run ends.

Locking (``db/LOCK_ORDER.md``): ``run`` (rank 7) alone, on the host session,
after the bank commit and so with every lower rank released, inside the
savepoint, in ``run_id`` order through ``run_service.lock_open_run``, and
committed before returning even when nothing changed, so the row lock is never
left held. Nothing else is locked after ``run``.

``report`` is the refresh's ``skill_xp`` (``api/link_connection.py``): plain
columns, no lock, ``None`` for a non-player, no open run or an unreadable state.
``required`` is ``skill_xp_required`` at the stored ordinal (held at 1 until A4
advances it), the run's deepest floor (clamped to ``MAX_INPUT``) and the world
seed (``floors.service.seed_for_world``).

This module imports ``run_service`` and ``body_service`` but never
``link_service``, which imports it; ``link_service`` marks the growth due for
the actors ``accrue_banked`` returns.

Every log line names a body by ``body_service.actor_ref``, a pseudonym, never by
its raw actor id: the ECS formatter does not scrub extras.
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Sequence
from dataclasses import dataclass

from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.link_growth import SkillXp
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import skill_xp_track
from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_required
from isekai_oracle.floors.service import seed_for_world
from isekai_oracle.services import body_service, run_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing

LOGGER = logging.getLogger(__name__)

SKILL_XP_ACCRUED = "skill_xp_accrued"
"""INFO, once per body that gained, after the accrual's commit."""
SKILL_XP_SKIPPED_NO_OPEN_RUN = "skill_xp_skipped_no_open_run"
"""INFO, once per body per batch whose banked crossings found no open run."""
SKILL_XP_ACCRUAL_FAILED = "skill_xp_accrual_failed"
"""WARNING for a data-driven skip, ERROR with the traceback for an exception or a failed commit."""
SKILL_XP_STATE_UNREADABLE = "skill_xp_state_unreadable"
"""WARNING, from ``report``, when a body's stored state cannot be read."""

REASON_MALFORMED_STATE = "malformed_state"
REASON_EXCEPTION = "exception"
REASON_COMMIT_FAILED = "commit_failed"


@dataclass(frozen=True, slots=True)
class Accrued:
    """One body whose skill XP moved in a batch, and where it now stands."""

    actor: str
    run: str
    gained: int
    earned: int
    required: int
    ordinal: int


async def accrue_banked(session: AsyncSession, entries: Sequence[FlooredCrossing]) -> list[Accrued]:
    """Fold the batch's just-banked crossings into each player's skill XP; the bodies that gained.

    Call only after the bank's commit. Never raises (``CancelledError`` aside):
    every failure is logged and costs that batch's XP. A batch with no player's
    crossing reads nothing.
    """
    by_actor: dict[str, list[FlooredCrossing]] = {}
    for entry in entries:
        if body_service.has_body(entry.crossing.actor):
            by_actor.setdefault(entry.crossing.actor, []).append(entry)
    if not by_actor:
        return []
    try:
        async with session.begin_nested():
            accrued = await _stage(session, by_actor)
    except Exception as error:
        _log_failed(REASON_EXCEPTION, sorted(by_actor), None, _count(by_actor), error)
        return []
    try:
        await _commit_accrual(session)
    except Exception as error:
        _log_failed(REASON_COMMIT_FAILED, sorted(by_actor), None, _count(by_actor), error)
        await session.rollback()
        return []
    for each in accrued:
        LOGGER.info(
            SKILL_XP_ACCRUED,
            extra={
                **get_logging_context(),
                "world": settings.world_id,
                "actor_ref": body_service.actor_ref(each.actor),
                "run": each.run,
                "gained": each.gained,
                "earned": each.earned,
                "required": each.required,
                "ordinal": each.ordinal,
            },
        )
    return accrued


async def _commit_accrual(session: AsyncSession) -> None:
    """The commit of the staged XP, one line so a test can fail it alone."""
    await session.commit()


async def _stage(session: AsyncSession, by_actor: dict[str, list[FlooredCrossing]]) -> list[Accrued]:
    """Lock each touched open run in ``run_id`` order and fold its bodies' crossings, without committing."""
    world = settings.world_id
    runs: dict[str, list[str]] = {}
    for actor in sorted(by_actor):
        run_id = await run_service.open_run_for_actor(session, world, actor)
        if run_id is None:
            _log_no_open_run(actor, len(by_actor[actor]))
            continue
        runs.setdefault(run_id, []).append(actor)
    seed = seed_for_world(world)
    accrued: list[Accrued] = []
    for run_id in sorted(runs):
        row = await run_service.lock_open_run(session, world, run_id)
        if row is None:
            for actor in runs[run_id]:
                _log_no_open_run(actor, len(by_actor[actor]))
            continue
        stored = row.skill_xp
        updated: dict[str, object] = dict(stored) if isinstance(stored, dict) else {}
        run_changed = False
        for actor in runs[run_id]:
            moved = _fold(stored, actor, by_actor[actor], run_id)
            if moved is None:
                continue
            state, gained, changed = moved
            if changed:
                updated[actor] = {
                    "earned": state["earned"],
                    "ordinal": state["ordinal"],
                    "banked": dict(state["banked"]),
                }
                run_changed = True
            required = _required(state["ordinal"], row.deepest_floor, seed)
            accrued.extend(_accrued(actor, run_id, state, gained, required))
        if run_changed:
            # A new dict, assigned: JSONB has no in-place change tracking.
            row.skill_xp = updated
    return accrued


def _fold(
    stored: object, actor: str, entries: Sequence[FlooredCrossing], run_id: str
) -> tuple[skill_xp_track.SkillXpState, int, bool] | None:
    """``actor``'s state after its crossings and their gain; ``None`` when it is unreadable."""
    state = skill_xp_track.load_for(stored, actor)
    if state is None:
        _log_failed(REASON_MALFORMED_STATE, [actor], run_id, len(entries), None)
        return None
    before_banked = dict(state["banked"])
    gained = 0
    skips: Counter[skill_xp_track.Skip] = Counter()
    for entry in entries:
        accrual = skill_xp_track.accrue(state, entry.crossing.motif_id, entry.crossing.score, entry.floor)
        gained += accrual.gained
        if accrual.skip is not None:
            skips[accrual.skip] += 1
    for skip, count in sorted(skips.items()):
        _log_failed(skip.value, [actor], run_id, count, None)
    return state, gained, state["banked"] != before_banked


def _accrued(actor: str, run_id: str, state: skill_xp_track.SkillXpState, gained: int, required: int) -> list[Accrued]:
    """Return the post-commit log result only when XP actually moved."""
    if not gained:
        return []
    return [Accrued(actor, run_id, gained, state["earned"], required, state["ordinal"])]


async def report(session: AsyncSession, actor: str) -> SkillXp | None:
    """``actor``'s ``{earned, required}`` as the refresh carries it, or ``None``.

    ``None`` for a non-player, a body with no open run (or an ambiguous one), and
    a stored state that cannot be read, the last logged
    ``skill_xp_state_unreadable``. Plain columns and no lock; never raises on
    stored data.
    """
    if not body_service.has_body(actor):
        return None
    world = settings.world_id
    run_id = await run_service.open_run_for_actor(session, world, actor)
    if run_id is None:
        return None
    view = await run_service.skill_xp_view(session, world, run_id)
    if view is None:
        return None
    state = skill_xp_track.load_for(view.skill_xp, actor)
    if state is None:
        LOGGER.warning(
            SKILL_XP_STATE_UNREADABLE,
            extra={
                **get_logging_context(),
                "world": world,
                "actor_ref": body_service.actor_ref(actor),
                "run": run_id,
            },
        )
        return None
    required = _required(state["ordinal"], view.deepest_floor, seed_for_world(world))
    return SkillXp(earned=state["earned"], required=required)


def _required(ordinal: int, deepest_floor: int, seed: int) -> int:
    """The next offer's cost: the stored ordinal, the run's deepest floor clamped to the curve's ceiling, the seed."""
    return skill_xp_required(ordinal, min(deepest_floor, MAX_INPUT), seed)


def _count(by_actor: dict[str, list[FlooredCrossing]]) -> int:
    return sum(len(entries) for entries in by_actor.values())


def _log_no_open_run(actor: str, crossings: int) -> None:
    LOGGER.info(
        SKILL_XP_SKIPPED_NO_OPEN_RUN,
        extra={
            **get_logging_context(),
            "world": settings.world_id,
            "actor_ref": body_service.actor_ref(actor),
            "crossings": crossings,
        },
    )


def _log_failed(
    reason: str, actors: Sequence[str], run_id: str | None, crossings: int, error: Exception | None
) -> None:
    """One ``skill_xp_accrual_failed``: WARNING for a data-driven skip, ERROR with the traceback for an error."""
    extra = {
        **get_logging_context(),
        "world": settings.world_id,
        "reason": reason,
        "actor_refs": sorted(body_service.actor_ref(actor) for actor in actors),
        "run": run_id,
        "crossings": crossings,
        "error_type": type(error).__name__ if error is not None else None,
    }
    if error is None:
        LOGGER.warning(SKILL_XP_ACCRUAL_FAILED, extra=extra)
    else:
        LOGGER.exception(SKILL_XP_ACCRUAL_FAILED, extra=extra)
