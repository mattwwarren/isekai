"""A motif hits only when its pattern matches ending at the newest event.

Gaps and spans count the acting body's own turns (``Event.actor_turn``), never
the clock: ``t_ticks`` is stamped a nominal interval apart here only so window
trimming sees realistic data, and the speed-independence cases below pull the
two apart on purpose.
"""

from __future__ import annotations

from typing import Any

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs import CompiledMotif, compile_motif
from isekai_oracle.tests.helpers.events import make_ctx, make_event


def _sequence(**pattern: object) -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": "seq",
        "kind": "sequence",
        "window_ticks": 5000,
        "threshold": 3,
        "decay_half_life_s": 60,
        "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_turns": 1, **pattern},
    }
    return compile_motif(doc)


def _social(**pattern: object) -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": "soc",
        "kind": "social",
        "window_ticks": 9000,
        "threshold": 3,
        "decay_half_life_s": 60,
        "pattern": {
            "steps": [{"verb": "observe"}, {"verb": "persuade"}],
            "same_target": True,
            "max_gap_turns": 6,
            **pattern,
        },
    }
    return compile_motif(doc)


def _frequency(**pattern: object) -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": "freq",
        "kind": "frequency",
        "window_ticks": 5000,
        "threshold": 3,
        "decay_half_life_s": 60,
        "pattern": {"verb": "dodge", "count": 3, "span_turns": 3, **pattern},
    }
    return compile_motif(doc)


def _context(**pattern: object) -> CompiledMotif:
    doc: dict[str, Any] = {
        "id": "ctx",
        "kind": "context",
        "window_ticks": 1000,
        "threshold": 3,
        "decay_half_life_s": 60,
        "pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}, **pattern},
    }
    return compile_motif(doc)


TICKS_PER_TURN = 700


def _at(turn: int, verb: str, **overrides: object) -> Event:
    fields: dict[str, Any] = {"t_ticks": turn * TICKS_PER_TURN, "actor_turn": turn, "verb": verb}
    return make_event(**(fields | overrides))


def _dodge(turn: int, **overrides: object) -> Event:
    return _at(turn, "dodge", **overrides)


def _strike(turn: int, **overrides: object) -> Event:
    return _at(turn, "strike", **overrides)


def test_empty_window_never_hits() -> None:
    assert _sequence().evaluate(()) is None
    assert _social().evaluate(()) is None
    assert _context().evaluate(()) is None
    assert _frequency().evaluate(()) is None


def test_sequence_hits_at_exactly_the_gap() -> None:
    window = (_dodge(0), _strike(1))

    hit = _sequence().evaluate(window)

    assert hit is not None
    assert hit.events == window


def test_sequence_hits_on_the_same_turn() -> None:
    assert _sequence().evaluate((_dodge(3), _strike(3))) is not None


def test_sequence_misses_one_turn_past_the_gap() -> None:
    assert _sequence().evaluate((_dodge(0), _strike(2))) is None


def test_sequence_gap_ignores_the_clock() -> None:
    """A slow body's next decision is many ticks later but still its very next turn."""
    slow = (_dodge(0, t_ticks=0), _strike(1, t_ticks=4 * TICKS_PER_TURN))
    fast_but_late = (_dodge(0, t_ticks=0), _strike(2, t_ticks=TICKS_PER_TURN // 2))

    assert _sequence().evaluate(slow) is not None
    assert _sequence().evaluate(fast_but_late) is None


def test_sequence_requires_the_newest_event_to_close_the_pattern() -> None:
    assert _sequence().evaluate((_dodge(0), _strike(1), _dodge(2))) is None


def test_sequence_honours_a_step_outcome() -> None:
    motif = _sequence(steps=[{"verb": "dodge"}, {"verb": "strike", "outcome": "success"}])

    assert motif.evaluate((_dodge(0), _strike(1, outcome="fail"))) is None
    assert motif.evaluate((_dodge(0), _strike(1, outcome="success"))) is not None


def test_sequence_binds_the_most_recent_occurrence_of_each_step() -> None:
    first, second, strike = _dodge(0), _dodge(1), _strike(2)

    hit = _sequence().evaluate((first, second, strike))

    assert hit is not None
    assert hit.events == (second, strike)
    assert first not in hit.events


def test_sequence_skips_past_unrelated_events_inside_the_gap() -> None:
    """An observed event from another body shares the window but not the body's turn count."""
    dodge, noise, strike = _dodge(4), _at(90, "observe", actor="guard-1"), _strike(5)

    hit = _sequence().evaluate((dodge, noise, strike))

    assert hit is not None
    assert hit.events == (dodge, strike)


def test_sequence_walks_only_the_closing_bodys_own_events() -> None:
    """An observed body's low turn count between two steps neither aborts nor joins the match (D-NPC)."""
    dodge, watched, strike = _dodge(200), _at(3, "strike", actor="guard-1"), _strike(201)

    hit = _sequence().evaluate((dodge, watched, strike))

    assert hit is not None
    assert hit.events == (dodge, strike)


def test_sequence_never_binds_another_bodys_step() -> None:
    """Two bodies' turn counts share no scale, so one body's dodge cannot open another's sequence."""
    assert _sequence().evaluate((_dodge(5, actor="guard-1"), _strike(5))) is None


def test_social_requires_one_target() -> None:
    motif = _social()
    observe = _at(0, "observe", target="guard-1")
    persuade_same = _at(3, "persuade", target="guard-1")
    persuade_other = _at(3, "persuade", target="guard-2")

    assert motif.evaluate((observe, persuade_same)) is not None
    assert motif.evaluate((observe, persuade_other)) is None


def test_social_without_same_target_ignores_the_target() -> None:
    motif = _social(same_target=False)
    observe = _at(0, "observe", target="guard-1")
    persuade = _at(3, "persuade", target="guard-2")

    assert motif.evaluate((observe, persuade)) is not None


def test_social_hits_at_exactly_the_gap() -> None:
    observe = _at(0, "observe", target="guard-1")
    persuade = _at(6, "persuade", target="guard-1")

    assert _social().evaluate((observe, persuade)) is not None


def test_social_misses_one_turn_past_the_gap() -> None:
    observe = _at(0, "observe", target="guard-1")
    persuade = _at(7, "persuade", target="guard-1")

    assert _social().evaluate((observe, persuade)) is None


def test_frequency_needs_the_full_count_inside_the_span() -> None:
    motif = _frequency()

    assert motif.evaluate((_dodge(0), _dodge(1))) is None

    hit = motif.evaluate((_dodge(0), _dodge(1), _dodge(2)))
    assert hit is not None
    assert len(hit.events) == 3


def test_frequency_hits_at_exactly_the_span() -> None:
    assert _frequency().evaluate((_dodge(0), _dodge(2), _dodge(3))) is not None


def test_frequency_misses_one_turn_past_the_span() -> None:
    assert _frequency().evaluate((_dodge(0), _dodge(3), _dodge(4))) is None


def test_frequency_span_ignores_the_clock() -> None:
    """Three consecutive turns of a slow body are one burst, however many ticks they took."""
    slow = tuple(_dodge(turn, t_ticks=turn * 4 * TICKS_PER_TURN) for turn in range(3))

    assert _frequency().evaluate(slow) is not None


def test_frequency_counts_only_the_newest_events_body() -> None:
    watched = (_dodge(0, actor="guard-1"), _dodge(1, actor="guard-1"))

    assert _frequency().evaluate((*watched, _dodge(1))) is None


def test_frequency_keeps_only_the_most_recent_occurrences() -> None:
    oldest = _dodge(0)
    recent = (_dodge(1), _dodge(2), _dodge(3))

    hit = _frequency().evaluate((oldest, *recent))

    assert hit is not None
    assert hit.events == recent


def test_frequency_requires_the_newest_event_to_match_the_verb() -> None:
    assert _frequency().evaluate((_dodge(0), _dodge(1), _dodge(2), _strike(3))) is None


def test_context_matches_only_under_its_condition() -> None:
    motif = _context()

    assert motif.evaluate((_dodge(0, ctx=make_ctx(hp_pct=20.0)),)) is not None
    assert motif.evaluate((_dodge(0, ctx=make_ctx(hp_pct=30.0)),)) is None


def test_context_honours_an_outcome_filter() -> None:
    motif = _context(outcome="success")
    low = make_ctx(hp_pct=20.0)

    assert motif.evaluate((_dodge(0, ctx=low, outcome="fail"),)) is None
    assert motif.evaluate((_dodge(0, ctx=low, outcome="success"),)) is not None


def test_context_ignores_the_wrong_verb() -> None:
    assert _context().evaluate((_strike(0, ctx=make_ctx(hp_pct=20.0)),)) is None
