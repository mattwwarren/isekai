"""Persisted granted-skill and mined-motif rows for the integration suites, and their readers."""

from collections.abc import Awaitable, Callable, Sequence
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.effect import Effect
from isekai_oracle.core.config import settings
from isekai_oracle.invention.service import crossing_to_json
from isekai_oracle.models.mined_motif import MinedMotif, MinedMotifStatus
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import make_crossing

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
