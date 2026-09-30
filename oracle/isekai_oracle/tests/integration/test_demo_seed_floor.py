"""The floor a first launch stands on (RFC 0001 C6).

Entering a floor builds the one below it, so floor 0 has nobody to trigger it
and a game pointed at a fresh oracle gets a 404 and builds nothing. This command
is the one that breaks that circle, which is why both demo scripts run it before
they start the game.
"""

from __future__ import annotations

import asyncio

import pytest
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col, select

from isekai_oracle.contract.common import ActorKind
from isekai_oracle.core.config import settings
from isekai_oracle.demo import seed_floor
from isekai_oracle.demo.seed_floor import RECORDED_LOOP_FIXTURE_INITIATOR, RECORDED_LOOP_FIXTURE_SPAWN_RESOURCE_TYPE
from isekai_oracle.floors.service import read_floor
from isekai_oracle.models.activity_log import ActivityLog

pytestmark = pytest.mark.asyncio

DEMO_FLOOR = 0
LOOP_FIXTURE_WORLD = seed_floor.fixture_world(settings.world_id)


async def test_it_builds_a_floor_the_oracle_had_not_stored_yet(session: AsyncSession) -> None:
    floor_id = await seed_floor.seed(settings.world_id, DEMO_FLOOR)

    stored = await read_floor(session, settings.world_id, DEMO_FLOOR)
    assert stored is not None
    assert stored.id == floor_id


async def test_running_it_twice_returns_the_same_floor(session: AsyncSession) -> None:
    """Idempotent because the player may already be standing in those rooms.

    ``session`` is unused by the assertions but not by the test: it is what
    creates the schema this command writes into.
    """
    assert session is not None

    first = await seed_floor.seed(settings.world_id, DEMO_FLOOR)
    second = await seed_floor.seed(settings.world_id, DEMO_FLOOR)

    assert first == second


async def test_main_reports_the_floor_it_readied(session: AsyncSession, capsys: pytest.CaptureFixture[str]) -> None:
    assert session is not None

    exit_code = await asyncio.to_thread(seed_floor.main, ["--world", settings.world_id, "--floor", str(DEMO_FLOOR)])

    assert exit_code == 0
    assert f"floor:{settings.world_id}:{DEMO_FLOOR}" in capsys.readouterr().out


async def test_it_builds_a_non_default_floor_when_asked(session: AsyncSession) -> None:
    """A `--floor` other than 0 has to actually reach `seed`, not just parse.

    `DEMO_FLOOR` (0) is also `parse_args`'s own default, so every other test in
    this file would pass identically if `--floor` were silently ignored.
    """
    non_default_floor = 1

    exit_code = await asyncio.to_thread(
        seed_floor.main, ["--world", settings.world_id, "--floor", str(non_default_floor)]
    )

    assert exit_code == 0
    stored = await read_floor(session, settings.world_id, non_default_floor)
    assert stored is not None


async def test_it_makes_the_stored_floors_hostiles_durable_and_leaves_the_rest(session: AsyncSession) -> None:
    """The loop's fixture (#421): one hostile gets the asked-for hp_max, the rest stay unchanged."""
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    before = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    assert before is not None
    hostiles = [s for s in before.spawns if s.actor_kind == ActorKind.HOSTILE]
    original_hostile_hp = [s.hp_max for s in hostiles]
    neutrals = {s.room: s.hp_max for s in before.spawns if s.actor_kind != ActorKind.HOSTILE}
    assert hostiles

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)
    session.expire_all()
    after = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)

    assert after is not None
    assert changed == 1
    assert [s.hp_max for s in after.spawns if s.actor_kind == ActorKind.HOSTILE] == [1000, *original_hostile_hp[1:]]
    assert {s.room: s.hp_max for s in after.spawns if s.actor_kind != ActorKind.HOSTILE} == neutrals

    audit = (
        await session.execute(
            select(ActivityLog).where(
                col(ActivityLog.resource_type) == RECORDED_LOOP_FIXTURE_SPAWN_RESOURCE_TYPE,
            )
        )
    ).scalar_one()
    assert audit.details["world"] == LOOP_FIXTURE_WORLD
    assert audit.details["floor"] == DEMO_FLOOR
    assert audit.details["record_id"] == str(audit.resource_id)
    assert audit.details["spawn_index"] == next(
        i for i, spawn in enumerate(before.spawns) if spawn.actor_kind == ActorKind.HOSTILE
    )
    assert audit.details["before_hp_max"] == original_hostile_hp[0]
    assert audit.details["after_hp_max"] == 1000
    assert audit.details["initiator"] == RECORDED_LOOP_FIXTURE_INITIATOR
    assert audit.details["reason"]
    assert audit.details["timestamp"]


async def test_making_hostiles_durable_twice_changes_nothing_the_second_time(session: AsyncSession) -> None:
    assert session is not None
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)

    await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)

    assert await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000) == 0


async def test_it_refuses_to_edit_a_floor_nobody_stored(session: AsyncSession) -> None:
    assert session is not None

    with pytest.raises(LookupError):
        await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)


async def test_main_passes_hostile_hp_max_through(session: AsyncSession) -> None:
    exit_code = await asyncio.to_thread(
        seed_floor.main, ["--world", settings.world_id, "--floor", str(DEMO_FLOOR), "--hostile-hp-max", "777"]
    )

    assert exit_code == 0
    session.expire_all()
    stored = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    assert stored is not None
    assert next(s.hp_max for s in stored.spawns if s.actor_kind == ActorKind.HOSTILE) == 777
