"""Integration tests for credit_service.ingest against Postgres (RFC 0001 D-CREDIT).

Direct service-function tests with a real session, matching
``test_membership_service.py``'s style. The idempotency ledger and the
``SELECT ... FOR UPDATE`` row lock both need a real database, so none of this
can live in ``tests/unit``.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from typing import Any, cast
from uuid import uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.balance.stats import NEUTRAL_ATTRIBUTE_VALUE
from isekai_oracle.contract.common import ATTRIBUTES, EffectOp, Outcome, Verb
from isekai_oracle.contract.event import RedRoll
from isekai_oracle.contract.link_placed import PLACED_CEILING
from isekai_oracle.contract.link_report import MeditatePayload
from isekai_oracle.core.config import settings
from isekai_oracle.core.metrics import verb_proficiency_updates_total, vital_credit_updates_total
from isekai_oracle.domain.credit import (
    base_curve_modifiers,
    difficulty_weight,
    proficiency_from_use_count,
    use_count_delta,
    use_count_from_proficiency,
    verb_modifier_delta,
)
from isekai_oracle.domain.vitals import (
    BODY_MAX_BONUS_CAP,
    CALM_CREDIT_PER_MEDITATION,
    LUCK_CREDIT_PER_SURVIVED_ROLL,
    UNTRAINED_PROFICIENCY,
    attribute_on_neutral_scale,
    body_credit_delta,
    body_max_bonus,
    calm_bonus,
    con_from_vitality,
    hp_max_bonus,
    mana_spend_credit_delta,
    vital_credit_delta,
    vitals_decay_amount,
)
from isekai_oracle.floors import service as floor_service
from isekai_oracle.floors.service import on_floor_entered
from isekai_oracle.models.activity_log import ActivityLog
from isekai_oracle.models.actor_progress import ActorProgress
from isekai_oracle.models.ingested_event import IngestedEvent
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.models.vital_credit import VitalCredit, VitalKind
from isekai_oracle.services import credit_service, ingested_event_service
from isekai_oracle.services.credit_service import get_verb_proficiencies, ingest
from isekai_oracle.skills import clamps
from isekai_oracle.tests.helpers import StatementGate, capture_logs, logged_events, make_ctx, make_event
from isekai_oracle.tests.integration.support.credit import (
    _progress,
    _seed_actor_progress,
    _seed_verb,
    _seed_vitals,
    _stamps,
)
from isekai_oracle.tests.integration.support.floors import _floor_records
from isekai_oracle.tests.integration.support.placed import LayerSeed, seed_layer
from isekai_oracle.tests.integration.support.statements import ForUpdateCounter, _capture_statements

GATE_TIMEOUT_SECONDS = 10.0
LEDGER_STATEMENT_MARKER = "ingested_event"
PROFICIENCY_STATEMENT_MARKER = "verb_proficiency"
# The lock select, not the insert or the write that follows it. Matching on
# "FOR UPDATE" would tie the barrier to the very clause these tests exist to
# hold the code to: drop the lock and the gate would stop firing, turning a
# lost update into a hang instead of a wrong total.
PROFICIENCY_SELECT_MARKER = "SELECT verb_proficiency"
# The vital_credit half of the same pair, for the meditation credit path. The
# select is the lock; the insert is the claim that settles the first-write race.
VITAL_SELECT_MARKER = "SELECT vital_credit"
VITAL_INSERT_MARKER = "INSERT INTO vital_credit"

BATCH_ACTORS = 8
BATCH_VERBS = (Verb.DODGE, Verb.STRIKE, Verb.PARRY, Verb.OBSERVE, Verb.SNEAK)
BATCH_REPEATS = 5
# One bulk ledger claim, one bulk actor_progress insert and lock, one bulk
# verb_proficiency insert, lock, and upsert -- six, plus the three vital_credit
# statements a batch that moves a pool adds, plus slack. Fixed: it is a function
# of ingest's shape, not of how many pairs or events the batch holds.
INGEST_STATEMENT_CEILING = 10


async def _unlocked_progress_rows(session: AsyncSession, actors: set[str]) -> dict[str, ActorProgress]:
    """``_lock_actor_progress_rows`` minus the row lock, for tests isolating verb_proficiency.

    ``actor_progress`` is locked first and held to commit, so two same-actor
    ingest calls are already fully serialized before either reaches
    ``verb_proficiency``. Dropping that one lock is what lets a test observe
    ``verb_proficiency`` contention at all; everything else stays real. The
    insert and select are shared with production so this test double cannot
    drift in batching or refresh behavior.
    """
    return await credit_service._select_actor_progress_rows(session, actors, for_update=False)


async def _row(session: AsyncSession, actor: str, verb: Verb) -> VerbProficiency | None:
    result = await session.execute(
        select(VerbProficiency).where(col(VerbProficiency.actor) == actor, col(VerbProficiency.verb) == verb)
    )
    row: VerbProficiency | None = result.scalar_one_or_none()
    return row


def _counter_value(verb: Verb, outcome: Outcome) -> float:
    try:
        value: float = verb_proficiency_updates_total.labels(verb=verb.value, outcome=outcome.value)._value.get()
    except AttributeError:  # pragma: no cover - prometheus_client always exposes _value
        return 0.0
    return value


class TestIngestEmptyBatch:
    @pytest.mark.asyncio
    async def test_empty_batch_is_a_no_op(self, session: AsyncSession) -> None:
        deltas, _credited = await ingest(session, [])

        assert deltas == []

        count = await session.execute(select(func.count()).select_from(VerbProficiency))
        assert count.scalar_one() == 0


class TestIngestFirstEvent:
    @pytest.mark.asyncio
    async def test_creates_the_row_and_returns_a_matching_delta(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        event = make_event(actor=actor, verb=Verb.DODGE, outcome=Outcome.SUCCESS)
        expected_credit = use_count_delta(event)

        deltas, _credited = await ingest(session, [event])

        assert len(deltas) == 1
        delta = deltas[0]
        assert delta.actor == actor
        assert delta.verb == Verb.DODGE
        assert delta.credit == pytest.approx(expected_credit)
        assert delta.use_count == pytest.approx(expected_credit)
        assert delta.proficiency == pytest.approx(proficiency_from_use_count(expected_credit))

        row = await _row(session, actor, Verb.DODGE)
        assert row is not None
        assert row.use_count == pytest.approx(delta.use_count)
        assert row.proficiency == pytest.approx(delta.proficiency)

    @pytest.mark.asyncio
    async def test_use_count_equals_the_difficulty_weight_for_a_success(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        event = make_event(
            actor=actor,
            verb=Verb.STRIKE,
            outcome=Outcome.SUCCESS,
            ctx=make_ctx(hp_pct=50.0, telegraph_tier=2, enemies_in_range=3),
        )

        await ingest(session, [event])

        row = await _row(session, actor, Verb.STRIKE)
        assert row is not None
        assert row.use_count == pytest.approx(difficulty_weight(event))


class TestIngestAccumulates:
    @pytest.mark.asyncio
    async def test_second_event_accumulates_and_delta_reports_both_readings(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """MUST_FIX 2: `credit` is this event's increment, `use_count` is the row total."""
        actor = actor_factory()
        first = make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000)
        second = make_event(actor=actor, verb=Verb.DODGE, t_ticks=2000, ctx=make_ctx(hp_pct=25.0, telegraph_tier=1))

        first_deltas, _credited = await ingest(session, [first])
        second_deltas, _credited = await ingest(session, [second])

        second_credit = use_count_delta(second)
        expected_total = first_deltas[0].use_count + second_credit

        assert len(second_deltas) == 1
        delta = second_deltas[0]
        assert delta.credit == pytest.approx(second_credit)
        assert delta.credit != pytest.approx(delta.use_count)
        assert delta.use_count == pytest.approx(expected_total)
        assert delta.use_count > first_deltas[0].use_count
        assert delta.proficiency == pytest.approx(proficiency_from_use_count(expected_total))

        row = await _row(session, actor, Verb.DODGE)
        assert row is not None
        assert row.use_count == pytest.approx(delta.use_count)
        assert row.proficiency == pytest.approx(delta.proficiency)

    @pytest.mark.asyncio
    async def test_failure_outcome_still_increases_use_count(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        success = make_event(actor=actor, verb=Verb.PARRY, outcome=Outcome.SUCCESS, t_ticks=1000)
        failure = make_event(actor=actor, verb=Verb.PARRY, outcome=Outcome.FAIL, t_ticks=2000)

        after_success, _credited = await ingest(session, [success])
        after_failure, _credited = await ingest(session, [failure])

        assert after_failure[0].credit > 0
        assert after_failure[0].use_count > after_success[0].use_count

    @pytest.mark.asyncio
    async def test_distinct_verbs_get_distinct_rows(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        events = [
            make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000),
            make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000),
        ]

        deltas, _credited = await ingest(session, events)

        assert {delta.verb for delta in deltas} == {Verb.DODGE, Verb.STRIKE}
        assert await _row(session, actor, Verb.DODGE) is not None
        assert await _row(session, actor, Verb.STRIKE) is not None

    @pytest.mark.asyncio
    async def test_distinct_actors_do_not_share_credit(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor_a = actor_factory()
        actor_b = actor_factory()
        events = [
            make_event(actor=actor_a, verb=Verb.DODGE, t_ticks=1000),
            make_event(actor=actor_b, verb=Verb.DODGE, t_ticks=1000),
        ]

        await ingest(session, events)

        row_a = await _row(session, actor_a, Verb.DODGE)
        row_b = await _row(session, actor_b, Verb.DODGE)
        assert row_a is not None
        assert row_b is not None
        assert row_a.use_count == pytest.approx(row_b.use_count)


class TestIngestIdempotency:
    @pytest.mark.asyncio
    async def test_replaying_the_same_event_id_is_a_no_op(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        event = make_event(actor=actor, verb=Verb.DODGE)

        first_deltas, _credited = await ingest(session, [event])
        replay_deltas, _credited = await ingest(session, [event])

        assert replay_deltas == []

        row = await _row(session, actor, Verb.DODGE)
        assert row is not None
        assert row.use_count == pytest.approx(first_deltas[0].use_count)
        assert row.proficiency == pytest.approx(first_deltas[0].proficiency)

        ledger = await session.execute(
            select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id) == event.id)
        )
        assert ledger.scalar_one() == 1

    @pytest.mark.asyncio
    async def test_duplicate_inside_one_batch_credits_once(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        event = make_event(actor=actor, verb=Verb.DODGE)

        deltas, _credited = await ingest(session, [event, event])

        assert len(deltas) == 1
        row = await _row(session, actor, Verb.DODGE)
        assert row is not None
        assert row.use_count == pytest.approx(use_count_delta(event))


class TestIngestOrdering:
    @pytest.mark.asyncio
    async def test_events_are_credited_in_t_ticks_order_within_an_actor(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Deltas are emitted in t_ticks order, so the snapshots reveal the sort.

        Passed newest-first: unsorted processing would put the success (credit
        1.0) first and report a 1.0 snapshot; sorted processing puts the fail
        (credit 0.3) first and reports a 0.3 snapshot.
        """
        actor = actor_factory()
        ctx = make_ctx(hp_pct=100.0, telegraph_tier=0, enemies_in_range=0)
        later_success = make_event(actor=actor, verb=Verb.DODGE, t_ticks=9000, outcome=Outcome.SUCCESS, ctx=ctx)
        earlier_fail = make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, outcome=Outcome.FAIL, ctx=ctx)

        deltas, _credited = await ingest(session, [later_success, earlier_fail])

        assert len(deltas) == 2
        assert deltas[0].credit == pytest.approx(use_count_delta(earlier_fail))
        assert deltas[0].use_count == pytest.approx(use_count_delta(earlier_fail))
        assert deltas[1].credit == pytest.approx(use_count_delta(later_success))
        assert deltas[1].use_count == pytest.approx(use_count_delta(earlier_fail) + use_count_delta(later_success))


class TestIngestBatching:
    @pytest.mark.asyncio
    @pytest.mark.parametrize(
        ("actor_count", "verbs"),
        [
            pytest.param(1, (Verb.DODGE,), id="one-pair"),
            pytest.param(BATCH_ACTORS, BATCH_VERBS, id="forty-pairs"),
        ],
    )
    async def test_statement_count_is_bounded_independent_of_pair_count(
        self,
        session: AsyncSession,
        engine: AsyncEngine,
        actor_factory: Callable[[], str],
        actor_count: int,
        verbs: tuple[Verb, ...],
    ) -> None:
        """No per-event or per-pair round trips as the batch grows.

        ``floor=0`` holds every actor at their starting depth, so the
        post-commit floor fan-out contributes no statements of its own and the
        count is ingest's alone. Testing one and forty distinct pairs makes the
        statement-count independence explicit instead of relying on one fixed
        batch shape.
        """
        actors = [actor_factory() for _ in range(actor_count)]
        ctx = make_ctx(floor=0)
        events = [
            make_event(actor=actor, verb=verb, t_ticks=1000 * repeat, ctx=ctx)
            for repeat in range(BATCH_REPEATS)
            for actor in actors
            for verb in verbs
        ]

        assert len(events) == actor_count * len(verbs) * BATCH_REPEATS
        assert len({(one.actor, one.verb) for one in events}) == actor_count * len(verbs)

        with _capture_statements(engine) as log:
            deltas, _credited = await ingest(session, events)

        assert len(deltas) == len(events)
        assert len(log.statements) <= INGEST_STATEMENT_CEILING, log.statements


class TestIngestConcurrentCredit:
    @pytest.mark.asyncio
    async def test_concurrent_batches_on_one_pair_do_not_lose_an_update(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """Data Safety Reviewer (issue #7 Stage 3, deferred): the row lock, not luck,
        serializes the read-modify-write on one ``(actor, verb)`` pair.

        A committed warm-up ingest creates the row first, so neither concurrent
        session blocks on the other's ``INSERT ... ON CONFLICT DO NOTHING`` and
        the only contention left is the lock under test. The barrier holds
        session 1's commit open until session 2's lock statement is in flight,
        so the two genuinely overlap rather than merely being launched
        together. Drop ``with_for_update`` from ``_lock_rows`` and this test
        reports the later writer's total instead of the sum.
        """
        actor = actor_factory()
        async with session_maker() as warmup_session:
            warmup_deltas, _credited = await ingest(
                warmup_session, [make_event(actor=actor, verb=Verb.DODGE, t_ticks=100)]
            )
        baseline = warmup_deltas[0].use_count

        monkeypatch.setattr(credit_service, "_lock_actor_progress_rows", _unlocked_progress_rows)

        event_1 = make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000)
        event_2 = make_event(
            actor=actor, verb=Verb.DODGE, t_ticks=2000, ctx=make_ctx(hp_pct=20.0, telegraph_tier=2, enemies_in_range=3)
        )

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains=PROFICIENCY_SELECT_MARKER)
            lock_rows = credit_service._lock_rows
            monkeypatch.setattr(
                credit_service,
                "_lock_rows",
                gate.wrap(lock_rows, pause_session=session_1, until=fired),
            )
            try:
                await asyncio.wait_for(
                    asyncio.gather(ingest(session_1, [event_1]), ingest(session_2, [event_2])),
                    timeout=GATE_TIMEOUT_SECONDS,
                )
            finally:
                gate.remove_all()

        async with session_maker() as verify_session:
            row = await _row(verify_session, actor, Verb.DODGE)

        assert row is not None
        expected = baseline + use_count_delta(event_1) + use_count_delta(event_2)
        assert row.use_count == pytest.approx(expected)
        assert row.proficiency == pytest.approx(proficiency_from_use_count(expected))


class TestIngestDuplicateBatchTakesNoLock:
    @pytest.mark.asyncio
    async def test_an_all_duplicate_batch_neither_locks_nor_blocks(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        """Reviewers (issue #7 Stage 3 round 3, deferred): duplicate detection runs before
        locking, so a pure backfill replay takes no ``verb_proficiency`` lock at all.

        Proven both ways: the replay issues no ``verb_proficiency`` statement,
        and it completes while another session holds a real lock on the very
        pair it would otherwise have wanted -- a replay that still locked would
        block there until the timeout.
        """
        actor = actor_factory()
        replayed = make_event(actor=actor, verb=Verb.DODGE)
        async with session_maker() as first_session:
            await ingest(first_session, [replayed])

        async with session_maker() as holder_session, session_maker() as replay_session:
            await credit_service._lock_rows(holder_session, [(actor, Verb.DODGE)])

            with _capture_statements(engine) as log:
                deltas, _credited = await asyncio.wait_for(
                    ingest(replay_session, [replayed]),
                    timeout=GATE_TIMEOUT_SECONDS,
                )

            await holder_session.rollback()

        assert deltas == []
        assert log.matching(PROFICIENCY_STATEMENT_MARKER) == []


class TestIngestLockOrdering:
    @pytest.mark.asyncio
    async def test_reversed_pair_order_batches_do_not_deadlock(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """MUST_FIX (issue #7 Stage 3, Comment 6): concurrent batches touching the
        same (actor, verb) pairs in reversed relative order must not deadlock.

        Before the fix, ``ingest`` locked rows in per-event traversal order, so
        two batches disagreeing on which pair comes first could each hold the
        lock the other needs next and hit Postgres deadlock error 55P03.
        ``ingest`` now locks every distinct pair in the batch in one sorted
        order up front, so two concurrent batches always agree on lock order
        regardless of their own event order, ruling the cycle out.

        The barrier is what makes that claim testable: launching both batches
        with ``asyncio.gather`` alone leaves it to the event loop whether they
        ever overlap, so the test passed just as happily when they did not.
        Session 1 now holds its locks until session 2's own lock statement is
        in flight, so the two provably contend. The assertion on the two lock
        SELECTs is the kill-check for the old per-pair implementation: it
        emitted four SELECTs for these two-pair batches instead of one per
        batch.
        """
        actor = actor_factory()
        # Both rows are created and committed first, so the contention observed
        # below is the row lock rather than a first-writer INSERT race.
        async with session_maker() as warmup_session:
            warmup_deltas, _credited = await ingest(
                warmup_session,
                [
                    make_event(actor=actor, verb=Verb.DODGE, t_ticks=100),
                    make_event(actor=actor, verb=Verb.STRIKE, t_ticks=200),
                ],
            )
        baseline = {delta.verb: delta.use_count for delta in warmup_deltas}

        monkeypatch.setattr(credit_service, "_lock_actor_progress_rows", _unlocked_progress_rows)

        # Batch 1 sees DODGE before STRIKE (by t_ticks); batch 2 sees STRIKE
        # before DODGE - the reversed relative pair order Comment 6 names.
        batch_1 = [
            make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000),
            make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000),
        ]
        batch_2 = [
            make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000),
            make_event(actor=actor, verb=Verb.DODGE, t_ticks=2000),
        ]

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains=PROFICIENCY_SELECT_MARKER)
            lock_rows = credit_service._lock_rows
            monkeypatch.setattr(
                credit_service,
                "_lock_rows",
                gate.wrap(lock_rows, pause_session=session_1, until=fired),
            )
            try:
                with _capture_statements(engine) as log:
                    result_1, result_2 = await asyncio.wait_for(
                        asyncio.gather(ingest(session_1, batch_1), ingest(session_2, batch_2)),
                        timeout=GATE_TIMEOUT_SECONDS,
                    )
            finally:
                gate.remove_all()

        assert len(log.matching(PROFICIENCY_SELECT_MARKER)) == 2, log.statements
        assert len(result_1[0]) == 2
        assert len(result_2[0]) == 2

        async with session_maker() as verify_session:
            row_dodge = await _row(verify_session, actor, Verb.DODGE)
            row_strike = await _row(verify_session, actor, Verb.STRIKE)

        assert row_dodge is not None
        assert row_strike is not None
        expected_dodge = baseline[Verb.DODGE] + use_count_delta(batch_1[0]) + use_count_delta(batch_2[1])
        expected_strike = baseline[Verb.STRIKE] + use_count_delta(batch_1[1]) + use_count_delta(batch_2[0])
        assert row_dodge.use_count == pytest.approx(expected_dodge)
        assert row_strike.use_count == pytest.approx(expected_strike)


class TestIngestLedgerClaimOrdering:
    @pytest.mark.asyncio
    async def test_reversed_ledger_claim_order_batches_do_not_deadlock(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """Architecture/Performance Reviewers (issue #7 Stage 3 round 3): concurrent
        batches sharing overlapping event ids, claimed in reversed relative order,
        must not deadlock on the ``ingested_event`` ledger.

        Before the fix, ``ingest`` claimed ledger rows in per-actor traversal
        order, a function of each caller's own batch construction. Two batches
        sharing ``event.id``s that disagree on which id comes first could each
        hold one ledger insert's uncommitted lock while waiting on the other's,
        the same ABBA cycle the sorted ``(actor, verb)`` lock order rules out
        for ``verb_proficiency``. ``ingest`` now claims every id in one
        canonical sort up front, so two concurrent batches always agree on
        claim order regardless of their own traversal order.

        Distinct actors per batch keep the ``(actor, verb)`` pairs disjoint,
        isolating the ledger-claim mechanism from the row-lock mechanism
        already covered by ``TestIngestLockOrdering``.

        As with the pair-order sibling, the barrier is what makes the claim
        testable: session 1 holds its claims open until session 2's own ledger
        statement is in flight, so the two provably contend instead of merely
        being launched together.
        """
        actor_1 = actor_factory()
        actor_2 = actor_factory()
        id_a = str(uuid4())
        id_b = str(uuid4())
        # Batch 1 sees id_a before id_b (by t_ticks, under actor_1); batch 2
        # shares both ids but sees id_b before id_a (under actor_2) - the
        # reversed relative claim order.
        batch_1 = [
            make_event(id=id_a, actor=actor_1, verb=Verb.DODGE, t_ticks=1000),
            make_event(id=id_b, actor=actor_1, verb=Verb.STRIKE, t_ticks=2000),
        ]
        batch_2 = [
            make_event(id=id_b, actor=actor_2, verb=Verb.PARRY, t_ticks=1000),
            make_event(id=id_a, actor=actor_2, verb=Verb.SNEAK, t_ticks=2000),
        ]

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains=LEDGER_STATEMENT_MARKER)
            claim_events = ingested_event_service.claim_events
            monkeypatch.setattr(
                ingested_event_service,
                "claim_events",
                gate.wrap(claim_events, pause_session=session_1, until=fired),
            )
            try:
                result_1, result_2 = await asyncio.wait_for(
                    asyncio.gather(ingest(session_1, batch_1), ingest(session_2, batch_2)),
                    timeout=GATE_TIMEOUT_SECONDS,
                )
            finally:
                gate.remove_all()

        total_credited = len(result_1[0]) + len(result_2[0])
        assert total_credited == 2

        # Whichever batch's claim wins for a given id is the only one credited;
        # the losing batch's event was skipped as a duplicate, so its
        # (actor, verb) row was never created at all.
        async with session_maker() as verify_session:
            row_dodge = await _row(verify_session, actor_1, Verb.DODGE)  # id_a, batch_1
            row_sneak = await _row(verify_session, actor_2, Verb.SNEAK)  # id_a, batch_2
            row_strike = await _row(verify_session, actor_1, Verb.STRIKE)  # id_b, batch_1
            row_parry = await _row(verify_session, actor_2, Verb.PARRY)  # id_b, batch_2

        assert (row_dodge is None) != (row_sneak is None)
        winning_id_a = row_dodge if row_dodge is not None else row_sneak
        assert winning_id_a is not None
        expected_id_a = use_count_delta(batch_1[0] if row_dodge is not None else batch_2[1])
        assert winning_id_a.use_count == pytest.approx(expected_id_a)

        assert (row_strike is None) != (row_parry is None)
        winning_id_b = row_strike if row_strike is not None else row_parry
        assert winning_id_b is not None
        expected_id_b = use_count_delta(batch_1[1] if row_strike is not None else batch_2[0])
        assert winning_id_b.use_count == pytest.approx(expected_id_b)


class TestGetVerbProficiencies:
    @pytest.mark.asyncio
    async def test_returns_only_persisted_rows_for_that_actor(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        other = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000),
                make_event(actor=actor, verb=Verb.OBSERVE, t_ticks=2000),
                make_event(actor=other, verb=Verb.STRIKE, t_ticks=3000),
            ],
        )

        proficiencies = await get_verb_proficiencies(session, actor)

        assert set(proficiencies) == {Verb.DODGE, Verb.OBSERVE}
        row = await _row(session, actor, Verb.DODGE)
        assert row is not None
        assert proficiencies[Verb.DODGE] == pytest.approx(row.proficiency)

    @pytest.mark.asyncio
    async def test_unknown_actor_returns_empty(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        assert await get_verb_proficiencies(session, actor_factory()) == {}


class TestIngestAdvancesActorProgress:
    @pytest.mark.asyncio
    async def test_the_deepest_floor_in_the_batch_becomes_the_actors_progress(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=2)),
                make_event(actor=actor, t_ticks=2000, ctx=make_ctx(floor=5)),
                make_event(actor=actor, t_ticks=3000, ctx=make_ctx(floor=3)),
            ],
        )

        row = await _progress(session, actor)
        assert row is not None
        assert row.last_seen_floor == 5

    @pytest.mark.asyncio
    async def test_progress_never_moves_backwards(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A late-arriving event from a shallower floor is not a retreat."""
        actor = actor_factory()

        await ingest(session, [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=5))])
        await ingest(session, [make_event(actor=actor, t_ticks=2000, ctx=make_ctx(floor=2))])

        row = await _progress(session, actor)
        assert row is not None
        assert row.last_seen_floor == 5

    @pytest.mark.asyncio
    async def test_entering_a_deeper_floor_generates_the_next_one(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        await ingest(session, [make_event(actor=actor, ctx=make_ctx(floor=6))])

        assert await _floor_records(session, 7) == 1

    @pytest.mark.asyncio
    async def test_a_credited_event_advances_progress_updated_at(self, session: AsyncSession) -> None:
        """The retention command's idle signal (#210): a changed snapshot is an UPDATE, so ``onupdate`` restamps it.

        The snapshot moves from ``None`` to 80 at an unchanged depth, so the
        only thing that can move the stamp is the snapshot write itself.
        """
        actor = "enemy:room:0:0"
        seeded = datetime.now(UTC) - timedelta(days=60)
        await _seed_actor_progress(session, actor, updated_at=seeded)

        await ingest(session, [make_event(actor=actor, ctx=make_ctx(hp_pct=80.0, floor=0))])

        [stamp] = (await _stamps(session, actor))["actor_progress"]
        assert stamp > seeded


class TestIngestFloorGenerationFailure:
    @pytest.mark.asyncio
    async def test_a_failed_generation_neither_rolls_back_credit_nor_reaches_the_caller(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """The fan-out runs after ingest's own commit, so it cannot undo it.

        A floor the oracle failed to build must not cost the player the credit
        they already earned, and must not surface as an ingest error either.
        """

        async def explode(*_args: object, **_kwargs: object) -> None:
            msg = "the oracle is having a day"
            raise RuntimeError(msg)

        monkeypatch.setattr("isekai_oracle.floors.service.generate_floor", explode)
        actor = actor_factory()
        event = make_event(actor=actor, verb=Verb.DODGE, ctx=make_ctx(floor=6))

        with capture_logs(floor_service.LOGGER) as records:
            deltas, _credited = await ingest(session, [event])

        assert len(deltas) == 1
        assert deltas[0].credit == pytest.approx(use_count_delta(event))
        row = await _progress(session, actor)
        assert row is not None
        assert row.last_seen_floor == 6
        assert await _floor_records(session, 7) == 0
        assert "floor_generation_failed" in logged_events(records)

    @pytest.mark.asyncio
    async def test_the_endpoint_trigger_still_recovers_the_missed_floor(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """Why both triggers exist: the endpoint keys on the row, not on progress.

        After a failed fan-out the actor's progress has already advanced, so a
        further ingest at the same depth will not retry. The floor-entered
        endpoint asks "does floor N+1 exist" instead, so it still recovers.
        """

        async def explode(*_args: object, **_kwargs: object) -> None:
            msg = "the oracle is having a day"
            raise RuntimeError(msg)

        monkeypatch.setattr("isekai_oracle.floors.service.generate_floor", explode)
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, ctx=make_ctx(floor=6))])
        assert await _floor_records(session, 7) == 0

        monkeypatch.undo()
        await on_floor_entered(session, settings.world_id, 6)

        assert await _floor_records(session, 7) == 1


class TestIngestMetrics:
    @pytest.mark.asyncio
    async def test_counter_increments_once_per_credited_event(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """MUST_FIX 1: verb_proficiency_updates_total labeled (verb, outcome)."""
        actor = actor_factory()
        success = make_event(actor=actor, verb=Verb.SNEAK, outcome=Outcome.SUCCESS, t_ticks=1000)
        failure = make_event(actor=actor, verb=Verb.SNEAK, outcome=Outcome.FAIL, t_ticks=2000)

        before_success = _counter_value(Verb.SNEAK, Outcome.SUCCESS)
        before_failure = _counter_value(Verb.SNEAK, Outcome.FAIL)

        await ingest(session, [success, failure])

        assert _counter_value(Verb.SNEAK, Outcome.SUCCESS) == pytest.approx(before_success + 1)
        assert _counter_value(Verb.SNEAK, Outcome.FAIL) == pytest.approx(before_failure + 1)

    @pytest.mark.asyncio
    async def test_duplicate_replay_does_not_increment_the_counter(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        event = make_event(actor=actor, verb=Verb.CROUCH, outcome=Outcome.SUCCESS)

        await ingest(session, [event])
        before = _counter_value(Verb.CROUCH, Outcome.SUCCESS)

        await ingest(session, [event])

        assert _counter_value(Verb.CROUCH, Outcome.SUCCESS) == pytest.approx(before)


class TestNpcActorParity:
    """R1: an NPC's own verb use credits exactly like a player's -- no prefix filter (D-NPC).

    NPCs run the player's engine, so the credit path must not be able to tell
    the two apart. Asserted as a *comparison* rather than against a pinned
    number, so a retune of the proficiency curve cannot make this pass for the
    wrong reason.
    """

    @pytest.mark.asyncio
    async def test_an_npc_dodge_credits_the_same_proficiency_a_players_does(self, session: AsyncSession) -> None:
        player = f"player:{uuid4()}"
        npc = f"npc:persona:{uuid4()}"

        await ingest(session, [make_event(actor=player, verb=Verb.DODGE, outcome=Outcome.SUCCESS)])
        await ingest(session, [make_event(actor=npc, verb=Verb.DODGE, outcome=Outcome.SUCCESS)])

        player_proficiencies = await get_verb_proficiencies(session, player)
        npc_proficiencies = await get_verb_proficiencies(session, npc)

        assert npc_proficiencies == player_proficiencies
        assert npc_proficiencies[Verb.DODGE] > 0.0

    @pytest.mark.asyncio
    async def test_an_npc_gets_a_verb_proficiency_row_of_its_own(self, session: AsyncSession) -> None:
        npc = f"npc:persona:{uuid4()}"

        await ingest(session, [make_event(actor=npc, verb=Verb.SNEAK, outcome=Outcome.SUCCESS)])

        result = await session.execute(
            select(func.count()).select_from(VerbProficiency).where(col(VerbProficiency.actor) == npc)
        )
        assert int(result.scalar_one()) == 1


class TestIngestRestampsVerbProficiency:
    """The ``verb_proficiency`` upsert restamps ``updated_at``: the retention command reads it as liveness (#210)."""

    @pytest.mark.asyncio
    async def test_ingest_advances_an_existing_verb_row_updated_at(self, session: AsyncSession) -> None:
        actor = "npc:persona:1:0"
        old = datetime.now(UTC) - timedelta(days=60)
        await _seed_verb(session, actor, Verb.DODGE, updated_at=old)

        await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, ctx=make_ctx(floor=0))])

        [stamp] = (await _stamps(session, actor))["verb_proficiency"]
        assert stamp > old


class TestTopVerbsByUseCount:
    """The offer's fallback axis when the motif tracker is empty (#141).

    Ordered by raw credited use rather than by the derived proficiency curve:
    ``proficiency`` is a logistic read off ``use_count`` and saturates, so two
    verbs a long way apart in actual use can sit a hair apart on the curve.
    """

    @staticmethod
    async def _row(session: AsyncSession, actor: str, verb: Verb, use_count: float) -> None:
        session.add(VerbProficiency(actor=actor, verb=verb, use_count=use_count))
        await session.commit()

    @pytest.mark.asyncio
    async def test_it_orders_by_use_count_desc_then_verb(self, session: AsyncSession) -> None:
        actor = f"player:{uuid4()}"
        await self._row(session, actor, Verb.STRIKE, 1.0)
        await self._row(session, actor, Verb.DODGE, 9.0)
        await self._row(session, actor, Verb.SNEAK, 4.0)

        assert await credit_service.top_verbs_by_use_count(session, actor, 3) == [Verb.DODGE, Verb.SNEAK, Verb.STRIKE]

    @pytest.mark.asyncio
    async def test_it_respects_the_limit(self, session: AsyncSession) -> None:
        actor = f"player:{uuid4()}"
        await self._row(session, actor, Verb.STRIKE, 1.0)
        await self._row(session, actor, Verb.DODGE, 9.0)

        assert await credit_service.top_verbs_by_use_count(session, actor, 1) == [Verb.DODGE]

    @pytest.mark.asyncio
    async def test_an_untrained_actor_has_no_verbs(self, session: AsyncSession) -> None:
        assert await credit_service.top_verbs_by_use_count(session, f"player:{uuid4()}", 3) == []

    @pytest.mark.asyncio
    async def test_it_is_scoped_to_the_actor_it_names(self, session: AsyncSession) -> None:
        mine, theirs = f"player:{uuid4()}", f"player:{uuid4()}"
        await self._row(session, theirs, Verb.STRIKE, 99.0)
        await self._row(session, mine, Verb.DODGE, 1.0)

        assert await credit_service.top_verbs_by_use_count(session, mine, 3) == [Verb.DODGE]


async def _vital_row(session: AsyncSession, actor: str, kind: VitalKind) -> VitalCredit | None:
    result = await session.execute(
        select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == kind)
    )
    row: VitalCredit | None = result.scalar_one_or_none()
    return row


async def _vital_decay_audits(session: AsyncSession, actor: str) -> list[dict[str, Any]]:
    """The ``details`` of every vital-decay audit row written for ``actor``."""
    result = await session.execute(
        select(ActivityLog).where(col(ActivityLog.resource_type) == credit_service.VITAL_DECAY_RESOURCE_TYPE)
    )
    return [row.details for row in result.scalars().all() if row.details["actor"] == actor]


async def _assert_death_leaves_the_row_alone(session: AsyncSession, actor: str, kind: VitalKind) -> None:
    """A death takes nothing from ``actor``'s ``kind`` row, writes neither field and audits nothing."""
    seeded = await _vital_row(session, actor, kind)
    assert seeded is not None
    before = (seeded.proficiency, seeded.use_count)

    decayed = await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:low")
    await session.commit()

    assert decayed[kind] == 0.0
    row = await _vital_row(session, actor, kind)
    assert row is not None
    await session.refresh(row)
    assert (row.proficiency, row.use_count) == before
    assert await _vital_decay_audits(session, actor) == []


def _vital_counter_value(kind: VitalKind) -> float:
    try:
        value: float = vital_credit_updates_total.labels(kind=kind.value)._value.get()
    except AttributeError:  # pragma: no cover - prometheus_client always exposes _value
        return 0.0
    return value


class TestIngestCreditsVitality:
    """A2: vitality is damage taken and *survived*, read off the actor's own hp snapshots."""

    @pytest.mark.asyncio
    async def test_crediting_an_existing_vital_row_advances_updated_at(self, session: AsyncSession) -> None:
        """The upsert restamps the row it credits, so the retention command can read it as liveness (#210)."""
        actor = "enemy:room:0:0"
        old = datetime.now(UTC) - timedelta(days=60)
        await _seed_vitals(session, actor, 10.0, kinds=(VitalKind.VITALITY,), updated_at=old)

        await ingest(
            session,
            [
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
            ],
        )

        [stamp] = (await _stamps(session, actor))["vital_credit"]
        assert stamp > old

    @pytest.mark.asyncio
    async def test_a_first_event_only_records_the_snapshot(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """There is no prior reading to subtract from, so nothing was survived yet."""
        actor = actor_factory()

        await ingest(session, [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=80.0, floor=0))])

        assert await _vital_row(session, actor, VitalKind.VITALITY) is None
        progress = await _progress(session, actor)
        assert progress is not None
        assert progress.last_hp_pct == pytest.approx(80.0)

    @pytest.mark.asyncio
    async def test_damage_taken_and_survived_raises_vitality(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        events = [
            make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
            make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
        ]

        await ingest(session, events)

        row = await _vital_row(session, actor, VitalKind.VITALITY)
        assert row is not None
        expected = vital_credit_delta(100.0, 60.0, Outcome.SUCCESS, require_survival=True)
        assert row.use_count == pytest.approx(expected)
        assert row.proficiency == pytest.approx(proficiency_from_use_count(expected))

    @pytest.mark.asyncio
    async def test_a_lethal_blow_credits_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Vitality is survival. A body that reached zero HP learned nothing from the blow."""
        actor = actor_factory()
        events = [
            make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
            make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=0.0, floor=0)),
        ]

        await ingest(session, events)

        assert await _vital_row(session, actor, VitalKind.VITALITY) is None

    @pytest.mark.asyncio
    async def test_a_failed_outcome_still_credits_a_nonzero_share(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        events = [
            make_event(actor=actor, t_ticks=1000, outcome=Outcome.FAIL, ctx=make_ctx(hp_pct=100.0, floor=0)),
            make_event(actor=actor, t_ticks=2000, outcome=Outcome.FAIL, ctx=make_ctx(hp_pct=60.0, floor=0)),
        ]

        await ingest(session, events)

        row = await _vital_row(session, actor, VitalKind.VITALITY)
        assert row is not None
        assert row.use_count > 0.0
        assert row.use_count == pytest.approx(vital_credit_delta(100.0, 60.0, Outcome.FAIL, require_survival=True))

    @pytest.mark.asyncio
    async def test_healing_between_events_credits_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        events = [
            make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=40.0, floor=0)),
            make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=95.0, floor=0)),
        ]

        await ingest(session, events)

        assert await _vital_row(session, actor, VitalKind.VITALITY) is None


class TestIngestCreditsResolve:
    """A2: resolve is will damage dealt *or* taken, so one exchange credits both sides."""

    @pytest.mark.asyncio
    async def test_a_social_exchange_credits_both_the_actor_and_the_target(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(
                actor=actor,
                target=target,
                verb=Verb.INTIMIDATE,
                t_ticks=1000,
                ctx=make_ctx(target_will_pct=100.0, floor=0),
            ),
            make_event(
                actor=actor,
                target=target,
                verb=Verb.INTIMIDATE,
                t_ticks=2000,
                ctx=make_ctx(target_will_pct=55.0, floor=0),
            ),
        ]

        await ingest(session, events)

        expected = vital_credit_delta(100.0, 55.0, Outcome.SUCCESS, require_survival=False)
        actor_row = await _vital_row(session, actor, VitalKind.RESOLVE)
        target_row = await _vital_row(session, target, VitalKind.RESOLVE)
        assert actor_row is not None
        assert target_row is not None
        assert actor_row.use_count == pytest.approx(expected)
        assert target_row.use_count == pytest.approx(expected)

    @pytest.mark.asyncio
    async def test_a_will_broken_outright_still_credits(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Unlike vitality, resolve has no survival gate -- a will driven to zero is the exchange."""
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(
                actor=actor,
                target=target,
                verb=Verb.PERSUADE,
                t_ticks=1000,
                ctx=make_ctx(target_will_pct=100.0, floor=0),
            ),
            make_event(
                actor=actor,
                target=target,
                verb=Verb.PERSUADE,
                t_ticks=2000,
                ctx=make_ctx(target_will_pct=0.0, floor=0),
            ),
        ]

        await ingest(session, events)

        row = await _vital_row(session, target, VitalKind.RESOLVE)
        assert row is not None
        assert row.use_count > 0.0

    @pytest.mark.asyncio
    async def test_a_target_that_never_acts_still_gets_its_own_rows(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The widened lock set exists for exactly this body: it is only ever a ``target``."""
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(
                actor=actor, target=target, verb=Verb.SOOTHE, t_ticks=1000, ctx=make_ctx(target_will_pct=90.0, floor=0)
            ),
            make_event(
                actor=actor, target=target, verb=Verb.SOOTHE, t_ticks=2000, ctx=make_ctx(target_will_pct=30.0, floor=0)
            ),
        ]

        await ingest(session, events)

        assert await _progress(session, target) is not None
        assert await _vital_row(session, target, VitalKind.RESOLVE) is not None
        assert await _vital_row(session, target, VitalKind.VITALITY) is None

    @pytest.mark.asyncio
    async def test_an_event_with_no_will_reading_credits_no_resolve(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(actor=actor, target=target, t_ticks=1000, ctx=make_ctx(target_will_pct=100.0, floor=0)),
            make_event(actor=actor, target=target, t_ticks=2000, ctx=make_ctx(target_will_pct=None, floor=0)),
        ]

        await ingest(session, events)

        assert await _vital_row(session, actor, VitalKind.RESOLVE) is None
        assert await _vital_row(session, target, VitalKind.RESOLVE) is None


class TestIngestVitalIdempotency:
    @pytest.mark.asyncio
    async def test_a_replayed_event_credits_vitals_exactly_once(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Vitals ride the same ``ingested_event_service.claim_events`` ledger verb proficiency does."""
        actor = actor_factory()
        first = make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0))
        second = make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0))

        await ingest(session, [first, second])
        row = await _vital_row(session, actor, VitalKind.VITALITY)
        assert row is not None
        after_first_pass = row.use_count

        await ingest(session, [first, second])

        await session.refresh(row)
        assert row.use_count == pytest.approx(after_first_pass)


class TestIngestVitalLocking:
    @pytest.mark.asyncio
    async def test_one_lock_batch_per_table_covers_the_actor_and_the_target(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        count_for_update_statements: ForUpdateCounter,
    ) -> None:
        """Three batched locks -- actor_progress, vital_credit, verb_proficiency -- never an N+1.

        ``floor=0`` holds every actor at their starting depth, so the
        post-commit floor fan-out contributes no locks of its own.
        """
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(
                actor=actor,
                target=target,
                verb=Verb.DECEIVE,
                t_ticks=1000,
                ctx=make_ctx(target_will_pct=100.0, hp_pct=100.0, floor=0),
            ),
            make_event(
                actor=actor,
                target=target,
                verb=Verb.DECEIVE,
                t_ticks=2000,
                ctx=make_ctx(target_will_pct=40.0, hp_pct=70.0, floor=0),
            ),
        ]

        await ingest(session, events)

        assert count_for_update_statements.count == 3
        assert await _progress(session, actor) is not None
        assert await _progress(session, target) is not None


class TestIngestVitalCreditedActors:
    """``ingest``'s widened return: who the caller must mark a growth frame due for."""

    @pytest.mark.asyncio
    async def test_it_names_exactly_the_actors_whose_vitals_moved(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor, target = actor_factory(), actor_factory()
        events = [
            make_event(
                actor=actor,
                target=target,
                verb=Verb.INTIMIDATE,
                t_ticks=1000,
                ctx=make_ctx(target_will_pct=100.0, floor=0),
            ),
            make_event(
                actor=actor,
                target=target,
                verb=Verb.INTIMIDATE,
                t_ticks=2000,
                ctx=make_ctx(target_will_pct=20.0, floor=0),
            ),
        ]

        _deltas, credited = await ingest(session, events)

        assert credited == {actor, target}

    @pytest.mark.asyncio
    async def test_a_batch_that_credits_only_verb_proficiency_names_nobody(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Deliberately not ``{delta.actor for delta in deltas}``: that fires on every event."""
        actor = actor_factory()

        deltas, credited = await ingest(session, [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=0))])

        assert len(deltas) == 1
        assert credited == set()


class TestIngestVitalMetrics:
    @pytest.mark.asyncio
    async def test_the_counter_increments_once_per_credited_vitals_delta(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        before = _vital_counter_value(VitalKind.VITALITY)

        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(actor=actor, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
            ],
        )

        assert _vital_counter_value(VitalKind.VITALITY) == pytest.approx(before + 1)


def _meditation(
    actor: str, floor: int, t_ms: int = 0, *, exhaustion_cleared: float = 10.0, exhaustion_residue: float = 0.0
) -> MeditatePayload:
    return MeditatePayload(
        actor=actor,
        floor=floor,
        t_ms=t_ms,
        exhaustion_cleared=exhaustion_cleared,
        exhaustion_residue=exhaustion_residue,
    )


class TestCreditMeditation:
    """RFC 0006 A1: a meditation credits calm, and nothing else on the body moves.

    Deliberately holds no idempotency case. ``credit_meditation`` is not
    idempotent by design -- the once-per-``(actor, floor)`` bound belongs to the
    link (per run through the ledger, per socket as the fallback) -- and a test
    here asserting otherwise would read as if this service owned a guarantee it
    does not.
    """

    @pytest.mark.asyncio
    async def test_a_first_meditation_creates_the_calm_row(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        delta = await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        assert delta.actor == actor
        assert delta.kind is VitalKind.CALM
        assert delta.credit == pytest.approx(CALM_CREDIT_PER_MEDITATION)
        row = await _vital_row(session, actor, VitalKind.CALM)
        assert row is not None
        assert row.use_count == pytest.approx(CALM_CREDIT_PER_MEDITATION)
        assert row.proficiency == pytest.approx(proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION))
        vitals = await credit_service.get_vitals(session, actor)
        assert vitals is not None
        assert vitals.calm_bonus == pytest.approx(calm_bonus(proficiency_from_use_count(CALM_CREDIT_PER_MEDITATION)))

    @pytest.mark.asyncio
    async def test_meditating_on_more_floors_means_more_calm(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """AC1: a body that has meditated repeatedly holds a higher calm, read across floors."""
        shallow, deep = actor_factory(), actor_factory()

        await credit_service.credit_meditation(session, _meditation(shallow, floor=1))
        for floor in range(1, 6):
            await credit_service.credit_meditation(session, _meditation(deep, floor=floor))

        shallow_row = await _vital_row(session, shallow, VitalKind.CALM)
        deep_row = await _vital_row(session, deep, VitalKind.CALM)
        assert shallow_row is not None
        assert deep_row is not None
        assert deep_row.proficiency > shallow_row.proficiency
        shallow_vitals = await credit_service.get_vitals(session, shallow)
        deep_vitals = await credit_service.get_vitals(session, deep)
        assert shallow_vitals is not None
        assert deep_vitals is not None
        assert shallow_vitals.calm_bonus is not None
        assert deep_vitals.calm_bonus is not None
        assert deep_vitals.calm_bonus > shallow_vitals.calm_bonus

    @pytest.mark.asyncio
    async def test_neither_the_floor_nor_the_clock_changes_what_one_meditation_is_worth(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """D-CALM: no duration, no channel, no timer -- a body meditates deeper, never longer."""
        early, late = actor_factory(), actor_factory()

        await credit_service.credit_meditation(session, _meditation(early, floor=0, t_ms=0))
        await credit_service.credit_meditation(session, _meditation(late, floor=7, t_ms=999999999))

        early_row = await _vital_row(session, early, VitalKind.CALM)
        late_row = await _vital_row(session, late, VitalKind.CALM)
        assert early_row is not None
        assert late_row is not None
        assert early_row.use_count == pytest.approx(late_row.use_count)

    @pytest.mark.asyncio
    async def test_it_touches_no_other_kind_and_no_other_body(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor, bystander = actor_factory(), actor_factory()

        await credit_service.credit_meditation(session, _meditation(actor, floor=2))

        for kind in (VitalKind.VITALITY, VitalKind.RESOLVE, VitalKind.LUCK):
            assert await _vital_row(session, actor, kind) is None
        assert await _vital_row(session, bystander, VitalKind.CALM) is None

    @pytest.mark.asyncio
    async def test_it_records_no_depth(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        """Advancing ``actor_progress`` would trigger generation of the floor below."""
        actor = actor_factory()

        await credit_service.credit_meditation(session, _meditation(actor, floor=3))

        assert await _progress(session, actor) is None
        assert await credit_service.get_last_seen_floor(session, actor) == 0

    @pytest.mark.asyncio
    async def test_it_claims_nothing_in_the_ledger(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The link owns the bound (per run through the ledger, per socket as fallback), so this writes no claim."""
        actor = actor_factory()

        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        claimed = await session.execute(
            select(func.count()).select_from(IngestedEvent).where(col(IngestedEvent.event_id).like("meditate|%"))
        )
        assert claimed.scalar_one() == 0

    @pytest.mark.asyncio
    async def test_the_counter_increments_once_per_credited_meditation(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        before = _vital_counter_value(VitalKind.CALM)

        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        assert _vital_counter_value(VitalKind.CALM) == pytest.approx(before + 1)

    @pytest.mark.asyncio
    async def test_a_further_meditation_advances_the_calm_rows_updated_at(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Calm shares the vital upsert, so a meditation restamps the row as well as crediting it (#210)."""
        actor = actor_factory()
        old = datetime.now(UTC) - timedelta(days=60)
        await _seed_vitals(session, actor, 10.0, kinds=(VitalKind.CALM,), updated_at=old)

        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        [stamp] = (await _stamps(session, actor))["vital_credit"]
        assert stamp > old


class TestCreditMeditationConcurrency:
    """The ``vital_credit`` row lock, not luck, serializes two meditations on one body.

    Both cases use two distinct floors for one actor: without a ledger claim
    there is nothing to make two identical frames collide, so the contention
    under test is the row lock alone.
    """

    @pytest.mark.asyncio
    async def test_two_meditations_on_a_warm_row_lose_no_update(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """A committed warm-up creates the row, so the only contention left is the lock.

        Drop ``with_for_update`` from ``_claim_and_lock_rows`` and this reports
        two credits' total instead of three.
        """
        actor = actor_factory()
        async with session_maker() as warmup_session:
            await credit_service.credit_meditation(warmup_session, _meditation(actor, floor=0))

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains=VITAL_SELECT_MARKER)
            lock_vital_rows = credit_service._lock_vital_rows
            monkeypatch.setattr(
                credit_service,
                "_lock_vital_rows",
                gate.wrap(lock_vital_rows, pause_session=session_1, until=fired),
            )
            try:
                await asyncio.wait_for(
                    asyncio.gather(
                        credit_service.credit_meditation(session_1, _meditation(actor, floor=1)),
                        credit_service.credit_meditation(session_2, _meditation(actor, floor=2)),
                    ),
                    timeout=GATE_TIMEOUT_SECONDS,
                )
            finally:
                gate.remove_all()

        async with session_maker() as verify_session:
            row = await _vital_row(verify_session, actor, VitalKind.CALM)

        assert row is not None
        expected = 3 * CALM_CREDIT_PER_MEDITATION
        assert row.use_count == pytest.approx(expected)
        assert row.proficiency == pytest.approx(proficiency_from_use_count(expected))

    @pytest.mark.asyncio
    async def test_two_first_meditations_race_to_create_the_row(
        self,
        engine: AsyncEngine,
        session_maker: async_sessionmaker[AsyncSession],
        monkeypatch: pytest.MonkeyPatch,
        actor_factory: Callable[[], str],
    ) -> None:
        """No warm-up: the first-write race the ledger claim used to run in front of.

        Session 2 provably waits on session 1's uncommitted row, so the two
        claims settle into one row rather than one losing the other's credit.
        """
        actor = actor_factory()

        gate = StatementGate(engine)
        async with session_maker() as session_1, session_maker() as session_2:
            fired = gate.event_for(await session_2.connection(), statement_contains=VITAL_INSERT_MARKER)
            lock_vital_rows = credit_service._lock_vital_rows
            monkeypatch.setattr(
                credit_service,
                "_lock_vital_rows",
                gate.wrap(lock_vital_rows, pause_session=session_1, until=fired),
            )
            try:
                await asyncio.wait_for(
                    asyncio.gather(
                        credit_service.credit_meditation(session_1, _meditation(actor, floor=1)),
                        credit_service.credit_meditation(session_2, _meditation(actor, floor=2)),
                    ),
                    timeout=GATE_TIMEOUT_SECONDS,
                )
            finally:
                gate.remove_all()

        async with session_maker() as verify_session:
            rows = await verify_session.execute(
                select(VitalCredit).where(col(VitalCredit.actor) == actor, col(VitalCredit.kind) == VitalKind.CALM)
            )
            calm_rows = list(rows.scalars().all())

        assert len(calm_rows) == 1
        assert calm_rows[0].use_count == pytest.approx(2 * CALM_CREDIT_PER_MEDITATION)


class TestGetVitals:
    """Adopted Assumption 4: ``vitals`` rides a frame iff the actor has any vital credit."""

    @pytest.mark.asyncio
    async def test_an_actor_with_no_vital_credit_has_no_vitals(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await credit_service.get_vitals(session, actor_factory()) is None

    @pytest.mark.asyncio
    async def test_it_maps_vitality_and_resolve_onto_their_pools(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A strike grows vitality, not body: the dex verbs alone grow the body pool (RFC 0015 A2)."""
        actor = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
            ],
        )

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        vitality = await _vital_row(session, actor, VitalKind.VITALITY)
        assert vitality is not None
        assert vitals.hp_max_bonus == pytest.approx(hp_max_bonus(vitality.proficiency))
        assert vitals.will_max_bonus == 0.0
        assert vitals.mana_max_bonus == 0.0
        assert vitals.body_max_bonus is None

    @pytest.mark.asyncio
    async def test_an_actor_without_calm_emits_no_calm_key_at_all(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """S1: absent means the base depth, so a body with no meditation history sends nothing."""
        actor = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
            ],
        )

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.calm_bonus is None
        assert set(vitals.model_dump(mode="json")) == {"hp_max_bonus", "will_max_bonus", "mana_max_bonus"}

    @pytest.mark.asyncio
    async def test_a_calm_only_actor_carries_zero_pool_figures_and_its_calm(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Calm feeds no pool, so it opens the object without opening the three pool figures."""
        actor = actor_factory()
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.hp_max_bonus == 0.0
        assert vitals.will_max_bonus == 0.0
        assert vitals.mana_max_bonus == 0.0
        row = await _vital_row(session, actor, VitalKind.CALM)
        assert row is not None
        assert vitals.calm_bonus == pytest.approx(calm_bonus(row.proficiency))
        assert vitals.calm_bonus is not None
        assert vitals.calm_bonus > 0.0

    @pytest.mark.asyncio
    async def test_calm_does_not_open_the_pool_gate_for_an_actor_with_verbs(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A dodge grows the body row, which opens the gate; a meditation alone never does, and adds no mana."""
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))])
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.body_max_bonus is not None
        assert vitals.body_max_bonus > 0.0
        assert vitals.mana_max_bonus == 0.0
        assert vitals.hp_max_bonus == 0.0
        assert vitals.will_max_bonus == 0.0

    @pytest.mark.asyncio
    async def test_a_real_vital_row_reports_exactly_what_it_did_before_plus_calm(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(hp_pct=60.0, floor=0)),
                make_event(actor=actor, verb=Verb.DODGE, t_ticks=3000, ctx=make_ctx(hp_pct=60.0, floor=0)),
            ],
        )
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        vitality = await _vital_row(session, actor, VitalKind.VITALITY)
        assert vitality is not None
        assert vitals.hp_max_bonus == pytest.approx(hp_max_bonus(vitality.proficiency))
        body = await _vital_row(session, actor, VitalKind.BODY)
        assert body is not None
        assert vitals.body_max_bonus == pytest.approx(body_max_bonus(body.proficiency))
        assert vitals.mana_max_bonus == 0.0
        assert vitals.calm_bonus is not None

    @pytest.mark.asyncio
    async def test_a_fully_decayed_calm_row_reports_the_untrained_figure(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A death floors calm at the untrained baseline, so its row reports that figure, not zero."""
        actor = actor_factory()
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))
        await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:calm")
        await session.commit()

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.calm_bonus == pytest.approx(calm_bonus(UNTRAINED_PROFICIENCY))
        assert vitals.hp_max_bonus == 0.0
        assert vitals.will_max_bonus == 0.0
        assert vitals.mana_max_bonus == 0.0

    @pytest.mark.asyncio
    async def test_a_calm_row_wiped_before_the_floor_reports_an_explicit_zero(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """S1 reads 0.0 and absent alike as the base depth; the row is what decides which is sent."""
        actor = actor_factory()
        await _seed_vitals(session, actor, 0.0, kinds=(VitalKind.CALM,))

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.calm_bonus == 0.0

    @pytest.mark.asyncio
    async def test_a_fully_decayed_body_row_reports_an_explicit_zero(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A death floors the body at the untrained baseline; the row still sends a zero figure (RFC 0015 A2)."""
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))])
        await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:body")
        await session.commit()

        vitals = await credit_service.get_vitals(session, actor)

        assert vitals is not None
        assert vitals.body_max_bonus == 0.0
        assert vitals.mana_max_bonus == 0.0


class TestGetVerbModifiers:
    """A3 (D-VERBMOD): per-verb modifiers proficiency implies, gated like ``get_vitals``."""

    @pytest.mark.asyncio
    async def test_an_actor_with_no_verb_use_has_no_verbs(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await credit_service.get_verb_modifiers(session, actor_factory()) is None

    @pytest.mark.asyncio
    async def test_zero_proficiency_yields_a_near_identity_modifier(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))])

        modifiers = await credit_service.get_verb_modifiers(session, actor)

        assert modifiers is not None
        dodge = modifiers[Verb.DODGE]
        assert dodge.cost == pytest.approx(0.0, abs=5.0)
        assert dodge.range == pytest.approx(0.0, abs=5.0)

    @pytest.mark.asyncio
    async def test_capped_proficiency_is_clamped_to_the_effect_validators_range(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VerbProficiency(actor=actor, verb=Verb.DODGE, use_count=0.0, proficiency=100.0))
        await session.commit()

        modifiers = await credit_service.get_verb_modifiers(session, actor)

        assert modifiers is not None
        dodge = modifiers[Verb.DODGE]
        multipliers = base_curve_modifiers(Verb.DODGE, 100.0)
        for param, value in (("cost", dodge.cost), ("range", dodge.range)):
            target = f"verb.dodge.{param}"
            bounds = clamps.allowed_range(target, EffectOp.MUL)
            assert bounds is not None
            clamped_multiplier = min(max(multipliers[target], bounds[0]), bounds[1])
            assert value == pytest.approx(verb_modifier_delta(Verb.DODGE, param, clamped_multiplier))

    @pytest.mark.asyncio
    async def test_it_is_scoped_to_the_actor_it_names(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        trained, untrained = actor_factory(), actor_factory()
        await ingest(session, [make_event(actor=trained, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))])

        assert await credit_service.get_verb_modifiers(session, untrained) is None
        assert await credit_service.get_verb_modifiers(session, trained) is not None


class TestGetLastSeenFloor:
    @pytest.mark.asyncio
    async def test_an_unknown_actor_reads_zero(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        assert await credit_service.get_last_seen_floor(session, actor_factory()) == 0

    @pytest.mark.asyncio
    async def test_it_reads_the_actors_recorded_depth(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, ctx=make_ctx(floor=4))])

        assert await credit_service.get_last_seen_floor(session, actor) == 4


class TestDecayAuditIsExplicit:
    """Vital decay requires an explicit audit key at its mutation boundary."""

    @pytest.mark.asyncio
    async def test_omitting_audit_context_cannot_persist_decay(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=VitalKind.VITALITY, use_count=0.0, proficiency=40.0))
        await session.commit()

        decay_without_audit = cast(Any, credit_service.decay_vitals_by)
        with pytest.raises(TypeError):
            await decay_without_audit(session, actor, 15.0)

        row = await _vital_row(session, actor, VitalKind.VITALITY)
        assert row is not None
        assert row.proficiency == 40.0

    @pytest.mark.asyncio
    async def test_an_explicit_death_key_writes_one_audit_row_per_pool_it_moves(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=VitalKind.VITALITY, use_count=0.0, proficiency=40.0))
        await session.commit()
        key = f"replay:{actor}:death"

        await ingested_event_service.claim_events(session, {key})
        await credit_service.decay_vitals_by(session, actor, 15.0, death_replay_key=key)
        await session.commit()

        rows = await session.execute(
            select(ActivityLog).where(col(ActivityLog.resource_type) == credit_service.VITAL_DECAY_RESOURCE_TYPE)
        )
        audited = list(rows.scalars().all())
        assert len(audited) == 1
        assert audited[0].details["replay_key"] == key
        assert audited[0].details["kind"] == VitalKind.VITALITY.value


class TestDecayVitalsBy:
    @pytest.mark.asyncio
    async def test_an_actor_with_no_rows_decays_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        decayed = await credit_service.decay_vitals_by(session, actor, 10.0, death_replay_key=f"test:{actor}:empty")

        assert decayed == dict.fromkeys(VitalKind, 0.0)

    @pytest.mark.asyncio
    async def test_it_subtracts_from_every_kind_the_actor_holds(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=VitalKind.VITALITY, use_count=0.0, proficiency=40.0))
        await session.commit()

        decayed = await credit_service.decay_vitals_by(session, actor, 15.0, death_replay_key=f"test:{actor}:vitality")
        await session.commit()

        assert decayed[VitalKind.VITALITY] == pytest.approx(15.0)
        assert decayed[VitalKind.RESOLVE] == 0.0
        row = await _vital_row(session, actor, VitalKind.VITALITY)
        assert row is not None
        assert row.proficiency == pytest.approx(25.0)
        assert row.use_count == pytest.approx(use_count_from_proficiency(25.0))

    @pytest.mark.asyncio
    async def test_it_reports_what_it_actually_took_when_the_row_runs_out(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=VitalKind.RESOLVE, use_count=0.0, proficiency=5.0))
        await session.commit()

        decayed = await credit_service.decay_vitals_by(session, actor, 20.0, death_replay_key=f"test:{actor}:resolve")
        await session.commit()

        assert decayed[VitalKind.RESOLVE] == pytest.approx(5.0 - UNTRAINED_PROFICIENCY)
        row = await _vital_row(session, actor, VitalKind.RESOLVE)
        assert row is not None
        assert row.proficiency == pytest.approx(UNTRAINED_PROFICIENCY)

    @pytest.mark.asyncio
    async def test_it_creates_no_row_for_a_kind_the_actor_has_never_earned(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Decay must not mint the very row ``get_vitals`` uses to decide there is growth to send."""
        actor = actor_factory()

        await credit_service.decay_vitals_by(session, actor, 10.0, death_replay_key=f"test:{actor}:none")
        await session.commit()

        assert await _vital_row(session, actor, VitalKind.VITALITY) is None
        assert await credit_service.get_vitals(session, actor) is None

    @pytest.mark.asyncio
    async def test_calm_pays_the_same_half_share_of_a_death_as_the_other_vitals(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """D-VITALS: calm decays at the same half rate, which it gets for free from the loop over kinds."""
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=VitalKind.CALM, use_count=0.0, proficiency=40.0))
        await session.commit()
        amount = vitals_decay_amount(20.0)

        decayed = await credit_service.decay_vitals_by(session, actor, amount, death_replay_key=f"test:{actor}:calm")
        await session.commit()

        assert decayed[VitalKind.CALM] == pytest.approx(amount)
        row = await _vital_row(session, actor, VitalKind.CALM)
        assert row is not None
        assert row.proficiency == pytest.approx(40.0 - amount)
        assert row.use_count == pytest.approx(use_count_from_proficiency(40.0 - amount))

    @pytest.mark.asyncio
    @pytest.mark.parametrize("kind", list(VitalKind))
    async def test_a_death_never_takes_any_vital_below_the_untrained_baseline(
        self, session: AsyncSession, actor_factory: Callable[[], str], kind: VitalKind
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, 40.0, kinds=(kind,))

        decayed = await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:floor")
        await session.commit()

        assert decayed[kind] == pytest.approx(40.0 - UNTRAINED_PROFICIENCY)
        row = await _vital_row(session, actor, kind)
        assert row is not None
        assert row.proficiency == pytest.approx(UNTRAINED_PROFICIENCY)
        assert row.use_count == 0.0
        (audit,) = await _vital_decay_audits(session, actor)
        assert audit["kind"] == kind.value
        assert audit["before"]["proficiency"] == pytest.approx(40.0)
        assert audit["after"] == {"proficiency": row.proficiency, "use_count": row.use_count}
        assert audit["amount_taken"] == pytest.approx(decayed[kind])

    @pytest.mark.asyncio
    @pytest.mark.parametrize("proficiency", [0.0, UNTRAINED_PROFICIENCY / 2])
    @pytest.mark.parametrize("kind", list(VitalKind))
    async def test_a_row_below_the_baseline_is_neither_raised_nor_taken_from(
        self, session: AsyncSession, actor_factory: Callable[[], str], kind: VitalKind, proficiency: float
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, proficiency, kinds=(kind,))

        await _assert_death_leaves_the_row_alone(session, actor, kind)

    @pytest.mark.asyncio
    @pytest.mark.parametrize("kind", list(VitalKind))
    async def test_a_row_at_the_baseline_has_nothing_taken(
        self, session: AsyncSession, actor_factory: Callable[[], str], kind: VitalKind
    ) -> None:
        actor = actor_factory()
        session.add(VitalCredit(actor=actor, kind=kind, use_count=0.0, proficiency=UNTRAINED_PROFICIENCY))
        await session.commit()

        await _assert_death_leaves_the_row_alone(session, actor, kind)

    @pytest.mark.asyncio
    async def test_a_death_leaves_con_and_lck_at_the_neutral_attribute(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, 40.0, kinds=(VitalKind.VITALITY, VitalKind.LUCK))
        await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:neutral")
        await session.commit()

        attributes = await credit_service.get_attributes(session, actor, None)

        assert attributes is not None
        assert attributes.con == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)
        assert attributes.lck == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)


def _survived_red(*, success: bool) -> RedRoll:
    return RedRoll(deficit_pct=40.0, chance=0.6, success=success)


class TestIngestCreditsLuck:
    """D-ATTR: ``lck`` grows on reds survived, and on nothing else."""

    @pytest.mark.asyncio
    async def test_a_survived_red_roll_credits_luck(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        await ingest(
            session,
            [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=0, red=_survived_red(success=True)))],
        )

        row = await _vital_row(session, actor, VitalKind.LUCK)
        assert row is not None
        assert row.use_count == pytest.approx(LUCK_CREDIT_PER_SURVIVED_ROLL)
        assert row.proficiency == pytest.approx(proficiency_from_use_count(LUCK_CREDIT_PER_SURVIVED_ROLL))

    @pytest.mark.asyncio
    async def test_luck_accumulates_across_survived_rolls(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Unlike vitality, a red roll is a reading in its own right -- the first one already counts."""
        actor = actor_factory()

        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=0, red=_survived_red(success=True))),
                make_event(actor=actor, t_ticks=2000, ctx=make_ctx(floor=0, red=_survived_red(success=True))),
            ],
        )

        row = await _vital_row(session, actor, VitalKind.LUCK)
        assert row is not None
        assert row.use_count == pytest.approx(2 * LUCK_CREDIT_PER_SURVIVED_ROLL)

    @pytest.mark.asyncio
    async def test_a_failed_red_roll_credits_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()

        await ingest(
            session,
            [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=0, red=_survived_red(success=False)))],
        )

        assert await _vital_row(session, actor, VitalKind.LUCK) is None

    @pytest.mark.asyncio
    async def test_an_event_that_never_went_to_the_red_credits_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Mana covered the cost, so there was no gamble to survive."""
        actor = actor_factory()

        await ingest(session, [make_event(actor=actor, t_ticks=1000, ctx=make_ctx(floor=0))])

        assert await _vital_row(session, actor, VitalKind.LUCK) is None

    @pytest.mark.asyncio
    async def test_it_credits_only_the_actor_who_took_the_gamble(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Resolve lands on both sides of an exchange; a red roll is one body's own risk."""
        actor = actor_factory()
        target = actor_factory()

        await ingest(
            session,
            [
                make_event(
                    actor=actor,
                    target=target,
                    t_ticks=1000,
                    ctx=make_ctx(floor=0, red=_survived_red(success=True)),
                )
            ],
        )

        assert await _vital_row(session, target, VitalKind.LUCK) is None


class TestGetAttributeProfile:
    """The always-full six-key profile the invention prompt conditions on."""

    @pytest.mark.asyncio
    async def test_an_actor_with_no_credit_still_gets_every_attribute(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        profile = await credit_service.get_attribute_profile(session, actor_factory())

        assert sorted(profile) == sorted(ATTRIBUTES)
        assert all(value == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE) for value in profile.values())

    @pytest.mark.asyncio
    async def test_it_reads_con_and_lck_off_the_stored_vital_rows(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(
                    actor=actor,
                    t_ticks=2000,
                    ctx=make_ctx(hp_pct=60.0, floor=0, red=_survived_red(success=True)),
                ),
            ],
        )

        profile = await credit_service.get_attribute_profile(session, actor)

        vitality = await _vital_row(session, actor, VitalKind.VITALITY)
        luck = await _vital_row(session, actor, VitalKind.LUCK)
        assert vitality is not None
        assert luck is not None
        assert profile["con"] == pytest.approx(attribute_on_neutral_scale(con_from_vitality(vitality.proficiency)))
        assert profile["lck"] == pytest.approx(attribute_on_neutral_scale(luck.proficiency))


class TestGetAttributes:
    """D-ATTR: all six attributes ride the refresh frame, gated like ``get_vitals``."""

    @pytest.mark.asyncio
    async def test_an_actor_with_no_credit_at_all_has_no_attributes(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await credit_service.get_attributes(session, actor_factory(), None) is None

    @pytest.mark.asyncio
    async def test_verb_credit_alone_is_enough_to_report_all_six(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """An actor who has only ever dodged still has a ``con`` -- the baseline one."""
        actor = actor_factory()
        await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))])

        attributes = await credit_service.get_attributes(session, actor, None)

        assert attributes is not None
        assert attributes.con == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)

    @pytest.mark.asyncio
    async def test_it_reports_the_same_six_values_the_profile_does(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await ingest(
            session,
            [
                make_event(actor=actor, t_ticks=1000, ctx=make_ctx(hp_pct=100.0, floor=0)),
                make_event(
                    actor=actor,
                    t_ticks=2000,
                    ctx=make_ctx(hp_pct=60.0, floor=0, red=_survived_red(success=True)),
                ),
            ],
        )

        attributes = await credit_service.get_attributes(session, actor, None)
        profile = await credit_service.get_attribute_profile(session, actor)

        assert attributes is not None
        assert attributes.model_dump() == pytest.approx(profile)

    @pytest.mark.asyncio
    async def test_a_calm_only_actor_still_has_nothing_to_say(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """Calm feeds no attribute, so a meditation alone must not open this gate."""
        actor = actor_factory()
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        assert await credit_service.get_attributes(session, actor, None) is None

    @pytest.mark.asyncio
    async def test_calm_moves_no_attribute_in_the_always_full_profile(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await credit_service.credit_meditation(session, _meditation(actor, floor=1))

        profile = await credit_service.get_attribute_profile(session, actor)

        assert sorted(profile) == sorted(ATTRIBUTES)
        assert all(value == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE) for value in profile.values())


class TestPlacedLayerInTheAttributes:
    """RFC 0017 A3: the placed layer is a third reason a body has attributes to report, and both views sum it."""

    @pytest.mark.asyncio
    async def test_no_credit_but_a_placed_layer_reports_neutral_plus_placed(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": 4}))
        placed = await credit_service.get_placed(session, actor)

        attributes = await credit_service.get_attributes(session, actor, placed)

        assert placed is not None
        assert attributes is not None
        assert attributes.dex == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE + 4)
        assert attributes.str == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)

    @pytest.mark.asyncio
    async def test_the_invention_profile_sums_the_layer_too(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, 30.0, kinds=[VitalKind.VITALITY])
        await seed_layer(session, actor, LayerSeed(points={"con": 5}))

        profile = await credit_service.get_attribute_profile(session, actor)

        assert profile["con"] == pytest.approx(attribute_on_neutral_scale(30.0) + 5)
        assert profile["lck"] == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE)

    @pytest.mark.asyncio
    async def test_a_body_with_no_layer_reads_none(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        assert await credit_service.get_placed(session, actor_factory()) is None

    @pytest.mark.asyncio
    async def test_a_non_player_reads_no_layer(self, session: AsyncSession) -> None:
        npc = "npc:persona:x:0"
        await seed_layer(session, npc, LayerSeed(points={"dex": 1}))
        assert await credit_service.get_placed(session, npc) is None

    @pytest.mark.asyncio
    async def test_a_layer_over_the_ceiling_is_clamped_on_read(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """A retune that lowers ``PLACED_CEILING`` must not make a stored layer unsendable."""
        actor = actor_factory()
        await seed_layer(session, actor, LayerSeed(points={"dex": PLACED_CEILING + 5}))

        placed = await credit_service.get_placed(session, actor)

        assert placed is not None
        assert placed.dex == PLACED_CEILING


class TestGrownPools:
    """RFC 0015 A2: body grows by dex-governing verbs, mana by mana spent and survived; decay floors both."""

    @pytest.mark.asyncio
    async def test_dex_verbs_grow_the_body_and_a_strike_does_not(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        dodge = make_event(actor=actor, verb=Verb.DODGE, t_ticks=1000, ctx=make_ctx(floor=0))
        strike = make_event(actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(floor=0))
        await ingest(session, [dodge, strike])

        body = await _vital_row(session, actor, VitalKind.BODY)
        assert body is not None
        assert body.use_count == pytest.approx(body_credit_delta(dodge))
        vitals = await credit_service.get_vitals(session, actor)
        assert vitals is not None
        assert vitals.body_max_bonus == pytest.approx(body_max_bonus(body.proficiency))
        assert vitals.body_max_bonus is not None
        assert vitals.body_max_bonus > 0.0

    @pytest.mark.asyncio
    async def test_mana_spent_and_survived_grows_the_mana_pool_after_a_first_reading(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        first = make_event(actor=actor, verb=Verb.STRIKE, t_ticks=1000, ctx=make_ctx(mana_pct=70.0, floor=0))
        spend = make_event(
            actor=actor, verb=Verb.STRIKE, t_ticks=2000, ctx=make_ctx(mana_pct=40.0, hp_pct=100.0, floor=0)
        )
        await ingest(session, [first, spend])

        mana = await _vital_row(session, actor, VitalKind.MANA)
        assert mana is not None
        assert mana.use_count == pytest.approx(mana_spend_credit_delta(70.0, spend))
        vitals = await credit_service.get_vitals(session, actor)
        assert vitals is not None
        assert vitals.mana_max_bonus > 0.0
        assert vitals.body_max_bonus is None

    @pytest.mark.asyncio
    async def test_a_fresh_dodge_crosses_no_whole_point_and_owes_no_frame(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        _, credited = await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, ctx=make_ctx(floor=0))])

        assert await _vital_row(session, actor, VitalKind.BODY) is not None
        assert credited == set()

    @pytest.mark.asyncio
    async def test_a_body_just_under_a_step_owes_a_frame_when_a_dodge_crosses_it(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, _proficiency_at_bonus(0.499), kinds=(VitalKind.BODY,))

        _, credited = await ingest(session, [make_event(actor=actor, verb=Verb.DODGE, ctx=make_ctx(floor=0))])

        assert credited == {actor}

    @pytest.mark.asyncio
    async def test_a_death_floors_the_body_at_the_untrained_baseline(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_vitals(session, actor, 40.0, kinds=(VitalKind.BODY, VitalKind.MANA))

        taken = await credit_service.decay_vitals_by(session, actor, 500.0, death_replay_key=f"test:{actor}:floor")
        await session.commit()

        assert taken[VitalKind.BODY] == pytest.approx(40.0 - UNTRAINED_PROFICIENCY)
        for kind in (VitalKind.BODY, VitalKind.MANA):
            row = await _vital_row(session, actor, kind)
            assert row is not None
            assert row.proficiency == pytest.approx(UNTRAINED_PROFICIENCY)
            assert row.use_count == 0.0
        vitals = await credit_service.get_vitals(session, actor)
        assert vitals is not None
        assert vitals.body_max_bonus == 0.0
        assert vitals.mana_max_bonus == 0.0


def _proficiency_at_bonus(figure: float) -> float:
    """The proficiency whose earned body figure is ``figure``, by inverting the linear part of the curve."""
    return UNTRAINED_PROFICIENCY + figure * 100.0 / BODY_MAX_BONUS_CAP
