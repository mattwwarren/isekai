"""The bravest's banked rite: generated at bestow time, carried by the next offer (RFC 0017 A5, #1065).

A player who bests floor five's bravest (D-BRAVEST, talked down or killed) is no longer granted the
rite on the spot. ``teaching_service`` enqueues the same taught job with an ``offer_id`` from
``bank_id_for``, so ``invention.service._work`` holds it at ``offered`` like any offer candidate, and
the actor's next offer carries it as a guaranteed card. Everything that decides what happens to that
row lives here; ``offer_service`` only wires it in.

- **The marker.** ``bank_offer_id`` is ``bravest_rite:<uuid4 hex>``. ``offer_id`` is any non-empty
  client string on the wire, so the suffix is random: a guessable marker would let another actor's
  ``offer_request`` or ``offer_choice`` name the banked row. Nothing in SQL matches on the prefix; a
  client id that starts with it is an ordinary offer id.
- **A rite row** is a taught job with no parents and an ``offer_id`` (``is_rite``): only
  ``enqueue_taught`` sets ``teacher_persona_id``, and a persona's teaching carries no ``offer_id``.
- **Who banks.** ``bank_id_for`` gives a marker only to an actor that may ask for an offer
  (``social.offer_withheld_kind``, the gate ``offer_service`` enforces). The boss and the ``player:``
  id with an empty peer keep the grant on the spot: a rite banked for them could never be asked for.
- **Body scope.** A rite belongs to the actor's open body iff the row was created at or after that
  body's ``started_at``. A keep-nothing death opens a later body, so the old body's rite is never
  adopted again (dropped with the body, D-KEEP and D-BRAVEST).
- **Adoption** (``adopt_for_offer``, the build path): one ``UPDATE`` rewrites a live rite's
  ``offer_id`` to the new offer, in any retirable status (a rite still generating is waited on). A
  rite inside another offer's running collection (``busy``) is left alone; one under an offer that is
  delivered but never answered is re-homed.
- **Top-up** (``top_up``, the re-ask of an offer persisted before the bestow): the same adoption,
  then the offer is trimmed back to ``MAX_OFFER_CANDIDATES``. A deliverable new-skill card of the
  rite's motif goes first, then ``lowest_ranked`` picks the rest from stored data. Victims are
  declined as superseded, so the offer stays open.
- **Release** (``release``): a compare-and-swap that moves a rite out from under an offer to a fresh
  marker. ``offer_service`` calls it at the offer deadline for a rite still generating and, before a
  pick, for a rite the player was never shown (``undelivered``), so neither is consumed.

Deliberately accepted (oracle/CLAUDE.md, "The bravest's rite"): the marker overloads ``offer_id``
(a column or a status would need a migration); a banked job takes offer slot priority and feeds the
offer latency window; the export and evaluation tooling see an unadopted rite as a one-row offer.

Imported by ``offer_service`` and ``teaching_service`` only, so there is no cycle.
"""

from __future__ import annotations

import logging
from collections.abc import Iterable, Sequence
from typing import NamedTuple
from uuid import UUID, uuid4

from sqlalchemy import ColumnElement, or_, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.link_offer import MAX_OFFER_CANDIDATES
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import social
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.body import Body
from isekai_oracle.models.invention_job import RETIRABLE_STATUSES, UNFINISHED_STATUSES, InventionJob, JobStatus
from isekai_oracle.services import offer_upgrade_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.services.offer_upgrade_service import UpgradeKey

LOGGER = logging.getLogger(__name__)

BANK_PREFIX = "bravest_rite:"
"""The prefix of a banked rite's ``offer_id``. A label for people reading rows; no query matches on it."""

RITE_RELEASE_PENDING = "_rite_release_pending"
"""The crossing-json key used to durably quarantine a failed release."""


class RiteCard(NamedTuple):
    """One rite an offer carries: its job and its motif (the motif is kept off the offer's other cards)."""

    job_id: UUID
    motif_id: str


class TopUp(NamedTuple):
    """What a re-ask's top-up did: the offer's live ids now, the rites it adopted and the cards it replaced."""

    job_ids: list[UUID]
    rites: list[RiteCard]
    replaced: list[UUID]


def bank_offer_id() -> str:
    """A fresh, unguessable bank marker: ``bravest_rite:<uuid4 hex>``."""
    return f"{BANK_PREFIX}{uuid4().hex}"


def bank_id_for(actor: str) -> str | None:
    """A bank marker for a rite taught to ``actor``, or ``None`` when ``actor`` can never ask for an offer."""
    return bank_offer_id() if social.offer_withheld_kind(actor) is None else None


def is_rite(job: InventionJob) -> bool:
    """Whether ``job`` is a bravest's rite: taught, parentless, and under an offer id or a bank marker."""
    return (
        job.teacher_persona_id is not None and not offer_upgrade_service.job_parents(job) and job.offer_id is not None
    )


def carries_rite(rows: Iterable[InventionJob]) -> bool:
    """Whether any of an offer's rows is a rite, in any status."""
    return any(is_rite(job) for job in rows)


def rite_ids(rows: Iterable[InventionJob]) -> set[UUID]:
    """The ids of the rites among ``rows`` that are still generating (queued or running)."""
    return {job.id for job in rows if is_rite(job) and job.status in UNFINISHED_STATUSES}


def undelivered(rows: Iterable[InventionJob], in_flight_ids: Iterable[UUID]) -> list[UUID]:
    """The rites among an offer's ``rows`` the player has not been shown.

    Only an ``offered`` row ever enters a frame, so a queued or running rite is undelivered in any
    process. An ``offered`` rite still listed by the offer's registered collection (``in_flight_ids``)
    has not been marked ready yet: the collection pops its flight and marks the frame with no await
    between, so "in flight" and "in a marked frame" never overlap.
    """
    flying = set(in_flight_ids)
    return [
        job.id
        for job in rows
        if is_rite(job)
        and job.status in RETIRABLE_STATUSES
        and (
            job.status in UNFINISHED_STATUSES
            or (job.status is JobStatus.OFFERED and job.id in flying)
            or (job.crossing_json or {}).get(RITE_RELEASE_PENDING) == job.offer_id
        )
    ]


def deliverable(rows: Iterable[InventionJob]) -> list[InventionJob]:
    """The rows that can still reach a frame: queued, running or offered."""
    return [job for job in rows if job.status in RETIRABLE_STATUSES]


def same_motif(rows: Iterable[InventionJob], motif_id: str) -> list[UUID]:
    """The deliverable new-skill cards of ``motif_id``: what a rite of that motif would duplicate.

    An upgrade card of the same motif is kept, as the build path keeps it (``excluding`` filters bank
    news only).
    """
    return [
        job.id
        for job in deliverable(rows)
        if not offer_upgrade_service.job_parents(job) and not is_rite(job) and job.motif_id == motif_id
    ]


def without_rites(rows: Iterable[InventionJob]) -> list[UUID]:
    """The ids of every row that is not a rite, in order: what an R7 supersede may retire."""
    return [job.id for job in rows if not is_rite(job)]


def excluding(banked: Sequence[BankedMotif], rites: Sequence[RiteCard]) -> list[BankedMotif]:
    """``banked`` less any motif a rite already carries, so an offer never shows two cards of one motif."""
    taken = {rite.motif_id for rite in rites}
    return [row for row in banked if row.motif_id not in taken]


def lowest_ranked(rows: Iterable[InventionJob], upgrade_order: Sequence[UpgradeKey], count: int) -> list[UUID]:
    """The ``count`` worst-ranked deliverable cards of a persisted offer, worst first.

    The rank is recomputed from what is stored. A new-skill card ranks by the offer's own order,
    ``(-score, motif_id)`` (``motifs.selection``), its score read back from ``crossing_json``: the
    lowest score is worst, and on a tie the greater motif id. An upgrade card ranks by its position in
    ``upgrade_order`` (the rotation, ``offer_upgrade_service.rank``): the last is worst, and a key no
    longer listed ranks after every listed one. Every new-skill card goes before any upgrade, so the
    offer keeps an upgrade while it has a new-skill card to give up. A terminal row is never returned.
    The final tie-break is the greater ``(motif_id, parents, id)``, so the choice is deterministic.
    """
    if count <= 0:
        return []
    cards = deliverable(rows)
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


async def adopt_for_offer(session: AsyncSession, actor: str, offer_id: str, *, busy: frozenset[str]) -> list[RiteCard]:
    """Move the actor's live rite under ``offer_id``, the build path's adoption, and commit.

    ``busy`` is the set of offers with a collection in flight; a rite under one of them, other than
    ``offer_id`` itself, is not taken. At most one rite exists per body, so at most one row moves.
    """
    rites = await _adopt(session, actor, offer_id, busy)
    await session.commit()
    for rite in rites:
        _log_carried(actor, offer_id, rite, via="build", replaced=[])
    return rites


async def top_up(
    session: AsyncSession, actor: str, offer_id: str, live: Sequence[InventionJob], busy: frozenset[str]
) -> TopUp | None:
    """Add the actor's live rite to an already-persisted offer, replacing cards past the cap; ``None`` if none.

    ``live`` is the offer's rows as read under its advisory lock (superseded rows left out). The
    adoption, the retire of the replaced cards and their commit land as one transaction:
    ``decline_offer_candidates`` commits it, or a plain commit does when nothing is replaced. Only
    deliverable rows count toward the cap or are replaced: a rejected or failed card can never be
    delivered, and declining one would replace nothing.
    """
    rites = await _adopt(session, actor, offer_id, busy)
    if not rites:
        return None
    adopted = {rite.job_id for rite in rites}
    others = [job for job in live if job.id not in adopted]
    dupes = [job_id for rite in rites for job_id in same_motif(others, rite.motif_id)]
    rest = [job for job in deliverable(others) if job.id not in dupes]
    free = len(rest) + len(rites) - MAX_OFFER_CANDIDATES
    news = sum(1 for job in rest if not offer_upgrade_service.job_parents(job))
    order = await _upgrade_order(session, actor, offer_id) if free > news else []
    victims = [*dupes, *lowest_ranked(rest, order, free)]
    if victims:
        await invention_service.decline_offer_candidates(session, victims, superseded=True, offer_id=offer_id)
    else:
        await session.commit()
    for rite in rites:
        _log_carried(actor, offer_id, rite, via="top_up", replaced=victims)
    kept = [job.id for job in others if job.id not in victims]
    return TopUp(job_ids=[*kept, *adopted], rites=rites, replaced=victims)


async def release(session: AsyncSession, offer_id: str, job_ids: Iterable[UUID], *, commit: bool = True) -> int:
    """Move each rite in ``job_ids`` out from under ``offer_id`` to a fresh bank marker. Returns how many moved.

    A compare-and-swap on the offer id and a retirable status, so a row something else already moved
    is left alone, and a rite that lands ``offered`` between the caller's read and this statement is
    still moved. Logs nothing: it has no actor, and an uncommitted release (``commit=False``, the pick
    path) may still be rolled back; the callers log.
    """
    moved = 0
    for job_id in job_ids:
        result = await session.execute(
            update(InventionJob)
            .where(
                col(InventionJob.id) == job_id,
                col(InventionJob.offer_id) == offer_id,
                col(InventionJob.status).in_(sorted(RETIRABLE_STATUSES)),
            )
            .values(
                offer_id=bank_offer_id(),
                crossing_json=col(InventionJob.crossing_json).op("-")(RITE_RELEASE_PENDING),
            )
        )
        moved += int(result.rowcount)
    if commit:
        await session.commit()
    return moved


async def mark_release_pending(session: AsyncSession, offer_id: str, job_ids: Iterable[UUID]) -> int:
    """Durably quarantine rites whose release could not be committed.

    The marker survives a later ``running -> offered`` transition because that transition does not rewrite
    ``crossing_json``. A later pick therefore still treats the row as undelivered and retries the release.
    """
    result = await session.execute(
        select(InventionJob).where(
            col(InventionJob.id).in_(list(job_ids)),
            col(InventionJob.offer_id) == offer_id,
            col(InventionJob.status).in_(sorted(RETIRABLE_STATUSES)),
        )
    )
    rows = list(result.scalars().all())
    for job in rows:
        crossing = dict(job.crossing_json)
        crossing[RITE_RELEASE_PENDING] = offer_id
        job.crossing_json = crossing
    await session.commit()
    return len(rows)


async def has_adoptable(session: AsyncSession, actor: str, offer_id: str, *, busy: frozenset[str]) -> bool:
    """Whether ``actor`` has a rite ``_adopt`` would take for ``offer_id``: one plain, non-locking read.

    The re-ask's probe: a re-ask with nothing to top up must take no lock and write nothing, as a re-ask
    did before A5. A rite banked between this read and the next ask rides that next ask.
    """
    result = await session.execute(select(col(InventionJob.id)).where(*_adoptable(actor, offer_id, busy)).limit(1))
    return result.first() is not None


async def _adopt(session: AsyncSession, actor: str, offer_id: str, busy: frozenset[str]) -> list[RiteCard]:
    """The adoption ``UPDATE``, uncommitted: every live rite ``_adoptable`` names moves under ``offer_id``."""
    result = await session.execute(
        update(InventionJob)
        .where(*_adoptable(actor, offer_id, busy))
        .values(offer_id=offer_id)
        .returning(col(InventionJob.id), col(InventionJob.motif_id))
    )
    return [RiteCard(job_id=job_id, motif_id=motif_id) for job_id, motif_id in result.all()]


def _adoptable(actor: str, offer_id: str, busy: frozenset[str]) -> list[ColumnElement[bool]]:
    """Every live rite of ``actor``'s open body that no other live offer holds.

    The ``offer_id = :offer`` arm makes adoption idempotent, so a rebuild of the same offer (R7)
    re-adopts its own rite. With no open body row the body predicate is NULL and nothing matches.
    """
    body_started = (
        select(col(Body.started_at)).where(col(Body.actor) == actor, col(Body.ended_at).is_(None)).scalar_subquery()
    )
    clauses = [
        col(InventionJob.actor) == actor,
        col(InventionJob.teacher_persona_id).is_not(None),
        col(InventionJob.parent_skill_id).is_(None),
        col(InventionJob.second_parent_skill_id).is_(None),
        col(InventionJob.offer_id).is_not(None),
        col(InventionJob.status).in_(sorted(RETIRABLE_STATUSES)),
        col(InventionJob.created_at) >= body_started,
    ]
    held_elsewhere = sorted(busy - {offer_id})
    if held_elsewhere:
        clauses.append(or_(col(InventionJob.offer_id) == offer_id, col(InventionJob.offer_id).not_in(held_elsewhere)))
    return clauses


async def _upgrade_order(session: AsyncSession, actor: str, offer_id: str) -> list[UpgradeKey]:
    """The actor's upgrade options in rotation order, as the offer ranked them: plain, non-locking reads."""
    options = offer_upgrade_service.rank(
        await offer_upgrade_service.list_upgrades(session, actor),
        await offer_upgrade_service.passed_on(session, actor, offer_id),
    )
    return [option.key for option in options]


def _log_carried(actor: str, offer_id: str, rite: RiteCard, *, via: str, replaced: Sequence[UUID]) -> None:
    LOGGER.info(
        "offer_rite_carried",
        extra={
            **get_logging_context(),
            "actor": actor,
            "offer_id": offer_id,
            "job_id": str(rite.job_id),
            "motif_id": rite.motif_id,
            "via": via,
            "replaced": [str(job_id) for job_id in replaced],
        },
    )
