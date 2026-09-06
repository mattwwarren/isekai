"""Motif sliding windows survive a restart (issue #44), against real Postgres.

``motif_tracker_state`` carries how close an actor is to a crossing; it says
nothing about the events still sitting in the engine's window. A restart
between a dodge and its strike therefore lost the dodge, and the strike alone
could not match backwards. This suite covers the table that closes that gap:
one row per actor holding the events inside the largest ``window_ms`` any
shipped motif declares.

Tests drive the service through ``MotifEngine.ingest_batch`` rather than
calling ``write_through`` directly, because ``write_through`` no longer commits
on its own -- the engine owns the one shared transaction that stages both
tables. The single exception is the no-op test, which has nothing to commit
either way.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable, Generator
from dataclasses import dataclass

import pytest
from sqlalchemy import event, func, select
from sqlalchemy.engine import Connection
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.services import actor_window_service, motif_tracker_service
from isekai_oracle.tests.helpers.events import make_ctx, make_event

WINDOW_TABLE = "actor_event_window"
FOR_UPDATE_MARKER = "FOR UPDATE"

DODGE_STRIKE = "dodge_then_strike"
DODGE_STRIKE_THRESHOLD = 12.0
# One decay step short of the threshold, so the split pair's hit is the only
# thing between this actor and a crossing. Seeding the score straight into the
# row keeps the test about the window, not about replaying eleven pairs.
NEARLY_CROSSED = 11.5
GAP_MS = 300

# Every shipped motif's window fits inside ``deceive_after_soothe``'s 12s, so an
# event this far past the newest one is outside all of them.
BEYOND_EVERY_WINDOW_MS = 20_000


@dataclass(slots=True)
class WindowLockCounter:
    """How many row locks were taken against ``actor_event_window``."""

    count: int = 0


@pytest.fixture
def count_window_locks(engine: AsyncEngine) -> Generator[WindowLockCounter]:
    """Table-scoped, unlike ``count_for_update_statements``.

    The shared counter counts every ``FOR UPDATE`` on the engine, which in a
    batch that also writes ``motif_tracker_state`` cannot tell the two tables
    apart. "One write per actor per batch" is a claim about this table alone.
    """
    counter = WindowLockCounter()

    def _on_execute(
        _conn: Connection,
        _cursor: object,
        statement: str,
        _parameters: object,
        _context: object,
        _executemany: bool,
    ) -> None:
        upper = statement.upper()
        if FOR_UPDATE_MARKER in upper and WINDOW_TABLE.upper() in upper:
            counter.count += 1

    event.listen(engine.sync_engine, "before_cursor_execute", _on_execute)
    yield counter
    event.remove(engine.sync_engine, "before_cursor_execute", _on_execute)


def _dodge_strike_motifs() -> list[CompiledMotif]:
    """Only ``dodge_then_strike``, the ticket's literal acceptance scenario."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == DODGE_STRIKE]


def _crouch(actor: str, t_ms: int) -> Event:
    """A verb no shipped motif matches, so only the window table is touched."""
    return make_event(actor=actor, verb=Verb.CROUCH, t_ms=t_ms)


def _intimidate(actor: str, t_ms: int) -> Event:
    return make_event(actor=actor, verb=Verb.INTIMIDATE, t_ms=t_ms, ctx=make_ctx(enemies_in_range=3))


async def _window_row(session: AsyncSession, actor: str) -> ActorEventWindow | None:
    result = await session.execute(select(ActorEventWindow).where(col(ActorEventWindow.actor) == actor))
    row: ActorEventWindow | None = result.scalar_one_or_none()
    return row


async def _row_count(session: AsyncSession) -> int:
    result = await session.execute(select(func.count()).select_from(ActorEventWindow))
    count: int = result.scalar_one()
    return count


async def _seed_tracker_row(session: AsyncSession, actor: str, score: float) -> None:
    session.add(MotifTrackerState(actor=actor, motif_id=DODGE_STRIKE, score=score, last_hit_t=0, crossed=False))
    await session.commit()


class TestWriteThroughOnEveryIngestedEvent:
    @pytest.mark.asyncio
    async def test_first_event_creates_the_row(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        ingested = _crouch(actor, 0)

        await engine.ingest_batch(session, [ingested])

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [ingested.id]

    @pytest.mark.asyncio
    async def test_a_non_hit_event_still_updates_the_window(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The window's trigger is "the actor appeared", not "the actor scored".

        ``motif_tracker_service`` writes only pairs that hit, because a score
        that merely decayed is not news. A window is the opposite: the event
        that hits nothing today is the earlier step some later event will match
        backwards to.
        """
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())

        await engine.ingest_batch(session, [_crouch(actor, 0)])

        tracker_rows = await session.execute(select(func.count()).select_from(MotifTrackerState))
        assert tracker_rows.scalar_one() == 0
        assert await _row_count(session) == 1

    @pytest.mark.asyncio
    async def test_second_event_appends_to_the_same_actors_row(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        first, second = _crouch(actor, 0), _crouch(actor, 500)

        await engine.ingest_batch(session, [first])
        await engine.ingest_batch(session, [second])

        assert await _row_count(session) == 1
        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [first.id, second.id]


class TestOneWritePerActorPerBatch:
    @pytest.mark.asyncio
    async def test_multiple_events_for_one_actor_in_one_batch_write_once(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_window_locks: WindowLockCounter,
    ) -> None:
        """The ticket's literal acceptance line: no more than one write per actor per batch."""
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, index * 100) for index in range(5)]

        await engine.ingest_batch(session, events)

        assert count_window_locks.count == 1
        row = await _window_row(session, actor)
        assert row is not None
        assert len(row.events) == len(events)

    @pytest.mark.asyncio
    async def test_events_for_two_actors_in_one_batch_write_twice(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_window_locks: WindowLockCounter,
    ) -> None:
        actor, other = actor_factory(), actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, 0), _crouch(other, 100), _crouch(actor, 200)]

        await engine.ingest_batch(session, events)

        assert count_window_locks.count == 2
        assert await _row_count(session) == 2


class TestTrimOnWrite:
    @pytest.mark.asyncio
    async def test_events_older_than_the_largest_window_ms_are_dropped_on_write(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The row is a bounded window, not an event log; nothing outside every motif survives."""
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        stale, fresh = _crouch(actor, 0), _crouch(actor, BEYOND_EVERY_WINDOW_MS)

        await engine.ingest_batch(session, [stale])
        await engine.ingest_batch(session, [fresh])

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [fresh.id]


class TestLoadAll:
    @pytest.mark.asyncio
    async def test_load_all_round_trips_the_persisted_events(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, 0), _crouch(actor, 500)]

        await engine.ingest_batch(session, events)

        assert await actor_window_service.load_all(session) == {actor: events}

    @pytest.mark.asyncio
    async def test_an_empty_table_loads_empty(self, session: AsyncSession) -> None:
        assert await actor_window_service.load_all(session) == {}

    @pytest.mark.asyncio
    async def test_write_through_with_no_windows_is_a_no_op(self, session: AsyncSession) -> None:
        await actor_window_service.write_through(session, {})

        assert await _row_count(session) == 0

    @pytest.mark.asyncio
    async def test_an_empty_batch_writes_nothing_and_logs_nothing(
        self, session: AsyncSession, caplog: pytest.LogCaptureFixture
    ) -> None:
        """No actor appeared, so there is no window to write and nothing to announce."""
        engine = MotifEngine(load_shipped_motifs())

        with caplog.at_level(logging.INFO, logger="isekai_oracle.services.actor_window_service"):
            assert await engine.ingest_batch(session, []) == []

        assert [record for record in caplog.records if record.message == "actor_window_persisted"] == []
        assert await _row_count(session) == 0

    @pytest.mark.asyncio
    async def test_write_through_logs_once_per_batch(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        caplog: pytest.LogCaptureFixture,
    ) -> None:
        """One line per batch, after the shared commit -- never one per event."""
        actor, other = actor_factory(), actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, 0), _crouch(other, 100), _crouch(actor, 200)]

        with caplog.at_level(logging.INFO, logger="isekai_oracle.services.actor_window_service"):
            await engine.ingest_batch(session, events)

        records = [record for record in caplog.records if record.message == "actor_window_persisted"]
        assert len(records) == 1
        assert records[0].actor == sorted([actor, other])  # type: ignore[attr-defined]
        assert records[0].rows == 2  # type: ignore[attr-defined]


class TestLockDiscipline:
    @pytest.mark.asyncio
    async def test_reversed_actor_order_batches_do_not_deadlock(
        self,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        """Two batches touching the same actors in reversed order must not hit 55P03.

        ``_lock_rows`` sorts internally, so both callers agree on lock order
        regardless of the order their own events arrived in -- the same
        reasoning ``test_motif_tracker_service.py::TestLockDiscipline`` proves
        for ``motif_tracker_state``.
        """
        actor_a, actor_b = sorted([actor_factory(), actor_factory()])
        engine_1 = MotifEngine(load_shipped_motifs())
        engine_2 = MotifEngine(load_shipped_motifs())
        batch_1 = [_crouch(actor_a, 0), _crouch(actor_b, 100)]
        batch_2 = [_crouch(actor_b, 0), _crouch(actor_a, 100)]

        async with session_maker() as session_1, session_maker() as session_2:
            await asyncio.gather(
                engine_1.ingest_batch(session_1, batch_1),
                engine_2.ingest_batch(session_2, batch_2),
            )

        async with session_maker() as verify_session:
            assert await _window_row(verify_session, actor_a) is not None
            assert await _window_row(verify_session, actor_b) is not None

    @pytest.mark.asyncio
    async def test_a_batch_touching_both_tables_takes_them_in_lock_order(
        self,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        """``motif_tracker_state`` (rank 3) before ``actor_event_window`` (rank 4).

        Both writes now share one transaction, so their locks are genuinely
        held concurrently and the rank in ``db/LOCK_ORDER.md`` is load-bearing
        rather than future-proofing.
        """
        actor_a, actor_b = sorted([actor_factory(), actor_factory()])
        engine_1 = MotifEngine(load_shipped_motifs())
        engine_2 = MotifEngine(load_shipped_motifs())
        batch_1 = [_intimidate(actor_a, 0), _intimidate(actor_b, 1000)]
        batch_2 = [_intimidate(actor_b, 0), _intimidate(actor_a, 1000)]

        async with session_maker() as session_1, session_maker() as session_2:
            await asyncio.gather(
                engine_1.ingest_batch(session_1, batch_1),
                engine_2.ingest_batch(session_2, batch_2),
            )

        async with session_maker() as verify_session:
            assert await _window_row(verify_session, actor_a) is not None
            assert await _window_row(verify_session, actor_b) is not None


class TestFullRestartAcceptance:
    @pytest.mark.asyncio
    async def test_kill_between_dodge_and_strike_then_restart_crosses_identically(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The ticket's acceptance criterion, end to end through Postgres."""
        actor = actor_factory()
        await _seed_tracker_row(session, actor, NEARLY_CROSSED)
        dodge = make_event(actor=actor, verb=Verb.DODGE, t_ms=0)
        strike = make_event(actor=actor, verb=Verb.STRIKE, t_ms=GAP_MS)

        before_restart = MotifEngine(_dodge_strike_motifs())
        before_restart.seed(await motif_tracker_service.load_all(session))
        assert await before_restart.ingest_batch(session, [dodge]) == []

        after_restart = MotifEngine(_dodge_strike_motifs())
        after_restart.seed(await motif_tracker_service.load_all(session))
        after_restart.seed_windows(await actor_window_service.load_all(session))
        crossings = await after_restart.ingest_batch(session, [strike])

        assert len(crossings) == 1
        assert (crossings[0].actor, crossings[0].motif_id) == (actor, DODGE_STRIKE)
        assert crossings[0].event_ids == (dodge.id, strike.id)
        assert crossings[0].score >= DODGE_STRIKE_THRESHOLD

    @pytest.mark.asyncio
    async def test_without_window_seed_the_split_pair_never_crosses(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Negative control: tracker-only reload is exactly the behaviour #44 fixes."""
        actor = actor_factory()
        await _seed_tracker_row(session, actor, NEARLY_CROSSED)
        dodge = make_event(actor=actor, verb=Verb.DODGE, t_ms=0)
        strike = make_event(actor=actor, verb=Verb.STRIKE, t_ms=GAP_MS)

        before_restart = MotifEngine(_dodge_strike_motifs())
        before_restart.seed(await motif_tracker_service.load_all(session))
        await before_restart.ingest_batch(session, [dodge])

        after_restart = MotifEngine(_dodge_strike_motifs())
        after_restart.seed(await motif_tracker_service.load_all(session))
        crossings = await after_restart.ingest_batch(session, [strike])

        assert crossings == []
