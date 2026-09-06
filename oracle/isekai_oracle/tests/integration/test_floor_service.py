"""Generate-once semantics for floor documents against Postgres (RFC 0001 D-FLOOR).

The idempotency guarantee is a unique constraint, so it cannot be tested
without a real database.
"""

from __future__ import annotations

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.floors import service
from isekai_oracle.floors.persona_source import PersonaFlavor, RecordedPersonaSource
from isekai_oracle.floors.service import generate_floor, on_floor_entered, seed_for_world
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.tests.helpers import capture_logs, logged_events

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


async def _record_count(session: AsyncSession, world: str, floor: int) -> int:
    result = await session.execute(
        select(func.count())
        .select_from(FloorRecord)
        .where(col(FloorRecord.world) == world, col(FloorRecord.floor) == floor)
    )
    return int(result.scalar_one())


class TestGenerateFloor:
    @pytest.mark.asyncio
    async def test_first_call_writes_a_record_and_returns_the_document(self, session: AsyncSession) -> None:
        source = CountingPersonaSource()

        document = await generate_floor(session, WORLD, 3, seed_for_world(WORLD), source)

        assert document.world == WORLD
        assert document.floor == 3
        assert source.calls > 0
        assert await _record_count(session, WORLD, 3) == 1

    @pytest.mark.asyncio
    async def test_a_repeat_call_returns_the_cached_document_without_regenerating(self, session: AsyncSession) -> None:
        source = CountingPersonaSource()
        seed = seed_for_world(WORLD)

        first = await generate_floor(session, WORLD, 3, seed, source)
        calls_after_first = source.calls
        second = await generate_floor(session, WORLD, 3, seed, source)

        assert second == first
        assert source.calls == calls_after_first
        assert await _record_count(session, WORLD, 3) == 1

    @pytest.mark.asyncio
    async def test_a_repeat_call_with_a_different_seed_keeps_the_stored_floor(self, session: AsyncSession) -> None:
        """Regenerating under a new seed would move a floor the player is standing on."""
        seed = seed_for_world(WORLD)
        first = await generate_floor(session, WORLD, 3, seed, CountingPersonaSource())

        with capture_logs(service.LOGGER) as records:
            second = await generate_floor(session, WORLD, 3, seed + 1, CountingPersonaSource())

        assert second == first
        assert second.seed == seed
        assert "floor_seed_mismatch" in logged_events(records)

    @pytest.mark.asyncio
    async def test_the_same_floor_number_in_two_worlds_is_two_floors(self, session: AsyncSession) -> None:
        here = await generate_floor(session, WORLD, 3, seed_for_world(WORLD), CountingPersonaSource())
        there = await generate_floor(session, OTHER_WORLD, 3, seed_for_world(OTHER_WORLD), CountingPersonaSource())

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

        monkeypatch.setattr("isekai_oracle.floors.service._read_record", explode)

        with capture_logs(service.LOGGER) as records:
            await on_floor_entered(session, WORLD, 3)

        assert "floor_generation_failed" in logged_events(records)
        failure_record = next(r for r in records if r.getMessage() == "floor_generation_failed")
        assert getattr(failure_record, "stage", None) == "read"
