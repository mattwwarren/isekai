"""The wheel itself: turning, resetting, and reading a world's rotation.

RFC 0010 D-WHEEL. ``floors.turn``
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
import json
import logging
import time
from collections.abc import Callable

import pytest
import sqlalchemy as sa
from sqlalchemy import func, select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_session import MAX_ACCOUNT_TEXT_LEN, Account
from isekai_oracle.contract.rotation import Answer, StoredRotation
from isekai_oracle.core.config import settings
from isekai_oracle.domain import run_record
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import turn
from isekai_oracle.floors.lost import StoredLost, dump_lost
from isekai_oracle.floors.rotation_moves import StoredMoves, dump_moves
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.floor import FloorRecord
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.run import Run, RunTransition
from isekai_oracle.models.taunt_job import TauntJob
from isekai_oracle.models.world_record import WorldRecord
from isekai_oracle.services import run_service, taunt_service, teaching_service
from isekai_oracle.tests.helpers.db_barriers import StatementGate
from isekai_oracle.tests.helpers.invention import StubClient, generation_jobs_of_kind
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import persona_response
from isekai_oracle.tests.integration.support.runs import (
    FLOOR,
    KILLER,
    T_MS,
    death,
    run_ended_payload,
    run_row,
    seed_run,
)
from isekai_oracle.tests.integration.support.wheel import (
    PARAGRAPH,
    commit_world_record,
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
        assert await floor_fill.read_floor(session, WORLD, FLOOR) is not None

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
            row.lost = dump_lost(StoredLost(rotation=1, floor=12, name="Vess, who reached floor 12", facts=1))
            await writer.commit()

        async with session_maker() as resetter:
            previous = await turn.reset_world(resetter, WORLD)
            await resetter.commit()

        assert previous == 1
        reset = await world_record_row(session_maker, WORLD)
        assert reset is not None
        assert (reset.rotation, reset.turning, reset.account) == (0, False, None)
        assert reset.lost is None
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

        async def inspecting(hook_session: turn.TurnWorkSession, outcome: turn.TurnOutcome) -> tuple[()]:
            assert not hasattr(hook_session, "_session")
            assert not hasattr(hook_session, "session")
            assert not hasattr(hook_session, "connection")
            assert not hasattr(hook_session, "begin_nested")
            for lifecycle_method in (hook_session.commit, hook_session.rollback, hook_session.begin):
                with pytest.raises(RuntimeError, match="must not commit or roll back"):
                    await lifecycle_method()
            await hook_session.execute(select(1))
            # A savepoint is offered, but it hands the hook no handle on the session.
            async with hook_session.savepoint() as handle:
                assert handle is None
                await hook_session.execute(select(1))
            seen.append(outcome)
            return ()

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

        async def reading(hook_session: turn.TurnWorkSession, outcome: turn.TurnOutcome) -> tuple[()]:
            await hook_session.execute(select(1))
            seen.append(outcome)
            return ()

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
        assert await floor_fill.read_floor(session, WORLD, FLOOR, rotation=served) is not None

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

        read = await floor_fill.read_floor(session, world, FLOOR)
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
        await taunt_service.drain_jobs()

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

            async def slow_hook(_hook_session: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> tuple[()]:
                nonlocal first_hook
                if first_hook:
                    first_hook = False
                    await fired.wait()
                return ()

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


ACCOUNT_RUN = "run:account"
OTHER_RUN = "run:another"
FIRST_PARAGRAPH = "We say somebody went down past floor 3 and did not come up."


async def _run_turn(session: AsyncSession, run: str = ACCOUNT_RUN) -> turn.TurnOutcome:
    """Turn ``WORLD``'s wheel in ``run``'s name, as a death close does, and commit."""
    outcome = await turn.turn_world(session, WORLD, source=turn.SOURCE_RUN_ENDED, run=run)
    await session.commit()
    return outcome


async def _reset(session_maker: async_sessionmaker[AsyncSession]) -> None:
    async with session_maker() as resetter:
        await turn.reset_world(resetter, WORLD)
        await resetter.commit()


async def _activity_count(session: AsyncSession) -> int:
    return int((await session.execute(select(func.count()).select_from(ActivityLog))).scalar_one())


class TestTheAccountHook:
    """RFC 0010 A4: the hook enqueues one account job per turn, in the turn's transaction, behind a savepoint."""

    @pytest.fixture(autouse=True)
    def gate_on(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

    async def test_a_run_turn_enqueues_one_job_and_names_it_on_the_outcome(self, session: AsyncSession) -> None:
        outcome = await _run_turn(session)

        [job] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert outcome.run == ACCOUNT_RUN
        assert outcome.jobs == (job.id,)
        assert (job.status, job.rotation, job.floor, job.attempts) == (JobStatus.QUEUED, 1, None, 0)
        assert job.subject == f"account:{WORLD}:r1:{ACCOUNT_RUN}"

    async def test_a_command_turn_enqueues_one_for_the_command(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await turn_and_commit(session_maker, WORLD)

        [job] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert job.subject == f"account:{WORLD}:r1:command"

    async def test_a_second_hook_call_for_the_same_turn_enqueues_none(self, session: AsyncSession) -> None:
        outcome = await _run_turn(session)

        again = await turn.enqueue_turn_work(turn.TurnWorkSession(session.execute, session.begin_nested), outcome)
        await session.commit()

        assert again == ()
        assert len(await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)) == 1

    async def test_a_re_turn_by_another_run_after_a_reset_enqueues_a_new_job(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await _run_turn(session)
        await _reset(session_maker)

        outcome = await _run_turn(session, OTHER_RUN)

        jobs = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert {job.subject for job in jobs} == {
            f"account:{WORLD}:r1:{ACCOUNT_RUN}",
            f"account:{WORLD}:r1:{OTHER_RUN}",
        }
        [fresh] = [job for job in jobs if job.subject.endswith(OTHER_RUN)]
        assert outcome.jobs == (fresh.id,)

    async def test_a_command_re_turn_after_a_reset_reuses_its_subject_and_enqueues_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """R12, the testing tool's documented limit: ``account:<world>:r1:command`` conflicts after ``--reset``."""
        await turn_and_commit(session_maker, WORLD)
        await _reset(session_maker)

        await turn_and_commit(session_maker, WORLD)

        assert len(await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)) == 1
        assert await _rotation(session_maker) == 1

    async def test_the_committed_flag_is_clear(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await _run_turn(session)

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning) == (1, False)

    async def test_the_gate_left_at_recorded_enqueues_none(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")

        outcome = await _run_turn(session)

        assert outcome.jobs == ()
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []

    async def test_a_failing_insert_is_absorbed_the_turn_commits_and_the_failure_is_logged(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def failing(work: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> tuple[()]:
            # A real DBAPIError from Postgres, which poisons the transaction the savepoint has to absorb.
            await work.execute(sa.text("SELECT 1/0"))
            return ()

        monkeypatch.setattr(turn, "_insert_account_job", failing)

        with capture_logs(TURN_LOGGER) as records:
            outcome = await _run_turn(session)

        assert outcome.jobs == ()
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning) == (1, False)
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []
        [failed] = logged_named(records, "account_job_enqueue_failed")
        assert failed.levelno == logging.ERROR
        assert logged_extra_fields(failed) == {"world", "rotation", "run", "error_type"}
        assert logged_text(failed, "world") == WORLD
        assert logged_number(failed, "rotation") == 1
        assert logged_text(failed, "run") == ACCOUNT_RUN
        assert failed.exc_info is not None
        assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__


class TestApplyAccount:
    """RFC 0010 A4: the account lands only while the world is still at its job's rotation, and moves nothing else."""

    async def test_it_applies_at_the_jobs_rotation_and_stores_the_contracts_account(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            outcome = await turn.apply_account(session, WORLD, 1, PARAGRAPH)

        assert outcome is turn.WriteOutcome.APPLIED
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.account == Account(rotation=1, text=PARAGRAPH).model_dump_json()
        [applied] = logged_named(records, "account_applied")
        assert applied.levelno == logging.INFO
        assert logged_extra_fields(applied) == {"world", "rotation", "length"}
        assert logged_text(applied, "world") == WORLD
        assert logged_number(applied, "rotation") == 1
        assert logged_number(applied, "length") == len(PARAGRAPH)

    async def test_a_world_at_another_rotation_is_superseded_and_keeps_its_paragraph(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        theirs = Account(rotation=2, text=FIRST_PARAGRAPH)
        await commit_world_record(session_maker, WORLD, rotation=2, account=theirs)

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            outcome = await turn.apply_account(session, WORLD, 1, PARAGRAPH)

        assert outcome is turn.WriteOutcome.SUPERSEDED
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.account == theirs.model_dump_json()
        assert logged_named(records, "account_applied") == []

    async def test_a_world_with_no_row_is_superseded_and_gets_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        assert await turn.apply_account(session, WORLD, 1, PARAGRAPH) is turn.WriteOutcome.SUPERSEDED

        assert await world_record_row(session_maker, WORLD) is None

    async def test_it_writes_nothing_but_the_paragraph(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        audits = await _activity_count(session)

        await turn.apply_account(session, WORLD, 1, PARAGRAPH)

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning) == (1, True)
        assert await _activity_count(session) == audits


class TestServedAccount:
    """RFC 0010 A4: the paragraph as authored, with the rotation it was written at; the shipped one otherwise."""

    SHIPPED = Account(rotation=0, text=turn.SHIPPED_ACCOUNT)

    def test_the_shipped_paragraph_is_lore_0003s_last_three_sentences(self) -> None:
        assert turn.SHIPPED_ACCOUNT == (
            "But we are only delaying the inevitable. No one makes it past floor 5. And the monsters always come back."
        )

    async def test_a_world_with_no_row_serves_the_shipped_paragraph(self, session: AsyncSession) -> None:
        assert await turn.served_account(session, WORLD) == self.SHIPPED

    async def test_a_turned_world_with_no_paragraph_yet_serves_the_shipped_paragraph(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)

        assert await turn.served_account(session, WORLD) == self.SHIPPED

    async def test_a_paragraph_at_the_worlds_rotation_is_served_as_written(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, account=Account(rotation=1, text=PARAGRAPH))

        assert await turn.served_account(session, WORLD) == Account(rotation=1, text=PARAGRAPH)

    async def test_a_pending_job_shows_as_the_older_authoring_rotation(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=2, account=Account(rotation=1, text=PARAGRAPH))

        assert await turn.served_account(session, WORLD) == Account(rotation=1, text=PARAGRAPH)

    async def test_a_set_turning_flag_changes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(
            session_maker, WORLD, rotation=2, turning=True, account=Account(rotation=1, text=PARAGRAPH)
        )

        assert await turn.served_account(session, WORLD) == Account(rotation=1, text=PARAGRAPH)

    @pytest.mark.parametrize(
        "stored",
        [
            "the run that ended it",
            json.dumps({"rotation": 1, "text": "x" * (MAX_ACCOUNT_TEXT_LEN + 1)}),
        ],
        ids=["plain-string", "over-600"],
    )
    async def test_an_unreadable_paragraph_degrades_to_the_shipped_one_and_logs_counts_only(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], stored: str
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, account=stored)

        with capture_logs(TURN_LOGGER) as records:
            served = await turn.served_account(session, WORLD)

        assert served == self.SHIPPED
        [unreadable] = logged_named(records, "account_unreadable")
        assert unreadable.levelno == logging.WARNING
        assert logged_extra_fields(unreadable) == {"world", "error_count"}
        assert logged_text(unreadable, "world") == WORLD
        assert logged_number(unreadable, "error_count") >= 1


ENQUEUE_FAILED_FIELDS = {"world", "rotation", "run", "error_type"}


async def _poisoning_insert(work: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> tuple[()]:
    """A real DBAPIError from Postgres, which poisons the transaction the savepoint has to absorb."""
    await work.execute(sa.text("SELECT 1/0"))
    return ()


def _assert_enqueue_failed(records: list[logging.LogRecord], event: str) -> None:
    [failed] = logged_named(records, event)
    assert failed.levelno == logging.ERROR
    assert logged_extra_fields(failed) == ENQUEUE_FAILED_FIELDS
    assert logged_text(failed, "world") == WORLD
    assert logged_number(failed, "rotation") == 1
    assert logged_text(failed, "run") == ACCOUNT_RUN
    assert failed.exc_info is not None


class TestTheRotationHook:
    """RFC 0010 A5 (R1): the rotation job is a second producer on the turn's hook, behind a savepoint of its own."""

    @pytest.fixture(autouse=True)
    def gate_on(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

    @pytest.fixture
    def moves_on(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "rotation_moves", True)

    async def test_with_the_setting_off_a_death_turn_enqueues_no_rotation_job(self, session: AsyncSession) -> None:
        outcome = await _run_turn(session)

        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION) == []
        [account] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert outcome.jobs == (account.id,)

    @pytest.mark.usefixtures("moves_on")
    async def test_with_the_setting_on_a_turn_enqueues_one_rotation_job_beside_the_account(
        self, session: AsyncSession
    ) -> None:
        outcome = await _run_turn(session)

        [rotation] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION)
        [account] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert (rotation.status, rotation.rotation, rotation.floor, rotation.attempts) == (
            JobStatus.QUEUED,
            1,
            None,
            0,
        )
        assert rotation.subject == f"rotation:{WORLD}:r1:{ACCOUNT_RUN}"
        assert outcome.jobs == (account.id, rotation.id)

    @pytest.mark.usefixtures("moves_on")
    async def test_a_command_turn_names_the_command(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await turn_and_commit(session_maker, WORLD)

        [rotation] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION)
        assert rotation.subject == f"rotation:{WORLD}:r1:command"

    @pytest.mark.usefixtures("moves_on")
    async def test_a_second_hook_call_for_the_same_turn_enqueues_none(self, session: AsyncSession) -> None:
        outcome = await _run_turn(session)

        again = await turn.enqueue_turn_work(turn.TurnWorkSession(session.execute, session.begin_nested), outcome)
        await session.commit()

        assert again == ()
        assert len(await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION)) == 1

    @pytest.mark.usefixtures("moves_on")
    async def test_the_setting_on_in_recorded_mode_enqueues_none(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")

        outcome = await _run_turn(session)

        assert outcome.jobs == ()
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION) == []

    @pytest.mark.usefixtures("moves_on")
    async def test_a_failing_account_insert_still_enqueues_the_rotation_job(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R1, direction A: the account's savepoint rolls back alone, and the rotation job lands."""
        monkeypatch.setattr(turn, "_insert_account_job", _poisoning_insert)

        with capture_logs(TURN_LOGGER) as records:
            outcome = await _run_turn(session)

        [rotation] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION)
        assert outcome.jobs == (rotation.id,)
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []
        _assert_enqueue_failed(records, "account_job_enqueue_failed")
        assert logged_named(records, "rotation_job_enqueue_failed") == []
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning) == (1, False)

    @pytest.mark.usefixtures("moves_on")
    async def test_a_failing_rotation_insert_still_enqueues_the_account_job(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R1, direction B: the rotation's savepoint rolls back alone, and the account job lands."""
        monkeypatch.setattr(turn, "_insert_rotation_job", _poisoning_insert)

        with capture_logs(TURN_LOGGER) as records:
            outcome = await _run_turn(session)

        [account] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert outcome.jobs == (account.id,)
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ROTATION) == []
        _assert_enqueue_failed(records, "rotation_job_enqueue_failed")
        [failed] = logged_named(records, "rotation_job_enqueue_failed")
        assert failed.exc_info is not None
        assert isinstance(failed.exc_info[1], DBAPIError)
        assert logged_text(failed, "error_type") == type(failed.exc_info[1]).__name__
        assert logged_named(records, "account_job_enqueue_failed") == []
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.turning) == (1, False)

    @pytest.mark.usefixtures("moves_on")
    async def test_a_raising_gate_is_absorbed_for_both_producers(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def raising() -> bool:
            message = "the gate could not be read"
            raise RuntimeError(message)

        monkeypatch.setattr(turn, "model_jobs_on", raising)

        with capture_logs(TURN_LOGGER) as records:
            outcome = await _run_turn(session)

        assert outcome.jobs == ()
        _assert_enqueue_failed(records, "account_job_enqueue_failed")
        _assert_enqueue_failed(records, "rotation_job_enqueue_failed")
        assert await _rotation(session_maker) == 1

    async def test_a_raising_gate_with_the_setting_off_is_logged_once(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The setting is read first, so the rotation producer never reaches a gate that raises."""

        def raising() -> bool:
            message = "the gate could not be read"
            raise RuntimeError(message)

        monkeypatch.setattr(turn, "model_jobs_on", raising)

        with capture_logs(TURN_LOGGER) as records:
            await _run_turn(session)

        _assert_enqueue_failed(records, "account_job_enqueue_failed")
        assert logged_named(records, "rotation_job_enqueue_failed") == []


MOVES = StoredRotation.model_validate(
    {"moves": [{"op": "roster_mix", "floor": 3, "shift": 0.2}, {"op": "add_standing", "floor": 3, "lineage": "Mara"}]}
).moves


class TestApplyMoves:
    """RFC 0010 A5: the moves land only while the world is still at their job's rotation, tagged with it."""

    async def test_it_applies_at_the_jobs_rotation_and_stores_the_tagged_moves(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            outcome = await turn.apply_moves(session, WORLD, 1, MOVES)

        assert outcome is turn.WriteOutcome.APPLIED
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.moves is not None
        assert json.loads(row.moves) == {"rotation": 1, "moves": [move.model_dump(mode="json") for move in MOVES]}
        [stored] = logged_named(records, "rotation_moves_stored")
        assert stored.levelno == logging.INFO
        assert logged_extra_fields(stored) == {"world", "rotation", "move_count"}
        assert logged_text(stored, "world") == WORLD
        assert logged_number(stored, "rotation") == 1
        assert logged_number(stored, "move_count") == len(MOVES)

    async def test_a_world_at_another_rotation_is_superseded_and_writes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=2)

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            outcome = await turn.apply_moves(session, WORLD, 1, MOVES)

        assert outcome is turn.WriteOutcome.SUPERSEDED
        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.moves is None
        assert logged_named(records, "rotation_moves_stored") == []

    async def test_a_world_with_no_row_is_superseded_and_gets_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        assert await turn.apply_moves(session, WORLD, 1, MOVES) is turn.WriteOutcome.SUPERSEDED

        assert await world_record_row(session_maker, WORLD) is None

    async def test_stored_moves_reads_back_what_was_applied(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)
        await turn.apply_moves(session, WORLD, 1, MOVES)

        assert await turn.stored_moves(session, WORLD, 1) == tuple(MOVES)

    async def test_no_row_or_no_moves_is_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        assert await turn.stored_moves(session, WORLD, 1) is None
        await commit_world_record(session_maker, WORLD, rotation=1)

        assert await turn.stored_moves(session, WORLD, 1) is None

    async def test_moves_tagged_with_another_rotation_are_none_and_silent(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=2, moves=StoredMoves(rotation=1, moves=MOVES))

        with capture_logs(TURN_LOGGER, logging.DEBUG) as records:
            assert await turn.stored_moves(session, WORLD, 2) is None

        assert records == []

    async def test_a_stored_empty_reply_reads_back_as_no_moves_not_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=StoredMoves(rotation=1, moves=[]))

        assert await turn.stored_moves(session, WORLD, 1) == ()

    @pytest.mark.parametrize(
        "stored",
        ["the stair grew", json.dumps({"rotation": 1, "moves": None}), json.dumps({"moves": []})],
        ids=["plain-string", "null-moves", "no-rotation"],
    )
    async def test_an_unreadable_value_is_none_and_logs_counts_only(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], stored: str
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=stored)

        with capture_logs(TURN_LOGGER) as records:
            assert await turn.stored_moves(session, WORLD, 1) is None

        [unreadable] = logged_named(records, "rotation_moves_unreadable")
        assert unreadable.levelno == logging.WARNING
        assert logged_extra_fields(unreadable) == {"world", "rotation", "error_count"}
        assert logged_text(unreadable, "world") == WORLD
        assert logged_number(unreadable, "rotation") == 1
        assert logged_number(unreadable, "error_count") >= 1

    async def test_reset_clears_the_moves(self, session_maker: async_sessionmaker[AsyncSession]) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=dump_moves(1, MOVES))

        async with session_maker() as resetter:
            await turn.reset_world(resetter, WORLD)
            await resetter.commit()

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert (row.rotation, row.moves) == (0, None)


ANSWER = Answer.model_validate({"op": "answer", "verb": "strike", "attribute": "con", "strength": 2})
"""An answer a wipe stored (RFC 0013 A4): the model's moves must land beside it, never over it."""


class TestApplyMovesKeepsTheAnswer:
    """RFC 0013 A4 (#802): ``apply_moves`` carries the wipe's answer for its rotation beside the model's moves."""

    async def test_a_stored_answer_for_the_rotation_is_carried_after_the_moves(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=StoredMoves(rotation=1, moves=[ANSWER]))

        with capture_logs(TURN_LOGGER, logging.INFO) as records:
            outcome = await turn.apply_moves(session, WORLD, 1, MOVES)

        assert outcome is turn.WriteOutcome.APPLIED
        assert await turn.stored_moves(session, WORLD, 1) == (*MOVES, ANSWER)
        [stored] = logged_named(records, "rotation_moves_stored")
        assert logged_number(stored, "move_count") == len(MOVES)

    async def test_an_answer_tagged_with_another_rotation_is_not_carried(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=2, moves=StoredMoves(rotation=1, moves=[ANSWER]))

        await turn.apply_moves(session, WORLD, 2, MOVES)

        assert await turn.stored_moves(session, WORLD, 2) == tuple(MOVES)

    async def test_with_nothing_stored_the_moves_are_written_as_given(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1)

        await turn.apply_moves(session, WORLD, 1, MOVES)

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.moves == dump_moves(1, MOVES)

    async def test_moves_that_already_carry_an_answer_are_written_as_given(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        other = Answer.model_validate({"op": "answer", "verb": "block", "attribute": "con", "strength": 1})
        await commit_world_record(session_maker, WORLD, rotation=1, moves=StoredMoves(rotation=1, moves=[ANSWER]))

        await turn.apply_moves(session, WORLD, 1, [*MOVES, other])

        assert await turn.stored_moves(session, WORLD, 1) == (*MOVES, other)

    async def test_an_empty_reply_keeps_the_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await commit_world_record(session_maker, WORLD, rotation=1, moves=StoredMoves(rotation=1, moves=[ANSWER]))

        await turn.apply_moves(session, WORLD, 1, [])

        assert await turn.stored_moves(session, WORLD, 1) == (ANSWER,)

    async def test_a_superseded_write_keeps_the_newer_answer(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        newer = StoredMoves(rotation=2, moves=[ANSWER])
        await commit_world_record(session_maker, WORLD, rotation=2, moves=newer)

        assert await turn.apply_moves(session, WORLD, 1, MOVES) is turn.WriteOutcome.SUPERSEDED

        row = await world_record_row(session_maker, WORLD)
        assert row is not None
        assert row.moves == dump_moves(2, [ANSWER])


class TestTheTurnOutcomesAnswer:
    def test_an_outcome_built_without_one_has_no_answer(self) -> None:
        outcome = turn.TurnOutcome(world=WORLD, previous=0, rotation=1)

        assert (outcome.answer, outcome.answer_carried) == (None, False)

    async def test_a_command_turn_carries_no_answer(self, session: AsyncSession) -> None:
        outcome = await turn.turn_world(session, WORLD)
        await session.commit()

        assert outcome.answer is None
