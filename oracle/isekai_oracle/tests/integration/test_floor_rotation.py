"""Floors keyed on the world's rotation, against Postgres (AC1 stored, AC2, AC6 generation).

RFC 0010 D-WHEEL. A floor row is
``(world, rotation, floor)``. Rotation zero is generated and stored exactly as
before the wheel; a ``death`` close turns the wheel, after which floors are
generated beside the old ones from the turned seed and stamped with their
rotation, and no stored row is ever edited by the turn. The backfill side of
the same rule (AC6 backfill, AC7) lives in ``test_backfill_service.py``.
"""

from __future__ import annotations

import hashlib
import json
import logging
from typing import Any
from uuid import UUID

import pytest
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.floors import document_migration, fill, personas, turn, writers
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.floors.service import GenerationOptions, generate_floor, seed_for_world
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.tests.helpers.logs import capture_logs
from isekai_oracle.tests.helpers.stat_blocks import strip_pool_on_defeat, strip_stat_blocks, with_pre_1043_hostiles
from isekai_oracle.tests.integration.support.floors import (
    _legacy_floor_document,
    _record_count,
    _stored_document,
    floor_row,
)
from isekai_oracle.tests.integration.support.runs import FLOOR, die
from isekai_oracle.tests.integration.support.wheel import turn_and_commit

GOLDEN_WORLD = "golden-world"

GOLDEN_STORED_DIGESTS = {
    0: "53ca80b09e3dba32b6d4da0f397c989697bd0df794c85c5a8109921cf8d31e9c",
    1: "009b5c4fc89acfd7215901e7582cedd12811f72e48c1d34e2669017f47e50f94",
    4: "6528aa1ebb642f14c36544ea06386100b21955652f8a7aa5584b0a35f192a4cb",
    5: "288612ea5e65706dd201cfb7a12595d9424682335642828405c40c407d3a56bf",
    7: "a89751dc88ec7ac73a67f68740ef9d96b916cb6b5a37c556e02e1cded99a705b",
    10: "71cd8660ecfb3dff70c63d5aedd28d942a748c4b717ab02fe4b1226a7b6f285d",
    15: "cb9dad5de3537ae14f86c487598eab6cf2a9e02175a59013d5f6eebce4373727",
    22: "e1059b68cdb2192e969b400f3687033a63b1589b75fd52d8dbb55cd2208a3f28",
    30: "4c0ca727e5ad5a2bf5f6cfc77b8d2369306e6ba0fd0099a97a27e0b3198c124c",
}
"""Captured at ``b82814f``, before this ticket touched floor code (the golden predates RFC 0015 A3's
``pool_on_defeat``, so it is compared with that key stripped): the sha256 of each stored
``floor_record.document`` (sorted keys, compact separators) after
``generate_floor(session, "golden-world", floor, seed_for_world("golden-world"))``.

Floor 30 was recaptured by #864: its loop sample drew ``(room:7, room:11)`` over the tree edge of
the same pair, and the fix drops that duplicate with nothing in its place. Its edge list is one
shorter and every other byte is what ``b82814f`` stored (``45bb9f90...`` before the fix).

Floors 10 and 30 were recaptured by #1043: a boss floor holds no hostile pack (D-CADENCE as
amended). ``PRE_1043_STORED_DIGESTS`` keeps their digests from before, and the pre-#1043 roster
put back (``with_pre_1043_hostiles``) reproduces them, so nothing but the packs moved."""

PRE_1043_STORED_DIGESTS = {
    10: "5de0bb564670459ac1f9a31654b0b334e864f68bd26fe208e5219fc31be834e5",
    30: "c55a817a2e6e1250a72c4f9e68c82eff574cef2b1899b14a2717acf0c7f0eba3",
}
"""``GOLDEN_STORED_DIGESTS``' floors 10 and 30 as they stood before #1043, a literal copy."""

TURNED_FLOOR = 7


def _digest(dump: object) -> str:
    return hashlib.sha256(json.dumps(dump, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def _named(records: list[logging.LogRecord], event: str) -> logging.LogRecord:
    [record] = [record for record in records if record.getMessage() == event]
    return record


async def _legacy_row(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord:
    """A stored row of ``rotation`` whose document predates the newer contract fields."""
    seed = seed_for_world(world, rotation)
    document: dict[str, Any] = {**_legacy_floor_document(world, floor, seed), "respawn_after_s": 120.0}
    record = FloorRecord(world=world, rotation=rotation, floor=floor, seed=seed, document=document)
    session.add(record)
    await session.commit()
    await session.refresh(record)
    return record


class TestRotationZeroIsUntouched:
    @pytest.mark.usefixtures("spawn_attributes_off")
    @pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_STORED_DIGESTS.items()))
    async def test_a_stored_rotation_zero_floor_is_the_golden_document(
        self, session: AsyncSession, floor: int, golden: str
    ) -> None:
        await generate_floor(session, GOLDEN_WORLD, floor, seed_for_world(GOLDEN_WORLD))

        row = await floor_row(session, GOLDEN_WORLD, floor)
        assert row is not None
        assert row.rotation == 0
        assert "rotation" not in row.document
        assert _digest(strip_pool_on_defeat(row.document)) == golden
        if floor in PRE_1043_STORED_DIGESTS:
            restored = with_pre_1043_hostiles(row.document, floor, seed_for_world(GOLDEN_WORLD))
            assert _digest(strip_pool_on_defeat(restored)) == PRE_1043_STORED_DIGESTS[floor]

    @pytest.mark.usefixtures("spawn_attributes_on")
    @pytest.mark.parametrize(("floor", "golden"), sorted(GOLDEN_STORED_DIGESTS.items()))
    async def test_a_gate_on_stored_floor_is_the_golden_document_plus_its_blocks(
        self, session: AsyncSession, floor: int, golden: str
    ) -> None:
        """RFC 0012 A2: the stored row gains blocks and nothing else moves."""
        await generate_floor(session, GOLDEN_WORLD, floor, seed_for_world(GOLDEN_WORLD))

        row = await floor_row(session, GOLDEN_WORLD, floor)
        assert row is not None
        assert any("attributes" in spawn for spawn in row.document["spawns"])
        assert all("attributes" in persona for persona in row.document["personas"])
        assert _digest(strip_pool_on_defeat(strip_stat_blocks(row.document))) == golden

    async def test_a_turn_leaves_a_stored_rotation_zero_floor_byte_identical(self, session: AsyncSession) -> None:
        world = settings.world_id
        await generate_floor(session, world, TURNED_FLOOR, seed_for_world(world))
        before = await _stored_document(session, world, TURNED_FLOOR)

        await die(session)
        await generate_floor(session, world, TURNED_FLOOR, seed_for_world(world))

        assert await _stored_document(session, world, TURNED_FLOOR) == before


class TestATurnedWorld:
    async def test_floors_after_a_death_carry_the_new_rotation_and_a_new_room_graph(
        self, session: AsyncSession
    ) -> None:
        """AC2: a different room graph from the same floor in the previous rotation, whose row is kept."""
        world = settings.world_id
        rotation_zero = await generate_floor(session, world, TURNED_FLOOR, seed_for_world(world))

        await die(session)
        rotation_one = await generate_floor(session, world, TURNED_FLOOR, seed_for_world(world))

        assert rotation_zero.rotation is None
        assert rotation_one.rotation == 1
        assert rotation_one.id == rotation_zero.id
        assert rotation_one.seed == floor_service.seed_for_rotation(seed_for_world(world), 1)
        assert (rotation_one.rooms, rotation_one.edges) != (rotation_zero.rooms, rotation_zero.edges)
        assert all(persona.id.startswith(f"persona:r1:{TURNED_FLOOR}:") for persona in rotation_one.personas)
        assert [event.id for event in rotation_one.events] == [event.id for event in rotation_zero.events]
        assert await _record_count(session, world, TURNED_FLOOR, rotation=0) == 1
        assert await _record_count(session, world, TURNED_FLOOR, rotation=1) == 1

    async def test_entering_a_floor_generates_the_next_one_in_the_current_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        world = settings.world_id
        await turn_and_commit(session_maker, world)

        await floor_service.on_floor_entered(session, world, FLOOR)

        assert await _record_count(session, world, FLOOR + 1, rotation=1) == 1
        assert await _record_count(session, world, FLOOR + 1, rotation=0) == 0
        document = await read_floor(session, world, FLOOR + 1)
        assert document is not None
        assert document.rotation == 1

    async def test_every_stored_row_carries_its_documents_rotation(self, session: AsyncSession) -> None:
        """The invariant ``apply_backfill`` relies on: a row's rotation is its document's, 0 when absent."""
        world = settings.world_id
        for floor in (0, 1, 5):
            await generate_floor(session, world, floor, seed_for_world(world))
        await die(session)
        for floor in (0, 1, 5):
            await generate_floor(session, world, floor, seed_for_world(world))

        rows = (await session.execute(select(FloorRecord).where(col(FloorRecord.world) == world))).scalars().all()
        assert len(rows) == 6
        for row in rows:
            assert row.rotation == (row.document.get("rotation") or 0)

    async def test_the_same_floor_at_a_new_rotation_is_a_new_row_and_a_duplicate_is_ignored(
        self, session: AsyncSession
    ) -> None:
        world = settings.world_id
        await generate_floor(session, world, FLOOR, seed_for_world(world))
        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1))

        duplicate = await session.execute(
            pg_insert(FloorRecord)
            .values(world=world, rotation=1, floor=FLOOR, seed=1, document={})
            .on_conflict_do_nothing(index_elements=["world", "rotation", "floor"])
            .returning(col(FloorRecord.id))
        )
        await session.commit()

        assert duplicate.scalar_one_or_none() is None
        assert await _record_count(session, world, FLOOR, rotation=0) == 1
        assert await _record_count(session, world, FLOOR, rotation=1) == 1
        stored = await floor_row(session, world, FLOOR, 1)
        assert stored is not None
        assert stored.document != {}


class TestMigrationAcrossRotations:
    async def test_migrating_a_world_migrates_every_rotation_and_rolls_one_back(self, session: AsyncSession) -> None:
        world = settings.world_id
        await _legacy_row(session, world, 3, 0)
        await _legacy_row(session, world, 3, 1)

        migrated = await document_migration.migrate_all_floor_documents(session, world)

        assert [(entry["floor"], entry["rotation"]) for entry in migrated] == [(3, 0), (3, 1)]
        assert "respawn_after_s" not in await _stored_document(session, world, 3, rotation=0)
        assert "respawn_after_s" not in await _stored_document(session, world, 3, rotation=1)
        rotation_one = migrated[1]
        migration_id = rotation_one["migration_id"]
        assert isinstance(migration_id, UUID)
        audit = await session.get(ActivityLog, migration_id)
        assert audit is not None
        assert audit.details["rotation"] == 1

        restored = await document_migration.rollback_floor_migration(session, migration_id)

        assert restored == rotation_one["before"]
        assert await _stored_document(session, world, 3, rotation=1) == rotation_one["before"]
        assert "respawn_after_s" not in await _stored_document(session, world, 3, rotation=0)

    async def test_an_audit_row_from_before_the_wheel_rolls_back_rotation_zero(self, session: AsyncSession) -> None:
        world = settings.world_id
        await _legacy_row(session, world, 3, 0)
        result = await document_migration.migrate_floor_document(session, world, 3)
        assert result is not None
        migration_id = result["migration_id"]
        audit = await session.get(ActivityLog, migration_id)
        assert audit is not None
        audit.details = {key: value for key, value in audit.details.items() if key != "rotation"}
        session.add(audit)
        await session.commit()

        restored = await document_migration.rollback_floor_migration(session, migration_id)

        assert restored == result["before"]


class TestEveryFloorLogNamesItsRotation:
    """R17: the five floor logs each carry ``rotation``, the resolved row's own."""

    async def test_a_seed_mismatch(self, session: AsyncSession) -> None:
        world = settings.world_id
        await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1))

        with capture_logs(floor_service.LOGGER) as records:
            await generate_floor(session, world, FLOOR, seed_for_world(world) + 1, GenerationOptions(rotation=1))

        assert _named(records, "floor_seed_mismatch").__dict__["rotation"] == 1

    async def test_a_filled_read_and_a_migration(self, session: AsyncSession) -> None:
        world = settings.world_id
        await _legacy_row(session, world, 3, 1)

        with (
            capture_logs(fill.LOGGER) as filled,
            capture_logs(document_migration.LOGGER) as migrated,
        ):
            await read_floor(session, world, 3, rotation=1)
            await document_migration.migrate_floor_document(session, world, 3, rotation=1)

        records = [*filled, *migrated]
        assert _named(records, "floor_document_filled").__dict__["rotation"] == 1
        assert _named(records, "floor_document_migrated").__dict__["rotation"] == 1

    async def test_a_backfill(self, session: AsyncSession) -> None:
        world = settings.world_id
        document = await generate_floor(session, world, FLOOR, seed_for_world(world), GenerationOptions(rotation=1))
        dead = document.personas[0]
        replacement = personas.backfill_persona(
            personas.MintContext(FLOOR, seed_for_world(world, 1), 1),
            room=dead.room,
            text="a voice",
            existing=document.personas,
        )

        with capture_logs(writers.LOGGER, logging.INFO) as records:
            await writers.apply_backfill(session, world, FLOOR, dead.id, replacement)

        assert _named(records, "floor_backfilled").__dict__["rotation"] == 1

    async def test_a_failed_generation_whose_rotation_lookup_failed(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def broken(_session: AsyncSession, _world: str) -> int:
            message = "world_record unreachable"
            raise RuntimeError(message)

        monkeypatch.setattr(turn, "current_rotation", broken)

        with capture_logs(floor_service.LOGGER) as records:
            await floor_service.on_floor_entered(session, settings.world_id, FLOOR)

        failed = _named(records, "floor_generation_failed")
        assert failed.__dict__["rotation"] is None
        assert failed.__dict__["stage"] == "read"

    async def test_a_failed_generation_after_the_lookup(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        async def broken(*_args: object, **_kwargs: object) -> None:
            message = "no floor today"
            raise RuntimeError(message)

        await turn_and_commit(session_maker, settings.world_id)
        monkeypatch.setattr(floor_service, "generate_floor", broken)

        with capture_logs(floor_service.LOGGER) as records:
            await floor_service.on_floor_entered(session, settings.world_id, FLOOR)

        failed = _named(records, "floor_generation_failed")
        assert failed.__dict__["rotation"] == 1
        assert failed.__dict__["stage"] == "generate"
