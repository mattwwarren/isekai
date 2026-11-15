"""Persisted granted-skill and mined-motif rows for the integration suites, and their readers."""

from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.effect import Effect
from isekai_oracle.core.config import settings
from isekai_oracle.domain.skill_progress import FUSE_PAIR_COUNT
from isekai_oracle.invention.service import crossing_to_json
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.skill_pair import SkillPairCount
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE, PARRY_THEN_STRIKE, make_crossing
from isekai_oracle.tests.integration.support.bodies import LOCK_NOT_AVAILABLE

PROMPT_HASH = "sha256:0000000000000000"


@pytest.fixture
def grant_skill(session: AsyncSession) -> Callable[..., Awaitable[GrantedSkill]]:
    """A factory for persisted ``GrantedSkill`` rows, mirroring ``actor_factory``'s callable shape.

    Builds the row through the same helpers ``invention.service._grant`` uses,
    so a fixture row and a real grant cannot drift apart in the shape of the
    two JSON columns. Keyword overrides set columns directly, which is how a
    test pins a proficiency, a lineage, or an ``evolved_at`` it wants to assert
    against.

    ``motif_id`` is the one override that is *not* a column write: it is popped
    out and steered into the crossing instead, so the trigger, the provenance
    and the column all name the same motif the way a real grant does. Popping it
    is also what stops it colliding with the ``motif_id=`` keyword the
    ``GrantedSkill`` call below already binds.

    ``effects`` is popped the same way, into the skill document rather than a
    column: a test that grants a skill carrying a ``shape`` (RFC 0012 proposal)
    names its effects, and ``skill_json=`` would collide with the keyword below.
    """

    async def _make(actor: str, **overrides: object) -> GrantedSkill:
        skill_id = str(overrides.pop("id", "") or f"skill:{uuid4()}")
        lineage = [str(parent) for parent in cast("Sequence[object]", overrides.pop("lineage", ()))]
        motif_id = overrides.pop("motif_id", None)
        effects = cast("Sequence[Effect] | None", overrides.pop("effects", None))
        crossing = make_crossing(actor=actor, **({"motif_id": motif_id} if motif_id is not None else {}))
        skill = make_skill(
            effects,
            id=skill_id,
            lineage=lineage,
            trigger=crossing.motif_id,
            provenance={
                "motif_id": crossing.motif_id,
                "event_ids": list(crossing.event_ids),
                "prompt_hash": PROMPT_HASH,
            },
        )
        row = GrantedSkill(
            id=skill_id,
            actor=actor,
            skill_json=skill.model_dump(mode="json", by_alias=True),
            motif_id=crossing.motif_id,
            crossing_json=crossing_to_json(crossing),
            prompt_hash=PROMPT_HASH,
            **overrides,
        )
        session.add(row)
        await session.commit()
        await session.refresh(row)
        return row

    return _make


GrantSkillFactory = Callable[..., Awaitable[GrantedSkill]]


async def _held(session_maker: async_sessionmaker[AsyncSession], actor: str) -> dict[str, tuple[float, float]]:
    """Every committed skill of ``actor`` as ``id -> (proficiency, use_count)``, through a session of its own."""
    async with session_maker() as observer:
        result = await observer.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))
        return {row.id: (row.proficiency, row.use_count) for row in result.scalars().all()}


MinedMotifRowFactory = Callable[..., Awaitable[MinedMotif]]


@pytest.fixture
def mined_motif_row(session: AsyncSession) -> MinedMotifRowFactory:
    """A factory for persisted ``MinedMotif`` rows, keyed by the document's own id unless ``motif_id`` says otherwise.

    The shared form of the private ``_add_row`` copies the mining and offer
    suites still keep. ``motif_id`` is a separate keyword so a row can name an
    id its document does not, the drift the link's grant resolution refuses.
    """

    async def _make(
        actor: str,
        document: dict[str, Any],
        status: MinedMotifStatus = MinedMotifStatus.ACTIVE,
        *,
        motif_id: str | None = None,
        world: str = settings.world_id,
    ) -> MinedMotif:
        row = MinedMotif(
            world=world,
            actor=actor,
            motif_id=str(document["id"]) if motif_id is None else motif_id,
            document=document,
            source_window=[],
            prompt_hash="deadbeef",
            status=status,
        )
        session.add(row)
        await session.commit()
        return row

    return _make


async def mined_motif_status(session: AsyncSession, row_id: UUID) -> MinedMotifStatus:
    """One ``mined_motif`` row's status as the table holds it now, past anything this session cached.

    Takes the id, not the row: ``expire_all`` expires a held row's ``id`` too,
    and reading it back outside an awaited call is a ``MissingGreenlet``.
    """
    session.expire_all()
    row: MinedMotif | None = await session.get(MinedMotif, row_id)
    assert row is not None
    return row.status


async def seed_pair_count(session: AsyncSession, actor: str, elder_id: str, younger_id: str, count: int) -> None:
    """One ``skill_pair_count`` row, the caller passing the canonical (elder, younger) order."""
    session.add(SkillPairCount(actor=actor, elder_id=elder_id, younger_id=younger_id, count=count))
    await session.commit()


async def pair_counts(session: AsyncSession, actor: str) -> dict[tuple[str, str], int]:
    """Every stored pair count of ``actor`` as ``(elder, younger) -> count``, read as columns past the identity map."""
    result = await session.execute(
        select(col(SkillPairCount.elder_id), col(SkillPairCount.younger_id), col(SkillPairCount.count)).where(
            col(SkillPairCount.actor) == actor
        )
    )
    return {(elder, younger): count for elder, younger, count in result.all()}


PAIR_EPOCH = datetime(2026, 1, 1, tzinfo=UTC)
"""The elder's pinned ``granted_at`` for ``seed_fusable_pair``; the younger is one minute later."""


async def seed_fusable_pair(
    session: AsyncSession,
    actor: str,
    grant_skill: GrantSkillFactory,
    *,
    ids: tuple[str, str] = ("skill:elder", "skill:younger"),
    count: int = FUSE_PAIR_COUNT,
) -> tuple[GrantedSkill, GrantedSkill]:
    """Grant two skills that may be fused and seed their pair count: ``ids`` are the elder's and the younger's.

    Distinct ``motif_id`` per skill (a shared motif is excluded) and a pinned ``granted_at`` with the elder
    first. A below-gate case passes ``count=FUSE_PAIR_COUNT - 1``.
    """
    elder_id, younger_id = ids
    elder = await grant_skill(actor, id=elder_id, motif_id=f"motif:{elder_id}", granted_at=PAIR_EPOCH)
    younger = await grant_skill(
        actor, id=younger_id, motif_id=f"motif:{younger_id}", granted_at=PAIR_EPOCH + timedelta(minutes=1)
    )
    await seed_pair_count(session, actor, elder_id, younger_id, count)
    return elder, younger


async def seed_runnable_pair(
    session: AsyncSession,
    actor: str,
    grant_skill: GrantSkillFactory,
    *,
    ids: tuple[str, str] = ("skill:elder", "skill:younger"),
    count: int = FUSE_PAIR_COUNT,
) -> tuple[GrantedSkill, GrantedSkill]:
    """``seed_fusable_pair`` with shipped triggers, so a fusion job built from the pair can run.

    A job resolves its crossing's motif (the elder's) to build its prompt, and only a shipped or mined
    motif resolves; ``seed_fusable_pair``'s synthetic motifs would fail the job before any model call.
    The ids must sort elder first: the service lists an actor's skills by id into the prompt.
    """
    elder_id, younger_id = ids
    elder = await grant_skill(actor, id=elder_id, motif_id="dodge_then_strike", granted_at=PAIR_EPOCH)
    younger = await grant_skill(
        actor, id=younger_id, motif_id="parry_then_strike", granted_at=PAIR_EPOCH + timedelta(minutes=1)
    )
    await seed_pair_count(session, actor, elder_id, younger_id, count)
    return elder, younger


@dataclass(frozen=True)
class SeededJob:
    """The granted job's own fields for ``seed_fused_child`` and ``seed_evolved_child`` (RFC 0017 A4).

    ``offer_id`` set makes the grant an upgrade candidate's. For one parent the arm follows the fields:
    no ``offer_id`` with real ``event_ids`` is a passive evolution, ``offer_id`` set an upgrade evolve,
    and ``event_ids=("offer:x",)`` with no ``offer_id`` a legacy bare ``evolve_id`` pick.
    """

    child_id: str = "skill:child"
    offer_id: str | None = None
    event_ids: tuple[str, ...] = ("e-1",)


async def seed_fused_child(
    session: AsyncSession,
    actor: str,
    grant_skill: GrantSkillFactory,
    *,
    parents: tuple[str, str] = ("skill:elder", "skill:younger"),
    job: SeededJob | None = None,
) -> str:
    """A fused skill as the pipeline leaves it: the child row, and the granted job naming both parents.

    The parents are gone, as after a real fusion. The child's lineage is the two ids, a root elder.
    """
    return await _seed_child(session, actor, grant_skill, parents, job or SeededJob())


async def seed_evolved_child(
    session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, parent: str, job: SeededJob | None = None
) -> str:
    """A one-parent evolution as the pipeline leaves it: the child row and the granted job naming its parent.

    ``seed_fused_child``'s one-parent sibling. The parent row is left as the caller seeded it.
    """
    return await _seed_child(session, actor, grant_skill, (parent,), job or SeededJob())


async def _seed_child(
    session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, parents: tuple[str, ...], job: SeededJob
) -> str:
    await grant_skill(actor, id=job.child_id, motif_id="dodge_then_strike", lineage=list(parents))
    crossing = make_crossing(actor=actor, event_ids=job.event_ids)
    session.add(
        InventionJob(
            actor=actor,
            motif_id=crossing.motif_id,
            crossing_json=crossing_to_json(crossing),
            status=JobStatus.GRANTED,
            parent_skill_id=parents[0],
            second_parent_skill_id=parents[1] if len(parents) > 1 else None,
            skill_id=job.child_id,
            offer_id=job.offer_id,
        )
    )
    await session.commit()
    return job.child_id


async def _held_ids(session: AsyncSession, actor: str) -> list[str]:
    """Every skill id ``actor`` holds, sorted, as a column select (never a cached row)."""
    result = await session.execute(
        select(col(GrantedSkill.id)).where(col(GrantedSkill.actor) == actor).order_by(col(GrantedSkill.id))
    )
    return list(result.scalars().all())


async def _evolved_at(session: AsyncSession, skill_id: str) -> datetime | None:
    """One held skill's ``evolved_at`` stamp, as a column select; the row must exist."""
    result = await session.execute(select(col(GrantedSkill.evolved_at)).where(col(GrantedSkill.id) == skill_id))
    stamped: datetime | None = result.scalar_one()
    return stamped


async def skill_row_is_locked(session_maker: async_sessionmaker[AsyncSession], skill_id: str) -> bool:
    """Whether another transaction holds ``skill_id``'s ``skills`` row, asked with ``FOR UPDATE NOWAIT``.

    The ``skills`` sibling of ``support/bodies.py``'s ``body_row_is_locked``: ``True`` only for SQLSTATE
    55P03, any other error re-raised, ``False`` when the lock was granted or the row is absent. The probe's
    session is closed on the way out.
    """
    async with session_maker() as probe:
        try:
            await probe.execute(
                select(col(GrantedSkill.id)).where(col(GrantedSkill.id) == skill_id).with_for_update(nowait=True)
            )
        except DBAPIError as error:
            if getattr(error.orig, "sqlstate", None) == LOCK_NOT_AVAILABLE:
                return True
            raise
        return False


async def seed_held_pair(
    grant_skill: GrantSkillFactory, session: AsyncSession, actor: str, count: int, proficiency: float = 0.0
) -> tuple[str, str]:
    """Two runnable held skills (shipped triggers, elder first) and their pair count; untrained unless told.

    Shared by the offer suites (RFC 0017 A4, A5) that need an actor holding a pair the offer may evolve or fuse.
    """
    await grant_skill(
        actor, id="skill:a-elder", motif_id=DODGE_THEN_STRIKE, granted_at=PAIR_EPOCH, proficiency=proficiency
    )
    await grant_skill(
        actor,
        id="skill:b-younger",
        motif_id=PARRY_THEN_STRIKE,
        granted_at=PAIR_EPOCH.replace(minute=1),
        proficiency=proficiency,
    )
    await seed_pair_count(session, actor, "skill:a-elder", "skill:b-younger", count)
    return "skill:a-elder", "skill:b-younger"
