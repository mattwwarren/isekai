"""The shipped decade allotment, end to end through the real generation path (#1045).

Every other integration test runs on the legacy per-floor curve through the
autouse ``personas_on_every_floor``. This module opts out, so the counts it
asserts are the ones a player's world actually gets. Expected floors come from
``curves.persona_floors``, never from hard-coded numbers.
"""

from __future__ import annotations

from collections.abc import Sequence
from http import HTTPStatus
from uuid import uuid4

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.floor import Persona
from isekai_oracle.core.config import settings
from isekai_oracle.floors import curves
from isekai_oracle.floors.service import GenerationOptions, generate_floor, seed_for_rotation, seed_for_world
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.tests.helpers.invention import generation_jobs_for, jobs_of_kind
from isekai_oracle.tests.helpers.persona_allotment import persona_bearing_floor, persona_free_floor
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

pytestmark = [pytest.mark.asyncio, pytest.mark.usefixtures("real_persona_allotment")]

DECADES = (0, 1)
FLOORS = list(range(20))


def _active(floor_personas: Sequence[Persona]) -> list[Persona]:
    return [persona for persona in floor_personas if not persona.retired]


def _first_bearing_floor(seed: int, rotation: int) -> int:
    """The first floor, scanning the first four decades, that this rotation's allotment gives a persona."""
    for decade in range(4):
        if curves.persona_floors(seed, rotation, decade):
            return persona_bearing_floor(seed, rotation, decade)
    pytest.fail(f"rotation {rotation} allots no persona in decades 0-3 for seed {seed}")


async def test_each_decade_stores_exactly_its_allotment(session: AsyncSession) -> None:
    world = settings.world_id
    seed = seed_for_world(world)

    stored: dict[int, int] = {}
    for floor in FLOORS:
        generated = await generate_floor(session, world, floor, seed, GenerationOptions(persona_jobs=True))
        stored[floor] = len(_active(generated.personas))

    for decade in DECADES:
        first = decade * curves.DECADE_FLOORS
        expected = curves.persona_floors(seed, 0, decade)
        assert len(expected) <= curves.PERSONAS_PER_DECADE_MAX
        for floor in range(first, first + curves.DECADE_FLOORS):
            assert stored[floor] == int(floor in expected), floor


async def test_a_persona_free_floor_stores_no_personas_and_enqueues_no_persona_job(session: AsyncSession) -> None:
    world = settings.world_id
    seed = seed_for_world(world)
    free = persona_free_floor(seed, 0, 0)

    generated = await generate_floor(session, world, free, seed, GenerationOptions(persona_jobs=True))

    assert generated.personas == []
    persona_jobs = jobs_of_kind(await generation_jobs_for(session, world), GenerationJobKind.PERSONA)
    assert persona_jobs == []


async def test_a_bearing_floor_enqueues_one_persona_job_per_persona(session: AsyncSession) -> None:
    world = settings.world_id
    seed = seed_for_world(world)
    bearing = persona_bearing_floor(seed, 0, 0)

    generated = await generate_floor(session, world, bearing, seed, GenerationOptions(persona_jobs=True))

    persona_jobs = jobs_of_kind(await generation_jobs_for(session, world), GenerationJobKind.PERSONA)
    assert len(generated.personas) == 1
    assert len(persona_jobs) == len(generated.personas)


async def test_a_rotation_one_turn_draws_its_own_allotment(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    world = f"{settings.world_id}-r1-{uuid4().hex[:8]}"
    rotation = await turn_and_commit(session_maker, world)

    assert rotation == 1
    rotation_seed = seed_for_rotation(seed_for_world(world), rotation)
    bearing = _first_bearing_floor(rotation_seed, rotation)
    generated = await generate_floor(
        session, world, bearing, seed_for_world(world), GenerationOptions(persona_jobs=True)
    )

    assert generated.personas
    assert all(persona.id.startswith("persona:r1:") for persona in generated.personas)


async def test_conversation_with_a_persona_on_a_persona_free_floor_is_not_found(
    session: AsyncSession, client: AsyncClient
) -> None:
    """The not-found path a persona-free floor opens (conversation_service.py:146-148, api/conversation.py:64-65)."""
    world = settings.world_id
    seed = seed_for_world(world)
    free = persona_free_floor(seed, 0, 0)
    await generate_floor(session, world, free, seed, GenerationOptions(persona_jobs=True))
    await session.commit()

    response = await client.post(
        f"/worlds/{world}/conversations",
        json={
            "actor": "player:api",
            "floor": free,
            "persona_id": "persona:missing",
            "message": "Is anyone there?",
        },
    )

    assert response.status_code == HTTPStatus.NOT_FOUND
