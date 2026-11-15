"""The bravest's banked rite: generated at bestow time, shown by the next offer (RFC 0017 A5, #1065).

A player who bests floor five's bravest (D-BRAVEST, talked down or killed) is no longer granted the
rite on the spot. ``teaching_service`` enqueues the same taught job with an ``offer_id`` from
``bank_id_for``, so ``invention.service._work`` holds it at ``offered`` like any offer candidate.
Everything that decides what happens to that row lives here; ``offer_service`` only wires it in.

- **The bank row is the rite's only owner, and it never moves.** Its ``offer_id`` is the bank
  marker for life, consumed or not. No offer adopts, re-homes, releases or quarantines it.
- **The marker.** ``bank_offer_id`` is ``bravest_rite:<uuid4 hex>``. ``offer_id`` is any non-empty
  client string on the wire, so the suffix is random: a guessable marker would let another actor's
  ``offer_request`` or ``offer_choice`` name the banked row. Nothing in SQL matches on the prefix; a
  client id that starts with it is an ordinary offer id.
- **A rite row** is a taught job with no parents and an ``offer_id`` (``is_rite``): only
  ``enqueue_taught`` sets ``teacher_persona_id``, and a persona's teaching carries no ``offer_id``.
- **Who banks.** ``bank_id_for`` gives a marker only to an actor that may ask for an offer
  (``social.offer_withheld_kind``). The boss and the ``player:`` id with an empty peer keep the
  grant on the spot: a rite banked for them could never be asked for.
- **Body scope.** A rite belongs to the actor's open body iff the row was created at or after that
  body's ``started_at``. A keep-nothing death opens a later body, so the old body's rite is never
  shown again, and a pick after the body ended grants nothing (``in_open_body``, D-KEEP).
- **Delivery** (``frame``): every offer frame is recomposed from its own ``offered`` rows plus the
  body's unconsumed, ``offered`` rite. An own card of the rite's motif is left out first; past
  ``MAX_OFFER_CANDIDATES`` the lowest-ranked cards are left out (``lowest_ranked``). Nothing is
  written: a left-out row stays ``offered`` until the resolution declines it. Two offers may show
  the same rite.
- **Consumption** (``consume``): only at resolution, as one guarded ``UPDATE ... WHERE id = :rite
  AND consumed_at IS NULL`` that records ``consumed_by_offer``, ``consumed_at`` and
  ``consumed_reason``. Those columns are the audit. A pick grants only if that update moved the row
  (``pick``); any other resolution of an offer that showed the rite consumes it as declined
  (``pass_on``). An abandoned offer consumes nothing.

Deliberately accepted (oracle/CLAUDE.md, "The bravest's rite"): the marker overloads ``offer_id``;
a banked job takes offer slot priority and feeds the offer latency window; the export and
evaluation tooling see a rite as a permanent one-row offer.

Imported by ``offer_service`` and ``teaching_service`` only. ``link_service`` (which imports
``teaching_service``) is imported for its ``IssuedRite`` annotation only, so there is no cycle.
"""

from __future__ import annotations

import logging
from collections.abc import Iterable, Sequence
from enum import StrEnum
from typing import TYPE_CHECKING, NamedTuple
from uuid import UUID, uuid4

import sqlalchemy as sa
from sqlalchemy import ColumnElement, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.link_offer import MAX_OFFER_CANDIDATES
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.body import Body
from isekai_oracle.models.invention_job import RETIRABLE_STATUSES, InventionJob, JobStatus
from isekai_oracle.services import offer_upgrade_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.services.offer_upgrade_service import UpgradeKey

if TYPE_CHECKING:
    # Annotation only: ``link_service`` imports ``teaching_service``, which imports this module.
    from isekai_oracle.services.link_service import IssuedRite

LOGGER = logging.getLogger(__name__)

BANK_PREFIX = "bravest_rite:"
"""The prefix of a banked rite's ``offer_id``. A label for people reading rows; no query matches on it."""


class Consumed(StrEnum):
    """Why a rite was consumed: the values ``invention_job.consumed_reason`` holds."""

    PICKED = "picked"
    DECLINED = "declined"
    BODY_ENDED = "body_ended"


class PickResult(StrEnum):
    """What a pick of a shown rite did. Only ``GRANTED`` grants."""

    GRANTED = "granted"
    ALREADY_CONSUMED = "already_consumed"
    BODY_ENDED = "body_ended"
    UNGRANTABLE = "ungrantable"


class Frame(NamedTuple):
    """One offer frame: the own rows it shows, the rite it shows (or ``None``) and the own rows it left out."""

    own: list[InventionJob]
    rite: InventionJob | None
    dropped: list[UUID]


def bank_offer_id() -> str:
    """A fresh, unguessable bank marker: ``bravest_rite:<uuid4 hex>``."""
    return f"{BANK_PREFIX}{uuid4().hex}"


def bank_id_for(actor: str) -> str | None:
    """A bank marker for a rite taught to ``actor``, or ``None`` when ``actor`` can never ask for an offer."""
    return bank_offer_id() if social.offer_withheld_kind(actor) is None else None


def is_rite(job: InventionJob) -> bool:
    """Whether ``job`` is a bravest's rite: taught, parentless, and under a bank marker."""
    return (
        job.teacher_persona_id is not None and not offer_upgrade_service.job_parents(job) and job.offer_id is not None
    )


def same_motif(rows: Iterable[InventionJob], motif_id: str) -> list[UUID]:
    """The ``offered`` new-skill cards of ``motif_id``: what a rite of that motif would duplicate.

    An upgrade card of the same motif is kept, as the build path keeps it (``excluding`` filters bank
    news only).
    """
    return [
        job.id
        for job in rows
        if job.status is JobStatus.OFFERED
        and not offer_upgrade_service.job_parents(job)
        and not is_rite(job)
        and job.motif_id == motif_id
    ]


def excluding(banked: Sequence[BankedMotif], motif_id: str | None) -> list[BankedMotif]:
    """``banked`` less the rite's motif, so an offer never shows two cards of one motif."""
    return [row for row in banked if row.motif_id != motif_id]


def lowest_ranked(rows: Iterable[InventionJob], upgrade_order: Sequence[UpgradeKey], count: int) -> list[UUID]:
    """The ``count`` worst-ranked of an offer's ``offered`` cards, worst first.

    The rank is recomputed from what is stored. A new-skill card ranks by the offer's own order,
    ``(-score, motif_id)`` (``motifs.selection``), its score read back from ``crossing_json``: the
    lowest score is worst, and on a tie the greater motif id. An upgrade card ranks by its position in
    ``upgrade_order`` (the rotation, ``offer_upgrade_service.rank``): the last is worst, and a key no
    longer listed ranks after every listed one. Every new-skill card goes before any upgrade, so the
    offer keeps an upgrade while it has a new-skill card to give up. The final tie-break is the greater
    ``(motif_id, parents, id)``, so the choice is deterministic.
    """
    if count <= 0:
        return []
    cards = list(rows)
    position = {key: index for index, key in enumerate(upgrade_order)}
    news = [job for job in cards if not offer_upgrade_service.job_parents(job)]
    upgrades = [job for job in cards if offer_upgrade_service.job_parents(job)]
    worst_news = sorted(news, key=lambda job: (-_score(job), *_tie_break(job)), reverse=True)
    worst_upgrades = sorted(
        upgrades, key=lambda job: (position.get(_upgrade_key(job), len(position)), *_tie_break(job)), reverse=True
    )
    return [job.id for job in [*worst_news, *worst_upgrades][:count]]


def _score(job: InventionJob) -> float:
    """The score a card's crossing was written with, ``0.0`` when it carries none (a verb fallback's is 0)."""
    return float((job.crossing_json or {}).get("score", 0.0))


def _tie_break(job: InventionJob) -> tuple[str, str, str, str]:
    return (job.motif_id, job.parent_skill_id or "", job.second_parent_skill_id or "", str(job.id))


def _upgrade_key(job: InventionJob) -> UpgradeKey:
    return (job.parent_skill_id or "", job.second_parent_skill_id)


def _shown(rite: InventionJob | None) -> InventionJob | None:
    """``rite`` if it can be shown: only an ``offered`` row ever enters a frame."""
    return rite if rite is not None and rite.status is JobStatus.OFFERED else None


def _overflow(
    offered: Sequence[InventionJob], rite: InventionJob | None
) -> tuple[list[UUID], list[InventionJob], int]:
    """``(same-motif ids, the rest, how many of the rest must go)`` for a frame showing ``rite``."""
    if rite is None:
        return [], list(offered), 0
    dupes = same_motif(offered, rite.motif_id)
    rest = [job for job in offered if job.id not in dupes]
    return dupes, rest, len(rest) + 1 - MAX_OFFER_CANDIDATES


def compose(offered: Sequence[InventionJob], rite: InventionJob | None, upgrade_order: Sequence[UpgradeKey]) -> Frame:
    """The pure half of ``frame``: the offer's ``offered`` own rows recomposed around the banked rite.

    With no rite, or one not ``offered`` yet, the rows are the frame unchanged. Otherwise the rite
    takes one of ``MAX_OFFER_CANDIDATES`` cards: an own card of its motif is left out first, then the
    lowest-ranked of the rest (``lowest_ranked``) until the frame fits.
    """
    shown = _shown(rite)
    dupes, rest, count = _overflow(offered, shown)
    dropped = [*dupes, *lowest_ranked(rest, upgrade_order, count)]
    return Frame(own=[job for job in offered if job.id not in dropped], rite=shown, dropped=dropped)


def _banked_clauses(actor: str) -> list[ColumnElement[bool]]:
    """The actor's unconsumed, retirable rite of its open body. No open body row matches nothing."""
    body_started = (
        select(col(Body.started_at)).where(col(Body.actor) == actor, col(Body.ended_at).is_(None)).scalar_subquery()
    )
    return [
        col(InventionJob.actor) == actor,
        col(InventionJob.teacher_persona_id).is_not(None),
        col(InventionJob.parent_skill_id).is_(None),
        col(InventionJob.second_parent_skill_id).is_(None),
        col(InventionJob.offer_id).is_not(None),
        col(InventionJob.consumed_at).is_(None),
        col(InventionJob.status).in_(sorted(RETIRABLE_STATUSES)),
        col(InventionJob.created_at) >= body_started,
    ]


async def banked_rite(session: AsyncSession, actor: str) -> InventionJob | None:
    """The actor's banked rite (at most one per body), refreshed past the identity map, or ``None``."""
    result = await session.execute(
        select(InventionJob)
        .where(*_banked_clauses(actor))
        .order_by(col(InventionJob.created_at).desc())
        .limit(1)
        .execution_options(populate_existing=True)
    )
    rite: InventionJob | None = result.scalars().first()
    return rite


async def banked_rite_id(session: AsyncSession, actor: str) -> UUID | None:
    """The id of ``banked_rite``, read alone: what an offer's collection waits on."""
    result = await session.execute(
        select(col(InventionJob.id))
        .where(*_banked_clauses(actor))
        .order_by(col(InventionJob.created_at).desc())
        .limit(1)
    )
    rite_id: UUID | None = result.scalars().first()
    return rite_id


async def in_open_body(session: AsyncSession, rite: InventionJob) -> bool:
    """Whether ``rite`` belongs to its actor's open body: created at or after that body's ``started_at``.

    A plain statement-level read with no ``body`` lock (``db/LOCK_ORDER.md``): a death committing in
    the same instant is the accepted residual.
    """
    result = await session.execute(
        select(sa.literal(True)).where(
            col(Body.actor) == rite.actor, col(Body.ended_at).is_(None), col(Body.started_at) <= rite.created_at
        )
    )
    return result.first() is not None


async def _upgrade_order(session: AsyncSession, actor: str, offer_id: str) -> list[UpgradeKey]:
    """The actor's upgrade options in rotation order, as the offer ranked them: plain, non-locking reads."""
    options = offer_upgrade_service.rank(
        await offer_upgrade_service.list_upgrades(session, actor),
        await offer_upgrade_service.passed_on(session, actor, offer_id),
    )
    return [option.key for option in options]


async def frame(session: AsyncSession, actor: str, offer_id: str, offered: Sequence[InventionJob]) -> Frame:
    """The frame ``offer_id`` delivers: its ``offered`` own rows plus the actor's banked rite (``compose``).

    Plain reads only, no write and no lock, so a re-ask recomposes the same frame. The two upgrade
    queries run only when the overflow cannot be met from new-skill cards. Logs ``offer_rite_shown``
    when the rite is in the frame.
    """
    rite = await banked_rite(session, actor)
    _, rest, count = _overflow(offered, _shown(rite))
    news = sum(1 for job in rest if not offer_upgrade_service.job_parents(job))
    order = await _upgrade_order(session, actor, offer_id) if count > news else []
    composed = compose(offered, rite, order)
    if composed.rite is not None:
        LOGGER.info(
            "offer_rite_shown",
            extra={
                **get_logging_context(),
                "actor": actor,
                "offer_id": offer_id,
                "job_id": str(composed.rite.id),
                "motif_id": composed.rite.motif_id,
                "dropped": [str(job_id) for job_id in composed.dropped],
            },
        )
    return composed


async def consume(session: AsyncSession, rite_id: UUID, offer_id: str, reason: Consumed) -> bool:
    """The one guarded consume, uncommitted: whether this call moved the row (``rowcount == 1``).

    ``UPDATE invention_job SET consumed_by_offer, consumed_at, consumed_reason WHERE id = :rite AND
    consumed_at IS NULL``. A decline and an ended body also set ``status`` to ``declined``; a pick's
    status is set by the grant. Two offers that showed the same rite race here, and only the first
    moves a row.
    """
    values: dict[str, object] = {
        "consumed_by_offer": offer_id,
        "consumed_at": sa.func.now(),
        "consumed_reason": reason.value,
    }
    if reason is not Consumed.PICKED:
        values["status"] = JobStatus.DECLINED
    result = await session.execute(
        update(InventionJob)
        .where(col(InventionJob.id) == rite_id, col(InventionJob.consumed_at).is_(None))
        .values(**values)
    )
    return int(result.rowcount) == 1


async def pick(session: AsyncSession, shown: IssuedRite, offer_id: str) -> PickResult:
    """Consume the shown rite as picked and grant it, if this offer is the one that consumes it.

    A rite whose body has ended is consumed as ``body_ended`` and grants nothing. A consume that
    moves no row (another offer consumed it) grants nothing. Otherwise the grant commits the consume
    with it; a grant that fails rolls the consume back, so the rite stays banked.
    """
    rite = await session.get(InventionJob, shown.job_id, populate_existing=True)
    if rite is None:
        return _not_granted(shown, offer_id, PickResult.ALREADY_CONSUMED)
    if not await in_open_body(session, rite):
        moved = await consume(session, shown.job_id, offer_id, Consumed.BODY_ENDED)
        await session.commit()
        return _not_granted(shown, offer_id, PickResult.BODY_ENDED if moved else PickResult.ALREADY_CONSUMED)
    if not await consume(session, shown.job_id, offer_id, Consumed.PICKED):
        await session.commit()
        return _not_granted(shown, offer_id, PickResult.ALREADY_CONSUMED)
    if not await in_open_body(session, rite):
        await session.rollback()
        moved = await consume(session, shown.job_id, offer_id, Consumed.BODY_ENDED)
        await session.commit()
        return _not_granted(shown, offer_id, PickResult.BODY_ENDED if moved else PickResult.ALREADY_CONSUMED)
    if not await invention_service.grant_offer_candidate(session, rite):
        await session.rollback()
        return _not_granted(shown, offer_id, PickResult.UNGRANTABLE)
    _log_consumed(shown, offer_id, Consumed.PICKED)
    return PickResult.GRANTED


async def pass_on(session: AsyncSession, shown: IssuedRite, offer_id: str) -> Consumed | None:
    """Consume the shown rite as declined (``body_ended`` once its body has ended), and commit.

    For every resolution of an offer that showed the rite other than a rite pick. ``None`` when
    another offer had already consumed it.
    """
    rite = await session.get(InventionJob, shown.job_id, populate_existing=True)
    if rite is None:
        return None
    reason = Consumed.DECLINED if await in_open_body(session, rite) else Consumed.BODY_ENDED
    moved = await consume(session, shown.job_id, offer_id, reason)
    await session.commit()
    if not moved:
        _not_granted(shown, offer_id, PickResult.ALREADY_CONSUMED)
        return None
    _log_consumed(shown, offer_id, reason)
    return reason


def _log_consumed(shown: IssuedRite, offer_id: str, reason: Consumed) -> None:
    LOGGER.info(
        "offer_rite_consumed",
        extra={
            **get_logging_context(),
            "actor": shown.actor,
            "offer_id": offer_id,
            "job_id": str(shown.job_id),
            "reason": reason.value,
        },
    )


def _not_granted(shown: IssuedRite, offer_id: str, result: PickResult) -> PickResult:
    LOGGER.warning(
        "offer_rite_not_granted",
        extra={
            **get_logging_context(),
            "actor": shown.actor,
            "offer_id": offer_id,
            "job_id": str(shown.job_id),
            "reason": result.value,
        },
    )
    return result
