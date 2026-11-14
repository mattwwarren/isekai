"""A reconnect's older batch, folded after a newer one, crosses as the in-order stream does (#105).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from typing import Any

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.compiler import CompiledMotif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import crossing_bank_service, link_service
from isekai_oracle.services.crossing_bank_service import FlooredCrossing
from isekai_oracle.tests.helpers.events import make_ctx, make_event, make_turn_event
from isekai_oracle.tests.integration.link_service.conftest import FREQUENCY_MOTIF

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
        banked: dict[str, list[MotifCrossing]] = {"baseline": [], "replayed": []}

        def spy(label: str) -> Callable[..., Any]:
            async def record(_db: AsyncSession, entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
                assert rotation >= 0
                banked[label].extend(entry.crossing for entry in entries)
                return len(entries)

            return record

        run = _REORDER_RUNS[motif_id]
        baseline_actor, replay_actor = actor_factory(), actor_factory()
        baseline_events = run(baseline_actor)
        replay_events = run(replay_actor)
        split = _REPLAY_SPLIT[motif_id]
        newer, older = replay_events[split:], replay_events[:split]

        monkeypatch.setattr(crossing_bank_service, "bank_crossings", spy("baseline"))
        await link_service.ingest_events(session, baseline_events)

        monkeypatch.setattr(crossing_bank_service, "bank_crossings", spy("replayed"))
        # newer half arrives first (live play), older half second (reconnect replay) -- out of
        # t_ticks order across the two calls, though each call's own batch is internally sorted
        await link_service.ingest_events(session, newer)
        await link_service.ingest_events(session, older)

        assert len(banked["replayed"]) == len(banked["baseline"]) > 0
        assert [c.motif_id for c in banked["replayed"]] == [c.motif_id for c in banked["baseline"]]
        assert [c.difficulty_tier for c in banked["replayed"]] == [c.difficulty_tier for c in banked["baseline"]]
