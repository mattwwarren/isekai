"""The floor a first launch stands on (RFC 0001 C6).

Entering a floor builds the one below it, so floor 0 has nobody to trigger it
and a game pointed at a fresh oracle gets a 404 and builds nothing. This command
is the one that breaks that circle, which is why both demo scripts run it before
they start the game.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col, select

from isekai_oracle.contract.common import ActorKind
from isekai_oracle.core.config import settings
from isekai_oracle.demo import seed_floor
from isekai_oracle.demo.seed_floor import RECORDED_LOOP_FIXTURE_INITIATOR, RECORDED_LOOP_FIXTURE_SPAWN_RESOURCE_TYPE
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.tests.integration.support.floors import floor_row
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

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


async def _rewrite_stored_spawns(
    session: AsyncSession, rewrite: Callable[[list[dict[str, Any]]], list[dict[str, Any]]]
) -> None:
    """Edit the fixture floor's stored spawns in place, the way a prior run would have left them."""
    session.expire_all()
    result = await session.execute(
        select(FloorRecord).where(col(FloorRecord.world) == LOOP_FIXTURE_WORLD, col(FloorRecord.floor) == DEMO_FLOOR)
    )
    record: FloorRecord = result.scalar_one()
    record.document = {**record.document, "spawns": rewrite(record.document["spawns"])}
    session.add(record)
    await session.commit()


def _is_hostile(stored: dict[str, Any]) -> bool:
    return bool(stored["actor_kind"] == ActorKind.HOSTILE.value)


async def _stored_hostile_hp(session: AsyncSession) -> list[int]:
    session.expire_all()
    stored = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    assert stored is not None
    return [s.hp_max for s in stored.spawns if s.actor_kind == ActorKind.HOSTILE]


async def test_it_makes_the_stored_floors_hostiles_durable_and_leaves_the_rest(session: AsyncSession) -> None:
    """The loop's fixture (#421, #457): every hostile gets the asked-for hp_max, the rest stay unchanged.

    The bot fights ``nearest_enemy()``, which depends on the layout, so no single
    hostile can be named in advance; hardening only the first left the nearer ones killable.
    """
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    before = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    assert before is not None
    hostile_indices = [i for i, s in enumerate(before.spawns) if s.actor_kind == ActorKind.HOSTILE]
    original_hostile_hp = [before.spawns[i].hp_max for i in hostile_indices]
    neutrals = {s.room: s.hp_max for s in before.spawns if s.actor_kind != ActorKind.HOSTILE}
    assert len(hostile_indices) > 1

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)
    session.expire_all()
    after = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)

    assert after is not None
    assert changed == len(hostile_indices)
    assert [s.hp_max for s in after.spawns if s.actor_kind == ActorKind.HOSTILE] == [1000] * len(hostile_indices)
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
    changes = audit.details["changes"]
    assert [c["spawn_index"] for c in changes] == hostile_indices
    assert [c["before_hp_max"] for c in changes] == original_hostile_hp
    assert [c["spawn"]["room"] for c in changes] == [before.spawns[i].room for i in hostile_indices]
    assert audit.details["after_hp_max"] == 1000
    assert audit.details["initiator"] == RECORDED_LOOP_FIXTURE_INITIATOR
    assert audit.details["reason"]
    assert audit.details["timestamp"]


async def test_making_hostiles_durable_twice_changes_nothing_the_second_time(session: AsyncSession) -> None:
    assert session is not None
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)

    await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)

    assert await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000) == 0


async def test_asking_for_a_different_hp_max_rehardens_every_hostile(session: AsyncSession) -> None:
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)
    hostile_count = len(await _stored_hostile_hp(session))
    assert hostile_count > 1

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 500)

    assert changed == hostile_count
    assert await _stored_hostile_hp(session) == [500] * hostile_count


async def test_a_first_hostile_already_at_target_does_not_shield_the_rest(session: AsyncSession) -> None:
    """The old selection logic stopped at the first hostile even when it needed no change."""
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    original_hostile_hp = await _stored_hostile_hp(session)
    hostile_count = len(original_hostile_hp)
    assert hostile_count > 1
    first_done = False

    def harden_first_hostile(spawns: list[dict[str, Any]]) -> list[dict[str, Any]]:
        nonlocal first_done
        rewritten = []
        for stored in spawns:
            is_first_hostile = _is_hostile(stored) and not first_done
            first_done = first_done or is_first_hostile
            rewritten.append({**stored, "hp_max": 1000} if is_first_hostile else stored)
        return rewritten

    await _rewrite_stored_spawns(session, harden_first_hostile)

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)

    assert changed == hostile_count - 1
    assert await _stored_hostile_hp(session) == [1000] * hostile_count
    audit = (
        await session.execute(
            select(ActivityLog).where(col(ActivityLog.resource_type) == RECORDED_LOOP_FIXTURE_SPAWN_RESOURCE_TYPE)
        )
    ).scalar_one()
    assert [c["before_hp_max"] for c in audit.details["changes"]] == original_hostile_hp[1:]


async def test_a_floor_with_no_hostiles_changes_nothing_and_writes_no_audit(session: AsyncSession) -> None:
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    await _rewrite_stored_spawns(session, lambda spawns: [s for s in spawns if not _is_hostile(s)])

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)

    assert changed == 0
    audits = (
        (
            await session.execute(
                select(ActivityLog).where(col(ActivityLog.resource_type) == RECORDED_LOOP_FIXTURE_SPAWN_RESOURCE_TYPE)
            )
        )
        .scalars()
        .all()
    )
    assert audits == []


async def test_it_refuses_to_edit_a_floor_nobody_stored(session: AsyncSession) -> None:
    assert session is not None

    with pytest.raises(LookupError):
        await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)


async def test_after_a_turn_it_builds_the_current_rotations_floor(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    """The recovery path for a missing floor 0 (RFC 0010 D-WHEEL)."""
    await seed_floor.seed(settings.world_id, DEMO_FLOOR)
    await turn_and_commit(session_maker, settings.world_id)

    await seed_floor.seed(settings.world_id, DEMO_FLOOR)

    stored = await read_floor(session, settings.world_id, DEMO_FLOOR)
    assert stored is not None
    assert stored.rotation == 1
    after = await floor_row(session, settings.world_id, DEMO_FLOOR, 1)
    assert after is not None
    assert after.rotation == 1

    await seed_floor.seed(settings.world_id, DEMO_FLOOR)
    again = await floor_row(session, settings.world_id, DEMO_FLOOR, 1)
    assert again is not None
    assert again.document == after.document


async def test_making_hostiles_durable_edits_only_rotation_zero(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
) -> None:
    """The fixture world is never turned; if it ever were, rotation 0 is still the one the loop plays."""
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    await turn_and_commit(session_maker, LOOP_FIXTURE_WORLD)
    await seed_floor.seed(LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    turned = await floor_row(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR, 1)
    assert turned is not None
    turned_document = dict(turned.document)

    changed = await seed_floor.make_hostiles_durable(settings.world_id, DEMO_FLOOR, 1000)

    assert changed > 1
    session.expire_all()
    stored = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR, rotation=0)
    assert stored is not None
    assert {s.hp_max for s in stored.spawns if s.actor_kind == ActorKind.HOSTILE} == {1000}
    still = await floor_row(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR, 1)
    assert still is not None
    assert still.document == turned_document


async def test_main_passes_hostile_hp_max_through(session: AsyncSession) -> None:
    exit_code = await asyncio.to_thread(
        seed_floor.main, ["--world", settings.world_id, "--floor", str(DEMO_FLOOR), "--hostile-hp-max", "777"]
    )

    assert exit_code == 0
    session.expire_all()
    stored = await read_floor(session, LOOP_FIXTURE_WORLD, DEMO_FLOOR)
    assert stored is not None
    hostile_hp = [s.hp_max for s in stored.spawns if s.actor_kind == ActorKind.HOSTILE]
    assert len(hostile_hp) > 1
    assert all(hp == 777 for hp in hostile_hp)
