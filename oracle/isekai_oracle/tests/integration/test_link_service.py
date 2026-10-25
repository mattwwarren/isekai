"""The link's ingest pipeline and its grant-delivery bookkeeping (RFC 0001 C1).

``ingest_events`` is the one place credit, motifs and invention run in
sequence, so the ordering assertion below is the contract: a crossing the motif
engine has not seen yet cannot enqueue an invention job, and a job enqueued
before the credit commit would run against proficiencies that do not exist.

Integration rather than unit because every step of that sequence is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Sequence
from typing import Any, cast
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor, FloorEvent
from isekai_oracle.contract.link_report import GrantReportPayload, MeditatePayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_grant_reports_total, link_grants_undeliverable_total
from isekai_oracle.domain import run_record
from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.domain.run_record import Fact, RunRecord
from isekai_oracle.domain.skill_progress import use_count_from_proficiency
from isekai_oracle.floors import service as floor_service
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.verb_proficiency import ProficiencyDelta
from isekai_oracle.motifs.compiler import CompiledMotif, compile_motif
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.export import motif_document
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import (
    body_service,
    credit_service,
    link_service,
    mining_service,
    skill_service,
    teaching_service,
)
from isekai_oracle.services.body_service import BodyState
from isekai_oracle.services.link_service import LINK_CROSSING_SKIP_REASON_HELD_MOTIF, LINK_CROSSING_SKIPPED_HELD
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.events import LONG_GAP_MS, make_ctx, make_event, make_turn_event
from isekai_oracle.tests.helpers.logs import (
    capture_logs,
    logged_events,
    logged_extra_fields,
    logged_named,
    logged_number,
    logged_text,
)
from isekai_oracle.tests.helpers.mining import (
    MINED_MOTIF_ID,
    expected_crossings,
    mined_motif_document,
    mining_events,
)
from isekai_oracle.tests.integration.support.bodies import body_row_is_locked, body_rows
from isekai_oracle.tests.integration.support.credit import committed_claim
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.grant_reports import counter_value
from isekai_oracle.tests.integration.support.invention import _taught_jobs
from isekai_oracle.tests.integration.support.link_frames import LinkLogs, skills_fired_event
from isekai_oracle.tests.integration.support.runs import run_row, seed_run
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory
from isekai_oracle.tests.integration.support.wheel import turn_and_commit
from isekai_oracle.tests.unit.motifs.test_model_mined import MINED_DOC

CROWD = "crowd_intimidate"
HITS_TO_CROSS = 7
STEP_MS = 1000

FREQUENCY_MOTIF = "dodge_burst"
SEQUENCE_MOTIF = "dodge_then_strike"
SOCIAL_MOTIF = "observe_then_intimidate"
_REORDER_MOTIF_IDS = {FREQUENCY_MOTIF, SEQUENCE_MOTIF, SOCIAL_MOTIF}

# The replay split (event count kept in the "older", second-delivered call) per run, tuned to
# actually reproduce the bug for each motif kind -- splitting elsewhere in a run does not reliably
# diverge. `evaluate_frequency` and `_match_backwards`'s own membership tests are symmetric in
# event *order* (a set/backward-scan test, not a position test), so neither motif's crossing
# *count* is order-sensitive by itself -- but the buggy `_append_trimmed` still corrupts *which*
# events compose the winning match (it appends blindly and re-derives the window's cutoff from the
# just-folded event's own t_ticks, so an out-of-order fold can splice stale events from the far side
# of the window into the match). `_frequency_run` and `_social_run` give each event a distinct,
# escalating `telegraph_tier` specifically so a wrong match is visible: `difficulty_tier` averages
# the matched events' tiers, so the corrupted-membership match the bug produces scores differently
# than the correct one. Hand-verified empirically against the unfixed `_append_trimmed` (blind
# `window.append` + cutoff from the just-folded event's own t_ticks): at split=8, frequency's crossing
# comes back `difficulty_tier=1` and social's `difficulty_tier=1`, versus `3` for both an in-order
# stream and the fixed engine. Sequence's split is tuned differently (see `_sequence_run`'s
# docstring) because its bug symptom is a spurious extra crossing, not a mis-scored one.
# A slow body's burst (speed 0.5, 1400 ticks a turn) runs through the same replay: its window is
# counted in its own turns (#442), so it crosses at all, and crosses identically when reordered.
SLOW_FREQUENCY_RUN = "dodge_burst_at_half_speed"
_REPLAY_SPLIT = {FREQUENCY_MOTIF: 8, SEQUENCE_MOTIF: 28, SOCIAL_MOTIF: 8, SLOW_FREQUENCY_RUN: 8}


def _crowd_motifs() -> list[CompiledMotif]:
    """Only ``crowd_intimidate``, so one batch produces exactly one crossing."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id == CROWD]


def _reorder_motifs() -> list[CompiledMotif]:
    """One shipped motif per kind, so a reordered replay is exercised against all three (#105)."""
    return [compiled for compiled in load_shipped_motifs() if compiled.motif.id in _REORDER_MOTIF_IDS]


@pytest.fixture
def reorder_engine() -> MotifEngine:
    engine = MotifEngine(_reorder_motifs())
    link_service.configure(engine)
    return engine


def _frequency_run(actor: str) -> list[Event]:
    """18 dodges on consecutive turns, 300 ticks apart: dodge_burst's span_turns=3 makes every event
    past the 3rd a hit, crossing threshold=10 with margin before the run ends.

    Each dodge carries its own index as ``telegraph_tier``, so the 3 events that end up composing
    the crossing's ``difficulty_tier`` (their tiers, averaged) reveal *which* 3 events the match
    actually used -- `evaluate_frequency`'s membership test itself is a set test keyed on actor_turn
    distance from the newest event, not a position test, so it is symmetric under reordering by
    itself; the bug corrupts things one level up, in which events `_append_trimmed` leaves in the
    window and which one it treats as "newest" for that distance.
    """
    return [
        make_event(
            actor=actor, verb=Verb.DODGE, t_ticks=index * 300, actor_turn=index, ctx=make_ctx(telegraph_tier=index)
        )
        for index in range(18)
    ]


def _slow_frequency_run(actor: str) -> list[Event]:
    """``_frequency_run`` played by a body at speed 0.5: the same 18 dodges on consecutive turns,
    each turn 1400 ticks apart. Under the old authored 2000-tick window only two dodges ever fit,
    so this run never crossed at all."""
    return [
        make_turn_event(index, speed=0.5, actor=actor, verb=Verb.DODGE, ctx=make_ctx(telegraph_tier=index))
        for index in range(18)
    ]


def _sequence_run(actor: str) -> list[Event]:
    """20 dodge-then-strike pairs on consecutive turns, 1500 ticks apart with a 200-tick internal
    gap: dodge_then_strike's max_gap_turns=1 matches every pair, crossing threshold=12 with margin.

    The dodges alone (1500 ticks, two turns apart) also sit close enough together to spuriously
    cross ``dodge_burst`` (span_turns=3, count=3, a window of three own turns) under the bug once the
    replay split below reorders them -- the same window-ordering defect, visible through a second motif sharing the
    reorder_engine. Hand-verified empirically (splitting at event 28 of 40): the buggy engine
    reports both a ``dodge_then_strike`` crossing and a spurious extra ``dodge_burst`` crossing on
    the reordered delivery, while an in-order stream reports only the legitimate
    ``dodge_then_strike`` one; the fix removes the spurious crossing, converging the two.
    """
    events: list[Event] = []
    for index in range(20):
        base = index * 1500
        events.append(make_event(actor=actor, verb=Verb.DODGE, t_ticks=base, actor_turn=2 * index))
        events.append(make_event(actor=actor, verb=Verb.STRIKE, t_ticks=base + 200, actor_turn=2 * index + 1))
    return events


def _social_run(actor: str) -> list[Event]:
    """9 observe-then-intimidate pairs on consecutive turns, 2000 ticks apart with a 500-tick
    internal gap, same default target: observe_then_intimidate's max_gap_turns=6 matches every
    pair, crossing threshold=6 with margin.

    Each pair carries the pair's index as ``telegraph_tier`` on both steps, for the same reason as
    `_frequency_run`: `_match_backwards`'s own scan always resolves each step's immediately
    preceding partner first, so it is symmetric under reordering by itself -- but a wrong "newest"
    from the buggy `_append_trimmed` still corrupts which pair actually ends the window, and a
    distinct tier per pair makes that visible in the crossing's ``difficulty_tier``.
    """
    events: list[Event] = []
    for index in range(9):
        base = index * 2000
        tier = make_ctx(telegraph_tier=index)
        events.append(make_event(actor=actor, verb=Verb.OBSERVE, t_ticks=base, actor_turn=2 * index, ctx=tier))
        events.append(
            make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=base + 500, actor_turn=2 * index + 1, ctx=tier)
        )
    return events


_REORDER_RUNS: dict[str, Callable[[str], list[Event]]] = {
    FREQUENCY_MOTIF: _frequency_run,
    SEQUENCE_MOTIF: _sequence_run,
    SOCIAL_MOTIF: _social_run,
    SLOW_FREQUENCY_RUN: _slow_frequency_run,
}


def _crossing_run(actor: str) -> list[Event]:
    return [
        make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=index * STEP_MS, ctx=make_ctx(enemies_in_range=3))
        for index in range(HITS_TO_CROSS)
    ]


@pytest.fixture
def crowd_engine() -> MotifEngine:
    engine = MotifEngine(_crowd_motifs())
    link_service.configure(engine)
    return engine


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    return actor_factory()


class TestPipelineOrder:
    async def test_it_calls_credit_then_motifs_then_invention(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        calls: list[str] = []
        real_credit = credit_service.ingest
        real_batch = crowd_engine.ingest_batch

        async def record_credit(db: AsyncSession, events: list[Event]) -> tuple[list[ProficiencyDelta], set[str]]:
            calls.append("credit")
            return await real_credit(db, events)

        async def record_batch(db: AsyncSession, events: Sequence[Event]) -> list[MotifCrossing]:
            calls.append("motifs")
            return await real_batch(db, events)

        async def record_enqueue(_db: AsyncSession, _crossing: MotifCrossing) -> UUID:
            calls.append("invention")
            return uuid4()

        monkeypatch.setattr(credit_service, "ingest", record_credit)
        monkeypatch.setattr(crowd_engine, "ingest_batch", record_batch)
        monkeypatch.setattr(invention_service, "enqueue", record_enqueue)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert calls == ["credit", "motifs", "invention"]

    async def test_a_batch_that_crosses_nothing_enqueues_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert crowd_engine is not None
        enqueued: list[MotifCrossing] = []

        async def record_enqueue(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            enqueued.append(crossing)
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", record_enqueue)

        await link_service.ingest_events(session, _crossing_run(actor)[:2])

        assert enqueued == []

    async def test_an_empty_batch_is_a_no_op(self, session: AsyncSession, crowd_engine: MotifEngine) -> None:
        assert crowd_engine is not None

        assert await link_service.ingest_events(session, []) == []


class TestGrantsReturned:
    async def test_a_granted_skill_comes_back_as_an_actor_skill_pair(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        granted = await link_service.ingest_events(session, _crossing_run(actor))

        assert [(grant.actor, grant.skill.id) for grant in granted] == [(actor, "skill:tide-step")]
        assert isinstance(granted[0][1], Skill)
        # A shipped trigger: nothing to carry beside the skill (#781).
        assert granted[0].motif is None

    async def test_a_repeat_call_does_not_re_offer_a_grant_already_dispatched(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        first = await link_service.ingest_events(session, _crossing_run(actor))
        link_service.record_dispatch(actor, link_service.next_seq(), first[0][1].id)
        second = await link_service.ingest_events(session, _crossing_run(actor))

        assert second == []

    async def test_another_actors_grant_is_not_offered_on_this_actors_batch(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(theirs, id="skill:their-step", motif_id=CROWD)

        granted = await link_service.ingest_events(session, _crossing_run(mine))

        assert granted == []


class TestAckCoverageGatesDelivery:
    async def test_a_dispatched_grant_is_not_sent_until_an_ack_covers_its_seq(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        assert await link_service.undelivered_grants(session, [actor]) != []

        link_service.apply_ack(seq, [actor])

        assert await link_service.undelivered_grants(session, [actor]) == []

    async def test_an_ack_covering_the_seq_does_not_settle_an_actor_the_caller_does_not_host(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The outbound seq is one counter for every socket: a watermark settles only the actors its sender hosts."""
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:tide-step", motif_id=CROWD)
        seq = link_service.next_seq()
        link_service.record_dispatch(mine, seq, "skill:tide-step")

        link_service.apply_ack(seq, [theirs])

        assert await link_service.undelivered_grants(session, [mine]) != []

        link_service.apply_ack(seq, [mine])

        assert await link_service.undelivered_grants(session, [mine]) == []

    async def test_an_ack_for_no_actors_settles_nothing(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        link_service.apply_ack(seq, [])

        assert await link_service.undelivered_grants(session, [actor]) != []

    async def test_an_ack_short_of_the_grants_seq_leaves_it_undelivered(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        earlier = link_service.next_seq()
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        link_service.apply_ack(earlier, [actor])

        assert await link_service.undelivered_grants(session, [actor]) != []

    async def test_undispatched_grants_skips_dispatched_and_confirmed_skills(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """What the reply to an ``offer_choice`` or an ``event`` sends: grants no frame has carried yet (#614)."""
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:tide-step", motif_id=CROWD)
        await grant_skill(theirs, id="skill:their-step", motif_id=CROWD)

        before = await link_service.undispatched_grants(session, [mine])

        seq = link_service.next_seq()
        link_service.record_dispatch(mine, seq, "skill:tide-step")
        dispatched = await link_service.undispatched_grants(session, [mine])
        # Dispatched but unconfirmed: a hello still resends it, an event or a pick's reply does not.
        resendable = await link_service.undelivered_grants(session, [mine])

        link_service.apply_ack(seq, [mine])
        confirmed = await link_service.undispatched_grants(session, [mine])

        assert [(grant.actor, grant.skill.id) for grant in before] == [(mine, "skill:tide-step")]
        assert dispatched == []
        assert [(grant.actor, grant.skill.id) for grant in resendable] == [(mine, "skill:tide-step")]
        assert confirmed == []

    async def test_a_mined_trigger_comes_back_with_its_document(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """#781: the grant carries the stored document of its ``mined:`` trigger, compiled, for the link to send."""
        await mined_motif_row(actor, mined_motif_document())
        await grant_skill(actor, id="skill:guard", motif_id=MINED_MOTIF_ID)

        (grant,) = await link_service.undelivered_grants(session, [actor])

        assert grant.skill.trigger == MINED_MOTIF_ID
        assert grant.motif is not None
        assert motif_document(grant.motif) == mined_motif_document()

    async def test_a_shipped_trigger_comes_back_with_no_document(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        (grant,) = await link_service.undispatched_grants(session, [actor])

        assert grant == link_service.OwedGrant(actor, grant.skill)
        assert grant.motif is None

    async def test_the_outbound_seq_is_monotonic_across_the_process(self) -> None:
        first = link_service.next_seq()
        second = link_service.next_seq()

        assert second == first + 1
        assert first >= 1


class TestReplayIdempotency:
    async def test_a_replayed_batch_does_not_double_apply_motif_state(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The link buffer guarantees at-least-once delivery: a lost ack + reconnect
        replays the identical batch (same event ids). The motif tracker and window
        must see that as a no-op the second time, the same way credit already does.
        """
        enqueued: list[MotifCrossing] = []

        async def record_enqueue(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            enqueued.append(crossing)
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", record_enqueue)

        events = _crossing_run(actor)
        await link_service.ingest_events(session, events)
        assert len(enqueued) == 1
        state_after_first = crowd_engine._tracker.get(actor, CROWD)

        await link_service.ingest_events(session, events)

        assert len(enqueued) == 1
        assert crowd_engine._tracker.get(actor, CROWD) == state_after_first

    async def test_a_within_batch_duplicate_event_id_does_not_double_apply_motif_state(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """``credit_service.ingest`` already collapses two ``Event`` objects that
        share an id within one call to a single ``ProficiencyDelta``. The dedup
        filter downstream of it has to match that same collapse -- by consumed
        count, not by set membership -- or a within-batch duplicate id slips
        both copies past the filter and folds the duplicate into the motif
        engine a second time.
        """
        enqueued: list[MotifCrossing] = []

        async def record_enqueue(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            enqueued.append(crossing)
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", record_enqueue)

        clean_actor, duped_actor = actor_factory(), actor_factory()
        clean_events = _crossing_run(clean_actor)
        duped_events = _crossing_run(duped_actor)

        await link_service.ingest_events(session, clean_events)
        await link_service.ingest_events(session, [*duped_events, duped_events[0]])

        assert len(enqueued) == 2
        assert crowd_engine._tracker.get(duped_actor, CROWD) == crowd_engine._tracker.get(clean_actor, CROWD)


class TestReorderedReplayCrossesIdentically:
    """A reconnect can deliver a buffered older batch after a newer one already folded (#105).
    Once the window is truly t_ticks-ordered, membership no longer depends on arrival order, so the
    crossings produced must match an in-order stream -- for every motif kind, not just frequency.

    Compared by crossing count and identity (motif_id, difficulty_tier), not raw tracker state:
    MotifTracker.record_hit's decay is legitimately a function of *processing* order (`_decay`
    treats a t_ticks that arrives before the tracker's current last_hit_t as zero elapsed time, per
    engine.py/tracker.py), so a two-call reordered delivery and a one-call in-order delivery can
    walk different decay paths to the same crossing even after this fix -- that is an accepted
    property of the decay model, not a regression this ticket is scoped to touch.
    """

    @pytest.mark.parametrize(
        "motif_id",
        [
            pytest.param(FREQUENCY_MOTIF, id="frequency"),
            pytest.param(SEQUENCE_MOTIF, id="sequence"),
            pytest.param(SOCIAL_MOTIF, id="social"),
            pytest.param(SLOW_FREQUENCY_RUN, id="frequency_at_half_speed"),
        ],
    )
    async def test_a_late_reconnect_batch_crosses_the_same_as_the_in_order_stream(
        self,
        session: AsyncSession,
        reorder_engine: MotifEngine,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        motif_id: str,
    ) -> None:
        assert reorder_engine is not None
        enqueued: dict[str, list[MotifCrossing]] = {"baseline": [], "replayed": []}

        def spy(label: str) -> Callable[[AsyncSession, MotifCrossing], Any]:
            async def record(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
                enqueued[label].append(crossing)
                return uuid4()

            return record

        run = _REORDER_RUNS[motif_id]
        baseline_actor, replay_actor = actor_factory(), actor_factory()
        baseline_events = run(baseline_actor)
        replay_events = run(replay_actor)
        split = _REPLAY_SPLIT[motif_id]
        newer, older = replay_events[split:], replay_events[:split]

        monkeypatch.setattr(invention_service, "enqueue", spy("baseline"))
        await link_service.ingest_events(session, baseline_events)

        monkeypatch.setattr(invention_service, "enqueue", spy("replayed"))
        # newer half arrives first (live play), older half second (reconnect replay) -- out of
        # t_ticks order across the two calls, though each call's own batch is internally sorted
        await link_service.ingest_events(session, newer)
        await link_service.ingest_events(session, older)

        assert len(enqueued["replayed"]) == len(enqueued["baseline"]) > 0
        assert [c.motif_id for c in enqueued["replayed"]] == [c.motif_id for c in enqueued["baseline"]]
        assert [c.difficulty_tier for c in enqueued["replayed"]] == [c.difficulty_tier for c in enqueued["baseline"]]


class TestGrantsSessionHygiene:
    async def test_ingest_events_does_not_leave_the_session_idle_in_transaction(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)

        await link_service.ingest_events(session, _crossing_run(actor)[:1])

        assert _in_transaction(session) is False

    async def test_undelivered_grants_does_not_leave_the_session_idle_in_transaction(
        self, session: AsyncSession
    ) -> None:
        """Regression for the ``hello`` path: a hello that names no actors used to
        short-circuit ``_grants`` before it reached its commit, leaving whatever the
        connection's session had already opened idle in a transaction for the rest of
        the connection's life. The commit is unconditional, so even an empty actor set
        closes it.
        """
        await session.execute(select(func.count()).select_from(GrantedSkill))
        assert _in_transaction(session) is True

        await link_service.undelivered_grants(session, [])

        assert _in_transaction(session) is False


def _in_transaction(session: AsyncSession) -> bool:
    """Whether ``session`` has an open transaction, bypassing the project's local
    ``AsyncSession`` stub -- which, being a deliberately narrow typed surface
    (``stubs/sqlalchemy/ext/asyncio/__init__.pyi``), never declared this method.
    """
    return bool(cast(Any, session).in_transaction())


class TestMeditationSessionHygiene:
    """A meditation commits and leaves nothing idle in a transaction (RFC 0006 A1).

    The link session is connection-lived, so a path that wrote without
    committing would hold a Postgres transaction open for as long as the player
    stayed connected.
    """

    @pytest.mark.asyncio
    async def test_crediting_a_meditation_leaves_no_open_transaction(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await credit_service.credit_meditation(
            session,
            MeditatePayload(actor=actor_factory(), floor=1, t_ms=0, exhaustion_cleared=10.0, exhaustion_residue=0.0),
        )

        assert _in_transaction(session) is False


async def _no_enqueue(_session: AsyncSession, _crossing: MotifCrossing) -> UUID:
    """Stand in for the invention job runner: A5's pipeline is not what these tests pin."""
    return uuid4()


class TestTeachingEnqueue:
    """C4: a social break against an NPC is what puts a taught skill in the queue.

    Wired here rather than folded into ``ingest_events``' own crossing loop:
    ``link_service`` sequences credit -> motifs -> invention, and teaching is a
    fourth step on the same events, not a different kind of crossing.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @staticmethod
    def _break_event(actor: str, persona_id: str, **ctx_overrides: object) -> Event:
        return make_event(
            actor=actor,
            verb=Verb.PERSUADE,
            outcome=Outcome.SUCCESS,
            target=f"npc:{persona_id}",
            ctx=make_ctx(floor=FLOOR_WITH_PERSONAS, **ctx_overrides),
        )

    @pytest.mark.asyncio
    async def test_a_social_break_enqueues_a_teaching_job(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 1

    @pytest.mark.asyncio
    async def test_an_event_with_no_social_break_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        """The discriminator: the same verb against the same NPC, without the break."""
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(session, [self._break_event(actor, persona.id)])
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 0

    @pytest.mark.asyncio
    async def test_the_taught_job_carries_the_teachers_own_text(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        result = await session.execute(
            select(InventionJob).where(
                col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None)
            )
        )
        job = result.scalars().one()
        assert job.teacher_persona_id == persona.id
        assert job.teacher_text == persona.text

    @pytest.mark.asyncio
    async def test_a_rotation_zero_teacher_is_still_found_after_a_turn(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        teaching_floor: Floor,
    ) -> None:
        """The teacher is resolved by persona id, whose rotation picks the document (RFC 0010 D-WHEEL)."""
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        await turn_and_commit(session_maker, settings.world_id)
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        [job] = await _taught_jobs(session, actor)
        assert job.teacher_persona_id == persona.id
        assert job.teacher_text == persona.text

    @pytest.mark.asyncio
    async def test_a_break_against_an_anonymous_body_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        assert teaching_floor is not None
        actor = actor_factory()

        await link_service.ingest_events(
            session,
            [
                make_event(
                    actor=actor,
                    verb=Verb.PERSUADE,
                    outcome=Outcome.SUCCESS,
                    target="npc:room:0:1",
                    ctx=make_ctx(floor=FLOOR_WITH_PERSONAS, social_break=SocialBreakState.YIELD),
                )
            ],
        )
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 0


def _bravest_break(actor: str, state: SocialBreakState, *, target: str = BRAVEST_ACTOR) -> Event:
    return make_event(
        actor=actor,
        verb=Verb.PERSUADE,
        outcome=Outcome.SUCCESS,
        target=target,
        ctx=make_ctx(floor=BRAVEST_FLOOR, social_break=state),
    )


@pytest.mark.usefixtures("parked_invention_jobs")
class TestBravestTeachingEnqueue:
    """D-BRAVEST (RFC 0008 A3): floor five's bravest, talked down, teaches from its own document.

    Nobody here has a crossed motif on record: the motif is the one the floor
    document names, which is the whole difference from a persona's teaching.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @pytest.mark.asyncio
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    async def test_a_bested_break_on_the_bravest_enqueues_a_taught_job_from_the_document(
        self, session: AsyncSession, actor_factory: Callable[[], str], state: SocialBreakState
    ) -> None:
        """``yield`` and ``follow`` are both "bested" (``BESTED_BREAK_STATES``), so both teach."""
        document = await floor_with_bravest(session, settings.world_id)
        bravest = document.event(BRAVEST_EVENT_ID)
        assert bravest is not None
        actor = actor_factory()

        await link_service.ingest_events(session, [_bravest_break(actor, state)])

        [job] = await _taught_jobs(session, actor)
        assert job.motif_id == bravest.motif_id == "dodge_then_strike"
        assert job.teacher_persona_id == BRAVEST_EVENT_ID
        assert job.teacher_text == bravest.text

    @pytest.mark.asyncio
    async def test_a_second_yield_break_on_the_same_bravest_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()
        first = _bravest_break(actor, SocialBreakState.YIELD)
        second = _bravest_break(actor, SocialBreakState.YIELD).model_copy(update={"id": f"{first.id}-again"})

        await link_service.ingest_events(session, [first])
        await link_service.ingest_events(session, [second])

        assert len(await _taught_jobs(session, actor)) == 1

    @pytest.mark.asyncio
    async def test_a_bested_break_on_a_later_miniboss_floor_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        document = await floor_with_bravest(session, settings.world_id)

        async def named_bravest(*_args: object) -> FloorEvent:
            return document.events[0]

        monkeypatch.setattr(teaching_service, "_bravest", named_bravest)
        event = _bravest_break(actor_factory(), SocialBreakState.YIELD).model_copy(
            update={"ctx": make_ctx(floor=15, social_break=SocialBreakState.YIELD)}
        )

        await link_service.ingest_events(session, [event])

        assert await _taught_jobs(session, event.actor) == []

    @pytest.mark.asyncio
    async def test_a_break_on_a_miniboss_event_id_the_floor_does_not_name_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()

        await link_service.ingest_events(
            session, [_bravest_break(actor, SocialBreakState.YIELD, target="enemy:miniboss:event:5:9")]
        )

        assert await _taught_jobs(session, actor) == []


def _bested_key(actor: str, ordinal: int) -> str:
    return teaching_service._bravest_bested_key(settings.world_id, actor, BRAVEST_EVENT_ID, ordinal)


async def _bested(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[bool]:
    """Whether each of ``actor``'s bodies, in ordinal order, has bested the bravest, as committed."""
    return [row.bested_bravest_at is not None for row in await body_rows(session_maker, actor)]


async def _committed_jobs(session_maker: async_sessionmaker[AsyncSession], actor: str) -> int:
    async with session_maker() as observer:
        return len(await _taught_jobs(observer, actor))


async def _enqueue_nothing(*_args: object, **_kwargs: object) -> None:
    return None


async def _assert_no_body_lock_reaches_credit_fires(
    session: AsyncSession,
    session_maker: async_sessionmaker[AsyncSession],
    actor: str,
    grant_skill: GrantSkillFactory,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Break the bravest with a real fire, and ask from outside whether the body row is locked as credit begins.

    The fire is real because ``ingest_events`` calls ``credit_fires`` only
    ``if fires``, and a fire exists only for a granted skill of the same actor
    the event names: without it the probe below would never run.
    """
    await floor_with_bravest(session, settings.world_id)
    skill = await grant_skill(actor)
    real_credit_fires = skill_service.credit_fires
    locked_on_entry: list[bool] = []

    async def probe_then_credit(own: AsyncSession, fires: Sequence[SkillFire]) -> object:
        locked_on_entry.append(await body_row_is_locked(session_maker, actor))
        return await real_credit_fires(own, fires)

    monkeypatch.setattr(skill_service, "credit_fires", probe_then_credit)
    event = _bravest_break(actor, SocialBreakState.YIELD).model_copy(update={"skills_fired": [skill.id]})

    await link_service.ingest_events(session, [event])

    assert locked_on_entry == [False]
    assert await _bested(session_maker, actor) == [True]
    await session.refresh(skill)
    assert skill.use_count > 0.0


@pytest.mark.usefixtures("parked_invention_jobs")
class TestBravestTeachingMarksTheBody:
    """RFC 0011 A1 (#545) on the ingest path: the claim is once per body, and so is the mark.

    A won claim, its ``bested_bravest_at`` mark and its job commit together in
    ``enqueue_taught``'s transaction (operator option (c)), so nothing is left
    pending between events and no ``body`` lock is carried into
    ``credit_fires``' rank-6 ``skills`` lock.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @pytest.mark.asyncio
    async def test_a_talked_down_bravest_marks_body_zero_and_pays_body_one_once_more(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()
        first = _bravest_break(actor, SocialBreakState.YIELD)

        await link_service.ingest_events(session, [first])
        assert await _bested(session_maker, actor) == [True]
        assert await committed_claim(session_maker, _bested_key(actor, 0)) is True

        await body_service.end_current_body(session, actor)
        await session.commit()
        await link_service.ingest_events(session, [first.model_copy(update={"id": f"{first.id}-body-one"})])
        await link_service.ingest_events(session, [first.model_copy(update={"id": f"{first.id}-body-one-again"})])

        assert await _bested(session_maker, actor) == [True, True]
        assert await committed_claim(session_maker, _bested_key(actor, 1)) is True
        assert await _committed_jobs(session_maker, actor) == 2

    @pytest.mark.asyncio
    async def test_each_breaks_claim_mark_and_job_are_committed_before_the_next_event_is_read(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Nothing pending between events: by the second player's lazy read the first's whole reward is durable."""
        await floor_with_bravest(session, settings.world_id)
        first_player, second_player = actor_factory(), actor_factory()
        real_current_body = body_service.current_body
        seen_by_the_second: list[tuple[bool, list[bool], int]] = []

        async def watch(own: AsyncSession, actor: str) -> BodyState:
            if actor == second_player:
                seen_by_the_second.append(
                    (
                        await committed_claim(session_maker, _bested_key(first_player, 0)),
                        await _bested(session_maker, first_player),
                        await _committed_jobs(session_maker, first_player),
                    )
                )
            return await real_current_body(own, actor)

        monkeypatch.setattr(body_service, "current_body", watch)

        await link_service.ingest_events(
            session,
            [
                _bravest_break(first_player, SocialBreakState.YIELD),
                _bravest_break(second_player, SocialBreakState.YIELD),
            ],
        )

        assert seen_by_the_second == [(True, [True], 1)]
        for player in (first_player, second_player):
            assert await committed_claim(session_maker, _bested_key(player, 0)) is True
            assert await _bested(session_maker, player) == [True]
            assert await _committed_jobs(session_maker, player) == 1

    @pytest.mark.asyncio
    async def test_no_body_lock_is_held_when_credit_fires_takes_the_skills(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Released by ``enqueue_taught``'s own commit."""
        await _assert_no_body_lock_reaches_credit_fires(session, session_maker, actor, grant_skill, monkeypatch)

    @pytest.mark.asyncio
    async def test_no_body_lock_is_held_when_credit_fires_follows_a_claim_that_enqueued_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Released by the caller's defensive commit when ``enqueue_taught`` returns ``None``."""
        monkeypatch.setattr(invention_service, "enqueue_taught", _enqueue_nothing)

        await _assert_no_body_lock_reaches_credit_fires(session, session_maker, actor, grant_skill, monkeypatch)

    @pytest.mark.asyncio
    async def test_a_failure_inside_enqueue_taught_commits_neither_the_claim_nor_the_mark(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()

        async def explode(*_args: object, **_kwargs: object) -> None:
            message = "the job could not be queued"
            raise RuntimeError(message)

        monkeypatch.setattr(invention_service, "_enqueue_and_schedule", explode)

        with pytest.raises(RuntimeError, match="the job could not be queued"):
            await link_service.ingest_events(session, [_bravest_break(actor, SocialBreakState.YIELD)])

        assert await committed_claim(session_maker, _bested_key(actor, 0)) is False
        assert await _bested(session_maker, actor) == [False]
        assert await body_row_is_locked(session_maker, actor) is True
        await session.rollback()
        assert await body_row_is_locked(session_maker, actor) is False


class TestSkillsFiredCredit:
    """An event's ``skills_fired`` is the authority telling the oracle which
    granted skills its own approximation fired (D-PREDICT). The oracle credits
    those through the same ``credit_fires`` path a natively-detected crossing
    uses -- the authority names skills, and ``GrantedSkill.motif_id`` is what
    turns each one back into the motif the credit is keyed on.
    """

    @pytest.fixture(autouse=True)
    def _no_invention(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)

    async def test_an_events_skills_fired_ids_credit_the_named_skills(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, ["skill:tide-step"])])

        await session.refresh(skill)
        assert skill.use_count > 0.0

    async def test_an_event_with_no_skills_fired_credits_nothing_new_via_that_path(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, [])])

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(0.0)

    async def test_a_skill_id_this_world_never_granted_is_ignored_rather_than_an_error(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(actor, ["skill:never-granted"])])

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(0.0)

    async def test_a_replayed_events_skills_fired_does_not_double_credit(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The link buffer is at-least-once: a lost ack replays the identical
        batch. ``credited_events`` is what keeps the second delivery from paying
        out again, the same filter the teaching step above already relies on.
        """
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        events = [skills_fired_event(actor, ["skill:tide-step"])]

        await link_service.ingest_events(session, events)
        await session.refresh(skill)
        after_first = skill.use_count

        await link_service.ingest_events(session, events)

        await session.refresh(skill)
        assert skill.use_count == pytest.approx(after_first)

    async def test_another_actors_grant_is_never_credited_by_this_actors_fire(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        my_skill = await grant_skill(mine, id="skill:mine", motif_id=CROWD)
        their_skill = await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:mine", "skill:theirs"])])

        await session.refresh(my_skill)
        await session.refresh(their_skill)
        assert my_skill.use_count > 0.0
        assert their_skill.use_count == pytest.approx(0.0)

    async def test_naming_a_skill_the_firing_actor_does_not_own_credits_nothing(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """A fire is keyed on ``(actor, motif_id)``, so an id belonging to
        somebody else would otherwise resolve to *this* actor's own skill on the
        same motif -- crediting a fire that never happened.
        """
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        my_skill = await grant_skill(mine, id="skill:mine", motif_id=CROWD)
        await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:theirs"])])

        await session.refresh(my_skill)
        assert my_skill.use_count == pytest.approx(0.0)

    # The push rule (#784): a credited fire marks its actor due for a skills
    # push when the displayed percent moves or the skill leaves zero.

    async def _fire_once(self, session: AsyncSession, actor: str, skill: GrantedSkill) -> tuple[float, float]:
        before = skill.proficiency
        await link_service.ingest_events(session, [skills_fired_event(actor, [skill.id])])
        await session.refresh(skill)
        return before, skill.proficiency

    async def test_a_fire_that_moves_the_displayed_percent_marks_the_actor_due(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor,
            id="skill:tide-step",
            motif_id=CROWD,
            proficiency=49.499,
            use_count=use_count_from_proficiency(49.499),
        )

        before, after = await self._fire_once(session, actor, skill)

        assert round_half_away_from_zero(before) == 49
        assert round_half_away_from_zero(after) >= 50
        assert link_service.actor_skills_due() == [actor]

    async def test_a_fire_that_leaves_the_displayed_percent_marks_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor, id="skill:tide-step", motif_id=CROWD, proficiency=1.0, use_count=use_count_from_proficiency(1.0)
        )

        before, after = await self._fire_once(session, actor, skill)

        assert after > before
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 1
        assert link_service.actor_skills_due() == []

    async def test_a_drained_skill_leaving_zero_is_due_though_its_percent_stays_zero(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """What a sacrifice leaves (D-SACRIFICE): 0.0, the curve's clamp, and dormant."""
        assert crowd_engine is not None
        skill = await grant_skill(
            actor,
            id="skill:tide-step",
            motif_id=CROWD,
            proficiency=0.0,
            use_count=use_count_from_proficiency(0.0),
            dormant=True,
        )

        before, after = await self._fire_once(session, actor, skill)

        assert 0.0 < after < 1e-5
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_fresh_grant_credited_to_about_a_fifth_is_due(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        skill = await grant_skill(
            actor, id="skill:tide-step", motif_id=CROWD, proficiency=0.0, use_count=use_count_from_proficiency(0.19)
        )

        before, after = await self._fire_once(session, actor, skill)

        assert before == 0.0
        assert 0.0 < after < 0.5
        assert round_half_away_from_zero(before) == round_half_away_from_zero(after) == 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_default_fresh_grant_is_due_by_its_percent(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """A row at 0.0 with ``use_count`` 0.0 jumps to about 6.6 on its first fire: both clauses hold."""
        assert crowd_engine is not None
        skill = await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        _, after = await self._fire_once(session, actor, skill)

        assert round_half_away_from_zero(after) > 0
        assert link_service.actor_skills_due() == [actor]

    async def test_a_replayed_event_marks_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        events = [skills_fired_event(actor, ["skill:tide-step"])]
        await link_service.ingest_events(session, events)
        assert link_service.take_actor_skills_due() == [actor]

        await link_service.ingest_events(session, events)

        assert link_service.actor_skills_due() == []

    async def test_naming_another_actors_skill_marks_nothing(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(theirs, id="skill:theirs", motif_id=CROWD)

        await link_service.ingest_events(session, [skills_fired_event(mine, ["skill:theirs"])])

        assert link_service.actor_skills_due() == []


FLOOR_WITH_PERSONAS = 3


@pytest.fixture
async def teaching_floor(session: AsyncSession) -> Floor:
    """The floor the broken NPC stands on, so ``teaching_service`` can read its text."""
    return await floor_service.generate_floor(
        session,
        settings.world_id,
        FLOOR_WITH_PERSONAS,
        floor_service.seed_for_world(settings.world_id),
    )


async def _teaching_jobs(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count())
        .select_from(InventionJob)
        .where(col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None))
    )
    return int(result.scalar_one())


class TestMiningIsScheduledFromIngest:
    """C3: ingest is where an actor's window is offered to the miner.

    ``ingest_events`` already computes the actors a batch touched and holds the
    engine that owns their windows, so nothing new has to be plumbed through --
    which is exactly why the scheduling call belongs here and not in a stream of
    its own.
    """

    async def test_it_offers_each_touched_actors_window_to_the_miner(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The engine's window, not the batch.

        Mining asks what an actor *keeps* doing, which is a question about the
        accumulated window the engine holds -- the widest loaded motif's turns,
        plus a player's newest own events up to the mining floor
        (``MINING_WINDOW_EVENTS``, #773) -- and not about the events that
        happened to arrive in this frame. A player's persisted window therefore
        holds all of its own events here, up to that floor.
        """
        offered: list[tuple[str, list[str]]] = []

        async def record(_session: AsyncSession, owner: str, events: Sequence[Event]) -> None:
            offered.append((owner, [event.id for event in events]))

        monkeypatch.setattr(mining_service, "maybe_schedule", record)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert [owner for owner, _ in offered] == [actor]
        assert offered[0][1] == [event.id for event in crowd_engine.actor_windows([actor])[actor]]

    async def test_a_miner_failure_does_not_cost_the_batch_its_grants(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Mining is opportunistic; ingest is not. A miner that raises must not fail the frame."""

        async def explode(_session: AsyncSession, _owner: str, _events: Sequence[Event]) -> None:
            msg = "the miner fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(mining_service, "maybe_schedule", explode)

        assert await link_service.ingest_events(session, _crossing_run(actor)) == []


class TestAddMinedMotif:
    def test_it_reaches_the_engine_the_lifespan_configured(self, crowd_engine: MotifEngine) -> None:
        compiled = compile_motif(MINED_DOC)

        link_service.add_mined_motif(compiled)

        assert str(MINED_DOC["id"]) in {compiled.motif.id for compiled in crowd_engine._motifs}

    def test_it_does_not_disturb_the_motifs_already_loaded(self, crowd_engine: MotifEngine) -> None:
        before = {compiled.motif.id for compiled in crowd_engine._motifs}

        link_service.add_mined_motif(compile_motif(MINED_DOC))

        assert before <= {compiled.motif.id for compiled in crowd_engine._motifs}


class TestActorGrowthDueSet:
    """The in-session half of vitals delivery (#185), mirroring the floor-refresh trio."""

    def test_marking_an_actor_makes_it_due(self) -> None:
        link_service.mark_actor_growth_due("player:1")

        assert link_service.actor_growth_due() == ["player:1"]

    def test_reading_does_not_clear(self) -> None:
        link_service.mark_actor_growth_due("player:1")

        assert link_service.actor_growth_due() == ["player:1"]
        assert link_service.actor_growth_due() == ["player:1"]

    def test_taking_clears(self) -> None:
        link_service.mark_actor_growth_due("player:2")
        link_service.mark_actor_growth_due("player:1")

        assert link_service.take_actor_growth() == ["player:1", "player:2"]
        assert link_service.take_actor_growth() == []

    def test_marking_the_same_actor_twice_owes_one_frame(self) -> None:
        link_service.mark_actor_growth_due("player:1")
        link_service.mark_actor_growth_due("player:1")

        assert link_service.take_actor_growth() == ["player:1"]

    def test_reset_clears_it_alongside_the_other_three(self) -> None:
        link_service.mark_actor_growth_due("player:1")
        link_service.mark_refresh_due(3)

        link_service.reset()

        assert link_service.take_actor_growth() == []
        assert link_service.take_refreshes() == []


class TestActorSkillsDueSet:
    """The skills push's due-set (#784), cloned from the taunt trio: scoped by actor when taken."""

    def test_marking_an_actor_makes_it_due(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        assert link_service.actor_skills_due() == ["player:1"]

    def test_reading_does_not_clear(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        assert link_service.actor_skills_due() == ["player:1"]
        assert link_service.actor_skills_due() == ["player:1"]

    def test_taking_clears(self) -> None:
        link_service.mark_actor_skills_due("player:2")
        link_service.mark_actor_skills_due("player:1")

        assert link_service.take_actor_skills_due() == ["player:1", "player:2"]
        assert link_service.take_actor_skills_due() == []

    def test_taking_is_scoped_to_the_actors_named_and_leaves_the_rest_pending(self) -> None:
        link_service.mark_actor_skills_due("player:1")
        link_service.mark_actor_skills_due("player:2")

        assert link_service.take_actor_skills_due(["player:2", "player:3"]) == ["player:2"]
        assert link_service.actor_skills_due() == ["player:1"]

    def test_marking_the_same_actor_twice_owes_one_frame(self) -> None:
        link_service.mark_actor_skills_due("player:1")
        link_service.mark_actor_skills_due("player:1")

        assert link_service.take_actor_skills_due() == ["player:1"]

    def test_reset_clears_it(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        link_service.reset()

        assert link_service.actor_skills_due() == []


class TestReadyOffersAreOwned:
    """A ready level-up offer belongs to the actor that requested it (#613).

    The queue used to be one global list that any connection's drain emptied, so
    a second socket could carry (and lose) an offer a first socket's game was
    waiting for. A drain now names the actors its socket hosts, as the taunt
    drain does, and an offer nobody has claimed waits for its owner.
    """

    def test_a_drain_claims_only_the_offers_of_the_actors_it_names(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)

        first = link_service.take_ready_offers(["player:a"])
        second = link_service.take_ready_offers(["player:b"])

        assert [ready.offer_id for ready in first] == ["offer:a:1"]
        assert [ready.offer_id for ready in second] == ["offer:b:1"]

    def test_an_offer_for_an_actor_nobody_named_is_held_for_its_owner(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        assert link_service.take_ready_offers(["player:b"]) == []
        assert link_service.take_ready_offers([]) == []
        owned = link_service.take_ready_offers(["player:a"])

        assert [(ready.offer_id, ready.actor) for ready in owned] == [("offer:a:1", "player:a")]

    def test_a_claimed_offer_is_claimed_once(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        assert len(link_service.take_ready_offers(["player:a"])) == 1
        assert link_service.take_ready_offers(["player:a"]) == []

    def test_marking_an_offer_again_replaces_it_rather_than_duplicating_it(self) -> None:
        """A replayed ``offer_request`` re-collects the same id and marks it a second time."""
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready(
            "offer:a:1", [make_skill(None, id="skill:later")], actor="player:a", exhausted=False
        )

        (ready,) = link_service.take_ready_offers(["player:a"])

        assert [skill.id for skill in ready.candidates] == ["skill:later"]
        assert ready.exhausted is False

    def test_a_drain_hands_over_an_actors_offers_oldest_first(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)
        link_service.mark_offer_ready("offer:a:2", [], actor="player:a", exhausted=True)

        ready = link_service.take_ready_offers(["player:a", "player:b"])

        assert [offer.offer_id for offer in ready] == ["offer:a:1", "offer:b:1", "offer:a:2"]

    def test_the_held_queue_is_bounded_and_drops_the_oldest_loudly(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(link_service, "MAX_PENDING_OFFERS", 2)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
            link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)
            link_service.mark_offer_ready("offer:c:1", [], actor="player:c", exhausted=True)

        ready = link_service.take_ready_offers(["player:a", "player:b", "player:c"])
        assert [offer.offer_id for offer in ready] == ["offer:b:1", "offer:c:1"]
        (dropped,) = logged_named(records, "link_offer_dropped")
        assert dropped.levelno == logging.WARNING
        assert logged_text(dropped, "reason") == "capacity"
        assert logged_text(dropped, "offer_id") == "offer:a:1"
        assert logged_text(dropped, "actor") == "player:a"

    def test_reset_empties_the_queue(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        link_service.reset()

        assert link_service.take_ready_offers(["player:a"]) == []


class TestIngestMarksActorGrowth:
    async def test_it_marks_exactly_the_actors_credit_named(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Driven by ``ingest``'s second return value, never by the verb deltas.

        Verb credit fires on every event; growth-since-last-frame does not.
        """
        real_credit = credit_service.ingest

        async def credit_naming_a_target(
            db: AsyncSession, events: list[Event]
        ) -> tuple[list[ProficiencyDelta], set[str]]:
            deltas, _credited = await real_credit(db, events)
            return deltas, {"npc:bystander"}

        monkeypatch.setattr(credit_service, "ingest", credit_naming_a_target)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert link_service.take_actor_growth() == ["npc:bystander"]

    async def test_a_batch_that_credits_no_vitals_owes_no_growth_frame(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        real_credit = credit_service.ingest

        async def credit_naming_nobody(
            db: AsyncSession, events: list[Event]
        ) -> tuple[list[ProficiencyDelta], set[str]]:
            deltas, _credited = await real_credit(db, events)
            return deltas, set()

        monkeypatch.setattr(credit_service, "ingest", credit_naming_nobody)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert link_service.take_actor_growth() == []


RUN = "run:ingest"
RUN_SERVICE_LOGGER = "isekai_oracle.services.run_service"


def _run_events(actor: str) -> list[Event]:
    """A strike and an intimidation on floor one, and the bravest talked down on five."""
    return [
        make_event(actor=actor, verb=Verb.STRIKE, t_ticks=0, ctx=make_ctx(floor=1)),
        make_event(actor=actor, verb=Verb.INTIMIDATE, t_ticks=700, ctx=make_ctx(floor=1)),
        _bravest_break(actor, SocialBreakState.YIELD),
    ]


@pytest.mark.usefixtures("parked_invention_jobs")
class TestRunFold:
    """``ingest_events`` folds what it newly claimed into the open run, and a fold never costs it the batch."""

    @staticmethod
    async def _record(session_maker: async_sessionmaker[AsyncSession]) -> dict[str, object]:
        row = await run_row(session_maker, RUN)
        assert row is not None
        return row.record

    async def test_the_events_counts_reach_the_open_run(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
    ) -> None:
        assert crowd_engine is not None
        await floor_with_bravest(session, settings.world_id)
        await seed_run(session, RUN, [actor])

        await link_service.ingest_events(session, _run_events(actor))

        record = run_record.load(await self._record(session_maker))
        assert record["floors"]["1"]["verbs"] == {"intimidate": 1, "strike": 1}
        assert record["floors"][str(BRAVEST_FLOOR)]["verbs"] == {"persuade": 1}
        assert record["floors"][str(BRAVEST_FLOOR)]["breaks"] == {"yield": 1}
        assert record["bravest"] == {BRAVEST_EVENT_ID: {"floor": BRAVEST_FLOOR, "name": "Hesk", "paths": ["yield"]}}

    async def test_a_replayed_batch_folds_nothing_more(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])
        events = _run_events(actor)
        await link_service.ingest_events(session, events)
        first = await self._record(session_maker)

        await link_service.ingest_events(session, events)

        assert await self._record(session_maker) == first

    async def test_a_body_that_is_not_a_player_folds_nothing(
        self, session: AsyncSession, session_maker: async_sessionmaker[AsyncSession], crowd_engine: MotifEngine
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, ["player:someone"])

        await link_service.ingest_events(session, [make_event(actor="enemy:husk:1", verb=Verb.STRIKE)])

        assert await self._record(session_maker) == {}

    async def test_a_failing_fold_does_not_fail_the_batch(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])

        def explode(_record: RunRecord, _fact: Fact) -> None:
            msg = "the fold fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(run_record, "apply", explode)

        with capture_logs(logging.getLogger(RUN_SERVICE_LOGGER), logging.INFO) as records:
            await link_service.ingest_events(session, _run_events(actor))

        assert "run_fold_failed" in logged_events(records)
        assert await credit_service.get_verb_proficiencies(session, actor) != {}
        assert await self._record(session_maker) == {}

    async def test_a_later_failure_in_the_batch_keeps_the_fold_exactly_once(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        crowd_engine: MotifEngine,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """The claim is committed before the fold, so the fold commits before anything after it can fail."""
        assert crowd_engine is not None
        await seed_run(session, RUN, [actor])
        events = _run_events(actor)

        async def teaching_falls_over(_session: AsyncSession, _event: Event) -> None:
            msg = "teaching fell over"
            raise RuntimeError(msg)

        with monkeypatch.context() as patched:
            patched.setattr(teaching_service, "maybe_enqueue_teaching", teaching_falls_over)
            with pytest.raises(RuntimeError, match="teaching fell over"):
                await link_service.ingest_events(session, events)
        await session.rollback()
        folded = await self._record(session_maker)

        await link_service.ingest_events(session, events)

        assert run_record.load(folded)["floors"]["1"]["verbs"] == {"intimidate": 1, "strike": 1}
        assert await self._record(session_maker) == folded


def _expected_crossing_pairs() -> list[tuple[str, str]]:
    """The recorded stream's crossings as ``(actor, motif_id)``, in replay order."""
    return [(str(doc["actor"]), str(doc["motif_id"])) for doc in expected_crossings()]


class TestCrossingSkipsHeldMotif:
    """A crossing on a motif its actor already holds a skill from enqueues nothing (#783, RFC 0013 D-GRANT)."""

    @pytest.fixture(autouse=True)
    def no_floor_generation(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The replay events carry floor 2; ``credit_service.ingest`` would generate floors below it."""

        async def no_floor_entered(*_args: object, **_kwargs: object) -> None:
            return None

        monkeypatch.setattr(credit_service, "on_floor_entered", no_floor_entered)

    @pytest.fixture
    def enqueued(self, monkeypatch: pytest.MonkeyPatch) -> list[MotifCrossing]:
        recorded: list[MotifCrossing] = []

        async def record_enqueue(_db: AsyncSession, crossing: MotifCrossing) -> UUID:
            recorded.append(crossing)
            return uuid4()

        monkeypatch.setattr(invention_service, "enqueue", record_enqueue)
        return recorded

    async def test_a_recorded_sequence_enqueues_every_crossing_when_nothing_is_held(
        self, session: AsyncSession, configured_engine: MotifEngine, enqueued: list[MotifCrossing]
    ) -> None:
        assert configured_engine is not None

        await link_service.ingest_events(session, mining_events())

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == _expected_crossing_pairs()

    async def test_a_recorded_sequence_skips_the_crossing_on_a_held_motif(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill("player", motif_id=CROWD)

        await link_service.ingest_events(session, mining_events())

        # Held is per actor: npc:boss-1 holds nothing, so its crossing on the same motif still enqueues.
        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == [
            ("player", "parry_then_strike"),
            ("npc:boss-1", CROWD),
        ]

    async def test_holding_a_different_motif_skips_nothing(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill("player", motif_id=FREQUENCY_MOTIF)

        await link_service.ingest_events(session, mining_events())

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == _expected_crossing_pairs()

    async def test_a_skipped_crossing_is_logged_with_actor_and_motif(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert configured_engine is not None
        await grant_skill("player", motif_id=CROWD)

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, mining_events())

        [skipped] = logged_named(records, LINK_CROSSING_SKIPPED_HELD)
        assert skipped.levelno == logging.INFO
        assert logged_text(skipped, "actor") == "player"
        assert logged_text(skipped, "motif_id") == CROWD
        assert logged_number(skipped, "score") > 0
        assert logged_text(skipped, "reason") == LINK_CROSSING_SKIP_REASON_HELD_MOTIF
        [ingested] = logged_named(records, "link_events_ingested")
        assert logged_number(ingested, "crossings") == len(_expected_crossing_pairs())
        assert logged_number(ingested, "crossings_skipped") == 1
        assert len(enqueued) == len(_expected_crossing_pairs()) - 1

    async def test_a_skipped_crossing_does_not_re_fire_on_the_next_hits(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, motif_id=CROWD)
        later = [
            make_event(
                actor=actor,
                verb=Verb.INTIMIDATE,
                t_ticks=(HITS_TO_CROSS + index) * STEP_MS,
                ctx=make_ctx(enemies_in_range=3),
            )
            for index in range(3)
        ]

        with capture_logs(link_service.LOGGER, logging.INFO) as records:
            await link_service.ingest_events(session, _crossing_run(actor))
            await link_service.ingest_events(session, later)

        assert enqueued == []
        assert len(logged_named(records, LINK_CROSSING_SKIPPED_HELD)) == 1

    async def test_a_skipped_crossing_enqueues_again_after_the_skill_is_gone(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        row = await grant_skill(actor, motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        assert enqueued == []
        await session.delete(row)
        await session.commit()
        again = [
            event.model_copy(update={"id": uuid4().hex, "t_ticks": event.t_ticks + LONG_GAP_MS})
            for event in _crossing_run(actor)
        ]

        await link_service.ingest_events(session, again)

        assert [(crossing.actor, crossing.motif_id) for crossing in enqueued] == [(actor, CROWD)]

    async def test_an_all_skipped_batch_leaves_no_open_transaction(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        assert crowd_engine is not None
        await grant_skill(actor, motif_id=CROWD)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert enqueued == []
        assert _in_transaction(session) is False

    async def test_no_held_lookup_without_crossings(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None

        async def no_lookup(_session: AsyncSession, _actor: str) -> set[str]:
            msg = "held_motif_ids read with no crossing to filter"
            raise AssertionError(msg)

        monkeypatch.setattr(skill_service, "held_motif_ids", no_lookup)

        await link_service.ingest_events(session, _crossing_run(actor)[:2])

        assert enqueued == []

    async def test_it_reads_held_motifs_once_per_distinct_crossing_actor(
        self,
        session: AsyncSession,
        configured_engine: MotifEngine,
        enqueued: list[MotifCrossing],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert configured_engine is not None
        read_for: list[str] = []
        real_held = skill_service.held_motif_ids

        async def spy(db: AsyncSession, who: str) -> set[str]:
            read_for.append(who)
            return await real_held(db, who)

        monkeypatch.setattr(skill_service, "held_motif_ids", spy)

        await link_service.ingest_events(session, mining_events())

        assert sorted(read_for) == ["npc:boss-1", "player"]
        assert len(enqueued) == len(_expected_crossing_pairs())


# --- #786: a grant counts as delivered only when the game reports it applied ---------------------------------

TRACKED = "skill:tracked"
OTHER = "skill:other"
UNDELIVERABLE = "link_grant_undeliverable"
REFUSED = "link_grant_refused"
IGNORED = "link_grant_report_ignored"
CONFIRMED = "link_grant_confirmed"
UNRESOLVED = "link_grant_motif_unresolved"
STRIPPED = link_service.DEGRADED_MOTIF_STRIPPED
UNRESOLVED_REASON = link_service.DEGRADED_MOTIF_UNRESOLVED
WORLD = settings.world_id
HELLO = link_service.DispatchInfo(hello_attempt=True)
"""A complete dispatch made on the hello path to a connection that hosts the actor, in ack mode."""
CAPABLE = link_service.DispatchInfo(awaiting_report=True)
"""A complete dispatch to a game that declared ``grant_report``, made on an event reply."""
CAPABLE_HELLO = link_service.DispatchInfo(awaiting_report=True, hello_attempt=True)


def _attempts(actor: str, skill_id: str) -> link_service.GrantAttempts | None:
    return link_service._STATE.delivery[actor].attempts.get(skill_id)


def _hello_resends(actor: str, skill_id: str) -> int:
    attempts = _attempts(actor, skill_id)
    assert attempts is not None
    return attempts.hello_resends


def _reason(actor: str, skill_id: str) -> str | None:
    attempts = _attempts(actor, skill_id)
    assert attempts is not None
    return attempts.reason


def _dispatch(actor: str, skill_id: str, dispatch: link_service.DispatchInfo | None = None) -> int:
    seq = link_service.next_seq()
    link_service.record_dispatch(actor, seq, skill_id, dispatch)
    return seq


def _report(actor: str, skill_id: str, grant_seq: int, reason: str | None = None) -> GrantReportPayload:
    if reason is None:
        return GrantReportPayload.model_validate(
            {"actor": actor, "skill_id": skill_id, "grant_seq": grant_seq, "outcome": "applied"}
        )
    return GrantReportPayload.model_validate(
        {"actor": actor, "skill_id": skill_id, "grant_seq": grant_seq, "outcome": "refused", "reason": reason}
    )


def _reports(outcome: str, disposition: str) -> float:
    return counter_value(link_grant_reports_total, world=WORLD, outcome=outcome, disposition=disposition)


def _undeliverable(reason: str) -> float:
    return counter_value(link_grants_undeliverable_total, world=WORLD, reason=reason)


async def _owed_ids(session: AsyncSession, actor: str, *, dispatched: bool = True) -> list[str]:
    grants = (
        await link_service.undelivered_grants(session, [actor])
        if dispatched
        else await link_service.undispatched_grants(session, [actor])
    )
    return [grant.skill.id for grant in grants]


def _to_the_cap(actor: str, skill_id: str, dispatch: link_service.DispatchInfo) -> None:
    """``MAX_DEGRADED_HELLOS`` allowed hello dispatches of ``skill_id``, each checked first as ``send_grants`` does."""
    for _hello in range(link_service.MAX_DEGRADED_HELLOS):
        assert link_service.grant_send_allowed(actor, skill_id, dispatch.degraded)
        _dispatch(actor, skill_id, dispatch)


class TestTheAckPathIsUnchanged:
    async def test_a_plain_dispatch_and_its_ack_are_final(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED)

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == []
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "ack"
        assert confirmed.__dict__["degraded"] is None
        assert logged_number(confirmed, "watermark") == seq
        (dispatched,) = logged_named(link_logs.dispatch, "link_grant_dispatched")
        assert dispatched.__dict__["degraded"] is None
        assert dispatched.__dict__["awaiting_report"] is False

    async def test_a_degraded_dispatch_stays_owed_through_its_ack(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED))

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]
        assert await _owed_ids(session, actor, dispatched=False) == [], "a tracked item goes out only at a hello"
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["degraded"] == STRIPPED
        assert _reason(actor, TRACKED) == STRIPPED

        complete = _dispatch(actor, TRACKED, HELLO)
        link_service.apply_ack(complete, [actor])

        assert await _owed_ids(session, actor) == []
        assert _attempts(actor, TRACKED) is None

    async def test_a_degraded_grant_does_not_block_a_later_grants_delivery(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """R2 test A: nothing pins the watermark; the later grant is final and the degraded one alone stays owed."""
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        await grant_skill(actor, id=OTHER, motif_id=CROWD)
        _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=UNRESOLVED_REASON))
        later = _dispatch(actor, OTHER)

        link_service.apply_ack(later, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]

    async def test_a_refused_grant_does_not_block_a_later_grants_delivery(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        await grant_skill(actor, id=OTHER, motif_id=CROWD)
        refused = _dispatch(actor, TRACKED, CAPABLE)
        link_service.apply_grant_report(_report(actor, TRACKED, refused, "frame_invalid"), hosted=True, declared=True)
        later = _dispatch(actor, OTHER)

        link_service.apply_ack(later, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]

    async def test_an_ack_cannot_settle_a_capable_dispatch(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """The headline loss: a cumulative ack covers a frame the game may have refused, so it settles nothing here."""
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, CAPABLE)

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}


class TestTheCap:
    def test_only_hello_dispatches_count_and_the_check_blocks_at_the_cap(self, actor: str) -> None:
        degraded = link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True)
        allowed = []
        for count in range(link_service.MAX_DEGRADED_HELLOS + 1):
            delivery = link_service._STATE.delivery.get(actor)
            at_cap = delivery is not None and link_service._at_cap(delivery, TRACKED)
            allowed.append(link_service.grant_send_allowed(actor, TRACKED, STRIPPED))
            assert at_cap is not allowed[-1], f"_at_cap disagrees with the check at {count}"
            if allowed[-1]:
                _dispatch(actor, TRACKED, degraded)

        assert allowed == [True, True, True, False]
        assert _hello_resends(actor, TRACKED) == link_service.MAX_DEGRADED_HELLOS

    def test_a_complete_item_with_no_failure_never_blocks(self, actor: str) -> None:
        for _hello in range(link_service.MAX_DEGRADED_HELLOS + 3):
            assert link_service.grant_send_allowed(actor, TRACKED, None)
            _dispatch(actor, TRACKED, HELLO)

        assert _reason(actor, TRACKED) is None

    def test_non_hello_dispatches_never_advance_the_count(self, actor: str) -> None:
        """R5: an event reply, a pick reply or an unhosted hello dispatch passes ``hello_attempt=False``."""
        for _dispatched in range(5):
            assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
            _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED))

        assert _hello_resends(actor, TRACKED) == 0
        assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

    def test_a_refused_report_leaves_the_count_alone(self, actor: str) -> None:
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
        before = _hello_resends(actor, TRACKED)

        link_service.apply_grant_report(_report(actor, TRACKED, seq, "motif_refused"), hosted=True, declared=True)

        assert _hello_resends(actor, TRACKED) == before == 2
        assert _reason(actor, TRACKED) == link_service.REASON_REFUSED

    def test_the_cap_logs_once_counts_once_and_rearms_only_on_reset(self, actor: str, link_logs: LinkLogs) -> None:
        """R2 test B at the service, and the once-per-lifecycle rule (R5)."""
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        before = _undeliverable(STRIPPED)

        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"actor", "skill_id", "reason", "hello_resends"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "actor") == actor
        assert logged_text(line, "skill_id") == TRACKED
        assert logged_text(line, "reason") == STRIPPED
        assert logged_number(line, "hello_resends") == link_service.MAX_DEGRADED_HELLOS
        assert _undeliverable(STRIPPED) == before + 1

        link_service.reset()
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert len(logged_named(link_logs.dispatch, UNDELIVERABLE)) == 2
        assert _undeliverable(STRIPPED) == before + 2


class TestReports:
    def test_an_applied_report_settles_a_complete_dispatch(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("applied", "settled")

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_SETTLED
        assert TRACKED in link_service._STATE.delivery[actor].sent_skill_ids
        assert _attempts(actor, TRACKED) is None
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "report"
        assert confirmed.__dict__["watermark"] is None
        assert _reports("applied", "settled") == before + 1

    def test_an_applied_report_on_a_degraded_dispatch_keeps_it_owed(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=UNRESOLVED_REASON, awaiting_report=True))
        before = _reports("applied", "kept_owed")

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_KEPT_OWED
        assert TRACKED not in link_service._STATE.delivery[actor].sent_skill_ids
        assert _reason(actor, TRACKED) == UNRESOLVED_REASON
        assert _reports("applied", "kept_owed") == before + 1

    def test_a_refused_report_keeps_it_owed_and_warns(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
        before = _reports("refused", "kept_owed")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, "frame_invalid"), hosted=True, declared=True
        )

        assert disposition == link_service.REPORT_KEPT_OWED
        assert link_service._STATE.delivery[actor].pending == {}
        assert _hello_resends(actor, TRACKED) == 1
        (line,) = logged_named(link_logs.dispatch, REFUSED)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"actor", "skill_id", "grant_seq", "reason", "hello_resends"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "reason") == "frame_invalid"
        assert logged_number(line, "grant_seq") == seq
        assert logged_number(line, "hello_resends") == 1
        assert _reports("refused", "kept_owed") == before + 1

    @pytest.mark.parametrize("reason", [None, "apply_failed"], ids=["applied", "refused"])
    def test_a_report_from_a_connection_that_does_not_host_the_actor_changes_nothing(
        self, actor: str, link_logs: LinkLogs, reason: str | None
    ) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        outcome = "applied" if reason is None else "refused"
        before = _reports(outcome, "wrong_host")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, reason), hosted=False, declared=True
        )

        assert disposition == link_service.REPORT_WRONG_HOST
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}
        assert _reason(actor, TRACKED) is None
        assert logged_named(link_logs.dispatch, REFUSED) == []
        (line,) = logged_named(link_logs.dispatch, IGNORED)
        assert line.levelno == logging.INFO
        assert logged_extra_fields(line) == {"actor", "skill_id", "grant_seq", "outcome", "disposition"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "disposition") == "wrong_host"
        assert _reports(outcome, "wrong_host") == before + 1

    def test_a_report_that_matches_nothing_is_unmatched(self, actor: str) -> None:
        old = _dispatch(actor, TRACKED, CAPABLE)
        current = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("applied", "unmatched")

        wrong_seq = link_service.apply_grant_report(_report(actor, TRACKED, current + 50), hosted=True, declared=True)
        superseded = link_service.apply_grant_report(_report(actor, TRACKED, old), hosted=True, declared=True)
        wrong_skill = link_service.apply_grant_report(_report(actor, OTHER, current), hosted=True, declared=True)
        stranger = link_service.apply_grant_report(
            _report("player:nobody", TRACKED, current), hosted=True, declared=True
        )
        link_service.reset()
        restarted = link_service.apply_grant_report(_report(actor, TRACKED, current), hosted=True, declared=True)

        assert [wrong_seq, superseded, wrong_skill, stranger, restarted] == [link_service.REPORT_UNMATCHED] * 5
        assert _reports("applied", "unmatched") == before + 5
        assert "player:nobody" not in link_service._STATE.delivery

    def test_a_report_on_an_ack_mode_dispatch_is_unmatched(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED)

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_UNMATCHED
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}

    def test_a_report_from_a_socket_that_never_declared_is_undeclared(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("refused", "undeclared")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, "frame_invalid"), hosted=True, declared=False
        )

        assert disposition == link_service.REPORT_UNDECLARED
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}
        assert _reason(actor, TRACKED) is None
        assert _reports("refused", "undeclared") == before + 1

    def test_a_replayed_refusal_counts_once(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        kept_before = _reports("refused", "kept_owed")
        unmatched_before = _reports("refused", "unmatched")
        report = _report(actor, TRACKED, seq, "motif_refused")

        first = link_service.apply_grant_report(report, hosted=True, declared=True)
        replay = link_service.apply_grant_report(report, hosted=True, declared=True)

        assert (first, replay) == (link_service.REPORT_KEPT_OWED, link_service.REPORT_UNMATCHED)
        assert _reports("refused", "kept_owed") == kept_before + 1
        assert _reports("refused", "unmatched") == unmatched_before + 1
        assert len(logged_named(link_logs.dispatch, REFUSED)) == 1


class TestUnreported:
    def test_a_capable_dispatch_with_no_report_is_flagged_at_the_next_hello_and_capped(self, actor: str) -> None:
        assert link_service.grant_send_allowed(actor, TRACKED, None)
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        assert _reason(actor, TRACKED) is None

        assert link_service.grant_send_allowed(actor, TRACKED, None)
        assert _reason(actor, TRACKED) == link_service.REASON_UNREPORTED
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        assert link_service.grant_send_allowed(actor, TRACKED, None)
        _dispatch(actor, TRACKED, CAPABLE_HELLO)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)

    def test_a_degraded_dispatch_keeps_its_own_reason(self, actor: str) -> None:
        _dispatch(
            actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, awaiting_report=True, hello_attempt=True)
        )

        assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert _reason(actor, TRACKED) == STRIPPED

    def test_an_undeliverable_degraded_items_unreported_retry_is_not_retried_again(self, actor: str) -> None:
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert link_service.grant_send_allowed(actor, TRACKED, None), "the document can now go whole"
        _dispatch(actor, TRACKED, CAPABLE_HELLO)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        assert _reason(actor, TRACKED) == link_service.REASON_UNREPORTED
        assert not link_service.grant_send_allowed(actor, TRACKED, None)


class TestRetryAfterTheCap:
    def test_an_undeliverable_stripped_item_is_retried_only_when_it_can_go_whole(self, actor: str) -> None:
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert link_service.grant_send_allowed(actor, TRACKED, None)

    def test_an_undeliverable_refused_item_is_never_retried(self, actor: str, link_logs: LinkLogs) -> None:
        for _hello in range(link_service.MAX_DEGRADED_HELLOS):
            assert link_service.grant_send_allowed(actor, TRACKED, None)
            seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
            link_service.apply_grant_report(_report(actor, TRACKED, seq, "motif_refused"), hosted=True, declared=True)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert logged_text(line, "reason") == link_service.REASON_REFUSED


class TestGrantsMarkAndQuiet:
    async def test_an_unresolved_mined_trigger_is_marked_and_a_resolved_one_is_not(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        bare, whole = actor_factory(), actor_factory()
        await grant_skill(bare, id=TRACKED, motif_id=MINED_MOTIF_ID)
        # Resolved by motif id, not by actor: the bare grant is read before any row exists.
        (unresolved,) = await link_service.undelivered_grants(session, [bare])
        await mined_motif_row(whole, mined_motif_document())
        await grant_skill(whole, id=OTHER, motif_id=MINED_MOTIF_ID)
        await grant_skill(whole, id="skill:shipped", motif_id=CROWD)

        resolved = await link_service.undelivered_grants(session, [whole])

        assert unresolved.degraded == UNRESOLVED_REASON
        assert unresolved.motif is None
        assert [(grant.skill.id, grant.degraded) for grant in resolved] == [(OTHER, None), ("skill:shipped", None)]

    async def test_a_tracked_item_is_left_for_the_hello(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        row = await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, CAPABLE)
        link_service.apply_grant_report(_report(actor, TRACKED, seq, "apply_failed"), hosted=True, declared=True)

        assert await link_service.undispatched_grants(session, [actor]) == []
        (grant,) = await link_service.undelivered_grants(session, [actor])
        assert grant == link_service.OwedGrant(actor, Skill.model_validate(row.skill_json))

    async def test_the_unresolved_warning_stops_at_the_cap_while_resolution_goes_on(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
        link_logs: LinkLogs,
    ) -> None:
        """R5: ``link_grant_motif_unresolved`` is logged per send below the cap, and never at or after it."""
        await grant_skill(actor, id=TRACKED, motif_id=MINED_MOTIF_ID)
        unresolved = link_service.DispatchInfo(degraded=UNRESOLVED_REASON, hello_attempt=True)
        for hello in range(link_service.MAX_DEGRADED_HELLOS):
            await link_service.undelivered_grants(session, [actor])
            assert len(logged_named(link_logs.dispatch, UNRESOLVED)) == hello + 1
            assert link_service.grant_send_allowed(actor, TRACKED, UNRESOLVED_REASON)
            _dispatch(actor, TRACKED, unresolved)

        (at_cap,) = await link_service.undelivered_grants(session, [actor])
        assert not link_service.grant_send_allowed(actor, TRACKED, at_cap.degraded)
        await link_service.undelivered_grants(session, [actor])

        assert len(logged_named(link_logs.dispatch, UNRESOLVED)) == link_service.MAX_DEGRADED_HELLOS
        assert len(logged_named(link_logs.dispatch, UNDELIVERABLE)) == 1

        await mined_motif_row(actor, mined_motif_document())
        (whole,) = await link_service.undelivered_grants(session, [actor])

        assert whole.motif is not None
        assert whole.degraded is None
        assert link_service.grant_send_allowed(actor, TRACKED, whole.degraded)
