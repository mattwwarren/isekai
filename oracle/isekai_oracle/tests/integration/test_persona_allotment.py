"""The shipped decade allotment and its unlock, end to end through the real generation path (#1045, #1094).

Every other integration test runs on the legacy per-floor curve through the
autouse ``personas_on_every_floor``. This module opts out, so the counts it
asserts are the ones a player's world actually gets. Expected floors come from
``curves.persona_floors``, never from hard-coded numbers.

RFC 0019 A1 (D-UNLOCK): rotation zero holds no persona, and a later rotation
holds its draw only when the run that turned it reached floor 11
(``touched_record(session, 11, ...)`` sets the run's deepest floor to 11).
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Sequence
from http import HTTPStatus

import pytest
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from isekai_oracle.contract.floor import Persona
from isekai_oracle.core.config import settings
from isekai_oracle.floors import curves, turn
from isekai_oracle.floors.service import GenerationOptions, generate_floor, seed_for_rotation, seed_for_world
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.invention import generation_jobs_for, jobs_of_kind
from isekai_oracle.tests.helpers.persona_allotment import persona_bearing_floor, persona_free_floor
from isekai_oracle.tests.integration.support.runs import KILLER, run_ended_payload, seed_run, touched_record
from isekai_oracle.tests.integration.support.wheel import turn_and_commit, unique_world

pytestmark = [pytest.mark.asyncio, pytest.mark.usefixtures("real_persona_allotment")]

DECADES = (0, 1)
FLOORS = list(range(20))
ADMITTED = 1
"""The rotation an admitting turn opens."""


def _active(floor_personas: Sequence[Persona]) -> list[Persona]:
    """The allotment's personas: neither retired nor the lost (RFC 0019 A2), who is additional to the budget."""
    return [persona for persona in floor_personas if not persona.retired and persona.kind != "lost"]


def _first_bearing_floor(seed: int, rotation: int) -> int:
    """The first floor, scanning the first four decades, that this rotation's allotment gives a persona."""
    for decade in range(4):
        if curves.persona_floors(seed, rotation, decade):
            return persona_bearing_floor(seed, rotation, decade)
    pytest.fail(f"rotation {rotation} allots no persona in decades 0-3 for seed {seed}")


async def _stored_counts(session: AsyncSession, world: str) -> dict[int, int]:
    """Generate floors 0 to 19 of ``world``'s current rotation and count each one's active personas."""
    stored: dict[int, int] = {}
    for floor in FLOORS:
        generated = await generate_floor(
            session, world, floor, seed_for_world(world), GenerationOptions(persona_jobs=True)
        )
        stored[floor] = len(_active(generated.personas))
    return stored


async def _persona_jobs(session: AsyncSession, world: str) -> list[object]:
    return list(jobs_of_kind(await generation_jobs_for(session, world), GenerationJobKind.PERSONA))


def _bearing_world() -> str:
    """A fresh world whose admitted rotation allots a persona in decades 0-3.

    The seed is a pure function of the world id, so a random id can land on a
    rotation that allots none (about one in eighty-one); draw again rather than
    let a test that needs a bearing floor flake on it.
    """
    while True:
        world = unique_world("admitted")
        seed = seed_for_rotation(seed_for_world(world), ADMITTED)
        if any(curves.persona_floors(seed, ADMITTED, decade) for decade in range(4)):
            return world


async def _admitted_world(session: AsyncSession) -> tuple[str, int]:
    """A fresh world turned by a run that reached floor 11, and that rotation's seed."""
    world = _bearing_world()
    rotation = await touched_record(session, 11, world=world)
    assert rotation == ADMITTED
    return world, seed_for_rotation(seed_for_world(world), rotation)


async def test_rotation_zero_stores_no_persona_and_enqueues_no_persona_job(session: AsyncSession) -> None:
    world = settings.world_id

    stored = await _stored_counts(session, world)

    assert stored == dict.fromkeys(FLOORS, 0)
    assert await _persona_jobs(session, world) == []


async def test_a_persona_free_floor_stores_no_personas_and_enqueues_no_persona_job(session: AsyncSession) -> None:
    world, seed = await _admitted_world(session)
    free = persona_free_floor(seed, ADMITTED, 0)

    generated = await generate_floor(session, world, free, seed_for_world(world), GenerationOptions(persona_jobs=True))

    assert generated.personas == []
    assert await _persona_jobs(session, world) == []


async def test_a_bearing_floor_enqueues_one_persona_job_per_persona(session: AsyncSession) -> None:
    world, seed = await _admitted_world(session)
    bearing = _first_bearing_floor(seed, ADMITTED)

    generated = await generate_floor(
        session, world, bearing, seed_for_world(world), GenerationOptions(persona_jobs=True)
    )

    assert len(_active(generated.personas)) == 1
    assert len(await _persona_jobs(session, world)) == len(generated.personas)


async def test_a_rotation_one_turn_draws_its_own_allotment(session: AsyncSession) -> None:
    """Each floor stores exactly the admitted rotation's draw, from the rotation's seed, not the world's."""
    world, seed = await _admitted_world(session)

    stored = await _stored_counts(session, world)

    lost_floors = []
    for floor in FLOORS:
        document = await generate_floor(session, world, floor, seed_for_world(world), GenerationOptions())
        lost_floors += [floor for persona in document.personas if persona.kind == "lost"]
    assert lost_floors == [11]
    for decade in DECADES:
        first = decade * curves.DECADE_FLOORS
        expected = curves.persona_floors(seed, ADMITTED, decade)
        assert len(expected) <= curves.PERSONAS_PER_DECADE_MAX
        for floor in range(first, first + curves.DECADE_FLOORS):
            assert stored[floor] == int(floor in expected), floor
    bearing = await generate_floor(
        session, world, _first_bearing_floor(seed, ADMITTED), seed_for_world(world), GenerationOptions()
    )
    assert all(persona.id.startswith("persona:r1:") for persona in bearing.personas)


async def _turn_reaching_ten(session: AsyncSession, _: async_sessionmaker[AsyncSession], world: str) -> None:
    await touched_record(session, 10, world=world)


async def _turn_reaching_three(session: AsyncSession, _: async_sessionmaker[AsyncSession], world: str) -> None:
    await touched_record(session, 3, world=world)


async def _command_turn(_: AsyncSession, session_maker: async_sessionmaker[AsyncSession], world: str) -> None:
    await turn_and_commit(session_maker, world)


async def _unreadable_record_turn(session: AsyncSession, _: async_sessionmaker[AsyncSession], world: str) -> None:
    """A run whose close proves floor 11 in the column but whose stored record cannot be read."""
    run_id = f"run:unreadable:{world}"
    await seed_run(session, run_id, [KILLER], world=world, record={"v": 1, "floors": 3})
    await run_service.close_run(session, world, run_ended_payload(run_id, deepest_floor=11))


@pytest.mark.parametrize(
    "turned_by",
    [_turn_reaching_ten, _turn_reaching_three, _command_turn, _unreadable_record_turn],
    ids=["deepest-10", "deepest-3", "command-turn", "unreadable-record"],
)
async def test_a_turn_that_did_not_clear_floor_ten_stores_no_persona(
    session: AsyncSession,
    session_maker: async_sessionmaker[AsyncSession],
    turned_by: Callable[[AsyncSession, async_sessionmaker[AsyncSession], str], Awaitable[None]],
) -> None:
    world = unique_world("shut")
    await turned_by(session, session_maker, world)
    assert await turn.current_rotation(session, world) == ADMITTED

    stored = await _stored_counts(session, world)

    assert stored == dict.fromkeys(FLOORS, 0)
    assert await _persona_jobs(session, world) == []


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
