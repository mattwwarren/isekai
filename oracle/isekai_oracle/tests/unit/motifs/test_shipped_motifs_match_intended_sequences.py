"""Every shipped sequence, social and frequency motif fires on the play its name describes.

The gap and span count the acting body's own turns (``Event.actor_turn``), so
the same decisions match whether the body is fast or slow on the clock. Each
case runs at speed 1.0 and at speed 0.5, where one turn is twice as many ticks
(``TimelineClock.interval``). The window the engine trims to is derived from
those same turn counts (``motifs.window.window_turns``) and trims in turns too,
so a pattern at its full gap or span still fits at any speed (#442): each case
runs once on the evaluator alone and once through ``MotifEngine.ingest``, where
the trim happens.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.motifs import MotifEngine, compile_motif
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.tests.helpers.events import make_turn_event

SPEEDS = [pytest.param(1.0, id="speed_1"), pytest.param(0.5, id="speed_half")]
TARGET = "guard-1"


def _act(speed: float, turn: int, verb: str) -> Event:
    return make_turn_event(turn, speed=speed, verb=verb, target=TARGET)


def _evaluator_fires(motif_id: str, window: list[Event]) -> bool:
    compiled = compile_motif(shipped_motif(motif_id).model_dump(mode="json"))
    return compiled.evaluate(tuple(window)) is not None


def _engine_fires(motif_id: str, events: list[Event]) -> bool:
    """Whether the last event, ingested after the rest, fires the motif through the engine's own trim."""
    engine = MotifEngine([compile_motif(shipped_motif(motif_id).model_dump(mode="json"))])
    *earlier, last = events
    for event in earlier:
        engine.ingest(event)
    return any(fire.motif_id == motif_id for fire in engine.ingest(last).fires)


def _fires(motif_id: str, window: list[Event]) -> bool:
    """The evaluator and the engine must agree; the engine's trim is what #442 moved to turns."""
    through_evaluator = _evaluator_fires(motif_id, window)
    through_engine = _engine_fires(motif_id, window)
    assert through_evaluator == through_engine, f"{motif_id}: evaluator {through_evaluator}, engine {through_engine}"
    return through_engine


def _gap(motif_id: str) -> int:
    motif = shipped_motif(motif_id)
    assert isinstance(motif, SequenceMotif | SocialMotif)
    return motif.pattern.max_gap_turns


def _two_steps(motif_id: str) -> tuple[str, str]:
    motif = shipped_motif(motif_id)
    assert isinstance(motif, SequenceMotif | SocialMotif)
    first, second = motif.pattern.steps
    return first.verb.value, second.verb.value


STEP_MOTIFS = [
    "dodge_then_strike",
    "parry_then_strike",
    "sneak_observe",
    "observe_then_intimidate",
    "observe_then_persuade",
    "deceive_after_soothe",
]


@pytest.mark.parametrize("speed", SPEEDS)
@pytest.mark.parametrize("motif_id", STEP_MOTIFS)
def test_the_first_step_then_the_second_on_the_very_next_turn_fires(motif_id: str, speed: float) -> None:
    first, second = _two_steps(motif_id)

    assert _fires(motif_id, [_act(speed, 0, first), _act(speed, 1, second)])


@pytest.mark.parametrize("speed", SPEEDS)
@pytest.mark.parametrize("motif_id", STEP_MOTIFS)
def test_the_second_step_at_exactly_the_gap_fires(motif_id: str, speed: float) -> None:
    first, second = _two_steps(motif_id)

    assert _fires(motif_id, [_act(speed, 0, first), _act(speed, _gap(motif_id), second)])


@pytest.mark.parametrize("speed", SPEEDS)
@pytest.mark.parametrize("motif_id", STEP_MOTIFS)
def test_the_second_step_one_turn_past_the_gap_does_not_fire(motif_id: str, speed: float) -> None:
    first, second = _two_steps(motif_id)

    assert not _fires(motif_id, [_act(speed, 0, first), _act(speed, _gap(motif_id) + 1, second)])


def _burst() -> FrequencyMotif:
    motif = shipped_motif("dodge_burst")
    assert isinstance(motif, FrequencyMotif)
    return motif


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_fires_on_consecutive_dodges(speed: float) -> None:
    burst = _burst()

    assert _fires("dodge_burst", [_act(speed, turn, burst.pattern.verb.value) for turn in range(burst.pattern.count)])


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_fires_with_the_oldest_dodge_at_exactly_the_span(speed: float) -> None:
    burst = _burst()
    span = burst.pattern.span_turns
    turns = [0, *range(span - burst.pattern.count + 2, span + 1)]

    assert _fires("dodge_burst", [_act(speed, turn, "dodge") for turn in turns])


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_does_not_fire_with_the_oldest_dodge_one_turn_past_the_span(speed: float) -> None:
    burst = _burst()
    span = burst.pattern.span_turns
    turns = [0, *range(span - burst.pattern.count + 3, span + 2)]

    assert not _fires("dodge_burst", [_act(speed, turn, "dodge") for turn in turns])


def test_a_slow_body_fires_dodge_burst_and_a_social_sequence_at_their_full_reach() -> None:
    """The #442 acceptance case: at speed 0.5 a full-span burst and a full-gap social both fit.

    A turn is 1400 ticks there, so the burst spans 4200 ticks (the old
    authored window was 2000) and deceive_after_soothe's nine-turn gap spans
    12600 (the old window was 12000). Both used to be trimmed away.
    """
    burst = [_act(0.5, turn, "dodge") for turn in (0, 2, 3)]
    social = [_act(0.5, 0, "soothe"), _act(0.5, 9, "deceive")]

    assert _engine_fires("dodge_burst", burst)
    assert _engine_fires("deceive_after_soothe", social)
