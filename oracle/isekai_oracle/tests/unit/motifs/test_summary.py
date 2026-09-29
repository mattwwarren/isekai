"""The window summary handed to the mining model is bounded and deterministic (C3, R4).

The summary is the whole of what the model sees about an actor's play, and a
recorded capture is keyed by the hash of the prompt it lands in (D-LLM). So
these are not readability tests: an unstable ordering or an unbounded length
would invalidate every mining fixture at once, silently.
"""

from __future__ import annotations

from isekai_oracle.contract.event import Event
from isekai_oracle.motifs.summary import SUMMARY_LIMIT_CHARS, TOP_SEQUENCES, summarise
from isekai_oracle.tests.helpers.events import make_ctx, make_event

VERBS = ("dodge", "strike", "parry", "sprint", "jump", "observe")


def _events(*verbs: str) -> list[Event]:
    return [make_event(id=f"event:{index}", t_ticks=index * 100, verb=verb) for index, verb in enumerate(verbs)]


class TestVerbCounts:
    def test_each_verb_is_reported_with_its_count(self) -> None:
        summary = summarise(_events("dodge", "strike", "dodge"))

        assert "dodge: 2" in summary
        assert "strike: 1" in summary

    def test_verbs_are_ordered_by_name(self) -> None:
        summary = summarise(_events("strike", "dodge", "parry"))

        section = summary.split("verbs")[1]
        assert section.index("dodge") < section.index("parry") < section.index("strike")

    def test_an_empty_window_still_summarises(self) -> None:
        summary = summarise([])

        assert isinstance(summary, str)
        assert len(summary) <= SUMMARY_LIMIT_CHARS


class TestSequences:
    def test_a_consecutive_pair_is_reported_with_an_arrow(self) -> None:
        summary = summarise(_events("dodge", "strike"))

        assert "dodge→strike: 1" in summary

    def test_a_repeated_pair_accumulates(self) -> None:
        summary = summarise(_events("dodge", "strike", "dodge", "strike"))

        assert "dodge→strike: 2" in summary

    def test_at_most_five_pairs_are_reported(self) -> None:
        """Seven distinct consecutive pairs, so two of them must be dropped."""
        summary = summarise(_events("dodge", "strike", "parry", "sprint", "jump", "crouch", "sneak", "observe"))

        pairs = [line for line in summary.splitlines() if "→" in line]
        assert len(pairs) == TOP_SEQUENCES

    def test_ties_are_broken_alphabetically(self) -> None:
        """Every pair below occurs exactly once, so only the ordering rule can pick the five."""
        summary = summarise(_events("strike", "dodge", "parry", "block", "sprint", "jump", "crouch"))

        pairs = [line.split(":")[0] for line in summary.splitlines() if "→" in line]
        assert pairs == sorted(pairs)


class TestContextDistributions:
    def test_hp_bands_are_named_and_counted(self) -> None:
        events = [
            make_event(id=f"event:{index}", t_ticks=index * 100, ctx=make_ctx(hp_pct=hp))
            for index, hp in enumerate((10.0, 50.0, 90.0))
        ]

        summary = summarise(events)

        assert "hp low: 1" in summary
        assert "hp mid: 1" in summary
        assert "hp high: 1" in summary

    def test_enemy_bands_are_named_and_counted(self) -> None:
        events = [
            make_event(id=f"event:{index}", t_ticks=index * 100, ctx=make_ctx(enemies_in_range=count))
            for index, count in enumerate((0, 2, 5))
        ]

        summary = summarise(events)

        assert "enemies alone: 1" in summary
        assert "enemies few: 1" in summary
        assert "enemies swarm: 1" in summary

    def test_target_kinds_and_telegraph_tiers_are_counted(self) -> None:
        summary = summarise(_events("dodge", "strike"))

        assert "hostile: 2" in summary
        assert "tier 1: 2" in summary


class TestDeterminismAndBound:
    def test_it_is_identical_across_calls(self) -> None:
        events = _events("dodge", "strike", "parry")

        assert summarise(events) == summarise(events)

    def test_input_order_does_not_change_the_summary(self) -> None:
        """Mirrors ``test_replay_sorts_the_stream_before_folding``: the fold sorts first."""
        events = _events("dodge", "strike", "parry", "sprint")

        assert summarise(list(reversed(events))) == summarise(events)

    def test_a_large_diverse_window_stays_inside_the_bound(self) -> None:
        events = [
            make_event(
                id=f"event:{index:04d}",
                t_ticks=index * 10,
                verb=VERBS[index % len(VERBS)],
                ctx=make_ctx(
                    hp_pct=float(index % 100),
                    enemies_in_range=index % 7,
                    telegraph_tier=index % 5,
                ),
            )
            for index in range(500)
        ]

        assert len(summarise(events)) <= SUMMARY_LIMIT_CHARS

    def test_an_explicit_limit_is_honoured(self) -> None:
        events = [
            make_event(id=f"event:{index}", t_ticks=index, verb=VERBS[index % len(VERBS)]) for index in range(200)
        ]

        assert len(summarise(events, limit_chars=80)) <= 80
