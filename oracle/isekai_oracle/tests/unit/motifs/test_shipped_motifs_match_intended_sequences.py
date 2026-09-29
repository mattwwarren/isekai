"""Every shipped sequence, social and frequency motif fires on the play its name describes.

The gap and span count the acting body's own turns (``Event.actor_turn``), so
the same decisions match whether the body is fast or slow on the clock. Each
case runs at speed 1.0 and at speed 0.5, where one turn is twice as many ticks
(``TimelineClock.interval``). The evaluator is called on the window directly:
trimming to ``window_ticks`` is the engine's job, and that bound stays on the
clock by design (D-WALL).
"""

from __future__ import annotations

from dataclasses import dataclass

import pytest

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import FrequencyMotif, SequenceMotif, SocialMotif
from isekai_oracle.motifs import compile_motif
from isekai_oracle.motifs.loader import shipped_motif
from isekai_oracle.tests.helpers.events import make_event

BASE_INTERVAL_TICKS = 700
SPEEDS = [pytest.param(1.0, id="speed_1"), pytest.param(0.5, id="speed_half")]
TARGET = "guard-1"


@dataclass(frozen=True, slots=True)
class _Body:
    speed: float

    def act(self, turn: int, verb: str) -> Event:
        interval = round(BASE_INTERVAL_TICKS / self.speed)
        return make_event(t_ticks=turn * interval, actor_turn=turn, verb=verb, target=TARGET)


def _fires(motif_id: str, window: list[Event]) -> bool:
    compiled = compile_motif(shipped_motif(motif_id).model_dump(mode="json"))
    return compiled.evaluate(tuple(window)) is not None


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
    body = _Body(speed)
    first, second = _two_steps(motif_id)

    assert _fires(motif_id, [body.act(0, first), body.act(1, second)])


@pytest.mark.parametrize("speed", SPEEDS)
@pytest.mark.parametrize("motif_id", STEP_MOTIFS)
def test_the_second_step_at_exactly_the_gap_fires(motif_id: str, speed: float) -> None:
    body = _Body(speed)
    first, second = _two_steps(motif_id)

    assert _fires(motif_id, [body.act(0, first), body.act(_gap(motif_id), second)])


@pytest.mark.parametrize("speed", SPEEDS)
@pytest.mark.parametrize("motif_id", STEP_MOTIFS)
def test_the_second_step_one_turn_past_the_gap_does_not_fire(motif_id: str, speed: float) -> None:
    body = _Body(speed)
    first, second = _two_steps(motif_id)

    assert not _fires(motif_id, [body.act(0, first), body.act(_gap(motif_id) + 1, second)])


def _burst() -> FrequencyMotif:
    motif = shipped_motif("dodge_burst")
    assert isinstance(motif, FrequencyMotif)
    return motif


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_fires_on_consecutive_dodges(speed: float) -> None:
    body = _Body(speed)
    burst = _burst()

    assert _fires("dodge_burst", [body.act(turn, burst.pattern.verb.value) for turn in range(burst.pattern.count)])


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_fires_with_the_oldest_dodge_at_exactly_the_span(speed: float) -> None:
    body = _Body(speed)
    burst = _burst()
    span = burst.pattern.span_turns
    turns = [0, *range(span - burst.pattern.count + 2, span + 1)]

    assert _fires("dodge_burst", [body.act(turn, "dodge") for turn in turns])


@pytest.mark.parametrize("speed", SPEEDS)
def test_dodge_burst_does_not_fire_with_the_oldest_dodge_one_turn_past_the_span(speed: float) -> None:
    body = _Body(speed)
    burst = _burst()
    span = burst.pattern.span_turns
    turns = [0, *range(span - burst.pattern.count + 3, span + 2)]

    assert not _fires("dodge_burst", [body.act(turn, "dodge") for turn in turns])
