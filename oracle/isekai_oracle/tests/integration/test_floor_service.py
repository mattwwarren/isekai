"""Generate-once semantics for floor documents against Postgres (RFC 0001 D-FLOOR).

The idempotency guarantee is a unique constraint, so it cannot be tested
without a real database.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable, Sequence
from uuid import UUID

import pytest
from sqlalchemy import select, text
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ActorKind, FloorEventKind, RoomKind
from isekai_oracle.contract.floor import POOL_ON_DEFEAT_FIELD, Floor, FloorEvent, Persona
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.floors import (
    curves,
    document_migration,
    encounters,
    events,
    fill,
    layout,
    service,
    stat_block,
    writers,
)
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.document import build_remembered_floor_document
from isekai_oracle.floors.document_migration import MigrationOptions
from isekai_oracle.floors.fill import read_floor
from isekai_oracle.floors.persona_source import PersonaFlavor, RecordedPersonaSource
from isekai_oracle.floors.service import (
    GenerationOptions,
    generate_floor,
    on_floor_entered,
    register_generation_job_scheduler,
    seed_for_world,
)
from isekai_oracle.floors.store import read_record
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.services import generation_job_service, taunt_service
from isekai_oracle.tests.helpers import capture_logs, logged_events
from isekai_oracle.tests.helpers.invention import StubClient, generation_jobs_of_kind
from isekai_oracle.tests.helpers.logs import logged_extra_fields, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.stat_blocks import (
    ATTRIBUTES_KEY,
    RESIST_KEY,
    STAT_BLOCK_KEYS,
    attribute_envelope,
    blockless,
)
from isekai_oracle.tests.integration.support.floors import (
    LegacyFloorFactory,
    _record_count,
    _stored_document,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter

WORLD = "world-1"
OTHER_WORLD = "world-2"


class CountingPersonaSource:
    """A recorded source that reports how often it was actually asked for text."""

    def __init__(self) -> None:
        self.calls = 0
        self._inner = RecordedPersonaSource()

    def personas(self, seed: int, count: int, flavor: PersonaFlavor) -> list[str]:
        self.calls += 1
        return self._inner.personas(seed, count, flavor)


async def _migrate_floor(session: AsyncSession, world: str, floor: int) -> dict[str, object]:
    result = await document_migration.migrate_floor_document(session, world, floor)
    assert result is not None
    return result


class TestGenerateFloor:
    @pytest.mark.asyncio
    async def test_first_call_writes_a_record_and_returns_the_document(self, session: AsyncSession) -> None:
        source = CountingPersonaSource()

        document = await generate_floor(
            session, WORLD, 3, seed_for_world(WORLD), GenerationOptions(persona_source=source)
        )

        assert document.world == WORLD
        assert document.floor == 3
        assert source.calls > 0
        assert await _record_count(session, WORLD, 3) == 1

    @pytest.mark.asyncio
    async def test_a_repeat_call_returns_the_cached_document_without_regenerating(self, session: AsyncSession) -> None:
        source = CountingPersonaSource()
        seed = seed_for_world(WORLD)

        first = await generate_floor(session, WORLD, 3, seed, GenerationOptions(persona_source=source))
        calls_after_first = source.calls
        second = await generate_floor(session, WORLD, 3, seed, GenerationOptions(persona_source=source))

        assert second == first
        assert source.calls == calls_after_first
        assert await _record_count(session, WORLD, 3) == 1

    @pytest.mark.asyncio
    async def test_a_repeat_call_with_a_different_seed_keeps_the_stored_floor(self, session: AsyncSession) -> None:
        """Regenerating under a new seed would move a floor the player is standing on."""
        seed = seed_for_world(WORLD)
        first = await generate_floor(
            session, WORLD, 3, seed, GenerationOptions(persona_source=CountingPersonaSource())
        )

        with capture_logs(service.LOGGER) as records:
            second = await generate_floor(
                session, WORLD, 3, seed + 1, GenerationOptions(persona_source=CountingPersonaSource())
            )

        assert second == first
        assert second.seed == seed
        assert "floor_seed_mismatch" in logged_events(records)

    @pytest.mark.asyncio
    async def test_the_same_floor_number_in_two_worlds_is_two_floors(self, session: AsyncSession) -> None:
        here = await generate_floor(
            session, WORLD, 3, seed_for_world(WORLD), GenerationOptions(persona_source=CountingPersonaSource())
        )
        there = await generate_floor(
            session,
            OTHER_WORLD,
            3,
            seed_for_world(OTHER_WORLD),
            GenerationOptions(persona_source=CountingPersonaSource()),
        )

        assert here != there
        assert await _record_count(session, WORLD, 3) == 1
        assert await _record_count(session, OTHER_WORLD, 3) == 1


class TestSeedForWorld:
    def test_a_world_id_always_derives_the_same_seed(self) -> None:
        assert seed_for_world(WORLD) == seed_for_world(WORLD)

    def test_different_worlds_derive_different_seeds(self) -> None:
        assert seed_for_world(WORLD) != seed_for_world(OTHER_WORLD)

    def test_the_seed_fits_the_column_it_is_stored_in(self) -> None:
        """floor_record.seed is a 32-bit signed integer."""
        assert 0 <= seed_for_world(WORLD) <= 2**31 - 1


class TestOnFloorEntered:
    @pytest.mark.asyncio
    async def test_entering_a_floor_generates_the_next_one(self, session: AsyncSession) -> None:
        await on_floor_entered(session, WORLD, 3)

        assert await _record_count(session, WORLD, 4) == 1
        assert await _record_count(session, WORLD, 3) == 0

    @pytest.mark.asyncio
    async def test_entering_the_same_floor_twice_generates_once(self, session: AsyncSession) -> None:
        await on_floor_entered(session, WORLD, 3)
        await on_floor_entered(session, WORLD, 3)

        assert await _record_count(session, WORLD, 4) == 1

    @pytest.mark.asyncio
    async def test_a_generation_failure_is_logged_and_never_reaches_the_caller(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """A floor that cannot be built must not take the fight down with it."""

        async def explode(*_args: object, **_kwargs: object) -> None:
            msg = "the oracle is having a day"
            raise RuntimeError(msg)

        monkeypatch.setattr("isekai_oracle.floors.service.generate_floor", explode)

        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, WORLD, 3)

        assert "floor_generation_failed" in logged_events(records)
        assert await _record_count(session, WORLD, 4) == 0

    @pytest.mark.asyncio
    async def test_a_read_failure_is_logged_and_never_reaches_the_caller(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """A DB read failure must not surface differently than a hard crash."""

        async def explode(*_args: object, **_kwargs: object) -> None:
            msg = "the database is having a day"
            raise RuntimeError(msg)

        monkeypatch.setattr("isekai_oracle.floors.service.read_record", explode)

        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, WORLD, 3)

        assert "floor_generation_failed" in logged_events(records)
        failure_record = next(r for r in records if r.getMessage() == "floor_generation_failed")
        assert getattr(failure_record, "stage", None) == "read"


TAUNT_WORLD = "taunt-line-world"


class TestTheTauntLineIsPrepared:
    """#1256: entering floor four or five asks for the taunt early, once, and only for a floor with a bravest."""

    @pytest.fixture(autouse=True)
    def live_mode(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

    @pytest.mark.asyncio
    async def test_entering_four_enqueues_one_job_and_entering_five_adds_none(self, session: AsyncSession) -> None:
        document = await floor_with_bravest(session, TAUNT_WORLD)

        await on_floor_entered(session, TAUNT_WORLD, 4)
        await on_floor_entered(session, TAUNT_WORLD, 5)

        [job] = await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE)
        assert (job.floor, job.rotation, job.subject) == (5, 0, document.id)
        assert (job.status, job.attempts) == (JobStatus.QUEUED, 0)

    @pytest.mark.asyncio
    async def test_entering_four_prepares_the_floor_it_has_just_generated(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The line is asked for on the entry that generates floor five, not only on a later one."""
        monkeypatch.setattr(events, "generate_events", _one_miniboss)

        await on_floor_entered(session, TAUNT_WORLD, 4)

        assert await _record_count(session, TAUNT_WORLD, 5) == 1
        assert len(await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE)) == 1

    @pytest.mark.asyncio
    async def test_entering_five_alone_enqueues_one_for_a_stored_floor(self, session: AsyncSession) -> None:
        await floor_with_bravest(session, TAUNT_WORLD)

        await on_floor_entered(session, TAUNT_WORLD, 5)

        assert len(await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE)) == 1

    @pytest.mark.asyncio
    async def test_the_committed_job_is_started_and_writes_its_line(
        self, session: AsyncSession, serve_persona: Callable[..., StubClient]
    ) -> None:
        await floor_with_bravest(session, TAUNT_WORLD)
        serve_persona(taunt_service, persona_response("I heard the one above me fall."))
        started: list[UUID] = []

        def start(job_ids: Sequence[UUID]) -> None:
            started.extend(job_ids)
            generation_job_service.schedule_jobs(job_ids)

        # Entered with floor five and six stored, so nothing but the taunt line is enqueued.
        await generate_floor(
            session, TAUNT_WORLD, 6, seed_for_world(TAUNT_WORLD), GenerationOptions(persona_jobs=False)
        )
        register_generation_job_scheduler(start)
        await on_floor_entered(session, TAUNT_WORLD, 5)
        await generation_job_service.drain_jobs()

        [job] = await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE)
        assert started == [job.id]
        assert (job.status, job.text) == (JobStatus.GRANTED, "I heard the one above me fall.")

    @pytest.mark.asyncio
    async def test_a_floor_five_with_no_bravest_enqueues_none(self, session: AsyncSession) -> None:
        document = await floor_with_bravest(session, TAUNT_WORLD)
        record = (await session.execute(select(FloorRecord).where(col(FloorRecord.id).is_not(None)))).scalars().one()
        record.document = document.model_copy(update={"events": []}).model_dump(mode="json")
        await session.commit()

        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, TAUNT_WORLD, 4)

        assert await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE) == []
        assert records == []

    @pytest.mark.asyncio
    async def test_the_bravest_is_the_named_miniboss_and_nothing_else(self, session: AsyncSession) -> None:
        """Fill-on-read names a legacy miniboss, so only a document read some other way holds an unnamed one."""
        document = await floor_with_bravest(session, TAUNT_WORLD)
        [bravest] = document.events
        unnamed = bravest.model_copy(update={"id": "event:5:8", "name": None})
        shop = bravest.model_copy(update={"id": "event:5:9", "kind": FloorEventKind.SHOP})

        def held(*floor_events: FloorEvent) -> FloorEvent | None:
            return service.named_bravest(document.model_copy(update={"events": list(floor_events)}))

        assert held(unnamed, shop, bravest) == bravest
        assert held(unnamed, shop) is None

    @pytest.mark.asyncio
    async def test_a_floor_five_that_is_not_stored_enqueues_none(self, session: AsyncSession) -> None:
        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, TAUNT_WORLD, 5)

        assert await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE) == []
        assert records == []

    @pytest.mark.asyncio
    @pytest.mark.parametrize("entered", [3, 6])
    async def test_any_other_floor_enqueues_none(self, session: AsyncSession, entered: int) -> None:
        await floor_with_bravest(session, TAUNT_WORLD)

        await on_floor_entered(session, TAUNT_WORLD, entered)

        assert await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE) == []

    @pytest.mark.asyncio
    async def test_recorded_mode_enqueues_none(self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        await floor_with_bravest(session, TAUNT_WORLD)

        await on_floor_entered(session, TAUNT_WORLD, 4)

        assert await generation_jobs_of_kind(session, TAUNT_WORLD, GenerationJobKind.TAUNT_LINE) == []

    @pytest.mark.asyncio
    async def test_a_failing_insert_is_logged_and_leaves_the_session_usable(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await floor_with_bravest(session, TAUNT_WORLD)

        async def refused(broken: AsyncSession, *_args: object) -> list[UUID]:
            await broken.execute(text("SELECT 1 / 0"))
            return []

        monkeypatch.setattr(service, "_enqueue_taunt_line_job", refused)
        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, TAUNT_WORLD, 4)

        [failed] = logged_named(records, "taunt_line_job_enqueue_failed")
        assert logged_text(failed, "world") == TAUNT_WORLD
        assert logged_number(failed, "floor") == 5
        assert logged_number(failed, "rotation") == 0
        assert logged_text(failed, "error_type") == "DBAPIError"
        assert await _record_count(session, TAUNT_WORLD, 5) == 1


def _one_miniboss(floor: int, _seed: int, graph: layout.Layout, stairs_room: str) -> list[FloorEvent]:
    """``generate_events`` with its kind roll fixed: one unnamed miniboss, which generation then names."""
    room = next(room for room in graph.rooms if room.kind is RoomKind.CHAMBER and room.id != stairs_room)
    return [
        FloorEvent(id=f"event:{floor}:0", room=room.id, kind=FloorEventKind.MINIBOSS, title="A Name", text="It waits.")
    ]


class TestReadFloor:
    """A read fills a legacy document in-memory; only the explicit migration persists it.

    A document written before the contract grew room sizes and stats is still
    the floor the player is standing on. Regenerating it would move rooms and
    reroll personas under their feet, so the missing keys are derived from the
    same keyed functions generation would have used and merged into the
    response -- never written back, since a read is not the place to take a
    row lock or grow the audit log. ``migrate_floor_document`` is the one path
    that persists a fill, for an operator's audited bulk rewrite.
    """

    @pytest.mark.asyncio
    async def test_returns_none_when_never_generated(self, session: AsyncSession) -> None:
        assert await read_floor(session, WORLD, 3) is None

    @pytest.mark.asyncio
    async def test_returns_a_freshly_generated_document_unchanged_and_logs_nothing(
        self, session: AsyncSession
    ) -> None:
        generated = await generate_floor(
            session, WORLD, 3, seed_for_world(WORLD), GenerationOptions(persona_source=CountingPersonaSource())
        )

        with capture_logs(fill.LOGGER) as records:
            read = await read_floor(session, WORLD, 3)

        assert read == generated
        assert "floor_document_filled" not in logged_events(records)

    @pytest.mark.asyncio
    async def test_fills_a_legacy_document_missing_new_fields_and_logs(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD))
        before = await _stored_document(session, WORLD, 3)

        with capture_logs(fill.LOGGER) as records:
            read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert all(room.w >= 1 and room.h >= 1 for room in read.rooms)
        assert read.events == []
        assert read.boss is not None
        assert read.boss.hp_max == curves.boss_hp_max(3)
        assert read.boss.will_max == curves.boss_will_max(3)
        assert [spawn.hp_max for spawn in read.spawns] == [curves.hostile_hp_max(3)]
        assert [spawn.strike_power for spawn in read.spawns] == [curves.hostile_strike_power(3)]
        assert read.heal_on_kill == curves.heal_on_kill(3)
        assert read.stairs_room == read.boss.room
        assert read.respawn_after_ticks == curves.RESPAWN_AFTER_TICKS_DEFAULT
        assert "floor_document_filled" in logged_events(records)

        fill_record = next(r for r in records if r.getMessage() == "floor_document_filled")
        assert getattr(fill_record, "filled_room_ids", None) == [room.id for room in read.rooms]
        assert getattr(fill_record, "filled_persona_ids", None) == []
        assert getattr(fill_record, "boss_filled", None) is True
        assert getattr(fill_record, "events_filled", None) is True
        assert getattr(fill_record, "filled_spawn_indices", None) == [0]
        assert getattr(fill_record, "heal_on_kill_filled", None) is True
        assert getattr(fill_record, "stairs_room_filled", None) is True
        assert getattr(fill_record, "respawn_after_ticks_filled", None) is True

        assert await _stored_document(session, WORLD, 3) == before

    @pytest.mark.asyncio
    async def test_fill_never_adds_pool_on_defeat_to_a_legacy_document(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """RFC 0015 A3: absent means no refund, so fill-on-read leaves the key out (D-DEFEATPAY)."""
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD))
        before = await _stored_document(session, WORLD, 3)

        with capture_logs(fill.LOGGER) as records:
            read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.pool_on_defeat is None
        fill_record = next(r for r in records if r.getMessage() == "floor_document_filled")
        assert not hasattr(fill_record, "pool_on_defeat_filled")
        assert await _stored_document(session, WORLD, 3) == before
        assert POOL_ON_DEFEAT_FIELD not in before

    @pytest.mark.asyncio
    async def test_a_stored_document_carrying_pool_on_defeat_is_served_untouched(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        await legacy_floor_record(
            WORLD,
            7,
            seed_for_world(WORLD),
            pool_on_defeat={"body": 0.1, "mana": 0.2},
        )
        before = await _stored_document(session, WORLD, 7)

        read = await read_floor(session, WORLD, 7)

        assert read is not None
        assert read.pool_on_defeat is not None
        assert (read.pool_on_defeat.body, read.pool_on_defeat.mana) == (0.1, 0.2)
        assert await _stored_document(session, WORLD, 7) == before

    @pytest.mark.asyncio
    async def test_a_stored_bossless_document_reads_without_inventing_a_boss(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """A floor off the boss cadence (D-CADENCE) has no ``boss`` key, and the fill must not add one."""
        await legacy_floor_record(
            WORLD,
            7,
            seed_for_world(WORLD),
            drop=("boss",),
            rooms=[
                {"id": "room:0", "kind": "entry", "depth": 0},
                {"id": "room:1", "kind": "chamber", "depth": 1},
            ],
            heal_on_kill=0.5,
            stairs_room="room:1",
        )

        with capture_logs(fill.LOGGER) as records:
            read = await read_floor(session, WORLD, 7)

        assert read is not None
        assert read.boss is None
        assert read.stairs_room == "room:1"
        assert read.heal_on_kill == 0.5

        fill_record = next(r for r in records if r.getMessage() == "floor_document_filled")
        assert getattr(fill_record, "boss_filled", None) is False

        stored = await _stored_document(session, WORLD, 7)
        assert "boss" not in stored
        assert stored["stairs_room"] == "room:1"

    @pytest.mark.asyncio
    async def test_a_stored_document_missing_both_boss_and_stairs_room_names_the_violation(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """No known source ever stores a document missing both keys -- a bossless one keeps

        its own ``stairs_room`` from generation, and a boss floor's ``stairs_room`` fill has
        the boss's room to fall back on. If that invariant is ever broken, the fill has to say
        so plainly rather than raise a bare ``KeyError`` off ``boss["room"]``.
        """
        await legacy_floor_record(
            WORLD,
            8,
            seed_for_world(WORLD),
            drop=("boss", "stairs_room"),
            rooms=[
                {"id": "room:0", "kind": "entry", "depth": 0},
                {"id": "room:1", "kind": "chamber", "depth": 1},
            ],
        )

        with pytest.raises(fill.FloorMigrationRequiredError, match="requires the explicit floor migration"):
            await read_floor(session, WORLD, 8)

    @pytest.mark.asyncio
    async def test_the_explicit_migration_persists_the_fill(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """Unlike a plain read's fill, the explicit migration command writes its rewrite back."""
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD))

        await _migrate_floor(session, WORLD, 3)
        await read_floor(session, WORLD, 3)

        stored = await _stored_document(session, WORLD, 3)
        assert all("w" in room and "h" in room for room in stored["rooms"])
        assert "hp_max" in stored["boss"]
        assert "will_max" in stored["boss"]
        assert all("hp_max" in spawn and "strike_power" in spawn for spawn in stored["spawns"])
        assert "heal_on_kill" in stored
        assert "stairs_room" in stored
        assert "respawn_after_ticks" in stored
        assert stored["events"] == []
        assert POOL_ON_DEFEAT_FIELD not in stored

    @pytest.mark.asyncio
    async def test_a_legacy_seconds_wait_migrates_to_ticks_and_loses_the_old_key(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """RFC 0009 B3: a stored ``respawn_after_s`` keeps its wait, in ticks, and leaves the document."""
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD), respawn_after_s=120.0)

        with capture_logs(document_migration.LOGGER) as records:
            await _migrate_floor(session, WORLD, 3)
            read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.respawn_after_ticks == 120_000
        stored = await _stored_document(session, WORLD, 3)
        assert stored["respawn_after_ticks"] == 120_000
        assert "respawn_after_s" not in stored
        fill_record = next(r for r in records if r.getMessage() == "floor_document_migrated")
        assert getattr(fill_record, "legacy_respawn_after_s_migrated", None) is True

    @pytest.mark.asyncio
    async def test_a_dry_run_reports_the_migration_without_writing(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD), respawn_after_s=120.0)

        result = await document_migration.migrate_floor_document(
            session, WORLD, 3, options=MigrationOptions(dry_run=True)
        )

        assert result is not None
        assert result["changed"] is True
        stored = await _stored_document(session, WORLD, 3)
        assert "respawn_after_s" in stored

        read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.respawn_after_ticks == 120_000
        assert await _stored_document(session, WORLD, 3) == stored

    @pytest.mark.asyncio
    async def test_a_migration_can_be_read_and_rolled_back(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD), respawn_after_s=120.0)

        result = await _migrate_floor(session, WORLD, 3)
        assert await read_floor(session, WORLD, 3) is not None

        migration_id = result["migration_id"]
        assert isinstance(migration_id, UUID)
        restored = await document_migration.rollback_floor_migration(session, migration_id)

        assert restored == result["before"]
        assert await _stored_document(session, WORLD, 3) == result["before"]

        read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.respawn_after_ticks == 120_000
        assert await _stored_document(session, WORLD, 3) == result["before"]

    @pytest.mark.asyncio
    async def test_a_document_already_in_ticks_is_not_migrated_again(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD), respawn_after_s=120.0)
        await _migrate_floor(session, WORLD, 3)
        await read_floor(session, WORLD, 3)

        with capture_logs(fill.LOGGER) as records:
            read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.respawn_after_ticks == 120_000
        assert "floor_document_filled" not in logged_events(records)

    @pytest.mark.asyncio
    async def test_leaves_already_present_fields_byte_identical(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        rooms = [
            {"id": "room:0", "kind": "entry", "depth": 0},
            {"id": "room:1", "kind": "checkpoint", "depth": 1},
            {"id": "room:2", "kind": "boss", "depth": 2},
        ]
        personas = [
            {
                "id": "persona:3:0",
                "name": "Oreni",
                "room": "room:1",
                "archetype": "lamplighter",
                "text": "Keeps the last lamp burning.",
                "rumors": [],
            }
        ]
        boss = {"room": "room:2", "archetype": "the-choirmaster", "telegraph_tier": 2}
        spawns = [
            {
                "room": "room:1",
                "actor_kind": "hostile",
                "archetype": "pikeman",
                "telegraph_tier": 2,
                "count": 3,
                "persona_id": None,
                "hp_max": 41,
                "strike_power": 7,
            }
        ]
        await legacy_floor_record(
            WORLD,
            3,
            seed_for_world(WORLD),
            rooms=rooms,
            personas=personas,
            boss=boss,
            spawns=spawns,
            edges=[["room:0", "room:1"], ["room:1", "room:2"]],
            checkpoint="room:1",
            heal_on_kill=0.25,
            stairs_room="room:1",
            respawn_after_ticks=120_000,
        )

        await _migrate_floor(session, WORLD, 3)
        read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert [(room.id, room.kind.value, room.depth) for room in read.rooms] == [
            (room["id"], room["kind"], room["depth"]) for room in rooms
        ]
        assert read.personas[0].name == "Oreni"
        assert read.personas[0].room == "room:1"
        assert read.personas[0].archetype == "lamplighter"
        assert read.personas[0].text == "Keeps the last lamp burning."
        assert read.personas[0].rumors == []
        assert read.boss is not None
        assert read.boss.room == "room:2"
        assert read.boss.archetype == "the-choirmaster"
        assert read.boss.telegraph_tier == 2
        assert (read.spawns[0].hp_max, read.spawns[0].strike_power) == (41, 7)
        assert read.heal_on_kill == 0.25
        assert read.stairs_room == "room:1"
        assert read.respawn_after_ticks == 120_000

    @pytest.mark.asyncio
    async def test_leaves_a_partially_present_room_size_byte_identical(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """A room with only ``w`` stored must not have it clobbered while ``h`` is derived."""
        seed = seed_for_world(WORLD)
        rooms = [
            {"id": "room:0", "kind": "entry", "depth": 0},
            {"id": "room:1", "kind": "boss", "depth": 1, "w": 777},
        ]
        await legacy_floor_record(WORLD, 3, seed, rooms=rooms)

        await _migrate_floor(session, WORLD, 3)
        read = await read_floor(session, WORLD, 3)

        assert read is not None
        _, expected_h = layout.room_size(seed, 3, "room:1", RoomKind.BOSS)
        assert read.rooms[1].w == 777
        assert read.rooms[1].h == expected_h

    @pytest.mark.asyncio
    async def test_leaves_a_partially_present_spawn_byte_identical(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """A spawn with only ``hp_max`` stored must not have it clobbered while ``strike_power`` is derived."""
        seed = seed_for_world(WORLD)
        spawns = [
            {
                "room": "room:1",
                "actor_kind": "hostile",
                "archetype": "husk",
                "telegraph_tier": 1,
                "count": 1,
                "persona_id": None,
                "hp_max": 999,
            }
        ]
        await legacy_floor_record(WORLD, 3, seed, spawns=spawns)

        await _migrate_floor(session, WORLD, 3)
        read = await read_floor(session, WORLD, 3)

        assert read is not None
        assert read.spawns[0].hp_max == 999
        assert read.spawns[0].strike_power == curves.hostile_strike_power(3)

    @pytest.mark.asyncio
    async def test_a_stored_miniboss_predating_the_bravest_is_named_and_persisted(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """D-BRAVEST: a bare miniboss is named from its own key; one already named is left alone."""
        seed = seed_for_world(WORLD)
        bare = {
            "id": "event:5:0",
            "room": "room:1",
            "kind": "miniboss",
            "title": "A Name in the Dark",
            "text": "A smaller tyrant has claimed this room.",
        }
        already_named = {
            "id": "event:5:1",
            "room": "room:1",
            "kind": "miniboss",
            "title": "Quill, the Bravest",
            "text": "Stored before this read.",
            "name": "Quill",
            "will_max": 7,
            "motif_id": "dodge_burst",
        }
        await legacy_floor_record(
            WORLD,
            5,
            seed,
            drop=("boss",),
            rooms=[
                {"id": "room:0", "kind": "entry", "depth": 0},
                {"id": "room:1", "kind": "chamber", "depth": 1},
            ],
            personas=[
                {
                    "id": "persona:5:0",
                    "name": "Oreni",
                    "room": "room:1",
                    "archetype": "lamplighter",
                    "text": "Keeps the last lamp burning.",
                    "rumors": [],
                }
            ],
            heal_on_kill=0.5,
            stairs_room="room:1",
            respawn_after_ticks=300_000,
            events=[bare, already_named],
        )

        with capture_logs(document_migration.LOGGER) as records:
            await _migrate_floor(session, WORLD, 5)
            read = await read_floor(session, WORLD, 5)

        assert read is not None
        [expected] = events.name_the_bravest(seed, 5, [FloorEvent.model_validate(bare)], read.personas)
        assert read.events[0] == expected
        assert read.events[0].name not in {persona.name for persona in read.personas}
        assert read.events[0].will_max == curves.miniboss_will_max(5)
        assert read.events[0].motif_id in events.MOTIF_IDS
        assert read.events[1] == FloorEvent.model_validate(already_named)

        fill_record = next(r for r in records if r.getMessage() == "floor_document_migrated")
        assert getattr(fill_record, "filled_miniboss_event_ids", None) == ["event:5:0"]
        assert getattr(fill_record, "events_filled", None) is False

        stored = await _stored_document(session, WORLD, 5)
        assert stored["events"][0] == expected.model_dump(mode="json")
        assert stored["events"][1] == already_named

    @pytest.mark.asyncio
    async def test_generation_and_fill_derive_identical_values_for_the_same_key(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """R6's central claim: the fill is the generator's arithmetic, not a second one.

        Pinned to a boss floor so the boss half of the claim has a boss to
        make it about; the bossless half is the test below.
        """
        seed = seed_for_world(WORLD)
        generated = await generate_floor(
            session, WORLD, 10, seed, GenerationOptions(persona_source=CountingPersonaSource())
        )
        stripped = generated.model_dump(mode="json")

        await legacy_floor_record(
            OTHER_WORLD,
            10,
            seed,
            rooms=[{k: v for k, v in room.items() if k not in {"w", "h"}} for room in stripped["rooms"]],
            personas=[
                {k: v for k, v in persona.items() if k not in {"disposition", "will_max", "hp_max"}}
                for persona in stripped["personas"]
            ],
            boss={k: v for k, v in stripped["boss"].items() if k not in {"hp_max", "will_max"}},
            edges=stripped["edges"],
            spawns=[
                {k: v for k, v in spawn.items() if k not in {"hp_max", "strike_power"}} for spawn in stripped["spawns"]
            ],
            rumors=stripped["rumors"],
            checkpoint=stripped["checkpoint"],
        )

        await _migrate_floor(session, OTHER_WORLD, 10)
        filled = await read_floor(session, OTHER_WORLD, 10)

        assert filled is not None
        assert [(room.w, room.h) for room in filled.rooms] == [(room.w, room.h) for room in generated.rooms]
        assert [persona.disposition for persona in filled.personas] == [
            persona.disposition for persona in generated.personas
        ]
        assert [persona.will_max for persona in filled.personas] == [
            persona.will_max for persona in generated.personas
        ]
        assert [persona.hp_max for persona in filled.personas] == [persona.hp_max for persona in generated.personas]
        assert filled.boss is not None
        assert generated.boss is not None
        assert (filled.boss.hp_max, filled.boss.will_max) == (generated.boss.hp_max, generated.boss.will_max)
        assert [(spawn.hp_max, spawn.strike_power) for spawn in filled.spawns] == [
            (spawn.hp_max, spawn.strike_power) for spawn in generated.spawns
        ]
        assert filled.heal_on_kill == generated.heal_on_kill
        assert filled.stairs_room == generated.stairs_room
        assert filled.respawn_after_ticks == generated.respawn_after_ticks

    @pytest.mark.asyncio
    async def test_generation_and_fill_derive_identical_values_for_the_same_key_without_a_boss(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """The same claim on a floor off the cadence, where the spawn curve is the fodder one.

        A bossless legacy row must carry its own ``stairs_room``: with neither
        key the fill has nowhere to put the stairs and says so rather than
        guessing (see the violation test above).
        """
        seed = seed_for_world(WORLD)
        generated = await generate_floor(
            session, WORLD, 3, seed, GenerationOptions(persona_source=CountingPersonaSource())
        )
        stripped = generated.model_dump(mode="json")

        await legacy_floor_record(
            OTHER_WORLD,
            3,
            seed,
            drop=("boss",),
            rooms=[{k: v for k, v in room.items() if k not in {"w", "h"}} for room in stripped["rooms"]],
            personas=[
                {k: v for k, v in persona.items() if k not in {"disposition", "will_max", "hp_max"}}
                for persona in stripped["personas"]
            ],
            edges=stripped["edges"],
            spawns=[
                {k: v for k, v in spawn.items() if k not in {"hp_max", "strike_power"}} for spawn in stripped["spawns"]
            ],
            rumors=stripped["rumors"],
            checkpoint=stripped["checkpoint"],
            stairs_room=stripped["stairs_room"],
        )

        await _migrate_floor(session, OTHER_WORLD, 3)
        filled = await read_floor(session, OTHER_WORLD, 3)

        assert filled is not None
        assert filled.boss is None
        assert generated.boss is None
        assert [(room.w, room.h) for room in filled.rooms] == [(room.w, room.h) for room in generated.rooms]
        assert [persona.disposition for persona in filled.personas] == [
            persona.disposition for persona in generated.personas
        ]
        assert [(spawn.hp_max, spawn.strike_power) for spawn in filled.spawns] == [
            (spawn.hp_max, spawn.strike_power) for spawn in generated.spawns
        ]
        assert filled.heal_on_kill == generated.heal_on_kill
        assert filled.stairs_room == generated.stairs_room
        assert filled.respawn_after_ticks == generated.respawn_after_ticks

    @pytest.mark.asyncio
    async def test_a_repeat_read_of_a_filled_document_does_not_log_or_write_again(
        self,
        session: AsyncSession,
        legacy_floor_record: LegacyFloorFactory,
        count_floor_record_updates: ForUpdateCounter,
    ) -> None:
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD))

        with capture_logs(document_migration.LOGGER) as records:
            await _migrate_floor(session, WORLD, 3)
            first = await read_floor(session, WORLD, 3)
            second = await read_floor(session, WORLD, 3)

        assert first == second
        assert sum(1 for record in records if record.getMessage() == "floor_document_migrated") == 1
        assert count_floor_record_updates.count == 1


class TestApplyBackfill:
    """C4: a floor may gain a persona, but the ground under the player never moves (D-FLOOR).

    The immutability guarantee is specific, not blanket: ``rooms``/``edges``/
    ``seed``/``boss``/``checkpoint`` are byte-identical across a backfill, while
    ``personas``/``spawns`` are exactly where the replacement is allowed to land.
    """

    @staticmethod
    def _replacement(document: Floor, room: str) -> Persona:
        return Persona(
            id="persona:backfill:0",
            name="Tallow",
            room=room,
            archetype="lamplighter",
            text="The last one is gone; the lamps are mine now.",
            rumors=[],
            disposition=0.0,
            will_max=curves.persona_will_max(document.floor),
            hp_max=curves.persona_hp_max(document.floor),
        )

    @pytest.mark.asyncio
    async def test_the_immutable_half_of_the_document_is_byte_identical(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-immutable"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        after = await writers.apply_backfill(session, world, 3, dead.id, persona)

        assert after.rooms == before.rooms
        assert after.edges == before.edges
        assert after.seed == before.seed
        assert after.boss == before.boss
        assert after.checkpoint == before.checkpoint
        assert after.rumors == before.rumors

    @pytest.mark.asyncio
    async def test_personas_grow_by_exactly_one(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-personas"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        after = await writers.apply_backfill(session, world, 3, dead.id, persona)

        assert len(after.personas) == len(before.personas) + 1
        assert after.personas[-1].id == persona.id

    @pytest.mark.asyncio
    async def test_the_dead_personas_spawn_is_replaced_not_doubled(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-spawns"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        after = await writers.apply_backfill(session, world, 3, dead.id, persona)

        assert [entry.persona_id for entry in after.spawns].count(dead.id) == 0
        assert [entry.persona_id for entry in after.spawns].count(persona.id) == 1
        assert len(after.spawns) == len(before.spawns)

    @pytest.mark.asyncio
    async def test_the_dead_persona_is_retired_in_place(self, session: AsyncSession) -> None:
        """Retired, not deleted: a rumor naming them still has someone to name."""
        world = f"{WORLD}-backfill-retire"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        after = await writers.apply_backfill(session, world, 3, dead.id, persona)

        retired = next(entry for entry in after.personas if entry.id == dead.id)
        assert retired.retired is True
        assert retired.name == dead.name
        assert retired.text == dead.text

    @pytest.mark.asyncio
    async def test_the_write_is_persisted_not_only_returned(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-persisted"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        await writers.apply_backfill(session, world, 3, dead.id, persona)
        reread = await read_floor(session, world, 3)

        assert reread is not None
        assert any(entry.id == persona.id for entry in reread.personas)

    @pytest.mark.asyncio
    async def test_backfilling_an_already_retired_persona_is_a_no_op(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-idempotent"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        once = await writers.apply_backfill(session, world, 3, dead.id, persona)
        twice = await writers.apply_backfill(session, world, 3, dead.id, persona)

        assert twice.personas == once.personas
        assert twice.spawns == once.spawns

    @pytest.mark.asyncio
    async def test_a_wanderer_is_refused_and_the_document_is_unchanged(self, session: AsyncSession) -> None:
        """RFC 0019 A3, D-WANDER as proposed: a persona carrying a ``kind`` is never retired for a replacement."""
        world = f"{WORLD}-backfill-wanderer"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        result = await session.execute(
            select(FloorRecord).where(
                col(FloorRecord.world) == world, col(FloorRecord.rotation) == 0, col(FloorRecord.floor) == 3
            )
        )
        record = result.scalars().one()
        record.document = {
            **record.document,
            "personas": [
                {**persona, "kind": "lost"} if persona["id"] == dead.id else persona
                for persona in record.document["personas"]
            ],
        }
        session.add(record)
        await session.commit()
        stored = dict(record.document)

        with pytest.raises(ValueError, match="wanderer"):
            await writers.apply_backfill(session, world, 3, dead.id, self._replacement(before, dead.room))

        assert await _stored_document(session, world, 3) == stored

    @pytest.mark.asyncio
    async def test_a_missing_floor_is_refused_rather_than_invented(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-missing"
        document = await generate_floor(session, world, 3, seed_for_world(world))
        persona = self._replacement(document, document.personas[0].room)

        with pytest.raises(LookupError):
            await writers.apply_backfill(session, world, 9, "persona:9:0", persona)

    @pytest.mark.asyncio
    async def test_backfilling_a_legacy_floor_heals_it_first(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory
    ) -> None:
        """A floor stored before the contract grew these fields must still accept a backfill."""
        world = f"{WORLD}-backfill-legacy"
        seed = seed_for_world(world)
        personas = [
            {
                "id": "persona:0",
                "name": "Oreni",
                "room": "room:0",
                "archetype": "lamplighter",
                "text": "Keeps the last lamp burning.",
                "rumors": [],
            }
        ]
        spawns = [
            {
                "room": "room:0",
                "actor_kind": "hostile",
                "archetype": "husk",
                "telegraph_tier": 1,
                "count": 1,
                "persona_id": None,
            },
            {
                "room": "room:1",
                "actor_kind": "hostile",
                "archetype": "pikeman",
                "telegraph_tier": 1,
                "count": 1,
                "persona_id": "persona:0",
            },
        ]
        await legacy_floor_record(world, 3, seed, personas=personas, spawns=spawns)
        replacement = Persona(
            id="persona:backfill:0",
            name="Tallow",
            room="room:0",
            archetype="lamplighter",
            text="The last one is gone; the lamps are mine now.",
            rumors=[],
            disposition=0.0,
            will_max=curves.persona_will_max(3),
            hp_max=curves.persona_hp_max(3),
        )

        after = await writers.apply_backfill(session, world, 3, "persona:0", replacement)

        assert after.heal_on_kill == curves.heal_on_kill(3)
        assert after.boss is not None
        assert after.stairs_room == after.boss.room
        assert after.respawn_after_ticks == curves.RESPAWN_AFTER_TICKS_DEFAULT
        surviving_spawn = next(entry for entry in after.spawns if entry.persona_id is None)
        assert surviving_spawn.hp_max == curves.hostile_hp_max(3)
        assert surviving_spawn.strike_power == curves.hostile_strike_power(3)

        stored = await _stored_document(session, world, 3)
        assert stored["heal_on_kill"] == curves.heal_on_kill(3)
        assert stored["stairs_room"] == stored["boss"]["room"]
        assert stored["respawn_after_ticks"] == curves.RESPAWN_AFTER_TICKS_DEFAULT
        stored_surviving = next(entry for entry in stored["spawns"] if entry.get("persona_id") is None)
        assert stored_surviving["hp_max"] == curves.hostile_hp_max(3)
        assert stored_surviving["strike_power"] == curves.hostile_strike_power(3)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_a_blocked_replacement_on_a_blockless_floor_brings_its_block_and_moves_nothing_else(
        self, session: AsyncSession
    ) -> None:
        """RFC 0012 A2, operator comment 2: the replacement and its spawn carry one block; nobody else gains one."""
        world = f"{WORLD}-backfill-blocked"
        seed = seed_for_world(world)
        before = await generate_floor(session, world, 3, seed)
        before_stored = await _stored_document(session, world, 3)
        dead = before.personas[0]
        replacement = personas_module.backfill_persona(
            personas_module.MintContext(3, seed, 0, stat_blocks=True),
            room=dead.room,
            text=dead.text,
            existing=before.personas,
        )
        assert replacement.attributes is not None

        await writers.apply_backfill(session, world, 3, dead.id, replacement)

        stored = await _stored_document(session, world, 3)
        [added] = [entry for entry in stored["personas"] if entry["id"] == replacement.id]
        [added_spawn] = [entry for entry in stored["spawns"] if entry.get("persona_id") == replacement.id]
        assert added[ATTRIBUTES_KEY] == replacement.attributes.model_dump(mode="json")
        assert added_spawn[ATTRIBUTES_KEY] == added[ATTRIBUTES_KEY]
        assert RESIST_KEY not in added
        assert RESIST_KEY not in added_spawn
        others = [entry for entry in stored["personas"] if entry["id"] != replacement.id]
        other_spawns = [entry for entry in stored["spawns"] if entry.get("persona_id") != replacement.id]
        assert all(not STAT_BLOCK_KEYS & set(entry) for entry in [*others, *other_spawns])
        assert [entry for entry in others if entry["id"] != dead.id] == [
            entry for entry in before_stored["personas"] if entry["id"] != dead.id
        ]

    @pytest.mark.asyncio
    async def test_a_blockless_replacement_appends_a_blockless_spawn(self, session: AsyncSession) -> None:
        world = f"{WORLD}-backfill-blockless"
        before = await generate_floor(session, world, 3, seed_for_world(world))
        dead = before.personas[0]
        persona = self._replacement(before, dead.room)

        await writers.apply_backfill(session, world, 3, dead.id, persona)

        stored = await _stored_document(session, world, 3)
        [added_spawn] = [entry for entry in stored["spawns"] if entry.get("persona_id") == persona.id]
        assert not STAT_BLOCK_KEYS & set(added_spawn)


class TestRumorPoolRoundTrip:
    """The floor's rumor pool is persisted state, not dialogue: it survives the round trip."""

    @pytest.mark.asyncio
    async def test_the_generated_pool_reads_back_byte_identical(self, session: AsyncSession) -> None:
        world = f"{WORLD}-rumor-round-trip"
        generated = await generate_floor(session, world, 4, seed_for_world(world))

        reread = await read_floor(session, world, 4)

        assert reread is not None
        assert reread.rumors == generated.rumors

    @pytest.mark.asyncio
    async def test_every_persona_held_rumor_names_one_in_the_pool(self, session: AsyncSession) -> None:
        world = f"{WORLD}-rumor-held"
        document = await generate_floor(session, world, 4, seed_for_world(world))

        pool = {rumor.id for rumor in document.rumors}
        for persona in document.personas:
            assert set(persona.rumors) <= pool


class TestStatBlocks:
    """RFC 0012 A2: the producer gate governs generation only; a stored floor is never edited by it."""

    @pytest.mark.asyncio
    async def test_a_floor_generated_under_the_real_default_carries_blocks_everywhere(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """RFC 0013 A1: with nothing set, generation derives a block for every hostile, the boss and every persona.

        Sets the setting to the class default rather than requesting ``spawn_attributes_on``, so a wrong
        shipped default cannot hide behind the opt-in fixture.
        """
        monkeypatch.delenv("ISEKAI_SPAWN_ATTRIBUTES", raising=False)
        monkeypatch.setattr(settings, "spawn_attributes", Settings.model_fields["spawn_attributes"].default)
        world = f"{WORLD}-blocks-real-default"

        # A boss floor holds no hostile pack (D-CADENCE as amended by #1043): the hostiles are read
        # off floor eleven, the boss off floor ten.
        await generate_floor(session, world, 10, seed_for_world(world))
        await generate_floor(session, world, 11, seed_for_world(world))

        boss_floor = await _stored_document(session, world, 10)
        stored = await _stored_document(session, world, 11)
        hostiles = [
            spawn
            for spawn in stored["spawns"]
            if spawn["actor_kind"] == ActorKind.HOSTILE and spawn.get("persona_id") is None
        ]
        assert hostiles
        assert all(ATTRIBUTES_KEY in spawn for spawn in hostiles)
        assert [spawn for spawn in boss_floor["spawns"] if spawn["actor_kind"] == ActorKind.HOSTILE] == []
        assert ATTRIBUTES_KEY in boss_floor["boss"]
        for document in (stored, boss_floor):
            assert document["personas"]
            assert all(ATTRIBUTES_KEY in persona for persona in document["personas"])
            assert not blockless(document)
            check = validate.check_document("floor", document)
            assert check.schema_valid, check.detail
            assert check.pydantic_valid, check.detail

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_a_gate_on_floor_is_deterministic_and_schema_valid(self, session: AsyncSession) -> None:
        """Acceptance 1: same world, same seed, same blocks; the stored document validates."""
        world = f"{WORLD}-blocks-deterministic"
        seed = seed_for_world(world)

        await generate_floor(session, world, 10, seed)

        stored = await _stored_document(session, world, 10)
        rebuilt = build_remembered_floor_document(
            personas_module.MintContext(10, seed, 0, stat_blocks=True), world, RecordedPersonaSource(), None
        )
        assert stored == rebuilt.model_dump(mode="json")
        assert not blockless(stored)
        assert ATTRIBUTES_KEY in stored["boss"]
        check = validate.check_document("floor", stored)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_on")
    async def test_a_gate_on_floor_stays_inside_the_parity_files_envelope(self, session: AsyncSession) -> None:
        """RFC 0012 B3: a block ``generate_floor`` stores agrees with ``contract/fixtures/stat_block/``.

        The gate-off half is ``test_a_floor_stored_with_the_gate_off_gains_nothing_when_it_is_turned_on``
        below. Persona blocks are outside the game mirror's scope and are not asserted.
        """
        world = f"{WORLD}-blocks-parity-envelope"
        tables = json.loads((validate.FIXTURE_DIR / "stat_block" / "01_tables.json").read_text(encoding="utf-8"))

        # A boss floor holds no hostile pack (D-CADENCE as amended by #1043): the hostiles' envelope
        # is checked on floor eleven, the boss's on floor ten.
        await generate_floor(session, world, 10, seed_for_world(world))
        await generate_floor(session, world, 11, seed_for_world(world))

        boss_floor = await _stored_document(session, world, 10)
        stored = await _stored_document(session, world, 11)
        bodies = [
            (11, stat_block.HOSTILE_KIND, spawn)
            for spawn in stored["spawns"]
            if spawn["actor_kind"] == ActorKind.HOSTILE
        ]
        assert bodies
        bodies.append((10, stat_block.BOSS_KIND, boss_floor["boss"]))
        for floor, kind, body in bodies:
            envelope = attribute_envelope(tables, floor, kind, body["archetype"])
            # A stored document is jsonb, which keeps keys in its own order, not the draw order.
            assert set(body[ATTRIBUTES_KEY]) == set(tables["attribute_order"])
            for attribute, value in body[ATTRIBUTES_KEY].items():
                low, high = envelope[attribute]
                assert low <= value <= high, f"{kind} {body['archetype']} {attribute}={value} not in [{low}, {high}]"
            resist = tables["resist_by_archetype"].get(body["archetype"])
            if resist is None:
                assert RESIST_KEY not in body
            else:
                assert body[RESIST_KEY] == resist

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_a_floor_stored_with_the_gate_off_gains_nothing_when_it_is_turned_on(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Acceptance 2: generate, read and the two narrow writers never add a block to a stored floor."""
        world = f"{WORLD}-blocks-flip"
        seed = seed_for_world(world)
        await generate_floor(session, world, 3, seed)
        stored = await _stored_document(session, world, 3)
        assert blockless(stored)
        monkeypatch.setattr(settings, "spawn_attributes", True)

        again = await generate_floor(session, world, 3, seed)
        read = await read_floor(session, world, 3)
        persona = again.personas[0]
        text_outcome = await writers.apply_persona_text(session, world, 3, persona.id, "A line the model wrote.")
        name_outcome = await writers.apply_floor_name(session, world, 3, 0, "The Unlit Stair")

        assert again.model_dump(mode="json") == stored
        assert read is not None
        assert read.model_dump(mode="json") == stored
        assert text_outcome is writers.PersonaTextOutcome.APPLIED
        assert name_outcome is writers.FloorNameOutcome.APPLIED
        after = await _stored_document(session, world, 3)
        assert blockless(after)
        assert after["name"] == "The Unlit Stair"

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("spawn_attributes_off")
    async def test_the_migration_fills_a_legacy_floor_without_a_block_with_the_gate_on(
        self, session: AsyncSession, legacy_floor_record: LegacyFloorFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Fill-on-read and its migration never derive a block, whatever the gate says."""
        monkeypatch.setattr(settings, "spawn_attributes", True)
        await legacy_floor_record(WORLD, 3, seed_for_world(WORLD))

        read = await read_floor(session, WORLD, 3)
        result = await _migrate_floor(session, WORLD, 3)

        assert read is not None
        assert blockless(read.model_dump(mode="json"))
        after = result["after"]
        assert result["changed"] is True
        assert isinstance(after, dict)
        assert blockless(after)
        assert blockless(await _stored_document(session, WORLD, 3))


class TestFloorPoints:
    """RFC 0021 A1: ``ISEKAI_FLOOR_POINTS`` governs a fresh build only, and an unplaced point is said out loud."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    async def test_a_generated_floor_stores_its_total(self, session: AsyncSession) -> None:
        world = f"{WORLD}-points-stored"

        await generate_floor(session, world, 3, seed_for_world(world))

        stored = await _stored_document(session, world, 3)
        assert stored["point_total"] == encounters.floor_pool(3)
        hostiles = [spawn for spawn in stored["spawns"] if spawn["actor_kind"] == ActorKind.HOSTILE]
        assert hostiles
        assert all({"encounter", "rank", "spends", "speed"} <= set(spawn) for spawn in hostiles)
        check = validate.check_document("floor", stored)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    @pytest.mark.asyncio
    async def test_the_setting_is_read_once_on_a_miss_and_never_on_a_hit(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        world = f"{WORLD}-points-one-read"
        reads: list[bool] = []

        def _spy() -> bool:
            reads.append(True)
            return True

        monkeypatch.setattr(encounters, "floor_points_enabled", _spy)

        first = await generate_floor(session, world, 3, seed_for_world(world))
        assert len(reads) == 1
        again = await generate_floor(session, world, 3, seed_for_world(world))

        assert len(reads) == 1
        assert first.point_total is not None
        assert again == first

    @pytest.mark.asyncio
    @pytest.mark.parametrize("stored_with", [False, True])
    async def test_flipping_the_setting_leaves_a_stored_floor_as_it_is(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch, stored_with: bool
    ) -> None:
        world = f"{WORLD}-points-flip-{stored_with}"
        monkeypatch.setattr(settings, "floor_points", stored_with)
        await generate_floor(session, world, 3, seed_for_world(world))
        stored = json.dumps(await _stored_document(session, world, 3), sort_keys=True)
        assert ("point_total" in stored) is stored_with
        monkeypatch.setattr(settings, "floor_points", not stored_with)

        again = await generate_floor(session, world, 3, seed_for_world(world))
        read = await read_floor(session, world, 3)

        assert read is not None
        assert json.dumps(again.model_dump(mode="json"), sort_keys=True) == stored
        assert json.dumps(read.model_dump(mode="json"), sort_keys=True) == stored
        assert json.dumps(await _stored_document(session, world, 3), sort_keys=True) == stored

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    async def test_a_stored_ranked_floor_keeps_the_hp_it_was_stored_with(self, session: AsyncSession) -> None:
        """41 is what a rare had on floor 9 at five strikes: a retune reaches new floors only (D-FLOOR)."""
        world = f"{WORLD}-points-stored-hp"
        await generate_floor(session, world, 9, seed_for_world(world))
        result = await session.execute(
            select(FloorRecord).where(
                col(FloorRecord.world) == world, col(FloorRecord.rotation) == 0, col(FloorRecord.floor) == 9
            )
        )
        record = result.scalars().one()
        record.document = {
            **record.document,
            "spawns": [
                {**spawn, "hp_max": 41} if spawn.get("rank") in ("rare", "unique") else spawn
                for spawn in record.document["spawns"]
            ],
        }
        session.add(record)
        await session.commit()
        stored = json.dumps(await _stored_document(session, world, 9), sort_keys=True)

        again = await generate_floor(session, world, 9, seed_for_world(world))
        read = await read_floor(session, world, 9)

        assert read is not None
        for document in (again, read):
            strong = [spawn.hp_max for spawn in document.spawns if spawn.rank in ("rare", "unique")]
            assert strong
            assert set(strong) == {41}
        assert json.dumps(await _stored_document(session, world, 9), sort_keys=True) == stored

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    async def test_a_floor_stored_above_the_ceilings_keeps_its_bodies(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The ceilings (#1330) limit generation; they are no rule a stored document must meet (D-FLOOR)."""
        world = f"{WORLD}-points-above-the-ceilings"
        with monkeypatch.context() as previous_build:
            previous_build.setattr(encounters, "_apply_ceilings", lambda _draws, placed: placed)
            await generate_floor(session, world, 0, seed_for_world(world))
        document = await _stored_document(session, world, 0)
        strong = [spawn for spawn in document["spawns"] if spawn.get("rank") in ("heavy", "rare", "unique")]
        assert len(strong) > 2
        stored = json.dumps(document, sort_keys=True)

        again = await generate_floor(session, world, 0, seed_for_world(world))
        read = await read_floor(session, world, 0)

        assert read is not None
        assert json.dumps(again.model_dump(mode="json"), sort_keys=True) == stored
        assert json.dumps(read.model_dump(mode="json"), sort_keys=True) == stored
        assert json.dumps(await _stored_document(session, world, 0), sort_keys=True) == stored

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    async def test_a_floor_too_deep_for_its_rooms_logs_what_it_could_not_place(self, session: AsyncSession) -> None:
        world = f"{WORLD}-points-overflow"

        with capture_logs(service.LOGGER) as records:
            await generate_floor(session, world, 201, seed_for_world(world))
            await generate_floor(session, world, 201, seed_for_world(world))

        [unplaced] = logged_named(records, "floor_points_unplaced")
        assert unplaced.levelno == logging.WARNING
        assert logged_extra_fields(unplaced) == {"world", "floor", "rotation", "pool", "placed", "unplaced"}
        assert logged_text(unplaced, "world") == world
        assert [logged_number(unplaced, field) for field in ("floor", "rotation")] == [201, 0]
        assert [logged_number(unplaced, field) for field in ("pool", "placed", "unplaced")] == [422, 168, 254]

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    async def test_a_build_that_loses_its_insert_logs_nothing(
        self, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        world = f"{WORLD}-points-race"
        both_missed = asyncio.Barrier(2)

        async def _read_together(session: AsyncSession, world: str, floor: int, rotation: int) -> FloorRecord | None:
            """Hold each miss until the other has missed too, so both calls build a floor."""
            record = await read_record(session, world, floor, rotation)
            if record is None:
                await both_missed.wait()
            return record

        monkeypatch.setattr(service, "read_record", _read_together)

        with capture_logs(service.LOGGER) as records:
            async with session_maker() as first, session_maker() as second:
                one, other = await asyncio.gather(
                    generate_floor(first, world, 201, seed_for_world(world)),
                    generate_floor(second, world, 201, seed_for_world(world)),
                )

        assert one == other
        assert len(logged_named(records, "floor_points_unplaced")) == 1

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("floor_points_on")
    @pytest.mark.parametrize("floor", [3, 10])
    async def test_a_floor_that_places_its_pool_or_has_none_logs_nothing(
        self, session: AsyncSession, floor: int
    ) -> None:
        world = f"{WORLD}-points-quiet-{floor}"

        with capture_logs(service.LOGGER) as records:
            await generate_floor(session, world, floor, seed_for_world(world))

        assert logged_named(records, "floor_points_unplaced") == []
