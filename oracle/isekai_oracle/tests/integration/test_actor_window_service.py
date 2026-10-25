"""Motif sliding windows survive a restart (issue #44), against real Postgres.

``motif_tracker_state`` carries how close an actor is to a crossing; it says
nothing about the events still sitting in the engine's window. A restart
between a dodge and its strike therefore lost the dodge, and the strike alone
could not match backwards. This suite covers the table that closes that gap:
one row per actor holding the events inside the largest window in turns any
loaded motif derives, each body's events counted back from that body's own
newest turn (#442).

Tests drive the service through ``MotifEngine.ingest_batch`` rather than
calling ``write_through`` directly, because ``write_through`` no longer commits
on its own -- the engine owns the one shared transaction that stages both
tables. The single exception is the no-op test, which has nothing to commit
either way.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable
from uuid import uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.models.actor_event_window import ActorEventWindow
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.window import MINING_WINDOW_EVENTS
from isekai_oracle.services import actor_window_service, motif_tracker_service
from isekai_oracle.tests.helpers.db_barriers import StatementGate
from isekai_oracle.tests.helpers.events import interval_ticks, make_ctx, make_event
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter

DODGE_STRIKE = "dodge_then_strike"
DODGE_STRIKE_THRESHOLD = 12.0
# One decay step short of the threshold, so the split pair's hit is the only
# thing between this actor and a crossing. Seeding the score straight into the
# row keeps the test about the window, not about replaying eleven pairs.
NEARLY_CROSSED = 11.5
GAP_MS = 300

# Every shipped motif's derived window fits inside ``deceive_after_soothe``'s
# nine turns (#442), so an event one turn further back is outside all of them.
WIDEST_WINDOW_TURNS = 9


def _dodge_strike_motifs() -> list[CompiledMotif]:
    """Only ``dodge_then_strike``, the ticket's literal acceptance scenario."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == DODGE_STRIKE]


def _crouch(actor: str, t_ticks: int, actor_turn: int = 0, **overrides: object) -> Event:
    """A verb no shipped motif matches, so only the window table is touched."""
    return make_event(actor=actor, verb=Verb.CROUCH, t_ticks=t_ticks, actor_turn=actor_turn, **overrides)


def _unstamped_crouch(actor: str, t_ticks: int) -> Event:
    """A crouch written before ``actor_turn`` existed: unknown history (D-WALL)."""
    event = _crouch(actor, t_ticks)
    return Event.model_validate(event.model_dump(mode="json", exclude={"actor_turn"}))


def _turn_crouch(actor: str, turn: int, **overrides: object) -> Event:
    """A crouch on the body's own ``turn``, stamped where that turn falls at speed 1.0 unless overridden."""
    stamp = {"actor": actor, "verb": Verb.CROUCH, "actor_turn": turn, "t_ticks": turn * interval_ticks(1.0)}
    return make_event(**{**stamp, **overrides})


def _intimidate(actor: str, t_ticks: int) -> Event:
    return make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=t_ticks, ctx=make_ctx(enemies_in_range=3))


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
        count_actor_event_window_locks: ForUpdateCounter,
    ) -> None:
        """The ticket's literal acceptance line: no more than one write per actor per batch."""
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, index * 100) for index in range(5)]

        await engine.ingest_batch(session, events)

        assert count_actor_event_window_locks.count == 1
        row = await _window_row(session, actor)
        assert row is not None
        assert len(row.events) == len(events)

    @pytest.mark.asyncio
    async def test_events_for_two_actors_in_one_batch_write_twice(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_actor_event_window_locks: ForUpdateCounter,
    ) -> None:
        actor, other = actor_factory(), actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        events = [_crouch(actor, 0), _crouch(other, 100), _crouch(actor, 200)]

        await engine.ingest_batch(session, events)

        assert count_actor_event_window_locks.count == 2
        assert await _row_count(session) == 2


class TestTrimOnWrite:
    @pytest.mark.asyncio
    async def test_events_older_than_the_largest_window_in_turns_are_dropped_on_write(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The row is a bounded window, not an event log; nothing outside every motif survives.

        A hostile body, so the plain turn trim shows: a mineable body's row also
        keeps the mining floor (#773, ``TestMiningFloorOnWrite``).
        """
        actor = f"enemy:{uuid4()}"
        engine = MotifEngine(load_shipped_motifs())
        stale, fresh = _turn_crouch(actor, 0), _turn_crouch(actor, WIDEST_WINDOW_TURNS + 1)

        await engine.ingest_batch(session, [stale])
        await engine.ingest_batch(session, [fresh])

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [fresh.id]

    @pytest.mark.asyncio
    async def test_an_event_exactly_the_largest_window_back_is_kept_on_write(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        oldest, newest = _turn_crouch(actor, 0), _turn_crouch(actor, WIDEST_WINDOW_TURNS)

        await engine.ingest_batch(session, [oldest])
        await engine.ingest_batch(session, [newest])

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [oldest.id, newest.id]

    @pytest.mark.asyncio
    async def test_events_far_apart_on_the_clock_but_one_turn_apart_are_both_kept(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A slow body's turn can be any number of ticks; the window counts the turn."""
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        earlier, later = _crouch(actor, 0, actor_turn=0), _crouch(actor, 1_000_000, actor_turn=1)

        await engine.ingest_batch(session, [earlier])
        await engine.ingest_batch(session, [later])

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [earlier.id, later.id]

    @pytest.mark.asyncio
    async def test_an_unstamped_event_is_kept_until_its_body_logs_a_stamped_one(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Unknown history no matcher can use (D-WALL) ends the backwards walk.

        A hostile body, so the mining floor does not keep the older legacy event (#773).
        """
        actor = f"enemy:{uuid4()}"
        engine = MotifEngine(load_shipped_motifs())
        legacy = [_unstamped_crouch(actor, 0), _unstamped_crouch(actor, 100)]
        stamped = _crouch(actor, 200, actor_turn=0)

        await engine.ingest_batch(session, legacy)
        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [legacy[-1].id]

        await engine.ingest_batch(session, [stamped])
        await session.refresh(row)
        assert [doc["id"] for doc in row.events] == [legacy[-1].id, stamped.id]

    @pytest.mark.asyncio
    async def test_a_watched_bodys_events_are_trimmed_against_that_bodys_own_turns(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """An observer's row holds another body's events (D-NPC); each body's turns count separately.

        The watcher is an NPC: only an NPC folds an event it merely watched (#773).
        """
        watcher, actor = f"npc:persona:{uuid4()}", actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        own = _crouch(watcher, 0, actor_turn=0)
        watched = [
            _turn_crouch(actor, turn, t_ticks=100 + turn, observers=[watcher])
            for turn in (0, WIDEST_WINDOW_TURNS // 2, WIDEST_WINDOW_TURNS + 1)
        ]

        await engine.ingest_batch(session, [own, *watched])

        row = await _window_row(session, watcher)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [own.id, watched[1].id, watched[2].id]


class TestMiningFloorOnWrite:
    """A mineable body's row keeps its newest ``MINING_WINDOW_EVENTS`` own events (#773).

    The miner reads only an actor's own events and needs forty of them, which
    nine turns could never hold. The write-through re-trims the merge of two
    workers' views, so it has to apply the same floor the engine does or the
    row would drop what the engine kept.
    """

    @staticmethod
    async def _ingest_sixty_turns_on_two_engines(session: AsyncSession, actor: str) -> list[Event]:
        events = [_turn_crouch(actor, turn) for turn in range(60)]
        await MotifEngine(load_shipped_motifs()).ingest_batch(session, events[:30])
        await MotifEngine(load_shipped_motifs()).ingest_batch(session, events[30:])
        return events

    @pytest.mark.asyncio
    async def test_a_players_row_keeps_its_newest_forty_own_events_through_the_merge(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        events = await self._ingest_sixty_turns_on_two_engines(session, actor)

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [event.id for event in events[-MINING_WINDOW_EVENTS:]]

    @pytest.mark.asyncio
    async def test_a_hostile_row_is_not_extended(self, session: AsyncSession) -> None:
        actor = f"enemy:{uuid4()}"

        events = await self._ingest_sixty_turns_on_two_engines(session, actor)

        row = await _window_row(session, actor)
        assert row is not None
        assert [doc["id"] for doc in row.events] == [event.id for event in events[-(WIDEST_WINDOW_TURNS + 1) :]]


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
        await actor_window_service.write_through(session, {}, max_window_turns=0)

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

    @pytest.mark.asyncio
    async def test_two_engines_racing_on_the_same_actor_merge_not_lose_events(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """Data Safety + Product Manager Reviewer (issue #44 cycle-3 fix): the row lock
        alone does not protect against a lost update -- write_through must merge
        against the row's current state, not overwrite it, because each worker in
        this repo's documented multi-worker/replica topology runs an independent
        MotifEngine with its own in-memory view of an actor's window.

        A warm-up write creates the row first, so neither session blocks on
        INSERT ... ON CONFLICT and the only contention left is the lock under
        test. The barrier holds session 1's write open until session 2's lock
        SELECT is in flight, so the two genuinely overlap rather than merely
        being launched together. Revert the merge in write_through and this test
        reports only the later writer's single event instead of all three.
        """
        actor = actor_factory()
        warmup_engine = MotifEngine(load_shipped_motifs())
        async with session_maker() as warmup_session:
            warmup_event = _crouch(actor, 0)
            await warmup_engine.ingest_batch(warmup_session, [warmup_event])

        engine_1 = MotifEngine(load_shipped_motifs())
        engine_2 = MotifEngine(load_shipped_motifs())
        event_1 = _crouch(actor, 100)
        event_2 = _crouch(actor, 200)

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains="SELECT actor_event_window")
            lock_rows = actor_window_service._lock_rows

            async def _gated_lock_rows(session: AsyncSession, actors: list[str]) -> dict[str, ActorEventWindow]:
                rows = await lock_rows(session, actors)
                if session is session_1:
                    await fired.wait()
                return rows

            monkeypatch.setattr(actor_window_service, "_lock_rows", _gated_lock_rows)
            try:
                await asyncio.wait_for(
                    asyncio.gather(
                        engine_1.ingest_batch(session_1, [event_1]),
                        engine_2.ingest_batch(session_2, [event_2]),
                    ),
                    timeout=10.0,
                )
            finally:
                gate.remove_all()

        async with session_maker() as verify_session:
            row = await _window_row(verify_session, actor)

        assert row is not None
        assert {doc["id"] for doc in row.events} == {warmup_event.id, event_1.id, event_2.id}


class TestFullRestartAcceptance:
    @pytest.mark.asyncio
    async def test_kill_between_dodge_and_strike_then_restart_crosses_identically(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The ticket's acceptance criterion, end to end through Postgres."""
        actor = actor_factory()
        await _seed_tracker_row(session, actor, NEARLY_CROSSED)
        dodge = make_event(actor=actor, verb=Verb.DODGE, t_ticks=0)
        strike = make_event(actor=actor, verb=Verb.STRIKE, t_ticks=GAP_MS)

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
        dodge = make_event(actor=actor, verb=Verb.DODGE, t_ticks=0)
        strike = make_event(actor=actor, verb=Verb.STRIKE, t_ticks=GAP_MS)

        before_restart = MotifEngine(_dodge_strike_motifs())
        before_restart.seed(await motif_tracker_service.load_all(session))
        await before_restart.ingest_batch(session, [dodge])

        after_restart = MotifEngine(_dodge_strike_motifs())
        after_restart.seed(await motif_tracker_service.load_all(session))
        crossings = await after_restart.ingest_batch(session, [strike])

        assert crossings == []
