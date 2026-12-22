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
from isekai_oracle.floors import curves, document_migration, fill, personas, turn, writers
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
    0: "5d8182a9c0d47a0cc627c76b1d7ed9eaf9a2dd63c1b42302f72de58ea56b9681",
    1: "fbf7decb79a33b2039116a1d73a13c55c0513af7dc978a8610bf2cad99f7a231",
    4: "88a68f3af5c9e3ace29740389807402b9398b5ad8c79c6a2584e462d1423b553",
    5: "31f81ff5bca7d241da8203b63d1ca6f21a9f95000e559c5c9e84fd5b39194184",
    7: "346a5de60a79a3d76110c30d92047d9c713f3ad88cfb858df878405d5a89c5ba",
    10: "31c811df82dba4f45ba64eca25c25e3ea0c24da0e0fbc6b497f3250044dadb3e",
    15: "41895725af1d476efd230924426c3367d70103c8d4c81d7e78b792c1673cd3b9",
    22: "ddef86a539d0822888cece7e09f4d3e1c91ed9c940832d9d9b48094f33cea348",
    30: "4cf9369b35ea46fb7e32ccb77089c470cbb9af196949e3377cae890de25b2b0e",
}
"""Recaptured by #1176 (shop, firepit and social rooms retired): floors 1, 4, 7, 10, 15, 22 and 30 moved
(their non-miniboss events are gone). Each stored floor's ``events`` is the only key that moved; the
unit golden's structural diff (``test_rotation_zero_golden.py``) shows the same for generation.

Recaptured by #1045 for the decade persona allotment (the stored counterpart of the unit golden).

Every stored rotation-zero floor changed with the allotment. The b82814f digests
are in #1045's commit message only. From this recapture on, the bytes are pinned.

Floor 30 was recaptured by #864: its loop sample drew ``(room:7, room:11)`` over the tree edge of
the same pair, and the fix drops that duplicate with nothing in its place. Its edge list is one
shorter and every other byte is what ``b82814f`` stored (``45bb9f90...`` before the fix).

Floors 10 and 30 were recaptured by #1043: a boss floor holds no hostile pack (D-CADENCE as
amended). ``PRE_1043_STORED_DIGESTS`` keeps their digests from before, and the pre-#1043 roster
put back (``with_pre_1043_hostiles``) reproduces them, so nothing but the packs moved.

#1039 recaptured floors 5 and 15 of ``GOLDEN_STORED_DIGESTS`` and floors 10 and 30 of
``PRE_1043_STORED_DIGESTS`` (against main ``f17f926a``): the headcount step moved from floors 5, 10,
15, ... to 6, 11, 16, ..., so each lost one hostile per chamber (the put-back roster of 10 and 30 draws
its count from ``curves.hostiles_per_room``). Restoring ``1 + floor // 5`` reproduces the pre-#1039
digests, so only the head-count moved.

Recaptured by #1094 (RFC 0019 A1, D-UNLOCK): rotation zero holds no wanderers. Floor 1 was the one
stored floor here holding a persona (``persona:1:0``), so only its digest moved: the persona and her
neutral spawn are gone, and every other byte is the #1045 document. ``PRE_1043_STORED_DIGESTS``' floors
10 and 30 held none, so they did not move.

Recaptured by #1096 (RFC 0019 A3, D-RUMORCARRY as proposed): rumors follow their carriers, and rotation
zero holds no adventurer, so every stored floor's ``rumors`` is ``[]`` and every digest moved, here
and in ``PRE_1043_STORED_DIGESTS``. ``rumors`` is the one key that moved: the unit golden's structural
diff (``test_rotation_zero_golden.py``) of each floor's document before and after shows personas,
spawns, events and rooms byte-equal.

Recaptured by #1217 (RFC 0020 D-ONEHIT): a fodder room holds three 10 HP hostiles where it held one of
30 HP, so floors 0, 1 and 4 moved. A structural diff of this world's documents before and after shows
``spawns[*].hp_max`` and ``spawns[*].count`` as the only keys that moved; floors 5, 7, 10, 15, 22 and 30
are byte-equal."""

PRE_1043_STORED_DIGESTS = {
    10: "135befedd7251132a73725483266d3d868c88943eb74f591d21720eec00341d0",
    30: "dc8b026eb88d6b0759071c0f0653d1b115204c2ca5f80d4fcb906d332dcbadcd",
}
"""``GOLDEN_STORED_DIGESTS``' floors 10 and 30 as they stood before #1043, recaptured by #1045."""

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


@pytest.mark.usefixtures("real_persona_allotment")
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
        if curves.is_boss_floor(floor):
            # #1043: a boss floor holds no hostile pack, so it has no spawn to gain blocks
            assert row.document["spawns"] == []
        else:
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
