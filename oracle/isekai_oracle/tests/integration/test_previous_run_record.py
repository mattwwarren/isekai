"""The previous rotation's run, read back through the wheel's audit row, against Postgres.

RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538).
``turn.previous_run(session, world, rotation)`` finds the ``world_rotation``
audit row of the turn that raised ``world`` to ``rotation`` and reads the run
it names. It never infers the run from the newest ``death``: a command turn
names none, and a rotation's run is the one that turned the wheel to it, not
the latest to die.
"""

from __future__ import annotations

import json
import logging
from typing import NoReturn

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import PersonaKilled, RiteGranted, RunRecord, VerbUsed
from isekai_oracle.floors import turn
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.services import run_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.logs import capture_logs, logged_number, logged_text
from isekai_oracle.tests.helpers.run_records import fold_facts
from isekai_oracle.tests.integration.conftest import (
    KILLER,
    die,
    run_ended_payload,
    run_row,
    seed_run,
    turn_and_commit,
)

OTHER_WORLD = "another-world"

_LOG_RECORD_FIELDS = frozenset(
    {*logging.LogRecord("", logging.WARNING, "", 0, "", None, None).__dict__, "message", "asctime"}
)
"""A ``LogRecord``'s own attributes, plus the two a formatter adds (pytest's capture handler formats it)."""


def _record(rite: str = "Answering Step") -> RunRecord:
    return fold_facts(
        [
            VerbUsed(floor=4, verb=Verb.PERSUADE, break_state=None),
            PersonaKilled(floor=4, persona_id="persona:r1:4:0", name="Mara", killer="Old Tam"),
            RiteGranted(skill_id="skill:answering-step", name=rite, motif="dodge_then_strike"),
        ]
    )


async def _reset(session_maker: async_sessionmaker[AsyncSession]) -> None:
    async with session_maker() as resetter:
        await turn.reset_world(resetter, settings.world_id)
        await resetter.commit()


async def _rotation_rows(session: AsyncSession) -> int:
    """Every ``world_rotation`` audit row of this test's world: with no reset, each one is a turn."""
    result = await session.execute(
        select(func.count())
        .select_from(ActivityLog)
        .where(
            col(ActivityLog.resource_type) == turn.WORLD_ROTATION_RESOURCE,
            func.jsonb_extract_path_text(col(ActivityLog.details), "world") == settings.world_id,
        )
    )
    return int(result.scalar_one())


class TestTheSeam:
    async def test_a_death_close_makes_the_runs_record_the_previous_run_of_the_new_rotation(
        self, session: AsyncSession
    ) -> None:
        record = _record()

        await die(session, "run:wiped", record=record, deepest_floor=4)

        previous = await turn.previous_run(session, settings.world_id, 1)
        assert previous == run_record.PreviousRun(run_id="run:wiped", deepest_floor=4, record=record)
        assert previous.has_facts

    async def test_rotation_zero_returns_none_without_a_query(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def refuse(*_args: object, **_kwargs: object) -> NoReturn:
            pytest.fail("rotation zero has no previous run and must not query for one")

        monkeypatch.setattr(session, "execute", refuse)

        assert await turn.previous_run(session, settings.world_id, 0) is None

    async def test_a_management_command_turn_has_no_previous_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        rotation = await turn_and_commit(session_maker, settings.world_id)

        assert rotation == 1
        assert await turn.previous_run(session, settings.world_id, rotation) is None

    async def test_the_rotation_argument_picks_the_run_not_the_newest_death(self, session: AsyncSession) -> None:
        await die(session, "run:first", record=_record("First Step"), deepest_floor=2)
        await die(session, "run:second", record=_record("Second Step"), deepest_floor=5)

        first = await turn.previous_run(session, settings.world_id, 1)
        second = await turn.previous_run(session, settings.world_id, 2)

        assert first is not None
        assert (first.run_id, first.deepest_floor) == ("run:first", 2)
        assert second is not None
        assert (second.run_id, second.deepest_floor) == ("run:second", 5)
        assert await turn.previous_run(session, settings.world_id, 3) is None

    async def test_a_reset_then_a_command_turn_yields_none_and_a_reset_then_a_death_yields_the_newer_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await die(session, "run:old")
        await _reset(session_maker)
        await turn_and_commit(session_maker, settings.world_id)

        assert await turn.previous_run(session, settings.world_id, 1) is None

        await _reset(session_maker)
        await die(session, "run:new")

        previous = await turn.previous_run(session, settings.world_id, 1)
        assert previous is not None
        assert previous.run_id == "run:new"

    async def test_a_death_close_with_no_hello_has_an_empty_record_and_no_facts(self, session: AsyncSession) -> None:
        """R2: the row is returned faithfully; the rule that it has nothing to say lives on ``PreviousRun``."""
        await run_service.close_run(session, settings.world_id, run_ended_payload("run:unseen", deepest_floor=3))

        previous = await turn.previous_run(session, settings.world_id, 1)

        assert previous is not None
        assert previous.record == run_record.empty_record()
        assert not previous.has_facts
        assert previous.deepest == 3

    async def test_a_returned_close_leaves_no_row_for_the_next_rotation(self, session: AsyncSession) -> None:
        await seed_run(session, "run:home", [KILLER], record=_record())
        await run_service.close_run(session, settings.world_id, run_ended_payload("run:home", reason="returned"))

        assert await turn.current_rotation(session, settings.world_id) == 0
        assert await turn.previous_run(session, settings.world_id, 1) is None

    async def test_a_turn_naming_a_run_with_no_row_yields_none(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        async with session_maker() as turner:
            await turn.turn_world(turner, settings.world_id, source=turn.SOURCE_RUN_ENDED, run="run:gone")
            await turner.commit()

        assert await turn.previous_run(session, settings.world_id, 1) is None

    async def test_a_row_for_another_world_is_not_returned(self, session: AsyncSession) -> None:
        await seed_run(session, "run:elsewhere", [KILLER], world=OTHER_WORLD, record=_record())
        await run_service.close_run(session, OTHER_WORLD, run_ended_payload("run:elsewhere"))

        assert await turn.current_rotation(session, OTHER_WORLD) == 1
        assert await turn.previous_run(session, settings.world_id, 1) is None
        elsewhere = await turn.previous_run(session, OTHER_WORLD, 1)
        assert elsewhere is not None
        assert elsewhere.run_id == "run:elsewhere"


class TestAnUnreadableRecord:
    async def test_an_unreadable_stored_record_yields_none_and_logs(self, session: AsyncSession) -> None:
        await seed_run(session, "run:bad", [KILLER], record={"v": 1, "floors": 3})
        await run_service.close_run(session, settings.world_id, run_ended_payload("run:bad"))

        with capture_logs(turn.LOGGER) as records:
            previous = await turn.previous_run(session, settings.world_id, 1)

        assert previous is None
        [warning] = [record for record in records if record.getMessage() == "previous_run_unreadable"]
        extras = set(warning.__dict__) - _LOG_RECORD_FIELDS
        assert extras == {*get_logging_context(), "world", "rotation", "run", "error_count"}
        assert logged_text(warning, "world") == settings.world_id
        assert logged_number(warning, "rotation") == 1
        assert logged_text(warning, "run") == "run:bad"
        assert logged_number(warning, "error_count") >= 1
        assert "floors" not in json.dumps({key: warning.__dict__[key] for key in extras})


class TestTheClosedRecordHolds:
    """Deferred Premise 1: a closed run's record is immutable, and a replayed close turns nothing."""

    async def test_a_replayed_death_close_adds_no_second_turn_row(self, session: AsyncSession) -> None:
        await die(session, "run:wiped", record=_record(), deepest_floor=4)
        await run_service.close_run(session, settings.world_id, run_ended_payload("run:wiped", deepest_floor=4))

        assert await _rotation_rows(session) == 1
        assert await turn.current_rotation(session, settings.world_id) == 1
        previous = await turn.previous_run(session, settings.world_id, 1)
        assert previous is not None
        assert previous.run_id == "run:wiped"
        assert await turn.previous_run(session, settings.world_id, 2) is None

    async def test_a_fold_after_the_close_does_not_change_the_closed_runs_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        record = _record()
        await die(session, "run:wiped", record=record, deepest_floor=4)
        late = make_event(actor=KILLER, verb=Verb.STRIKE, ctx=make_ctx(floor=7))

        await run_service.fold_events(settings.world_id, [late])
        await seed_run(session, "run:next", [KILLER])
        await run_service.fold_events(settings.world_id, [late])

        closed = await run_row(session_maker, "run:wiped")
        assert closed is not None
        assert closed.record == record
        assert closed.deepest_floor == 4
        following = await run_row(session_maker, "run:next")
        assert following is not None
        assert "7" in run_record.load(following.record)["floors"]
        previous = await turn.previous_run(session, settings.world_id, 1)
        assert previous is not None
        assert previous.record == record
