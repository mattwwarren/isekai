"""Count how often two held skills are paired, and say which pairs a level-up may fuse (RFC 0015 A5, proposal D-FUSE).

Three jobs, each with one definition: ``record_pairs`` is the counting step of
``link_service.ingest_events``, ``delete_pairs_for`` forgets a skill's pairs when
the skill goes, and ``fusable_pairs`` / ``fusable_pair`` are the one place that
says whether a pair currently qualifies. The offer lists from the first and the
pick is vetted against the second, so the two cannot disagree.

This module imports only models, ``domain``, ``db.locking`` and the contract. It
must not import ``skill_service``, ``invention.service`` or ``mining_service``:
``invention.service`` calls ``delete_pairs_for`` when it retires a fusion's
parents, and ``skill_service`` imports ``invention.service``, so any of those
imports would close a cycle.

Every read here is a column select, never an entity read. The link's session is
connection-lived with ``expire_on_commit=False`` (``db/session.py``), so an entity
read could be served a stale copy from its identity map; a column select cannot.

Locking (``db/LOCK_ORDER.md``, 6a): pair rows come after ``skills``. ``record_pairs``
runs after ``credit_fires`` has committed and locks only pair rows, through
``lock_or_create_rows``, which sorts; ``delete_pairs_for`` is called by a caller that
already holds ``skills`` and takes its pair rows in the same key order. Neither can
deadlock the other, and neither takes ``skills`` while holding a pair row.
"""

from __future__ import annotations

import logging
from collections import Counter
from collections.abc import Sequence
from datetime import datetime
from typing import Any

from sqlalchemy import delete as sql_delete
from sqlalchemy import or_, select, tuple_
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.contract.event import Event
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.db.locking import lock_or_create_rows
from isekai_oracle.domain import skill_pairs, social
from isekai_oracle.domain.offer_evidence import is_offer_evidence
from isekai_oracle.domain.skill_pairs import HeldSkill
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.invention_job import UNFINISHED_STATUSES, InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.skill_pair import SkillPairCount

LOGGER = logging.getLogger(__name__)

PAIR_KEY_FIELDS = ["actor", "elder_id", "younger_id"]
SKILLS_PER_PAIR = 2


async def record_pairs(session: AsyncSession, events: Sequence[Event]) -> None:
    """Add each credited event's skill pairs to the counts, and never fail the batch for it.

    ``events`` are the batch's credited events only, so a replayed frame cannot count twice.
    An actor that cannot hold skills (``social.invention_withheld_kind``) and an event that
    fired nothing are skipped, and with nothing left no query runs.

    Best-effort: the batch also carries the credited events' grants and delivery, and the
    counter's only failure mode is a missed count for that batch. A failure inside the
    savepoint is unwound by the savepoint itself (the ``try`` encloses it), logged and
    skipped; it deliberately does not call ``session.rollback()``, which would expire every
    instance in the link's connection-lived session. A failed commit leaves the session in a
    failed-transaction state the next step would trip over, so only that path rolls back.
    """
    relevant = [
        event for event in events if event.skills_fired and social.invention_withheld_kind(event.actor) is None
    ]
    if not relevant:
        return
    try:
        async with session.begin_nested():
            await _stage_counts(session, relevant)
    except Exception:
        _log_failed(events)
        return
    try:
        await _commit_pairs(session)
    except Exception:
        _log_failed(events)
        await session.rollback()


async def _commit_pairs(session: AsyncSession) -> None:
    """The commit of the staged counts, one line so a test can fail it alone."""
    await session.commit()


def _log_failed(events: Sequence[Event]) -> None:
    LOGGER.exception(
        "skill_pair_record_failed",
        extra={
            **get_logging_context(),
            "actors": sorted({event.actor for event in events if event.skills_fired}),
            "events": len(events),
        },
    )


async def _stage_counts(session: AsyncSession, events: Sequence[Event]) -> None:
    """Fold ``events`` into pair counts and upsert them, locked in key order, without committing."""
    actors = sorted({event.actor for event in events})
    held = await _held_by_actor(session, actors)
    totals: Counter[tuple[str, str, str]] = Counter()
    for actor in actors:
        actor_held = held.get(actor, {})
        if len(actor_held) < SKILLS_PER_PAIR:
            continue
        window = await _window_for(session, actor) if any(skill.chains for skill in actor_held.values()) else []
        counted = skill_pairs.count_pairs([event for event in events if event.actor == actor], actor_held, window)
        for (elder, younger), count in counted.items():
            totals[(actor, elder, younger)] += count
    if not totals:
        return
    locked = await lock_or_create_rows(
        session,
        SkillPairCount,
        PAIR_KEY_FIELDS,
        [{"actor": actor, "elder_id": elder, "younger_id": younger, "count": 0} for actor, elder, younger in totals],
    )
    for key, row in locked.items():
        row.count += totals[(str(key[0]), str(key[1]), str(key[2]))]


async def _held_by_actor(session: AsyncSession, actors: Sequence[str]) -> dict[str, dict[str, HeldSkill]]:
    result = await session.execute(
        select(
            col(GrantedSkill.id),
            col(GrantedSkill.actor),
            col(GrantedSkill.motif_id),
            col(GrantedSkill.granted_at),
            col(GrantedSkill.skill_json),
        ).where(col(GrantedSkill.actor).in_(list(actors)))
    )
    held: dict[str, dict[str, HeldSkill]] = {}
    for skill_id, actor, motif_id, granted_at, document in result.all():
        held.setdefault(actor, {})[skill_id] = skill_pairs.held_from_document(skill_id, motif_id, granted_at, document)
    return held


async def _window_for(session: AsyncSession, actor: str) -> list[Event]:
    """The actor's persisted event window, read only for an actor that holds a chain skill."""
    result = await session.execute(select(col(ActorEventWindow.events)).where(col(ActorEventWindow.actor) == actor))
    stored: list[dict[str, Any]] | None = result.scalar_one_or_none()
    return [Event.model_validate(raw) for raw in stored or []]


async def delete_pairs_for(session: AsyncSession, skill_ids: Sequence[str]) -> None:
    """Delete every pair row that names one of ``skill_ids``, without committing.

    Locks the rows first, ordered by key, then deletes exactly the locked keys: a bare
    ``DELETE ... WHERE`` locks in scan order, and ``record_pairs`` locks in key order, so
    the two could otherwise take rank-6a rows in opposite orders. The caller holds
    ``skills`` (rank 6) already, in ``_grant`` and in ``apply_player_death``.
    """
    ids = sorted(set(skill_ids))
    if not ids:
        return
    result = await session.execute(
        select(col(SkillPairCount.actor), col(SkillPairCount.elder_id), col(SkillPairCount.younger_id))
        .where(or_(col(SkillPairCount.elder_id).in_(ids), col(SkillPairCount.younger_id).in_(ids)))
        .order_by(col(SkillPairCount.actor), col(SkillPairCount.elder_id), col(SkillPairCount.younger_id))
        .with_for_update()
    )
    keys = [(actor, elder, younger) for actor, elder, younger in result.all()]
    if keys:
        await session.execute(
            sql_delete(SkillPairCount).where(
                tuple_(col(SkillPairCount.actor), col(SkillPairCount.elder_id), col(SkillPairCount.younger_id)).in_(
                    keys
                )
            )
        )


async def fusion_parents(session: AsyncSession, skill_ids: Sequence[str]) -> dict[str, tuple[str, str]]:
    """Each fused skill's ``(elder, younger)`` by the skill id, read off its granted job row.

    A fusion deletes both parents in the grant's transaction, so the job row is the only durable
    record of them: ``link_service`` derives a grant's ``retires`` from it on every send, and
    ``skill_service.lineage_tree`` places the child under both. A column select, so a cached job
    row is never read. A skill no fusion granted is absent.
    """
    if not skill_ids:
        return {}
    result = await session.execute(
        select(
            col(InventionJob.skill_id),
            col(InventionJob.parent_skill_id),
            col(InventionJob.second_parent_skill_id),
        ).where(
            col(InventionJob.skill_id).in_(list(skill_ids)),
            col(InventionJob.second_parent_skill_id).is_not(None),
            col(InventionJob.status) == JobStatus.GRANTED,
        )
    )
    return {
        str(skill_id): (str(elder), str(younger))
        for skill_id, elder, younger in result.all()
        if elder is not None and younger is not None
    }


async def retired_parents(session: AsyncSession, skill_ids: Sequence[str]) -> dict[str, tuple[str, ...]]:
    """The parent ids each granted skill's grant retired, by the skill id: a grant frame's ``retires`` (RFC 0017 A4).

    A superset of ``fusion_parents``, read off the granted job row, with three arms:

    1. A fusion (``second_parent_skill_id`` set): ``(elder, younger)``, an upgrade fuse included.
    2. An upgrade evolve (``offer_id`` and one parent): ``(parent,)``.
    3. A passive evolution (no ``offer_id``, one parent, evidence that is not an offer,
       ``domain.offer_evidence``): ``(parent,)`` only when the parent row is no longer held. A
       child granted before the passive route retired its parent still has that parent in both
       ledgers, and this is re-derived on every hello, so without the guard the game would be
       told to drop a skill the oracle still holds.

    A legacy bare ``evolve_id`` pick (offer evidence, no ``offer_id``) keeps its parent and is
    always absent, as is a skill no evolution or fusion granted. Column selects only.
    """
    if not skill_ids:
        return {}
    result = await session.execute(
        select(
            col(InventionJob.skill_id),
            col(InventionJob.parent_skill_id),
            col(InventionJob.second_parent_skill_id),
            col(InventionJob.offer_id),
            col(InventionJob.crossing_json),
        ).where(
            col(InventionJob.skill_id).in_(list(skill_ids)),
            col(InventionJob.parent_skill_id).is_not(None),
            col(InventionJob.status) == JobStatus.GRANTED,
        )
    )
    retires: dict[str, tuple[str, ...]] = {}
    passive: dict[str, str] = {}
    for skill_id, parent, second, offer_id, crossing in result.all():
        if second is not None:
            retires[str(skill_id)] = (str(parent), str(second))
        elif offer_id is not None:
            retires[str(skill_id)] = (str(parent),)
        elif not is_offer_evidence((crossing or {}).get("event_ids") or ()):
            passive[str(skill_id)] = str(parent)
    if passive:
        held = await session.execute(
            select(col(GrantedSkill.id)).where(col(GrantedSkill.id).in_(sorted(set(passive.values()))))
        )
        still_held = set(held.scalars().all())
        retires.update({skill_id: (parent,) for skill_id, parent in passive.items() if parent not in still_held})
    return retires


async def fusable_pairs(session: AsyncSession, actor: str, *, limit: int | None = None) -> list[tuple[str, str]]:
    """The ``(elder, younger)`` pairs ``actor`` may fuse, most-paired first, cut at ``limit``.

    The one definition of "qualifies": the offer lists the top of it and ``fusable_pair``
    vets a pick against the same four tests. A pair qualifies when its count has reached
    ``FUSE_PAIR_COUNT``, both skills are held and structurally fusable (neither in the
    other's lineage, no shared motif), neither has an unfinished job naming it, and the
    elder's trigger is not a retired mined motif (the child inherits it; no fresh id is
    minted). Ordered by count descending, then elder id, then younger id.
    """
    return await _qualifying(session, actor, only=None, limit=limit)


async def fusable_pair(session: AsyncSession, actor: str, first: str, second: str) -> tuple[str, str] | None:
    """The canonical ``(elder, younger)`` of ``first`` and ``second`` if they qualify now, else ``None``.

    The single-pair form of ``fusable_pairs``, for vetting a pick: it runs the same four
    tests through the same column selects, so it never reads a stale count.
    """
    found = await _qualifying(session, actor, only=(first, second), limit=None)
    return found[0] if found else None


async def _qualifying(
    session: AsyncSession, actor: str, *, only: tuple[str, str] | None, limit: int | None
) -> list[tuple[str, str]]:
    counts = await _counts_at_the_gate(session, actor, only)
    if not counts:
        return []
    ids = sorted({skill_id for elder, younger, _ in counts for skill_id in (elder, younger)})
    held = await _held_rows(session, actor, ids)
    busy = await _busy_skill_ids(session, actor)
    retired = await _retired_motifs(session, {motif for _, motif, _ in held.values()})
    qualifying: list[tuple[int, str, str]] = []
    for elder_id, younger_id, count in counts:
        elder, younger = held.get(elder_id), held.get(younger_id)
        if elder is None or younger is None:
            continue
        if elder_id in busy or younger_id in busy or elder[1] in retired:
            continue
        if not skill_pairs.structurally_fusable(_held_skill(elder_id, elder), _held_skill(younger_id, younger)):
            continue
        qualifying.append((count, elder_id, younger_id))
    qualifying.sort(key=lambda each: (-each[0], each[1], each[2]))
    ordered = [(elder, younger) for _, elder, younger in qualifying]
    return ordered if limit is None else ordered[:limit]


def _held_skill(skill_id: str, row: tuple[dict[str, Any], str, datetime]) -> HeldSkill:
    document, motif_id, granted_at = row
    return skill_pairs.held_from_document(skill_id, motif_id, granted_at, document)


async def _counts_at_the_gate(
    session: AsyncSession, actor: str, only: tuple[str, str] | None
) -> list[tuple[str, str, int]]:
    statement = select(col(SkillPairCount.elder_id), col(SkillPairCount.younger_id), col(SkillPairCount.count)).where(
        col(SkillPairCount.actor) == actor, col(SkillPairCount.count) >= FUSE_PAIR_COUNT
    )
    if only is not None:
        first, second = only
        statement = statement.where(
            or_(
                tuple_(col(SkillPairCount.elder_id), col(SkillPairCount.younger_id)) == (first, second),
                tuple_(col(SkillPairCount.elder_id), col(SkillPairCount.younger_id)) == (second, first),
            )
        )
    result = await session.execute(statement)
    return [(elder, younger, count) for elder, younger, count in result.all()]


async def _held_rows(
    session: AsyncSession, actor: str, ids: Sequence[str]
) -> dict[str, tuple[dict[str, Any], str, datetime]]:
    result = await session.execute(
        select(
            col(GrantedSkill.id),
            col(GrantedSkill.skill_json),
            col(GrantedSkill.motif_id),
            col(GrantedSkill.granted_at),
        ).where(col(GrantedSkill.actor) == actor, col(GrantedSkill.id).in_(list(ids)))
    )
    return {skill_id: (document, motif_id, granted_at) for skill_id, document, motif_id, granted_at in result.all()}


async def _busy_skill_ids(session: AsyncSession, actor: str) -> set[str]:
    """Every skill an unfinished invention job of ``actor`` names as a parent, evolve or fusion."""
    result = await session.execute(
        select(col(InventionJob.parent_skill_id), col(InventionJob.second_parent_skill_id)).where(
            col(InventionJob.status).in_(sorted(UNFINISHED_STATUSES)), col(InventionJob.actor) == actor
        )
    )
    return {skill_id for pair in result.all() for skill_id in pair if skill_id is not None}


async def _retired_motifs(session: AsyncSession, motif_ids: set[str]) -> set[str]:
    """The motif ids with a stored mined row and no active one (``motifs.retire`` drops, never deletes)."""
    if not motif_ids:
        return set()
    result = await session.execute(
        select(col(MinedMotif.motif_id), col(MinedMotif.status)).where(col(MinedMotif.motif_id).in_(sorted(motif_ids)))
    )
    statuses: dict[str, set[MinedMotifStatus]] = {}
    for motif_id, status in result.all():
        statuses.setdefault(motif_id, set()).add(status)
    return {motif_id for motif_id, seen in statuses.items() if MinedMotifStatus.ACTIVE not in seen}
