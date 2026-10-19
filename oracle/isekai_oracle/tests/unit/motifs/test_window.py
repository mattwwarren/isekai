"""A motif's window is derived from its own turn counts and trimmed per body in turns (D-WALL, #442).

No motif carries an authored window: a sequence or social pattern reaches back
its gap times its steps less one, a frequency pattern its span, and a context
pattern only the newest event. Trimming counts each acting body's own turns back
from that body's newest stamped turn, so the same decisions fit the window at
any speed.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import MotifKind, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.motif import (
    ContextMotif,
    FrequencyMotif,
    FrequencyPattern,
    SequenceMotif,
    SequencePattern,
    SequenceStep,
    SocialMotif,
    SocialPattern,
    SocialStep,
)
from isekai_oracle.motifs import window_turns
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.window import MINING_WINDOW_EVENTS, trim_persisted, trim_to_turns
from isekai_oracle.tests.helpers.events import make_event, make_turn_event

# The operator-confirmed window of every shipped motif, in the body's own turns
# (#442 R2). The game pins the same table in `test_motif_matcher.gd` (D-PREDICT).
SHIPPED_WINDOW_TURNS = {
    "crowd_intimidate": 0,
    "dodge_low_hp": 0,
    "jump_over_sweep": 0,
    "dodge_then_strike": 1,
    "parry_then_strike": 1,
    "sneak_observe": 2,
    "dodge_burst": 3,
    "observe_then_intimidate": 6,
    "observe_then_persuade": 6,
    "deceive_after_soothe": 9,
}


def _sequence(steps: int, gap: int) -> SequenceMotif:
    return SequenceMotif(
        id="seq",
        kind=MotifKind.SEQUENCE,
        threshold=1,
        decay_half_life_s=60,
        pattern=SequencePattern(steps=[SequenceStep(verb=Verb.DODGE)] * steps, max_gap_turns=gap),
    )


def _social(steps: int, gap: int) -> SocialMotif:
    return SocialMotif(
        id="social",
        kind=MotifKind.SOCIAL,
        threshold=1,
        decay_half_life_s=60,
        pattern=SocialPattern(steps=[SocialStep(verb=Verb.OBSERVE)] * steps, same_target=True, max_gap_turns=gap),
    )


def _frequency(span: int) -> FrequencyMotif:
    return FrequencyMotif(
        id="freq",
        kind=MotifKind.FREQUENCY,
        threshold=1,
        decay_half_life_s=60,
        pattern=FrequencyPattern(verb=Verb.DODGE, count=3, span_turns=span),
    )


def _context() -> ContextMotif:
    return ContextMotif.model_validate(
        {
            "id": "ctx",
            "kind": MotifKind.CONTEXT,
            "threshold": 1,
            "decay_half_life_s": 60,
            "pattern": {"verb": Verb.DODGE, "where": {"field": "hp_pct", "op": "lt", "value": 25}},
        }
    )


def _turns(events: list[Event]) -> list[int | None]:
    return [event.actor_turn for event in events]


def test_a_two_step_sequence_reaches_back_one_gap() -> None:
    assert window_turns(_sequence(steps=2, gap=4)) == 4


def test_a_three_step_sequence_reaches_back_two_gaps() -> None:
    assert window_turns(_sequence(steps=3, gap=4)) == 8


def test_a_single_step_sequence_reaches_back_nothing() -> None:
    assert window_turns(_sequence(steps=1, gap=4)) == 0


def test_a_social_pattern_reaches_back_its_gap_times_its_steps_less_one() -> None:
    assert window_turns(_social(steps=3, gap=6)) == 12


def test_a_frequency_pattern_reaches_back_its_span() -> None:
    assert window_turns(_frequency(span=5)) == 5


def test_a_context_pattern_reaches_back_nothing() -> None:
    assert window_turns(_context()) == 0


def test_every_shipped_motifs_window_is_the_pinned_value() -> None:
    derived = {compiled.motif.id: window_turns(compiled.motif) for compiled in load_shipped_motifs()}

    assert derived == SHIPPED_WINDOW_TURNS


def test_events_within_the_window_are_kept_and_the_next_turn_back_is_dropped() -> None:
    window = [make_turn_event(turn) for turn in range(6)]

    kept = trim_to_turns(window, 3)

    assert _turns(kept) == [2, 3, 4, 5]


def test_an_event_exactly_the_window_back_is_kept() -> None:
    kept = trim_to_turns([make_turn_event(0), make_turn_event(4)], 4)

    assert _turns(kept) == [0, 4]


def test_an_event_one_turn_past_the_window_is_dropped() -> None:
    kept = trim_to_turns([make_turn_event(0), make_turn_event(5)], 4)

    assert _turns(kept) == [5]


def test_the_trim_counts_turns_not_ticks() -> None:
    far_apart = [make_turn_event(0, t_ticks=0), make_turn_event(1, t_ticks=1_000_000)]

    assert trim_to_turns(far_apart, 1) == far_apart


def test_a_slow_bodys_full_window_is_kept() -> None:
    slow = [make_turn_event(turn, speed=0.5) for turn in range(4)]

    assert trim_to_turns(slow, 3) == slow


def test_the_newest_event_is_always_kept_with_a_zero_window() -> None:
    window = [make_turn_event(0), make_turn_event(1), make_turn_event(2)]

    kept = trim_to_turns(window, 0)

    assert kept == [window[-1]]


def test_the_newest_event_is_kept_even_without_a_turn() -> None:
    stamped = make_turn_event(3)
    newest = _unstamped(t_ticks=5000)

    kept = trim_to_turns([stamped, newest], 0)

    assert kept == [newest]


def test_each_body_is_trimmed_against_its_own_newest_turn() -> None:
    mine = [make_turn_event(turn, actor="player") for turn in (10, 11, 12)]
    theirs = [make_turn_event(turn, actor="guard-1", t_ticks=100 + turn) for turn in (0, 1, 2)]
    window = sorted([*mine, *theirs], key=lambda event: event.t_ticks)

    kept = trim_to_turns(window, 1)

    assert [(event.actor, event.actor_turn) for event in kept] == [
        ("guard-1", 1),
        ("guard-1", 2),
        ("player", 11),
        ("player", 12),
    ]


def test_an_out_of_order_window_anchors_on_the_bodys_highest_turn() -> None:
    # A reconnect replay (#105) can land a lower turn later on the clock.
    # Anchored on the last event by t_ticks (turn 7), turn 5 would still fit;
    # anchored on the body's highest turn (9), it is four turns back.
    window = [make_turn_event(5, t_ticks=100), make_turn_event(9, t_ticks=150), make_turn_event(7, t_ticks=200)]

    kept = trim_to_turns(window, 3)

    assert _turns(kept) == [9, 7]


def _unstamped(**overrides: object) -> Event:
    event = make_event(**overrides)
    return Event.model_validate(event.model_dump(mode="json", exclude={"actor_turn"}))


def test_an_unstamped_event_is_kept_while_its_body_has_logged_no_stamped_one() -> None:
    window = [_unstamped(t_ticks=10)]

    assert trim_to_turns(window, 0) == window


def test_an_unstamped_event_stops_the_walk_once_its_body_logs_a_stamped_one() -> None:
    legacy = _unstamped(t_ticks=0)
    stamped = make_turn_event(0, t_ticks=10)

    assert trim_to_turns([legacy, stamped], 9) == [legacy, stamped]


def test_a_middle_unstamped_event_stops_the_backwards_walk() -> None:
    middle = _unstamped(t_ticks=10)
    window = [make_turn_event(4, t_ticks=0), middle, make_turn_event(5, t_ticks=20), make_turn_event(6, t_ticks=30)]

    assert _turns(trim_to_turns(window, 9)) == [None, 5, 6]


def test_another_bodys_stamped_event_does_not_evict_this_bodys_unstamped_one() -> None:
    legacy = _unstamped(t_ticks=0, actor="guard-1")
    stamped = make_turn_event(0, t_ticks=10, actor="player")

    assert trim_to_turns([legacy, stamped], 0) == [legacy, stamped]


@pytest.mark.parametrize("turns", [0, 3])
def test_an_empty_window_trims_to_empty(turns: int) -> None:
    assert trim_to_turns([], turns) == []


class TestTrimPersisted:
    """The persisted window keeps a mineable body's newest own events past the turn trim (#773).

    The miner reads only an actor's own events and asks for ``MINING_MIN_EVENTS``
    of them, which the widest shipped motif's nine turns could never hold. Hostile
    and NPC bodies are never mined, so they keep the plain turn trim.
    """

    TURNS = 9

    @staticmethod
    def _own(actor: str, count: int) -> list[Event]:
        return [make_turn_event(turn, actor=actor) for turn in range(count)]

    def test_the_floor_is_a_positive_event_count(self) -> None:
        assert isinstance(MINING_WINDOW_EVENTS, int)
        assert MINING_WINDOW_EVENTS > 0

    def test_a_mineable_body_keeps_its_newest_forty_own_events_in_order(self) -> None:
        events = self._own("player:1", 60)

        kept = trim_persisted(events, self.TURNS, "player:1")

        assert kept == events[-MINING_WINDOW_EVENTS:]

    @pytest.mark.parametrize("owner", ["enemy:hollow-1", "npc:persona:1"])
    def test_a_hostile_or_npc_body_keeps_only_the_turn_trim(self, owner: str) -> None:
        events = self._own(owner, 60)

        kept = trim_persisted(events, self.TURNS, owner)

        assert kept == trim_to_turns(events, self.TURNS)
        assert len(kept) == self.TURNS + 1

    def test_other_bodies_events_do_not_count_toward_the_floor(self) -> None:
        watched = [make_turn_event(turn, actor="enemy:hollow-1", t_ticks=turn * 700) for turn in range(50)]
        own = [make_turn_event(turn, actor="player:1", t_ticks=turn * 700 + 350) for turn in range(5)]
        events = sorted([*watched, *own], key=lambda event: (event.t_ticks, event.id))

        kept = trim_persisted(events, self.TURNS, "player:1")

        assert [event for event in kept if event.actor == "player:1"] == own
        assert [event for event in kept if event.actor == "enemy:hollow-1"] == watched[-(self.TURNS + 1) :]

    def test_the_floor_never_drops_or_reorders_what_the_turn_trim_keeps(self) -> None:
        watched = [make_turn_event(turn, actor="enemy:hollow-1", t_ticks=turn * 700) for turn in range(30)]
        own = [make_turn_event(turn, actor="player:1", t_ticks=turn * 700 + 350) for turn in range(60)]
        events = sorted([*watched, *own], key=lambda event: (event.t_ticks, event.id))

        kept = trim_persisted(events, self.TURNS, "player:1")

        kept_ids = {event.id for event in kept}
        assert {event.id for event in trim_to_turns(events, self.TURNS)} <= kept_ids
        assert kept == [event for event in events if event.id in kept_ids]
