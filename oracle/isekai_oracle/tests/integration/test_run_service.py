"""The oracle's run, and the record folded into it.

RFC 0010 D-RUN and D-MEMORY.
Three halves. ``bind_run`` and ``close_run`` write the row on the host session
the link hands them, and commit before returning. The folds take no host
session at all: each runs in a short-lived session of its own (R9), so the last
class here holds the host's own pending work up against a fold that fails and
one that succeeds.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import AsyncIterator, Awaitable, Callable, Iterator, Sequence
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
import sqlalchemy as sa
from sqlalchemy import func, inspect, select
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_report import RunEndReason
from isekai_oracle.contract.link_session import Account
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.demo import seed_floor
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord
from isekai_oracle.floors import fill as floor_fill
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors import turn
from isekai_oracle.floors.service import (
    GenerationOptions,
    generate_floor,
    register_generation_job_scheduler,
    seed_for_world,
)
from isekai_oracle.models.generation_job import GenerationJobKind
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.run import Run, RunReason, RunTransition
from isekai_oracle.motifs.run_summary import render_record
from isekai_oracle.services import generation_job_service, run_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.helpers.invention import GatedClient, generation_jobs_of_kind
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    _record_count,
    _stored_document,
    floor_row,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import RiteGranter, persona_response
from isekai_oracle.tests.integration.support.runs import (
    FLOOR,
    KILLER,
    death,
    run_ended_payload,
    run_row,
    seed_run,
    stored_record,
)
from isekai_oracle.tests.integration.support.wheel import (
    PARAGRAPH,
    commit_world_record,
    turn_and_commit,
    world_record_row,
)

LOGGER_NAME = "isekai_oracle.services.run_service"
TURN_LOGGER_NAME = "isekai_oracle.floors.turn"

WORLD = settings.world_id

RUN_A = "run:a"
RUN_B = "run:b"
RUN_C = "run:c"

T0 = datetime(2026, 10, 1, 12, 0, tzinfo=UTC)

CLOSE_BOUND_S = 10.0
"""How long a test waits on a close or a job call before calling it hung."""


@pytest.fixture
def records() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(LOGGER_NAME), logging.INFO) as captured:
        yield captured


async def _row(session_maker: async_sessionmaker[AsyncSession], run_id: str) -> Run:
    row = await run_row(session_maker, run_id)
    assert row is not None, run_id
    return row


async def _flush(session: AsyncSession) -> None:
    """Send the host's pending work to the database without committing it: a query autoflushes first."""
    await session.execute(select(func.count()).select_from(IngestedEvent))


def _strike(actor: str, floor: int = 1) -> Event:
    return make_event(actor=actor, verb=Verb.STRIKE, ctx=make_ctx(floor=floor))


async def _rotation(session_maker: async_sessionmaker[AsyncSession]) -> int | None:
    row = await world_record_row(session_maker, WORLD)
    return None if row is None else row.rotation


async def _no_floor(*_args: object, **_kwargs: object) -> Floor:
    message = "floor zero could not be built"
    raise RuntimeError(message)


async def _never_wait(*_args: object, **_kwargs: object) -> int:
    message = "serving_rotation reached off the GET route"
    raise AssertionError(message)


async def _assert_closed_and_turned_without_floor_zero(
    session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], records: list[logging.LogRecord]
) -> None:
    """R12 / R21: the close and the turn are durable, floor 0 is missing, and the failure is logged once."""
    row = await _row(session_maker, RUN_A)
    assert row.ended_at is not None
    assert await _rotation(session_maker) == 1
    assert await floor_row(session, WORLD, 0, 1) is None
    [failed] = logged_named(records, "world_floor_zero_failed")
    assert failed.levelno == logging.ERROR
    assert logged_text(failed, "world") == WORLD
    assert logged_text(failed, "run") == RUN_A
    assert logged_number(failed, "rotation") == 1


class TestBindRun:
    async def test_a_run_is_created_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()

        first = await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        again = await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        assert (first.created, first.closed, first.abandoned) == (True, False, ())
        assert (again.created, again.closed, again.joined, again.abandoned) == (False, False, 0, ())
        row = await _row(session_maker, RUN_A)
        assert (row.world, row.actors, row.ended_at, row.reason) == (settings.world_id, [player], None, None)
        assert row.deepest_floor == 0
        assert row.record == {}

    async def test_a_new_run_for_an_overlapping_body_records_an_abandoned_candidate_and_leaves_the_old_run_open(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [other, player])

        assert outcome.abandoned == (RUN_A,)
        old = await _row(session_maker, RUN_A)
        assert old.ended_at is None
        assert old.reason is None
        assert (await _row(session_maker, RUN_B)).ended_at is None
        [abandoned] = logged_named(records, "link_run_abandoned")
        assert (logged_text(abandoned, "run"), logged_text(abandoned, "by_run")) == (RUN_A, RUN_B)

    async def test_three_hellos_union_the_bodies_and_then_record_an_abandoned_candidate(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R8: a run first bound by a hello naming no bodies still learns them, and so can still draw a candidate."""
        player = actor_factory()

        bare = await run_service.bind_run(session, settings.world_id, RUN_A, [])
        joined = await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        assert (await _row(session_maker, RUN_A)).actors == [player]
        replaced = await run_service.bind_run(session, settings.world_id, RUN_B, [player])

        assert (bare.created, bare.abandoned) == (True, ())
        assert (joined.created, joined.joined) == (False, 1)
        assert replaced.abandoned == (RUN_A,)
        old = await _row(session_maker, RUN_A)
        assert (old.ended_at, old.reason) == (None, None)

    async def test_a_new_run_naming_no_bodies_abandons_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [])

        assert (outcome.created, outcome.abandoned) == (True, ())
        assert (await _row(session_maker, RUN_A)).ended_at is None

    async def test_disjoint_bodies_leave_a_concurrent_run_open(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_B, [actor_factory()])

        assert outcome.abandoned == ()
        assert (await _row(session_maker, RUN_A)).ended_at is None

    async def test_a_hello_naming_a_closed_run_changes_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], ended_at=T0, reason=RunReason.DEATH)
        await seed_run(session, RUN_C, [other])

        outcome = await run_service.bind_run(session, settings.world_id, RUN_A, [player, other])

        assert (outcome.created, outcome.closed, outcome.joined, outcome.abandoned) == (False, True, 0, ())
        closed = await _row(session_maker, RUN_A)
        assert (closed.actors, closed.reason, closed.ended_at) == ([player], RunReason.DEATH, T0)
        assert (await _row(session_maker, RUN_C)).ended_at is None

    async def test_the_union_is_capped(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        for batch in range(6):
            bodies = [f"player:{batch}{index}" for index in range(8)]
            await run_service.bind_run(session, settings.world_id, RUN_A, bodies)

        actors = (await _row(session_maker, RUN_A)).actors
        assert len(actors) == run_record.MAX_RUN_ACTORS
        assert actors == sorted(actors)

    async def test_every_bind_is_logged_with_counts_rather_than_ids(
        self, session: AsyncSession, actor_factory: Callable[[], str], records: list[logging.LogRecord]
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        [bound] = logged_named(records, "link_run_bound")
        assert logged_text(bound, "world") == settings.world_id
        assert logged_text(bound, "run") == RUN_A
        assert (bound.__dict__["run_created"], bound.__dict__["closed"]) == (True, False)
        assert logged_number(bound, "actors_joined") == 0
        assert logged_number(bound, "actor_count") == 1
        assert logged_number(bound, "abandoned") == 0
        assert player not in json.dumps({key: str(value) for key, value in bound.__dict__.items()})


class TestCloseRun:
    async def test_a_run_ended_closes_the_run_with_the_frames_facts(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        outcome = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, deepest_floor=4, actors=[other, player, other])
        )

        assert (outcome.closed, outcome.inserted, outcome.prior_reason) == (True, False, None)
        row = await _row(session_maker, RUN_A)
        assert row.ended_at is not None
        assert (row.reason, row.deepest_floor, row.actors) == (RunReason.DEATH, 4, sorted([player, other]))

    async def test_a_second_run_ended_changes_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, actors=[player]))
        closed = await _row(session_maker, RUN_A)

        again = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, reason="returned", deepest_floor=9)
        )

        assert (again.closed, again.prior_reason) == (False, RunReason.DEATH)
        after = await _row(session_maker, RUN_A)
        assert (after.ended_at, after.reason, after.deepest_floor, after.actors) == (
            closed.ended_at,
            RunReason.DEATH,
            closed.deepest_floor,
            [player],
        )
        assert len(logged_named(records, "link_run_ended")) == 1
        [ignored] = logged_named(records, "link_run_ended_ignored")
        assert (logged_text(ignored, "reason"), logged_text(ignored, "prior_reason")) == ("returned", "death")

    async def test_two_racing_closers_close_once(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await run_service.bind_run(session, settings.world_id, RUN_A, [actor_factory()])

        async def close(reason: RunEndReason) -> bool:
            async with session_maker() as own:
                outcome = await run_service.close_run(own, settings.world_id, run_ended_payload(RUN_A, reason=reason))
                return outcome.closed

        assert sorted(await asyncio.gather(close("death"), close("returned"))) == [False, True]

    async def test_a_run_ended_for_an_unknown_run_inserts_it_closed(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()

        outcome = await run_service.close_run(
            session, settings.world_id, run_ended_payload(RUN_A, reason="returned", actors=[player])
        )
        late_hello = await run_service.bind_run(session, settings.world_id, RUN_A, [player])

        assert (outcome.closed, outcome.inserted) == (True, True)
        assert (late_hello.created, late_hello.closed) == (False, True)
        row = await _row(session_maker, RUN_A)
        assert row.ended_at is not None
        assert (row.reason, row.actors) == (RunReason.RETURNED, [player])

    async def test_a_late_run_ended_closes_a_provisional_abandonment_candidate(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, settings.world_id, RUN_A, [player])
        await run_service.bind_run(session, settings.world_id, RUN_B, [player])

        outcome = await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, actors=[player]))

        assert (outcome.closed, outcome.prior_reason) == (True, None)
        assert (await _row(session_maker, RUN_A)).reason is RunReason.DEATH
        assert logged_named(records, "link_run_ended_ignored") == []
        assert len(logged_named(records, "link_run_ended")) == 1
        transitions = (
            await session.execute(
                select(RunTransition)
                .where(RunTransition.run_id == RUN_A)
                .order_by(RunTransition.occurred_at, RunTransition.new_reason)
            )
        ).scalars()
        assert [(row.prior_reason, row.new_reason, row.actor_match_basis) for row in transitions] == [
            (None, "abandoned", "actor_intersection"),
            (None, "death", None),
        ]

    async def test_a_trusted_close_does_not_reopen_an_abandoned_row(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        records: list[logging.LogRecord],
    ) -> None:
        await seed_run(session, RUN_A, ended_at=T0, reason=RunReason.ABANDONED)

        outcome = await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.prior_reason) == (False, RunReason.ABANDONED)
        row = await _row(session_maker, RUN_A)
        assert (row.ended_at, row.reason) == (T0, RunReason.ABANDONED)
        [ignored] = logged_named(records, "link_run_ended_ignored")
        assert logged_text(ignored, "prior_reason") == "abandoned"

    async def test_the_closing_is_logged(self, session: AsyncSession, records: list[logging.LogRecord]) -> None:
        await run_service.close_run(session, settings.world_id, run_ended_payload(RUN_A, deepest_floor=6))

        [ended] = logged_named(records, "link_run_ended")
        assert (logged_text(ended, "run"), logged_text(ended, "reason")) == (RUN_A, "death")
        assert logged_number(ended, "deepest_floor") == 6
        assert ended.__dict__["inserted_closed"] is True


class TestADeathCloseTurnsTheWheel:
    """RFC 0010 D-WHEEL, inside ``close_run``.

    The first close with reason ``death`` raises the world's rotation by one in
    the close's own transaction, whatever candidate rows exist (R2); a
    ``returned`` close, a replay and a hello that records an abandoned
    candidate raise none. After the commit, the new rotation's floor 0 is built
    in a session of its own (R12, R21).
    """

    async def test_a_death_close_raises_the_rotation_by_one(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.rotation) == (True, 1)
        assert await _rotation(session_maker) == 1

    async def test_a_returned_close_turns_nothing_and_builds_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, reason="returned"))

        assert (outcome.closed, outcome.rotation) == (True, None)
        assert await world_record_row(session_maker, WORLD) is None
        assert await floor_row(session, WORLD, 0, 1) is None

    async def test_a_replay_raises_nothing_and_writes_no_second_floor(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        again = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (again.closed, again.rotation) == (False, None)
        assert await _rotation(session_maker) == 1
        assert await _record_count(session, WORLD, 0, rotation=1) == 1

    async def test_a_run_inserted_closed_by_death_turns(self, session_maker: async_sessionmaker[AsyncSession]) -> None:
        async with session_maker() as own:
            outcome = await run_service.close_run(own, WORLD, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.inserted, outcome.rotation) == (True, True, 1)
        assert await _rotation(session_maker) == 1

    async def test_a_hello_that_records_an_abandoned_candidate_turns_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R1: abandonment is candidate-only; the old run stays open and the wheel stays put."""
        player = actor_factory()
        await run_service.bind_run(session, WORLD, RUN_A, [player])

        bound = await run_service.bind_run(session, WORLD, RUN_B, [player])

        assert bound.abandoned == (RUN_A,)
        assert (await _row(session_maker, RUN_A)).ended_at is None
        assert await world_record_row(session_maker, WORLD) is None

    async def test_a_candidate_abandoned_run_that_later_closes_by_death_still_turns(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R2: the game's ``death`` frame is the trusted wipe signal, whatever candidate rows exist."""
        player = actor_factory()
        await run_service.bind_run(session, WORLD, RUN_A, [player])
        await run_service.bind_run(session, WORLD, RUN_B, [player])

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, actors=[player]))

        assert (outcome.closed, outcome.rotation) == (True, 1)
        assert await _rotation(session_maker) == 1

    async def test_a_close_of_an_already_abandoned_row_turns_and_heals_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, ended_at=T0, reason=RunReason.ABANDONED)

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.rotation) == (False, None)
        assert await world_record_row(session_maker, WORLD) is None
        assert await _record_count(session, WORLD, 0, rotation=0) == 0

    async def test_two_runs_dying_at_once_turn_the_wheel_exactly_twice(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """AC5 end to end. O2: a rotation-1 floor 0 may be left behind too; only rotation 2's is asserted."""
        await seed_run(session, RUN_A, [KILLER])
        await seed_run(session, RUN_B, ["player:2"])

        async def close(run: str) -> int | None:
            async with session_maker() as own:
                return (await run_service.close_run(own, WORLD, run_ended_payload(run))).rotation

        raised = await asyncio.gather(close(RUN_A), close(RUN_B))
        replayed = await close(RUN_A)

        assert sorted(rotation for rotation in raised if rotation is not None) == [1, 2]
        assert replayed is None
        assert await _rotation(session_maker) == 2
        document = await floor_fill.read_floor(session, WORLD, 0, rotation=2)
        assert document is not None
        assert document.rotation == 2

    async def test_the_turn_is_logged_with_its_run_after_the_commit(self, session: AsyncSession) -> None:
        await seed_run(session, RUN_A, [KILLER])

        with capture_logs(logging.getLogger(TURN_LOGGER_NAME), logging.INFO) as turned:
            await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        [record] = [record for record in turned if record.getMessage() == "world_turned"]
        assert logged_text(record, "world") == WORLD
        assert logged_text(record, "source") == "run_ended"
        assert logged_text(record, "run") == RUN_A
        assert logged_number(record, "previous_rotation") == 0
        assert logged_number(record, "rotation") == 1

    async def test_the_new_rotations_floor_zero_is_built_and_rotation_zero_is_untouched(
        self, session: AsyncSession
    ) -> None:
        """R12: after a ``death`` close the next run's ``GET floors/0`` finds its floor."""
        await floor_service.generate_floor(session, WORLD, 0, floor_service.seed_for_world(WORLD))
        before = await _stored_document(session, WORLD, 0)
        await seed_run(session, RUN_A, [KILLER])

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        document = await floor_fill.read_floor(session, WORLD, 0, rotation=1)
        assert document is not None
        assert document.rotation == 1
        row = await floor_row(session, WORLD, 0, 1)
        assert row is not None
        assert row.seed == floor_service.seed_for_rotation(floor_service.seed_for_world(WORLD), 1)
        assert await _stored_document(session, WORLD, 0) == before

    async def test_a_failing_floor_zero_leaves_the_close_and_the_turn_committed(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        monkeypatch.setattr(floor_service, "generate_floor", _no_floor)

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.rotation) == (True, 1)
        await _assert_closed_and_turned_without_floor_zero(session, session_maker, records)

    async def test_a_session_that_cannot_open_is_swallowed_too(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The helper's ``async with`` sits inside its ``try``, so even opening the session cannot escape."""
        await seed_run(session, RUN_A, [KILLER])

        def no_session() -> AsyncSession:
            message = "the pool is gone"
            raise ConnectionError(message)

        monkeypatch.setattr(db_session, "async_session_maker", no_session)

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (outcome.closed, outcome.rotation) == (True, 1)
        await _assert_closed_and_turned_without_floor_zero(session, session_maker, records)

    async def test_a_resent_death_close_heals_a_missing_floor_zero(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """O1: the RESENT frame of a close cut off before its floor 0 heals it; the wheel does not move again.

        This models a resend of an unacked frame. A swallowed generation failure
        in production is acked and never resent; only ``demo.seed_floor`` heals that.
        """
        await seed_run(session, RUN_A, [KILLER])
        real = floor_service.generate_floor
        monkeypatch.setattr(floor_service, "generate_floor", _no_floor)
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        assert await floor_row(session, WORLD, 0, 1) is None
        monkeypatch.setattr(floor_service, "generate_floor", real)

        again = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (again.closed, again.rotation) == (False, None)
        assert await _rotation(session_maker) == 1
        assert logged_named(records, "link_run_ended_ignored")
        assert await floor_fill.read_floor(session, WORLD, 0, rotation=1) is not None

    async def test_a_returned_replay_builds_no_floor(self, session: AsyncSession) -> None:
        await seed_run(session, RUN_A, [KILLER])
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, reason="returned"))

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, reason="returned"))

        assert await _record_count(session, WORLD, 0, rotation=0) == 0
        assert await _record_count(session, WORLD, 0, rotation=1) == 0

    async def test_a_failed_floor_zero_is_recovered_by_the_seed_command(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R12: with no resend, re-running ``demo.seed_floor`` builds the current rotation's floor 0."""
        await seed_run(session, RUN_A, [KILLER])
        real = floor_service.generate_floor
        monkeypatch.setattr(floor_service, "generate_floor", _no_floor)
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        monkeypatch.setattr(floor_service, "generate_floor", real)

        await seed_floor.seed(WORLD, 0)

        row = await floor_row(session, WORLD, 0, 1)
        assert row is not None
        assert row.document["rotation"] == 1


class TestADeathCloseEnqueuesTheAccount:
    """RFC 0010 A4, AC1: a death close queues exactly one account job, with the gate on (``ORACLE_MODEL_MODE=live``).

    In the default ``recorded`` mode none is queued; the last test pins that.
    """

    @pytest.fixture(autouse=True)
    def gate_on(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

    async def test_a_death_close_queues_exactly_one_account_job(self, session: AsyncSession) -> None:
        await seed_run(session, RUN_A, [KILLER])

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert outcome.rotation == 1
        [job] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert (job.status, job.rotation, job.floor) == (JobStatus.QUEUED, 1, None)
        assert job.subject == f"account:{WORLD}:r1:{RUN_A}"

    @pytest.mark.parametrize("prior", ["death", "abandoned"])
    async def test_a_close_of_an_already_closed_run_queues_no_second(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], prior: str
    ) -> None:
        """A replayed death close, and a close of a row already abandoned, never reach the hook."""
        if prior == "death":
            await seed_run(session, RUN_A, [KILLER])
            await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        else:
            await seed_run(session, RUN_A, ended_at=T0, reason=RunReason.ABANDONED)

        again = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert (again.closed, again.rotation) == (False, None)
        assert len(await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)) == (
            1 if prior == "death" else 0
        )
        assert await _rotation(session_maker) == (1 if prior == "death" else None)

    async def test_a_returned_close_queues_none(self, session: AsyncSession) -> None:
        await seed_run(session, RUN_A, [KILLER])

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A, reason="returned"))

        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []

    async def test_a_hello_that_records_an_abandoned_candidate_queues_none(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await run_service.bind_run(session, WORLD, RUN_A, [player])

        await run_service.bind_run(session, WORLD, RUN_B, [player])

        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []

    async def test_two_runs_dying_at_once_queue_one_job_each_for_rotations_one_and_two(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        await seed_run(session, RUN_B, ["player:2"])

        async def close(run: str) -> None:
            async with session_maker() as own:
                await run_service.close_run(own, WORLD, run_ended_payload(run))

        await asyncio.gather(close(RUN_A), close(RUN_B))

        jobs = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        assert sorted(job.rotation for job in jobs) == [1, 2]
        turned_by: set[str] = set()
        for job in jobs:
            # Each job names the run that turned the wheel to its rotation, whichever close won the row.
            previous = await turn.previous_run(session, WORLD, job.rotation)
            assert previous is not None
            assert job.subject == f"account:{WORLD}:r{job.rotation}:{previous.run_id}"
            turned_by.add(previous.run_id)
        assert turned_by == {RUN_A, RUN_B}

    async def test_with_the_gate_left_at_recorded_none_is_queued(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The default mode (R10): no account job, and ``hello`` serves the shipped paragraph."""
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")
        await seed_run(session, RUN_A, [KILLER])

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert outcome.rotation == 1
        assert await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT) == []
        assert await turn.served_account(session, WORLD) == Account(rotation=0, text=turn.SHIPPED_ACCOUNT)

    async def test_the_job_is_scheduled_once_after_the_commit(self, session: AsyncSession) -> None:
        """F1: floor 0's persona jobs share the registry, so only the account id's call is counted."""
        calls: list[tuple[list[UUID], bool]] = []

        def recording(job_ids: Sequence[UUID]) -> None:
            calls.append((list(job_ids), session.in_transaction()))

        register_generation_job_scheduler(recording)
        await seed_run(session, RUN_A, [KILLER])

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        [job] = await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)
        carrying = [index for index, (ids, _) in enumerate(calls) if job.id in ids]
        assert len(carrying) == 1
        [index] = carrying
        assert calls[index] == ([job.id], False), "the account job was scheduled before the close committed"
        assert all(index < other for other in range(len(calls)) if other != index)
        replayed_from = len(calls)

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert all(job.id not in ids for ids, _ in calls[replayed_from:])

    async def test_a_scheduler_that_raises_never_fails_the_close(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        def broken(_job_ids: Sequence[UUID]) -> None:
            message = "no loop to schedule on"
            raise RuntimeError(message)

        register_generation_job_scheduler(broken)
        await seed_run(session, RUN_A, [KILLER])

        with capture_logs(floor_service.LOGGER) as captured:
            outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert outcome.rotation == 1
        [failed] = logged_named(captured, "turn_job_schedule_failed")
        assert failed.levelno == logging.ERROR
        assert logged_extra_fields(failed) == {"world", "rotation", "job_count", "error_type"}
        assert logged_text(failed, "world") == WORLD
        assert logged_number(failed, "rotation") == 1
        assert logged_number(failed, "job_count") == 1
        assert logged_text(failed, "error_type") == "RuntimeError"
        assert {job.status for job in await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)} == {
            JobStatus.QUEUED
        }
        assert await _rotation(session_maker) == 1

    async def test_a_model_that_never_answers_does_not_hold_the_close(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        gated = GatedClient(persona_response(PARAGRAPH))
        monkeypatch.setattr(generation_job_service, "default_model_client", lambda: gated)
        register_generation_job_scheduler(generation_job_service.schedule_jobs)
        await seed_run(session, RUN_A, [KILLER])

        try:
            outcome = await asyncio.wait_for(
                run_service.close_run(session, WORLD, run_ended_payload(RUN_A)), CLOSE_BOUND_S
            )
            assert outcome.rotation == 1
            await asyncio.wait_for(gated.entered.wait(), CLOSE_BOUND_S)
        finally:
            gated.release()
            await generation_job_service.drain_jobs()

        assert await turn.served_account(session, WORLD) == Account(rotation=1, text=PARAGRAPH)

    async def test_with_the_rotation_grammar_on_a_model_that_never_answers_does_not_hold_the_close(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """RFC 0010 A5: both turn jobs are asked after the commit; neither model's silence holds the close (D-LLM)."""
        monkeypatch.setattr(settings, "rotation_moves", True)
        lines = GatedClient(persona_response(PARAGRAPH))
        moves = GatedClient(json.dumps({"moves": []}))
        monkeypatch.setattr(generation_job_service, "default_model_client", lambda: lines)
        monkeypatch.setattr(generation_job_service, "default_rotation_model_client", lambda: moves)
        register_generation_job_scheduler(generation_job_service.schedule_jobs)
        await seed_run(session, RUN_A, [KILLER])

        try:
            outcome = await asyncio.wait_for(
                run_service.close_run(session, WORLD, run_ended_payload(RUN_A)), CLOSE_BOUND_S
            )
            assert outcome.rotation == 1
            # The persona and account calls share the model-call slots; let them through first.
            lines.release()
            await asyncio.wait_for(moves.entered.wait(), CLOSE_BOUND_S)
        finally:
            lines.release()
            moves.release()
            await generation_job_service.drain_jobs()

        assert await turn.stored_moves(session, WORLD, 1) == ()


@dataclass(frozen=True, slots=True)
class _TurnProducer:
    """One of the turn hook's producers: the job kind it enqueues and the event its failure logs."""

    kind: GenerationJobKind
    failed_event: str


ACCOUNT_PRODUCER = _TurnProducer(GenerationJobKind.ACCOUNT, "account_job_enqueue_failed")
ROTATION_PRODUCER = _TurnProducer(GenerationJobKind.ROTATION, "rotation_job_enqueue_failed")


class TestAFailingEnqueueNeverBlocksTheClose:
    """R1: a turn job's enqueue that fails costs the player nothing; the wipe commits whole."""

    @pytest.fixture(autouse=True)
    def gate_on(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "live")

    async def _assert_the_turn_committed_without_a_job(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        outcome: run_service.CloseOutcome,
        failed: list[logging.LogRecord],
        producer: _TurnProducer = ACCOUNT_PRODUCER,
    ) -> logging.LogRecord:
        """The close and the turn committed whole, with no job of the producer's kind, its event logged once."""
        assert (outcome.closed, outcome.rotation) == (True, 1)
        world_row = await world_record_row(session_maker, WORLD)
        assert world_row is not None
        assert (world_row.rotation, world_row.turning) == (1, False)
        row = await _row(session_maker, RUN_A)
        assert row.ended_at is not None
        assert row.reason == RunReason.DEATH
        assert await turn.previous_run(session, WORLD, 1) is not None
        assert await generation_jobs_of_kind(session, WORLD, producer.kind) == []
        [record] = logged_named(failed, producer.failed_event)
        assert record.levelno == logging.ERROR
        assert record.exc_info is not None
        return record

    async def test_a_failing_rotation_insert_still_commits_the_close_and_the_account_job(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """RFC 0010 A5 (R1): with the rotation grammar on, its failed enqueue costs the close nothing."""
        monkeypatch.setattr(settings, "rotation_moves", True)
        monkeypatch.setattr(turn, "_insert_rotation_job", _poisoning_insert)
        await seed_run(session, RUN_A, [KILLER])

        with capture_logs(logging.getLogger(TURN_LOGGER_NAME)) as failed:
            outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        record = await self._assert_the_turn_committed_without_a_job(
            session, session_maker, outcome, failed, ROTATION_PRODUCER
        )
        assert record.exc_info is not None
        assert isinstance(record.exc_info[1], DBAPIError)
        assert len(await generation_jobs_of_kind(session, WORLD, GenerationJobKind.ACCOUNT)) == 1

    async def test_a_failing_insert_still_commits_rotation_one_and_clears_the_flag(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(turn, "_insert_account_job", _poisoning_insert)
        await seed_run(session, RUN_A, [KILLER])

        with capture_logs(logging.getLogger(TURN_LOGGER_NAME)) as failed:
            outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        record = await self._assert_the_turn_committed_without_a_job(session, session_maker, outcome, failed)
        assert record.exc_info is not None
        assert isinstance(record.exc_info[1], DBAPIError)

    async def test_a_gate_that_raises_is_absorbed_too(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def raising() -> bool:
            message = "the gate could not be read"
            raise RuntimeError(message)

        monkeypatch.setattr(turn, "model_jobs_on", raising)
        await seed_run(session, RUN_A, [KILLER])

        with capture_logs(logging.getLogger(TURN_LOGGER_NAME)) as failed:
            outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        record = await self._assert_the_turn_committed_without_a_job(session, session_maker, outcome, failed)
        assert logged_text(record, "error_type") == "RuntimeError"

    async def test_without_the_savepoint_the_same_failure_poisons_the_close(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The control: it is the savepoint, not the ``try``, that keeps the turn's transaction alive."""

        @asynccontextmanager
        async def no_savepoint(_view: turn.TurnWorkSession) -> AsyncIterator[None]:
            yield

        monkeypatch.setattr(turn, "_insert_account_job", _poisoning_insert)
        monkeypatch.setattr(turn.TurnWorkSession, "savepoint", no_savepoint)
        await seed_run(session, RUN_A, [KILLER])

        with pytest.raises(DBAPIError):
            await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        await session.rollback()

        assert (await _row(session_maker, RUN_A)).ended_at is None
        assert await world_record_row(session_maker, WORLD) is None


async def _poisoning_insert(work: turn.TurnWorkSession, _outcome: turn.TurnOutcome) -> tuple[()]:
    """A real DBAPIError from Postgres (``test_floor_persona_jobs.py``'s precedent), which aborts the transaction."""
    await work.execute(sa.text("SELECT 1/0"))
    return ()


class TestFoldNamingAcrossATurn:
    """``_named`` reads each fact's floor in the right rotation, and never waits (R18)."""

    async def test_a_persona_is_named_from_the_document_of_its_own_rotation(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        seed = floor_service.seed_for_world(WORLD)
        rotation_zero = await floor_service.generate_floor(session, WORLD, FLOOR, seed)
        await turn_and_commit(session_maker, WORLD)
        rotation_one = await floor_service.generate_floor(session, WORLD, FLOOR, seed)
        await seed_run(session, RUN_A, [KILLER])
        monkeypatch.setattr(turn, "serving_rotation", _never_wait)
        old, new = rotation_zero.personas[0], rotation_one.personas[0]

        await run_service.fold_death(WORLD, death(f"npc:{old.id}"))
        await run_service.fold_death(WORLD, death(f"npc:{new.id}"))

        killed = (await stored_record(session_maker, RUN_A))["floors"][str(FLOOR)]["killed"]
        assert killed == {
            old.id: {"name": old.name, "killers": ["player"]},
            new.id: {"name": new.name, "killers": ["player"]},
        }

    async def test_a_bravest_is_named_from_the_current_rotation_without_waiting(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """A bravest is found by event id, which carries no rotation: the current one names it."""
        other = "player:2"
        await floor_with_bravest(session, WORLD, "Hesk")
        await turn_and_commit(session_maker, WORLD)
        await floor_with_bravest(session, WORLD, "Vael", rotation=1)
        await seed_run(session, RUN_A, [KILLER])
        await seed_run(session, RUN_B, [other])

        await run_service.fold_death(
            WORLD, DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=KILLER, t_ms=1)
        )
        await commit_world_record(session_maker, WORLD, rotation=1, turning=True)
        monkeypatch.setattr(turn, "serving_rotation", _never_wait)
        await run_service.fold_death(
            WORLD, DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=other, t_ms=1)
        )

        assert (await stored_record(session_maker, RUN_A))["bravest"][BRAVEST_EVENT_ID]["name"] == "Vael"
        assert (await stored_record(session_maker, RUN_B))["bravest"][BRAVEST_EVENT_ID]["name"] == "Hesk"


class TestRouting:
    async def test_a_matching_body_beats_a_newer_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [other], started_at=T0 + timedelta(hours=1))

        await run_service.fold_events(settings.world_id, [_strike(player)])

        floors = (await stored_record(session_maker, RUN_A))["floors"]
        assert list(floors) == ["1"]
        assert (floors["1"]["verbs"], floors["1"]["breaks"], floors["1"]["killed"]) == ({"strike": 1}, {}, {})
        assert (await _row(session_maker, RUN_B)).record == {}

    async def test_no_match_falls_back_to_the_newest_open_run(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        await seed_run(session, RUN_A, [actor_factory()], started_at=T0)
        await seed_run(session, RUN_B, [actor_factory()], started_at=T0 + timedelta(hours=1))
        await seed_run(session, RUN_C, [], started_at=T0 + timedelta(hours=2), ended_at=T0, reason=RunReason.DEATH)

        await run_service.fold_events(settings.world_id, [_strike(actor_factory())])

        assert (await _row(session_maker, RUN_B)).record != {}
        assert (await _row(session_maker, RUN_A)).record == {}
        assert (await _row(session_maker, RUN_C)).record == {}

    async def test_a_tie_on_start_goes_to_the_smaller_id_whatever_the_insert_order(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        """R10: routing, and so the rendered record, never depends on row order."""
        renders: list[str] = []
        for world, order in (("world:forward", ("a", "b")), ("world:backward", ("b", "a"))):
            for suffix in order:
                await seed_run(session, f"run:{suffix}:{world}", [actor_factory()], world=world, started_at=T0)

            await run_service.fold_events(world, [_strike(actor_factory()), _strike(actor_factory(), floor=2)])

            smaller = await _row(session_maker, f"run:a:{world}")
            assert (await _row(session_maker, f"run:b:{world}")).record == {}
            renders.append(render_record(smaller.record, deepest_floor=smaller.deepest_floor))

        assert renders[0] == renders[1]
        assert "strike: 2" in renders[0]

    async def test_with_no_open_run_a_fold_is_skipped(self, records: list[logging.LogRecord]) -> None:
        await run_service.fold_events(settings.world_id, [_strike("player:nobody")])

        [skipped] = logged_named(records, "run_fold_skipped")
        assert logged_text(skipped, "why") == "no_open_run"
        assert logged_number(skipped, "facts") == 1

    async def test_a_run_closed_between_routing_and_locking_is_skipped(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        real_route = run_service._route

        async def route_then_close(own: AsyncSession, world: str, bodies: set[str]) -> str | None:
            target = await real_route(own, world, bodies)
            assert target is not None
            async with session_maker() as other:
                await run_service.close_run(other, world, run_ended_payload(target))
            return target

        monkeypatch.setattr(run_service, "_route", route_then_close)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        [skipped] = logged_named(records, "run_fold_skipped")
        assert logged_text(skipped, "why") == "run_closed"
        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_an_empty_fold_opens_no_session(self, monkeypatch: pytest.MonkeyPatch) -> None:
        def refuse() -> None:
            msg = "no facts, no session"
            raise AssertionError(msg)

        monkeypatch.setattr(db_session, "async_session_maker", refuse)

        await run_service.fold_events(settings.world_id, [make_event(actor="enemy:husk:1")])


class TestFacts:
    async def test_a_persona_death_is_named_with_its_killers_label(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        document = await generate_floor(session, settings.world_id, FLOOR, seed_for_world(settings.world_id))
        persona = document.personas[0]
        await seed_run(session, RUN_A, [KILLER])

        await run_service.fold_death(settings.world_id, death(f"npc:{persona.id}"))

        killed = (await stored_record(session_maker, RUN_A))["floors"][str(FLOOR)]["killed"]
        assert killed == {persona.id: {"name": persona.name, "killers": ["player"]}}

    async def test_a_bravest_talked_down_and_then_killed_keeps_both_paths(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await floor_with_bravest(session, settings.world_id)
        await seed_run(session, RUN_A, [player])
        talked_down = make_event(
            actor=player,
            verb=Verb.PERSUADE,
            target=BRAVEST_ACTOR,
            ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=SocialBreakState.YIELD),
        )

        await run_service.fold_events(settings.world_id, [talked_down])
        await run_service.fold_death(
            settings.world_id, DeathPayload(actor=BRAVEST_ACTOR, floor=BRAVEST_FLOOR, killer=player, t_ms=1)
        )

        assert (await stored_record(session_maker, RUN_A))["bravest"] == {
            BRAVEST_EVENT_ID: {"floor": BRAVEST_FLOOR, "name": "Hesk", "paths": ["death", "yield"]}
        }
        assert (await _row(session_maker, RUN_A)).deepest_floor == BRAVEST_FLOOR

    async def test_a_player_death_folds_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])

        await run_service.fold_death(settings.world_id, death(player))

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_rite_is_folded_with_its_name_and_motif_and_no_build(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        rite_granter: RiteGranter,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])

        skill_id = await rite_granter(player, name="Answering Step")

        record = await stored_record(session_maker, RUN_A)
        assert record["rites"] == {skill_id: {"name": "Answering Step", "motif": "dodge_then_strike"}}
        assert "skill_json" not in json.dumps(record)
        assert "effects" not in json.dumps(record)

    async def test_a_rite_granted_after_the_run_closed_is_not_folded(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        rite_granter: RiteGranter,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], ended_at=T0, reason=RunReason.DEATH)

        await rite_granter(player)

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_rite_granted_to_anybody_but_a_player_is_not_folded(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], rite_granter: RiteGranter
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])

        await rite_granter("npc:persona:2:0")

        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_folds_in_either_order_store_the_same_record(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        events = [
            _strike(player),
            make_event(actor=player, verb=Verb.SOOTHE, ctx=make_ctx(floor=2, social_break=SocialBreakState.FOLLOW)),
        ]
        the_death = DeathPayload(actor="npc:persona:2:0", floor=2, killer=player, t_ms=1)
        folds: Sequence[Callable[[str], Awaitable[None]]] = (
            lambda world: run_service.fold_events(world, events[:1]),
            lambda world: run_service.fold_events(world, events[1:]),
            lambda world: run_service.fold_death(world, the_death),
        )

        stored: list[RunRecord] = []
        for world, order in (("world:one", folds), ("world:two", tuple(reversed(folds)))):
            await seed_run(session, f"run:{world}", [player], world=world)
            for fold in order:
                await fold(world)
            stored.append(await stored_record(session_maker, f"run:{world}"))

        assert stored[0] == stored[1]
        assert stored[0]["floors"]["2"]["killed"] == {"persona:2:0": {"name": None, "killers": ["player"]}}


async def _claims(session_maker: async_sessionmaker[AsyncSession], event_id: str) -> int:
    """How many committed ``IngestedEvent`` claims carry ``event_id``, read through a session of its own."""
    async with session_maker() as fresh:
        result = await fresh.execute(
            select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id) == event_id)
        )
        return int(result.scalar_one())


class TestTheFoldNeverTouchesTheHost:
    """R9: a fold runs in a session of its own, so the host's pending work is neither lost nor joined."""

    async def test_a_failing_fold_leaves_the_hosts_pending_claim_intact(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        records: list[logging.LogRecord],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        claim = IngestedEvent(event_id=f"event:{uuid4()}")
        session.add(claim)
        await _flush(session)

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(run_record, "apply", explode)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        [failed] = logged_named(records, "run_fold_failed")
        assert logged_text(failed, "run") == RUN_A
        assert logged_number(failed, "facts") == 1
        # Readable without a refresh: an expired instance would have to lazy-load, and fail.
        assert claim.event_id.startswith("event:")
        await session.commit()
        assert await _claims(session_maker, claim.event_id) == 1
        assert (await _row(session_maker, RUN_A)).record == {}

    async def test_a_fold_commits_on_its_own_and_survives_a_host_rollback(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player])
        claim = IngestedEvent(event_id=f"event:{uuid4()}")
        session.add(claim)
        await _flush(session)

        await run_service.fold_events(settings.world_id, [_strike(player)])

        folded = (await _row(session_maker, RUN_A)).record
        assert folded != {}
        await session.rollback()
        assert (await _row(session_maker, RUN_A)).record == folded
        assert await _claims(session_maker, claim.event_id) == 0


_HostState = tuple[
    bool, frozenset[int], frozenset[int], frozenset[int], frozenset[int], frozenset[tuple[int, frozenset[str]]]
]
"""``in_transaction()``, then the ids of the identity map, ``new``, ``dirty`` and ``deleted``, then each
identity-map instance's expired attributes."""


def _host_state(session: AsyncSession) -> _HostState:
    """Everything a helper could do to the host session, as one comparable snapshot.

    The project's ``AsyncSession`` stub declares ``in_transaction`` but hides the
    four collections, so only those go through ``cast(Any, ...)``.
    """
    host = cast(Any, session)
    instances = list(host.identity_map.values())
    return (
        session.in_transaction(),
        frozenset(id(instance) for instance in instances),
        frozenset(id(instance) for instance in host.new),
        frozenset(id(instance) for instance in host.dirty),
        frozenset(id(instance) for instance in host.deleted),
        frozenset((id(instance), frozenset(inspect(instance).expired_attributes)) for instance in instances),
    )


class _GenerationSpy:
    """Wraps ``floor_service.generate_floor`` and remembers the session each call was handed."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch, *, fail: bool = False) -> None:
        self.sessions: list[AsyncSession] = []
        real = floor_service.generate_floor

        async def spy(
            spied: AsyncSession, world: str, floor: int, seed: int, options: GenerationOptions | None = None
        ) -> Floor:
            self.sessions.append(spied)
            if fail:
                return await _no_floor()
            return await real(spied, world, floor, seed, options)

        monkeypatch.setattr(floor_service, "generate_floor", spy)


class TestTheFloorZeroNeverTouchesTheHost:
    """R21: floor 0 is built in a session of its own; the host is neither left in a transaction nor touched.

    Split in two because ``Session.add()`` autobegins: a host holding a pending
    claim is in a transaction by definition. Group (a) adds nothing and asserts
    the host is out of any transaction after the call; group (b) holds a pending
    claim and asserts the host is the same before and after the helper.
    """

    async def test_a_death_close_leaves_the_host_out_of_any_transaction(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        run = await seed_run(session, RUN_A, [KILLER])
        spy = _GenerationSpy(monkeypatch)

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert session.in_transaction() is False
        assert spy.sessions
        assert all(handed is not session for handed in spy.sessions)
        assert not inspect(run).expired_attributes

    async def test_a_replay_heal_leaves_the_host_out_of_any_transaction(
        self, session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        spy = _GenerationSpy(monkeypatch)

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert session.in_transaction() is False
        assert spy.sessions
        assert all(handed is not session for handed in spy.sessions)

    async def test_a_failing_floor_zero_leaves_the_host_out_of_any_transaction(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        spy = _GenerationSpy(monkeypatch, fail=True)

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert outcome.closed is True
        assert session.in_transaction() is False
        assert spy.sessions
        assert (await _row(session_maker, RUN_A)).ended_at is not None
        assert await _rotation(session_maker) == 1

    @staticmethod
    def _hold_a_claim_around_the_helper(
        session: AsyncSession, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[list[IngestedEvent], list[tuple[_HostState, _HostState]]]:
        """Wrap ``_open_floor_zero``: add a pending claim to the host, snapshot, run the real helper, snapshot.

        The snapshots surround the helper, never ``close_run``: ``close_run``
        commits the host itself before the helper runs.
        """
        claims: list[IngestedEvent] = []
        snapshots: list[tuple[_HostState, _HostState]] = []
        real = run_service._open_floor_zero

        async def spy(world: str, run: str, rotation: int | None) -> None:
            claim = IngestedEvent(event_id=f"event:{uuid4()}")
            session.add(claim)
            claims.append(claim)
            before = _host_state(session)
            await real(world, run, rotation)
            snapshots.append((before, _host_state(session)))

        monkeypatch.setattr(run_service, "_open_floor_zero", spy)
        return claims, snapshots

    async def _assert_untouched(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        claims: list[IngestedEvent],
        snapshots: list[tuple[_HostState, _HostState]],
    ) -> None:
        [claim] = claims
        [(before, after)] = snapshots
        assert before == after
        assert before[0] is True
        assert after[0] is True
        assert claim in cast(Any, session).new
        await session.commit()
        assert await _claims(session_maker, claim.event_id) == 1

    async def test_a_death_close_leaves_a_pending_claim_untouched(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        claims, snapshots = self._hold_a_claim_around_the_helper(session, monkeypatch)

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        await self._assert_untouched(session, session_maker, claims, snapshots)

    async def test_a_replay_heal_leaves_a_pending_claim_untouched(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))
        claims, snapshots = self._hold_a_claim_around_the_helper(session, monkeypatch)

        await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        await self._assert_untouched(session, session_maker, claims, snapshots)

    async def test_a_failing_floor_zero_leaves_a_pending_claim_untouched(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await seed_run(session, RUN_A, [KILLER])
        monkeypatch.setattr(floor_service, "generate_floor", _no_floor)
        claims, snapshots = self._hold_a_claim_around_the_helper(session, monkeypatch)

        outcome = await run_service.close_run(session, WORLD, run_ended_payload(RUN_A))

        assert outcome.closed is True
        await self._assert_untouched(session, session_maker, claims, snapshots)
        assert (await _row(session_maker, RUN_A)).ended_at is not None
        assert await _rotation(session_maker) == 1


class TestOpenRunForActor:
    """The run a frame that names none belongs to (#283).

    RFC 0010 D-RUN.

    Found by world and actor through ``_route``, with one refusal: a newer open
    run that names no bodies makes the answer ambiguous (R4), because ``_route``
    alone would hand back a stale run the new descent has already left.
    """

    async def test_the_actors_open_run_is_found(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_a_newer_run_naming_the_body_beats_a_stale_one(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [player], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_B

    async def test_an_older_run_holding_the_body_beats_a_newer_run_holding_others(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player, other = actor_factory(), actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [other], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_a_newer_run_naming_no_bodies_makes_the_actors_run_ambiguous(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """R4: the stale run holds the body, but the newer descent may be the actor's, so name neither."""
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_an_older_run_naming_no_bodies_is_ignored(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [], started_at=T0)
        await seed_run(session, RUN_B, [player], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_B

    async def test_a_body_in_no_run_takes_the_newest_open_run(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """R5: an actor id that changed across a reconnect lands where ``_route`` lands any fold."""
        await seed_run(session, RUN_A, [actor_factory()], started_at=T0)
        await seed_run(session, RUN_B, [actor_factory()], started_at=T0 + timedelta(hours=1))

        assert await run_service.open_run_for_actor(session, settings.world_id, actor_factory()) == RUN_B

    async def test_a_closed_run_is_never_found(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0, ended_at=T0, reason=RunReason.DEATH)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_a_closed_bodyless_run_does_not_make_an_older_open_one_ambiguous(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)
        await seed_run(session, RUN_B, [], started_at=T0 + timedelta(hours=1), ended_at=T0, reason=RunReason.DEATH)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) == RUN_A

    async def test_another_worlds_run_is_never_found(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], world="world:other", started_at=T0)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None

    async def test_with_no_open_run_it_is_none(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        assert await run_service.open_run_for_actor(session, settings.world_id, actor_factory()) is None

    async def test_a_run_closed_between_the_two_reads_is_none(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``_route`` named RUN_B, but by the walk it is no longer open: say nothing rather than name a ghost."""
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0)

        async def routed_to_a_run_that_has_since_closed(_own: AsyncSession, _world: str, _bodies: set[str]) -> str:
            return RUN_B

        monkeypatch.setattr(run_service, "_route", routed_to_a_run_that_has_since_closed)

        assert await run_service.open_run_for_actor(session, settings.world_id, player) is None


async def test_get_run_reads_one_row(session: AsyncSession, actor_factory: Callable[[], str]) -> None:
    player = actor_factory()
    await seed_run(session, RUN_A, [player])

    row = await run_service.get_run(session, settings.world_id, RUN_A)

    assert row is not None
    assert row.actors == [player]
    assert await run_service.get_run(session, settings.world_id, RUN_B) is None


class TestDeepestFloorForActor:
    """The held cap's floor (RFC 0017 A4): the open run's ``deepest_floor``, else 0."""

    async def test_the_open_runs_deepest_floor(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0, deepest_floor=17)

        assert await run_service.deepest_floor_for_actor(session, settings.world_id, player) == 17

    async def test_an_ambiguous_run_gives_zero(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        player = actor_factory()
        await seed_run(session, RUN_A, [player], started_at=T0, deepest_floor=17)
        await seed_run(session, RUN_B, [], started_at=T0 + timedelta(hours=1), deepest_floor=4)

        assert await run_service.deepest_floor_for_actor(session, settings.world_id, player) == 0

    async def test_no_run_gives_zero(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        assert await run_service.deepest_floor_for_actor(session, settings.world_id, actor_factory()) == 0
