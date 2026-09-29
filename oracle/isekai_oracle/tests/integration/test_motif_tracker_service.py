"""Motif tracker state survives a restart (issue #33), against real Postgres.

The in-memory ``MotifTracker`` stays the hot cache; every batch that scores a
hit writes the touched pairs through under the same ``SELECT ... FOR UPDATE``
discipline ``credit_service`` uses for ``verb_proficiency``. The row lock and
the reload both need a real database, so none of this can live in
``tests/unit``.
"""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine, replay
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing, MotifTracker
from isekai_oracle.services import actor_window_service
from isekai_oracle.services.motif_tracker_service import highest_crossed, load_all, top_scored, write_through
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.integration.conftest import ForUpdateCounter

CROWD = "crowd_intimidate"
CROWD_THRESHOLD = 6.0
HITS_TO_CROSS = 7
STEP_MS = 1000
LONG_GAP_MS = 400_000

REPLAY_FIXTURE_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "motif_replay"
# The recorded stream's first eighteen events are nine parry/strike pairs for
# ``parry_then_strike`` (a sequence motif); the rest are the intimidate run
# that crosses ``crowd_intimidate``. The split lands between the fourth and
# fifth pair (after ``a-strike-3``, before ``a-parry-4``) -- inside the
# sequence run, but between two of its completed hits rather than inside one.
#
# Historical: this index was chosen because a split carrying no pending step
# was the only kind the tracker's score alone could survive. Issue #44 closed
# that gap by persisting the sliding window too, so a split *inside* a pair is
# now recoverable as well -- ``REPLAY_SPLIT_INSIDE_PAIR`` below exercises it.
# This split is kept as the narrower case: it still proves the persisted score
# is sufficient on its own when no step is in flight.
REPLAY_SPLIT = 8
# After ``a-parry-4``, before its matching ``a-strike-4``: a step is in flight
# across the restart, so only the reloaded window can complete the pair.
REPLAY_SPLIT_INSIDE_PAIR = 9


def _crowd_motifs() -> list[CompiledMotif]:
    """Only ``crowd_intimidate``, so hit counts and lock counts are unambiguous."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == CROWD]


def _intimidate(actor: str, t_ticks: int) -> Event:
    return make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=t_ticks, ctx=make_ctx(enemies_in_range=3))


def _crossing_run(actor: str) -> list[Event]:
    """Enough intimidate events to take ``crowd_intimidate`` over its threshold."""
    return [_intimidate(actor, index * STEP_MS) for index in range(HITS_TO_CROSS)]


def _replay_events() -> list[Event]:
    raw: list[dict[str, Any]] = json.loads((REPLAY_FIXTURE_DIR / "events.json").read_text())
    events = [Event.model_validate(doc) for doc in raw]
    return sorted(events, key=lambda item: (item.t_ticks, item.id))


async def _row(session: AsyncSession, actor: str, motif_id: str) -> MotifTrackerState | None:
    result = await session.execute(
        select(MotifTrackerState).where(
            col(MotifTrackerState.actor) == actor,
            col(MotifTrackerState.motif_id) == motif_id,
        )
    )
    row: MotifTrackerState | None = result.scalar_one_or_none()
    return row


async def _row_count(session: AsyncSession) -> int:
    result = await session.execute(select(func.count()).select_from(MotifTrackerState))
    count: int = result.scalar_one()
    return count


class TestWriteThroughOnEveryHit:
    @pytest.mark.asyncio
    async def test_first_hit_creates_the_row(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        actor = actor_factory()
        engine = MotifEngine(_crowd_motifs())

        await engine.ingest_batch(session, [_intimidate(actor, 0)])

        row = await _row(session, actor, CROWD)
        assert row is not None
        assert row.score == pytest.approx(1.0)
        assert row.last_hit_t == 0
        assert row.crossed is False

    @pytest.mark.asyncio
    async def test_second_hit_updates_the_same_row(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(_crowd_motifs())

        await engine.ingest_batch(session, [_intimidate(actor, 0)])
        await engine.ingest_batch(session, [_intimidate(actor, STEP_MS)])

        assert await _row_count(session) == 1
        row = await _row(session, actor, CROWD)
        assert row is not None
        assert row.score > 1.0
        assert row.last_hit_t == STEP_MS

    @pytest.mark.asyncio
    async def test_load_all_reads_back_exactly_what_the_row_holds(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(_crowd_motifs())

        await engine.ingest_batch(session, _crossing_run(actor))

        row = await _row(session, actor, CROWD)
        assert row is not None
        assert await load_all(session) == {(actor, CROWD): (row.score, row.last_hit_t, row.crossed)}

    @pytest.mark.asyncio
    async def test_a_crossing_persists_crossed_true(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        engine = MotifEngine(_crowd_motifs())

        crossings = await engine.ingest_batch(session, _crossing_run(actor))

        assert len(crossings) == 1
        row = await _row(session, actor, CROWD)
        assert row is not None
        assert row.crossed is True
        assert row.score >= CROWD_THRESHOLD

    @pytest.mark.asyncio
    async def test_a_tick_that_rearms_crossed_persists_crossed_false(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The boolean flips are write-through too, not just the score."""
        actor = actor_factory()
        engine = MotifEngine(_crowd_motifs())

        await engine.ingest_batch(session, _crossing_run(actor))
        crossed_row = await _row(session, actor, CROWD)
        assert crossed_row is not None
        assert crossed_row.crossed is True

        await engine.ingest_batch(session, [_intimidate(actor, LONG_GAP_MS)])

        rearmed_row = await _row(session, actor, CROWD)
        assert rearmed_row is not None
        assert rearmed_row.crossed is False
        assert rearmed_row.score < CROWD_THRESHOLD

    @pytest.mark.asyncio
    async def test_write_through_logs_once_per_batch(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        caplog: pytest.LogCaptureFixture,
    ) -> None:
        """One log line per batch, never one per hit -- mirrors A1's ``proficiency_ingested``."""
        actor = actor_factory()
        other = actor_factory()
        engine = MotifEngine(_crowd_motifs())
        events = sorted(
            [*_crossing_run(actor), *_crossing_run(other)],
            key=lambda item: (item.t_ticks, item.id),
        )

        with caplog.at_level(logging.INFO, logger="isekai_oracle.services.motif_tracker_service"):
            await engine.ingest_batch(session, events)

        records = [record for record in caplog.records if record.message == "motif_tracker_persisted"]
        assert len(records) == 1
        assert records[0].actor == sorted([actor, other])  # type: ignore[attr-defined]
        assert records[0].motifs == [CROWD]  # type: ignore[attr-defined]
        assert records[0].rows == 2  # type: ignore[attr-defined]


class TestNoWriteOnNonHitEvents:
    @pytest.mark.asyncio
    async def test_an_event_matching_no_motif_writes_nothing(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_for_update_statements: ForUpdateCounter,
    ) -> None:
        """Ticking every event through the shipped motifs must not touch ``motif_tracker_state``.

        The one lock counted here is the actor's ``actor_event_window`` row:
        since #44 the window is written on every ingested event, hit or not,
        and ``count_for_update_statements`` is table-agnostic. The tracker
        table stays empty, which is the claim this test makes.
        """
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        before = count_for_update_statements.count

        crossings = await engine.ingest_batch(session, [make_event(actor=actor, verb=Verb.CROUCH, t_ticks=0)])

        assert crossings == []
        assert count_for_update_statements.count - before == 1
        assert await _row_count(session) == 0

    @pytest.mark.asyncio
    async def test_a_decaying_but_unhit_pair_is_not_rewritten(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_for_update_statements: ForUpdateCounter,
    ) -> None:
        """``tick`` decays the score on every event; only a hit earns a tracker write.

        The single lock is the actor's ``actor_event_window`` row (see the test
        above): the non-hit event still belongs in the window, just not in the
        tracker.
        """
        actor = actor_factory()
        engine = MotifEngine(load_shipped_motifs())
        await engine.ingest_batch(session, [_intimidate(actor, 0)])

        before = count_for_update_statements.count
        await engine.ingest_batch(session, [make_event(actor=actor, verb=Verb.CROUCH, t_ticks=STEP_MS)])

        assert count_for_update_statements.count - before == 1


class TestLockDiscipline:
    @pytest.mark.asyncio
    async def test_one_for_update_per_distinct_pair_per_batch(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_for_update_statements: ForUpdateCounter,
    ) -> None:
        """Repeat hits on one pair collapse into a single lock -- no N+1 on a batch.

        Four locks across two tables in one shared transaction, not four
        batches' worth: one ``motif_tracker_state`` row per distinct
        ``(actor, motif_id)`` pair, plus one ``actor_event_window`` row per
        distinct actor. ``count_for_update_statements`` is table-agnostic, so
        the total is the number the no-N+1 claim is made against.
        """
        actor = actor_factory()
        other = actor_factory()
        engine = MotifEngine(_crowd_motifs())
        events = sorted(
            [*_crossing_run(actor), *_crossing_run(other)],
            key=lambda item: (item.t_ticks, item.id),
        )

        before = count_for_update_statements.count
        await engine.ingest_batch(session, events)

        assert count_for_update_statements.count - before == 4

    @pytest.mark.asyncio
    async def test_reversed_pair_order_batches_do_not_deadlock(
        self,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        """Two batches touching the same pairs in reversed order must not hit 55P03.

        ``_lock_rows`` sorts internally, so both callers agree on lock order
        regardless of the order their own events arrived in -- the same
        reasoning ``test_credit_service.py::TestIngestLockOrdering`` proves for
        ``verb_proficiency``.
        """
        actor_a, actor_b = sorted([actor_factory(), actor_factory()])
        engine_1 = MotifEngine(_crowd_motifs())
        engine_2 = MotifEngine(_crowd_motifs())
        batch_1 = [_intimidate(actor_a, 0), _intimidate(actor_b, STEP_MS)]
        batch_2 = [_intimidate(actor_b, 0), _intimidate(actor_a, STEP_MS)]

        async with session_maker() as session_1, session_maker() as session_2:
            await asyncio.gather(
                engine_1.ingest_batch(session_1, batch_1),
                engine_2.ingest_batch(session_2, batch_2),
            )

        async with session_maker() as verify_session:
            assert await _row(verify_session, actor_a, CROWD) is not None
            assert await _row(verify_session, actor_b, CROWD) is not None


class TestLoadAll:
    @pytest.mark.asyncio
    async def test_returns_every_persisted_pair(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        actor = actor_factory()
        other = actor_factory()
        engine = MotifEngine(_crowd_motifs())
        await engine.ingest_batch(session, [_intimidate(actor, 0), _intimidate(other, 0)])

        persisted = await load_all(session)

        assert set(persisted) == {(actor, CROWD), (other, CROWD)}

    @pytest.mark.asyncio
    async def test_an_empty_table_loads_empty(self, session: AsyncSession) -> None:
        assert await load_all(session) == {}

    @pytest.mark.asyncio
    async def test_write_through_with_no_pairs_is_a_no_op(self, session: AsyncSession) -> None:
        await write_through(session, MotifTracker(), [])

        assert await _row_count(session) == 0


class TestReloadMatchesAnUninterruptedRun:
    @pytest.mark.asyncio
    async def test_a_partial_score_survives_the_restart(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Half the run, a restart, then the rest: the crossing still fires.

        The negative control below proves this is the persistence doing the
        work -- a fresh engine that skips the reload never gets there.
        """
        actor = actor_factory()
        run = _crossing_run(actor)
        first, second = run[:4], run[4:]

        await MotifEngine(_crowd_motifs()).ingest_batch(session, first)

        restarted = MotifEngine(_crowd_motifs())
        restarted.seed(await load_all(session))
        crossings = await restarted.ingest_batch(session, second)

        assert len(crossings) == 1
        assert (crossings[0].actor, crossings[0].motif_id) == (actor, CROWD)

    @pytest.mark.asyncio
    async def test_without_the_reload_the_second_half_never_crosses(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Negative control for the test above."""
        actor = actor_factory()
        run = _crossing_run(actor)

        await MotifEngine(_crowd_motifs()).ingest_batch(session, run[:4])
        crossings = await MotifEngine(_crowd_motifs()).ingest_batch(session, run[4:])

        assert crossings == []

    @pytest.mark.asyncio
    async def test_the_recorded_stream_replays_identically_across_a_restart(
        self, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """The ticket's acceptance criterion, against the pinned replay fixture.

        The restart falls between hits of the ``parry_then_strike`` sequence
        run (see ``REPLAY_SPLIT``), not inside the later context-motif run --
        this proves the persisted score alone is enough to carry a sequence
        motif's progress across a restart when no step is in flight. The
        harder case, a split inside a pair, is the test below.

        ``uninterrupted`` is the ground truth and must stay DB-free: the
        fixture's events all carry the literal actor ``"player"``, so an
        ``ingest_batch`` here would write through to the exact
        ``(player, motif_id)`` rows the restart scenario below also reads via
        ``load_all`` -- a fresh row for one, contamination for the other.
        ``replay`` folds the stream through a plain in-memory engine, which is
        all the ground truth needs.
        """
        events = _replay_events()

        uninterrupted = replay(events)

        async with session_maker() as restart_session:
            first_engine = MotifEngine(load_shipped_motifs())
            first_half = await first_engine.ingest_batch(restart_session, events[:REPLAY_SPLIT])

            second_engine = MotifEngine(load_shipped_motifs())
            second_engine.seed(await load_all(restart_session))
            # The first engine's windows die with it; replaying the events it
            # already saw would double-count, so the fresh engine gets only the
            # remainder, exactly as an oracle resuming a live stream would.
            second_half = await second_engine.ingest_batch(restart_session, events[REPLAY_SPLIT:])

        assert _shape(first_half + second_half) == _shape(uninterrupted)

    @pytest.mark.asyncio
    async def test_a_split_inside_a_pair_now_reproduces_the_uninterrupted_run(
        self, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """Issue #44: the restart lands mid-pair and the run still replays identically.

        ``REPLAY_SPLIT_INSIDE_PAIR`` cuts after ``a-parry-4`` and before its
        matching ``a-strike-4``. Before #44 the fresh engine's window came back
        empty, the strike had no earlier step to match backwards to, and the
        run lost a hit it never recovered. Seeding the window alongside the
        tracker restores that step, so the crossing list matches ``replay``
        exactly. The negative control is the test below.
        """
        events = _replay_events()

        uninterrupted = replay(events)

        async with session_maker() as restart_session:
            first_engine = MotifEngine(load_shipped_motifs())
            first_half = await first_engine.ingest_batch(restart_session, events[:REPLAY_SPLIT_INSIDE_PAIR])

            second_engine = MotifEngine(load_shipped_motifs())
            second_engine.seed(await load_all(restart_session))
            second_engine.seed_windows(await actor_window_service.load_all(restart_session))
            second_half = await second_engine.ingest_batch(restart_session, events[REPLAY_SPLIT_INSIDE_PAIR:])

        assert _shape(first_half + second_half) == _shape(uninterrupted)

    @pytest.mark.asyncio
    async def test_a_split_inside_a_pair_without_the_window_seed_loses_the_hit(
        self, session_maker: async_sessionmaker[AsyncSession]
    ) -> None:
        """Negative control for the test above: tracker-only reload is not enough."""
        events = _replay_events()

        uninterrupted = replay(events)

        async with session_maker() as restart_session:
            first_engine = MotifEngine(load_shipped_motifs())
            first_half = await first_engine.ingest_batch(restart_session, events[:REPLAY_SPLIT_INSIDE_PAIR])

            second_engine = MotifEngine(load_shipped_motifs())
            second_engine.seed(await load_all(restart_session))
            second_half = await second_engine.ingest_batch(restart_session, events[REPLAY_SPLIT_INSIDE_PAIR:])

        assert _shape(first_half + second_half) != _shape(uninterrupted)


def _shape(crossings: list[MotifCrossing]) -> list[tuple[str, str, int, tuple[str, ...]]]:
    """A crossing list reduced to the fields a replay must reproduce exactly."""
    return [
        (crossing.actor, crossing.motif_id, crossing.difficulty_tier, crossing.event_ids) for crossing in crossings
    ]


class TestHighestCrossed:
    """D-MOTIF: a taught skill's motif has to be a real one somebody actually crossed.

    ``enqueue_taught`` asks this for the teacher NPC first and the breaking
    player second, so the query has to answer for any raw actor id the engine
    writes rows under -- ``npc:<persona_id>`` included.
    """

    @staticmethod
    async def _pair(session: AsyncSession, actor: str, motif_id: str, score: float, *, crossed: bool) -> None:
        session.add(MotifTrackerState(actor=actor, motif_id=motif_id, score=score, last_hit_t=1, crossed=crossed))
        await session.commit()

    @pytest.mark.asyncio
    async def test_it_returns_the_higher_scoring_of_two_crossed_pairs(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await self._pair(session, actor, "low_motif", 2.0, crossed=True)
        await self._pair(session, actor, "high_motif", 9.0, crossed=True)

        assert await highest_crossed(session, actor) == ("high_motif", 9.0)

    @pytest.mark.asyncio
    async def test_an_equal_score_breaks_the_tie_by_motif_id(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Deterministic on purpose: the same state must always pick the same motif."""
        actor = actor_factory()
        await self._pair(session, actor, "b_motif", 4.0, crossed=True)
        await self._pair(session, actor, "a_motif", 4.0, crossed=True)

        assert await highest_crossed(session, actor) == ("a_motif", 4.0)

    @pytest.mark.asyncio
    async def test_a_higher_scoring_uncrossed_pair_does_not_win(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await self._pair(session, actor, "uncrossed_motif", 99.0, crossed=False)
        await self._pair(session, actor, "crossed_motif", 1.0, crossed=True)

        assert await highest_crossed(session, actor) == ("crossed_motif", 1.0)

    @pytest.mark.asyncio
    async def test_an_actor_with_rows_but_no_crossing_has_none(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await self._pair(session, actor, "still_climbing", 3.0, crossed=False)

        assert await highest_crossed(session, actor) is None

    @pytest.mark.asyncio
    async def test_an_actor_with_no_rows_at_all_has_none(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await highest_crossed(session, actor_factory()) is None

    @pytest.mark.asyncio
    async def test_it_is_scoped_to_the_actor_it_names(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await self._pair(session, theirs, "their_motif", 50.0, crossed=True)
        await self._pair(session, mine, "my_motif", 1.0, crossed=True)

        assert await highest_crossed(session, mine) == ("my_motif", 1.0)

    @pytest.mark.asyncio
    async def test_it_answers_for_an_npc_actor_id(self, session: AsyncSession) -> None:
        """The join D-NPC needs: an NPC accrues crossed motifs under ``npc:<persona_id>``."""
        npc = "npc:persona:4:2"
        await self._pair(session, npc, "npc_motif", 7.0, crossed=True)

        assert await highest_crossed(session, npc) == ("npc_motif", 7.0)


class TestTopScored:
    """What a level-up offer picks candidates from (#141).

    Deliberately not ``highest_crossed`` with a bigger limit: an offer lowers
    the bar to *anything the actor has been doing*, crossed or not, where a
    taught skill's provenance still requires a motif somebody genuinely crossed.
    """

    @staticmethod
    async def _pair(session: AsyncSession, actor: str, motif_id: str, score: float, *, crossed: bool) -> None:
        session.add(MotifTrackerState(actor=actor, motif_id=motif_id, score=score, last_hit_t=1, crossed=crossed))
        await session.commit()

    @pytest.mark.asyncio
    async def test_it_returns_uncrossed_pairs_too(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await self._pair(session, actor, "still_climbing", 3.0, crossed=False)

        assert await top_scored(session, actor, 3) == [("still_climbing", 3.0)]
        assert await highest_crossed(session, actor) is None

    @pytest.mark.asyncio
    async def test_it_orders_by_score_then_id(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        actor = actor_factory()
        await self._pair(session, actor, "b_motif", 5.0, crossed=False)
        await self._pair(session, actor, "a_motif", 5.0, crossed=True)
        await self._pair(session, actor, "loudest", 9.0, crossed=False)

        assert await top_scored(session, actor, 3) == [("loudest", 9.0), ("a_motif", 5.0), ("b_motif", 5.0)]

    @pytest.mark.asyncio
    async def test_it_respects_the_limit(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        actor = actor_factory()
        for index in range(5):
            await self._pair(session, actor, f"motif_{index}", float(index), crossed=False)

        assert await top_scored(session, actor, 2) == [("motif_4", 4.0), ("motif_3", 3.0)]

    @pytest.mark.asyncio
    async def test_an_actor_with_no_rows_has_nothing_to_offer(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await top_scored(session, actor_factory(), 3) == []

    @pytest.mark.asyncio
    async def test_it_is_scoped_to_the_actor_it_names(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await self._pair(session, theirs, "their_motif", 50.0, crossed=False)
        await self._pair(session, mine, "my_motif", 1.0, crossed=False)

        assert await top_scored(session, mine, 3) == [("my_motif", 1.0)]
