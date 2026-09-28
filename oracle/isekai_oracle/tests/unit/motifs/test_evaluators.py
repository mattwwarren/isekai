"""A motif hits only when its pattern matches ending at the newest event."""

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
        "pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_ms": 500, **pattern},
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
            "max_gap_ms": 4000,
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
        "pattern": {"verb": "dodge", "count": 3, "span_ms": 2000, **pattern},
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


def _dodge(t_ms: int, **overrides: object) -> Event:
    return make_event(t_ms=t_ms, verb="dodge", **overrides)


def _strike(t_ms: int, **overrides: object) -> Event:
    return make_event(t_ms=t_ms, verb="strike", **overrides)


def test_empty_window_never_hits() -> None:
    assert _sequence().evaluate(()) is None
    assert _social().evaluate(()) is None
    assert _context().evaluate(()) is None
    assert _frequency().evaluate(()) is None


def test_sequence_hits_inside_the_gap() -> None:
    window = (_dodge(0), _strike(400))

    hit = _sequence().evaluate(window)

    assert hit is not None
    assert hit.events == window


def test_sequence_misses_outside_the_gap() -> None:
    assert _sequence().evaluate((_dodge(0), _strike(501))) is None


def test_sequence_requires_the_newest_event_to_close_the_pattern() -> None:
    assert _sequence().evaluate((_dodge(0), _strike(100), _dodge(200))) is None


def test_sequence_honours_a_step_outcome() -> None:
    motif = _sequence(steps=[{"verb": "dodge"}, {"verb": "strike", "outcome": "success"}])

    assert motif.evaluate((_dodge(0), _strike(100, outcome="fail"))) is None
    assert motif.evaluate((_dodge(0), _strike(100, outcome="success"))) is not None


def test_sequence_binds_the_most_recent_occurrence_of_each_step() -> None:
    first, second, strike = _dodge(0), _dodge(200), _strike(300)

    hit = _sequence().evaluate((first, second, strike))

    assert hit is not None
    assert hit.events == (second, strike)
    assert first not in hit.events


def test_sequence_skips_past_unrelated_events_inside_the_gap() -> None:
    dodge, noise, strike = _dodge(0), make_event(t_ms=100, verb="observe"), _strike(200)

    hit = _sequence().evaluate((dodge, noise, strike))

    assert hit is not None
    assert hit.events == (dodge, strike)


def test_social_requires_one_target() -> None:
    motif = _social()
    observe = make_event(t_ms=0, verb="observe", target="guard-1")
    persuade_same = make_event(t_ms=1000, verb="persuade", target="guard-1")
    persuade_other = make_event(t_ms=1000, verb="persuade", target="guard-2")

    assert motif.evaluate((observe, persuade_same)) is not None
    assert motif.evaluate((observe, persuade_other)) is None


def test_social_without_same_target_ignores_the_target() -> None:
    motif = _social(same_target=False)
    observe = make_event(t_ms=0, verb="observe", target="guard-1")
    persuade = make_event(t_ms=1000, verb="persuade", target="guard-2")

    assert motif.evaluate((observe, persuade)) is not None


def test_social_misses_outside_the_gap() -> None:
    observe = make_event(t_ms=0, verb="observe", target="guard-1")
    persuade = make_event(t_ms=4001, verb="persuade", target="guard-1")

    assert _social().evaluate((observe, persuade)) is None


def test_frequency_needs_the_full_count_inside_the_span() -> None:
    motif = _frequency()

    assert motif.evaluate((_dodge(0), _dodge(100))) is None

    hit = motif.evaluate((_dodge(0), _dodge(100), _dodge(200)))
    assert hit is not None
    assert len(hit.events) == 3


def test_frequency_ignores_occurrences_older_than_the_span() -> None:
    assert _frequency().evaluate((_dodge(0), _dodge(2500), _dodge(2600))) is None


def test_frequency_keeps_only_the_most_recent_occurrences() -> None:
    oldest = _dodge(0)
    recent = (_dodge(100), _dodge(200), _dodge(300))

    hit = _frequency().evaluate((oldest, *recent))

    assert hit is not None
    assert hit.events == recent


def test_frequency_requires_the_newest_event_to_match_the_verb() -> None:
    assert _frequency().evaluate((_dodge(0), _dodge(100), _dodge(200), _strike(300))) is None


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
