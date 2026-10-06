"""The wheel itself: turning, resetting, and reading a world's rotation.

RFC 0010 D-WHEEL (proposed; ARCHITECTURE.md entry pending #538). ``floors.turn``
owns the ``world_record`` row: the turn a ``death`` close runs, the management
command, and the three readers -- ``peek_rotation``, ``current_rotation`` (never
waits) and ``serving_rotation`` (the GET route's bounded wait, the one reader
that may wait at all).

A1's own turn sets and clears ``turning`` in one transaction, so no reader can
see it set; every test of the bounded wait therefore commits a flagged row
directly with ``commit_world_record``.
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Callable

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.link_message import DeathPayload
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import turn
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.run import Run, RunTransition
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.services import link_service, run_service, taunt_service, teaching_service
from isekai_oracle.tests.helpers.db_barriers import StatementGate
from isekai_oracle.tests.helpers.invention import StubClient
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_number, logged_text
from isekai_oracle.tests.integration.conftest import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    FLOOR,
    KILLER,
    T_MS,
    commit_world_record,
    death,
    floor_with_bravest,
    persona_response,
    run_ended_payload,
    run_row,
    seed_run,
    turn_and_commit,
    world_record_row,
)

WORLD = "wheel-world"
TURN_LOGGER = logging.getLogger("isekai_oracle.floors.turn")

GAME_FLOOR_LOAD_TIMEOUT_S = 5.0
"""``game/floors/floor_loader.gd``'s ``ORACLE_LOAD_TIMEOUT_S``: the bounded wait must fit inside it."""


def _fast_bound(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(turn, "TURN_WAIT_BOUND_S", 0.3)
    monkeypatch.setattr(turn, "TURN_POLL_INTERVAL_S", 0.05)


async def _rotation(session_maker: async_sessionmaker[AsyncSession], world: str = WORLD) -> int | None:
    row = await world_record_row(session_maker, world)
    return None if row is None else row.rotation


async def _count(session: AsyncSession, model: type[Run] | type[RunTransition] | type[FloorRecord]) -> int:
    return int((await session.execute(select(func.count()).select_from(model))).scalar_one())


class TestTurnWorld:
    async def test_the_first_turn_creates_the_row_and_the_second_raises_it_again(
        self, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        assert await world_record_row(session_maker, WORLD) is None

        assert await turn_and_commit(session_maker, WORLD) == 1
        assert await turn_and_commit(session_maker, WORLD) == 2

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning, row.account) == (2, False, None)

    async def test_a_turn_reports_the_rotation_it_left(self, session: AsyncSession) -> None:
        outcome = await turn.turn_world(session, WORLD)
        await session.commit()

        assert outcome == turn.TurnOutcome(world=WORLD, previous=0, rotation=1)

    async def test_reading_or_generating_never_creates_the_row(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        assert await turn.peek_rotation(session, WORLD) == turn.RotationPeek(rotation=0, turning=False)
        assert await turn.current_rotation(session, WORLD) == 0
        assert await turn.serving_rotation(session, WORLD) == 0
        await floor_service.generate_floor(session, WORLD, FLOOR, floor_service.seed_for_world(WORLD))
        assert await floor_service.read_floor(session, WORLD, FLOOR) is not None

        assert await world_record_row(session_maker, WORLD) is None

    async def test_a_normal_turn_leaves_the_flag_clear(self, session_maker: async_sessionmaker[AsyncSession]) -> None:
        """Set and clear share one transaction, so the committed row never says ``turning``."""
        await turn_and_commit(session_maker, WORLD)

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.turning is False


class TestResetWorld:
    async def test_reset_returns_to_zero_clears_the_flag_and_account_and_keeps_floors(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await turn_and_commit(session_maker, WORLD)
        await floor_service.generate_floor(session, WORLD, FLOOR, floor_service.seed_for_world(WORLD))
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        async with session_maker() as writer:
            row = await writer.get(WorldRecord, WORLD)
            assert row is not None
            row.account = "the run that ended it"
            await writer.commit()

        async with session_maker() as resetter:
            previous = await turn.reset_world(resetter, WORLD)
            await resetter.commit()

        assert previous == 1
        reset = await world_record_row(session_maker, WORLD)
        assert reset is not None
        assert (reset.rotation, reset.turning, reset.account) == (0, False, None)
        assert await _count(session, FloorRecord) == 1

    async def test_reset_creates_the_row_for_a_world_that_never_turned(
        self, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        async with session_maker() as resetter:
            assert await turn.reset_world(resetter, WORLD) == 0
            await resetter.commit()

        assert await _rotation(session_maker) == 0


class TestTheHookMustNotCommit:
    """R13 / O4: the A4 hook runs inside the turn's one transaction, and the turn checks it stayed there."""

    async def test_hook_gets_only_a_statement_executor(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seen: list[turn.TurnOutcome] = []

        async def inspecting(hook_session: turn.TurnWorkSession, outcome: turn.TurnOutcome) -> None:
            assert not hasattr(hook_session, "_session")
            assert not hasattr(hook_session, "session")
            assert not hasattr(hook_session, "connection")
            for lifecycle_method in (hook_session.commit, hook_session.rollback, hook_session.begin):
                with pytest.raises(RuntimeError, match="must not commit or roll back"):
                    await lifecycle_method()
            await hook_session.execute(select(1))
            seen.append(outcome)

        monkeypatch.setattr(turn, "enqueue_turn_work", inspecting)

        outcome = await turn.turn_world(session, WORLD)

        assert seen == [outcome]

    async def test_a_hook_that_commits_is_refused(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def committing(hook_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> None:
            await hook_session.commit()

        monkeypatch.setattr(turn, "enqueue_turn_work", committing)

        with pytest.raises(RuntimeError, match="must not commit"):
            await turn.turn_world(session, WORLD)

    async def test_attempted_hook_commit_cannot_commit_a_close_or_turn(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        run = "run:hook-commit"
        await seed_run(session, run, [KILLER])

        async def committing(hook_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> None:
            await hook_session.commit()

        monkeypatch.setattr(turn, "enqueue_turn_work", committing)

        with pytest.raises(RuntimeError, match="must not commit"):
            await run_service.close_run(session, settings.world_id, run_ended_payload(run))
        await session.rollback()

        row = await run_row(session_maker, run)
        assert row is not None
        assert row.ended_at is None
        assert await world_record_row(session_maker, settings.world_id) is None

    async def test_a_hook_that_rolls_back_is_refused(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def rolling_back(hook_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> None:
            await hook_session.rollback()

        monkeypatch.setattr(turn, "enqueue_turn_work", rolling_back)

        with pytest.raises(RuntimeError, match="must not commit"):
            await turn.turn_world(session, WORLD)

    async def test_a_hook_that_only_executes_statements_is_allowed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seen: list[turn.TurnOutcome] = []

        async def reading(hook_session: turn.TurnWorkSession, outcome: turn.TurnOutcome) -> None:
            await hook_session.execute(select(1))
            seen.append(outcome)

        monkeypatch.setattr(turn, "enqueue_turn_work", reading)

        outcome = await turn.turn_world(session, WORLD)
        await session.commit()

        assert seen == [outcome]
        assert await _rotation(session_maker) == 1

    async def test_a_hook_that_raises_rolls_the_close_and_the_turn_back(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        run = "run:hooked"
        await seed_run(session, run, [KILLER])

        async def failing(_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> None:
            message = "A4 could not enqueue"
            raise LookupError(message)

        monkeypatch.setattr(turn, "enqueue_turn_work", failing)

        with pytest.raises(LookupError, match="A4 could not enqueue"):
            await run_service.close_run(session, settings.world_id, run_ended_payload(run))
        await session.rollback()

        row = await run_row(session_maker, run)
        assert row is not None
        assert row.ended_at is None
        assert await world_record_row(session_maker, settings.world_id) is None


class TestServingRotation:
    """AC4: a floor read during a turn returns within the bound, and on timeout serves the previous rotation."""

    async def test_a_flag_that_never_clears_times_out_to_the_previous_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await floor_service.generate_floor(session, WORLD, FLOOR, floor_service.seed_for_world(WORLD))
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        _fast_bound(monkeypatch)

        with capture_logs(TURN_LOGGER) as records:
            started = time.monotonic()
            served = await turn.serving_rotation(session, WORLD)
            elapsed = time.monotonic() - started

        assert served == 0
        assert elapsed < 0.3 + 1.0
        [record] = [record for record in records if record.getMessage() == "floor_read_turn_timeout"]
        assert record.levelno == logging.WARNING
        assert logged_text(record, "world") == WORLD
        assert logged_number(record, "rotation") == 1
        assert logged_number(record, "served_rotation") == 0
        assert logged_number(record, "waited_s") >= 0.3
        assert logged_number(record, "bound_s") == 0.3
        assert await floor_service.read_floor(session, WORLD, FLOOR, rotation=served) is not None

    async def test_a_flag_that_clears_serves_the_new_rotation_before_the_bound(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        monkeypatch.setattr(turn, "TURN_WAIT_BOUND_S", 4.0)
        monkeypatch.setattr(turn, "TURN_POLL_INTERVAL_S", 0.05)

        async def clear_soon() -> None:
            await asyncio.sleep(0.2)
            await commit_world_record(session_maker, WORLD, rotation=1, turning=False)

        with capture_logs(TURN_LOGGER) as records:
            started = time.monotonic()
            served, _ = await asyncio.gather(turn.serving_rotation(session, WORLD), clear_soon())
            elapsed = time.monotonic() - started

        assert served == 1
        assert elapsed < 2.0
        assert "floor_read_turn_timeout" not in logged_events(records)

    async def test_the_callers_transaction_is_ended_before_the_first_sleep(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R18: the peek's transaction is rolled back, so the wait holds no connection while it sleeps."""
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        _fast_bound(monkeypatch)
        in_transaction: list[bool] = []
        real_sleep = asyncio.sleep

        async def spy(seconds: float) -> None:
            in_transaction.append(session.in_transaction())
            await real_sleep(seconds)

        monkeypatch.setattr(turn, "SLEEP", spy)

        await turn.serving_rotation(session, WORLD)

        assert in_transaction
        assert not any(in_transaction)

    async def test_current_rotation_never_waits_and_serves_the_previous_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=2, turning=True)

        assert await turn.peek_rotation(session, WORLD) == turn.RotationPeek(rotation=2, turning=True)
        assert await turn.current_rotation(session, WORLD) == 1

    def test_the_production_bound_fits_inside_the_games_floor_load_timeout(self) -> None:
        assert turn.TURN_WAIT_BOUND_S < GAME_FLOOR_LOAD_TIMEOUT_S
        assert 0 < turn.TURN_POLL_INTERVAL_S < turn.TURN_WAIT_BOUND_S


class TestNothingButTheFloorRouteWaits:
    """R18 / R22: ``serving_rotation`` has one caller, the GET route. Every other reader serves at once."""

    @pytest.fixture
    def flagged(self, monkeypatch: pytest.MonkeyPatch) -> Callable[[], None]:
        def refuse(*_args: object, **_kwargs: object) -> None:
            message = "serving_rotation reached off the GET route"
            raise AssertionError(message)

        def install() -> None:
            monkeypatch.setattr(turn, "serving_rotation", refuse)

        return install

    async def test_floor_reads_and_generation_serve_the_previous_rotation_without_waiting(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        flagged: Callable[[], None],
    ) -> None:
        world = settings.world_id
        seed = floor_service.seed_for_world(world)
        rotation_zero = await floor_service.generate_floor(session, world, FLOOR, seed)
        await commit_world_record(session_maker, world, rotation=1, turning=True)
        flagged()

        read = await floor_service.read_floor(session, world, FLOOR)
        generated = await floor_service.generate_floor(session, world, FLOOR + 1, seed)
        await floor_service.on_floor_entered(session, world, FLOOR + 1)

        assert read == rotation_zero
        assert generated.rotation is None
        assert generated.seed == seed
        assert all(persona.id.startswith(f"persona:{FLOOR + 1}:") for persona in generated.personas)
        rows = (
            await session.execute(
                select(col(FloorRecord.floor), col(FloorRecord.rotation)).where(col(FloorRecord.world) == world)
            )
        ).all()
        assert sorted((int(floor), int(rotation)) for floor, rotation in rows) == [
            (FLOOR, 0),
            (FLOOR + 1, 0),
            (FLOOR + 2, 0),
        ]

    async def test_the_fold_names_a_death_without_waiting(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        flagged: Callable[[], None],
    ) -> None:
        world = settings.world_id
        document = await floor_service.generate_floor(session, world, FLOOR, floor_service.seed_for_world(world))
        await floor_with_bravest(session, world, "Hesk")
        await seed_run(session, "run:folding", [KILLER])
        await commit_world_record(session_maker, world, rotation=1, turning=True)
        flagged()
        victim = document.personas[0]

        await run_service.fold_death(
            world, DeathPayload(actor=f"npc:{victim.id}", floor=FLOOR, killer=KILLER, t_ms=T_MS)
        )
        await run_service.fold_death(
            world, DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=KILLER, t_ms=T_MS)
        )

        row = await run_row(session_maker, "run:folding")
        assert row is not None
        record = run_record.load(row.record)
        assert record["floors"][str(FLOOR)]["killed"][victim.id]["name"] == victim.name
        assert record["bravest"][BRAVEST_EVENT_ID]["name"] == "Hesk"

    async def test_a_taunt_job_and_the_teaching_bravest_read_serve_without_waiting(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        flagged: Callable[[], None],
        serve_persona: Callable[..., StubClient],
    ) -> None:
        world = settings.world_id
        await floor_with_bravest(session, world, "Hesk")
        await commit_world_record(session_maker, world, rotation=1, turning=True)
        flagged()
        serve_persona(taunt_service, persona_response("Hesk knelt to you. I will not."))

        bravest = await teaching_service._bravest(session, world, BRAVEST_FLOOR, BRAVEST_EVENT_ID)
        job_id = await taunt_service.schedule_taunt_for_death(session, world, death(BRAVEST_ACTOR, BRAVEST_FLOOR))
        try:
            await taunt_service.drain_jobs()
        finally:
            link_service.reset()

        assert bravest is not None
        assert bravest.name == "Hesk"
        assert job_id is not None
        session.expire_all()
        job = await session.get(TauntJob, job_id)
        assert job is not None
        assert job.status == JobStatus.GRANTED, job.error


class TestConcurrentTurns:
    """AC5 at the service level: two turns on one world serialize on the row and add exactly two."""

    async def _race(
        self, engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> list[int]:
        """Both turns, the first held open in its hook until the second's ``world_record`` statement is in flight."""
        gate = StatementGate(engine)
        async with session_maker() as first, session_maker() as second:
            fired = gate.event_for(await second.connection(), statement_contains="world_record")

            first_hook = True

            async def slow_hook(_hook_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> None:
                nonlocal first_hook
                if first_hook:
                    first_hook = False
                    await fired.wait()

            monkeypatch.setattr(turn, "enqueue_turn_work", slow_hook)

            async def turn_in(turner: AsyncSession) -> int:
                outcome = await turn.turn_world(turner, WORLD)
                await turner.commit()
                return outcome.rotation

            try:
                raised = await asyncio.wait_for(asyncio.gather(turn_in(first), turn_in(second)), timeout=10.0)
            finally:
                gate.remove_all()
        return sorted(raised)

    async def test_two_first_ever_turns_end_at_exactly_two(
        self, engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert await world_record_row(session_maker, WORLD) is None

        raised = await self._race(engine, session_maker, monkeypatch)

        assert raised == [1, 2]
        assert await _rotation(session_maker) == 2

    async def test_two_turns_on_an_existing_row_end_at_exactly_two_more(
        self, engine: AsyncEngine, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)

        raised = await self._race(engine, session_maker, monkeypatch)

        assert raised == [2, 3]
        assert await _rotation(session_maker) == 3


class TestTheCommand:
    """R19 / R23: ``python -m isekai_oracle.floors.turn <world> [--reset]``, a testing tool."""

    async def test_a_turn_prints_two_lines_logs_it_and_creates_no_run_and_no_floor(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        capsys: pytest.CaptureFixture[str],
    ) -> None:
        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            assert await asyncio.to_thread(turn.main, [WORLD]) == 0

        assert await _rotation(session_maker) == 1
        assert capsys.readouterr().out.splitlines() == [
            f"world {WORLD}: rotation 0 -> 1",
            "to build floor 0 of rotation 1 if it is missing, run: "
            f"python -m isekai_oracle.demo.seed_floor --world {WORLD}",
        ]
        [record] = [record for record in records if record.getMessage() == "world_turned"]
        assert record.levelno == logging.INFO
        assert logged_text(record, "world") == WORLD
        assert logged_text(record, "source") == "command"
        assert record.__dict__["run"] is None
        assert logged_number(record, "previous_rotation") == 0
        assert logged_number(record, "rotation") == 1
        assert await _count(session, Run) == 0
        assert await _count(session, RunTransition) == 0
        assert await _count(session, FloorRecord) == 0

    async def test_reset_prints_one_line_and_logs_it(
        self, session_maker: async_sessionmaker[AsyncSession], capsys: pytest.CaptureFixture[str]
    ) -> None:
        await turn_and_commit(session_maker, WORLD)

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            assert await asyncio.to_thread(turn.main, [WORLD, "--reset"]) == 0

        assert await _rotation(session_maker) == 0
        assert capsys.readouterr().out.splitlines() == [f"world {WORLD}: rotation 1 -> 0 (floor rows kept)"]
        [record] = [record for record in records if record.getMessage() == "world_reset"]
        assert record.levelno == logging.INFO
        assert logged_text(record, "world") == WORLD
        assert logged_text(record, "source") == "command"
        assert logged_number(record, "previous_rotation") == 1
        assert logged_number(record, "rotation") == 0

    async def test_reset_at_zero_still_prints_its_line(self, capsys: pytest.CaptureFixture[str]) -> None:
        assert await asyncio.to_thread(turn.main, [WORLD, "--reset"]) == 0

        assert capsys.readouterr().out.splitlines() == [f"world {WORLD}: rotation 0 -> 0 (floor rows kept)"]

    async def test_a_turn_after_a_reset_prints_the_same_hint(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        capsys: pytest.CaptureFixture[str],
    ) -> None:
        """Rotation 1's floors are still stored after the reset, so the hint says "if it is missing"."""
        await turn_and_commit(session_maker, WORLD)
        await floor_service.generate_floor(session, WORLD, 0, floor_service.seed_for_world(WORLD))
        assert await asyncio.to_thread(turn.main, [WORLD, "--reset"]) == 0
        capsys.readouterr()

        assert await asyncio.to_thread(turn.main, [WORLD]) == 0

        assert capsys.readouterr().out.splitlines() == [
            f"world {WORLD}: rotation 0 -> 1",
            "to build floor 0 of rotation 1 if it is missing, run: "
            f"python -m isekai_oracle.demo.seed_floor --world {WORLD}",
        ]
        assert await _count(session, FloorRecord) == 1
