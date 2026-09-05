"""Scores decay between hits, and a crossing fires once until the score re-arms."""

from __future__ import annotations

import math
from typing import Any

import pytest

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import ContextMotif
from isekai_oracle.motifs import Hit, MotifTracker, compile_motif
from isekai_oracle.tests.helpers.events import make_ctx, make_event

HALF_LIFE_S = 60.0
HALF_LIFE_MS = HALF_LIFE_S * 1000.0


def _motif(threshold: float = 2.0, decay_half_life_s: float = HALF_LIFE_S) -> ContextMotif:
    doc: dict[str, Any] = {
        "id": "tracked",
        "kind": "context",
        "window_ms": 1000,
        "threshold": threshold,
        "decay_half_life_s": decay_half_life_s,
        "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
    }
    motif = compile_motif(doc).motif
    assert isinstance(motif, ContextMotif)
    return motif


def _hit(*telegraph_tiers: int) -> Hit:
    return Hit(events=tuple(make_event(ctx=make_ctx(telegraph_tier=tier)) for tier in telegraph_tiers))


def _decay(delta_ms: float) -> float:
    return math.exp(-delta_ms / HALF_LIFE_MS)


def test_the_first_hit_scores_one() -> None:
    tracker = MotifTracker()
    motif = _motif(threshold=99.0)

    tracker.record_hit("player", motif, _hit(1), 0)

    assert tracker.score("player", motif, 0) == pytest.approx(1.0)


def test_a_later_hit_decays_the_running_score_before_adding_one() -> None:
    tracker = MotifTracker()
    motif = _motif(threshold=99.0)

    tracker.record_hit("player", motif, _hit(1), 0)
    tracker.record_hit("player", motif, _hit(1), 10_000)

    assert tracker.score("player", motif, 10_000) == pytest.approx(_decay(10_000) + 1.0)


def test_the_score_keeps_decaying_between_hits() -> None:
    tracker = MotifTracker()
    motif = _motif(threshold=99.0)

    tracker.record_hit("player", motif, _hit(1), 0)

    assert tracker.score("player", motif, 30_000) == pytest.approx(_decay(30_000))


def test_an_untouched_motif_scores_zero() -> None:
    assert MotifTracker().score("player", _motif(), 0) == 0.0


def test_a_crossing_fires_once_and_only_once() -> None:
    tracker = MotifTracker()
    motif = _motif()

    assert tracker.record_hit("player", motif, _hit(1), 0) is None
    assert tracker.record_hit("player", motif, _hit(1), 1_000) is None

    crossing = tracker.record_hit("player", motif, _hit(1), 2_000)
    assert crossing is not None
    assert crossing.actor == "player"
    assert crossing.motif_id == "tracked"
    assert crossing.score == pytest.approx(2.9507, abs=1e-4)

    assert tracker.record_hit("player", motif, _hit(1), 3_000) is None


def test_a_crossing_re_arms_once_the_score_decays_below_half_the_threshold() -> None:
    tracker = MotifTracker()
    motif = _motif()

    for t_ms in (0, 1_000, 2_000):
        tracker.record_hit("player", motif, _hit(1), t_ms)

    assert tracker.score("player", motif, 200_000) < motif.threshold / 2

    assert tracker.record_hit("player", motif, _hit(1), 200_000) is None
    assert tracker.record_hit("player", motif, _hit(1), 201_000) is not None


def test_a_crossing_does_not_refire_while_the_score_holds_above_half_the_threshold() -> None:
    tracker = MotifTracker()
    motif = _motif()

    for t_ms in (0, 1_000, 2_000):
        tracker.record_hit("player", motif, _hit(1), t_ms)

    tracker.tick("player", motif, 10_000)

    assert tracker.score("player", motif, 10_000) > motif.threshold / 2
    assert tracker.record_hit("player", motif, _hit(1), 10_001) is None


def test_a_zero_half_life_forgets_the_previous_score() -> None:
    tracker = MotifTracker()
    motif = _motif(threshold=99.0, decay_half_life_s=0.0)

    tracker.record_hit("player", motif, _hit(1), 0)
    tracker.record_hit("player", motif, _hit(1), 1)

    assert tracker.score("player", motif, 1) == pytest.approx(1.0)


def test_actors_are_scored_independently() -> None:
    tracker = MotifTracker()
    motif = _motif()

    for t_ms in (0, 1_000, 2_000):
        tracker.record_hit("player", motif, _hit(1), t_ms)

    assert tracker.record_hit("rival", motif, _hit(1), 2_000) is None
    assert tracker.score("rival", motif, 2_000) == pytest.approx(1.0)


DIFFICULTY_CASES: list[tuple[str, tuple[int, ...], int]] = [
    ("flat", (1, 1), 1),
    ("mean of two tiers", (1, 3), 2),
    ("clamped at three", (5, 5), 3),
    ("zero", (0,), 0),
]


@pytest.mark.parametrize("case", DIFFICULTY_CASES, ids=lambda case: case[0])
def test_difficulty_tier_is_the_clamped_mean_telegraph_tier(case: tuple[str, tuple[int, ...], int]) -> None:
    _label, tiers, expected = case
    tracker = MotifTracker()
    motif = _motif(threshold=0.5)

    crossing = tracker.record_hit("player", motif, _hit(*tiers), 0)

    assert crossing is not None
    assert crossing.difficulty_tier == expected


def test_a_crossing_carries_the_ids_of_the_events_that_formed_the_hit() -> None:
    tracker = MotifTracker()
    motif = _motif(threshold=0.5)
    events: tuple[Event, ...] = (make_event(t_ms=0), make_event(t_ms=100))

    crossing = tracker.record_hit("player", motif, Hit(events=events), 100)

    assert crossing is not None
    assert crossing.event_ids == tuple(event.id for event in events)
