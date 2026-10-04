"""The mining prompt is a pinned artefact, exactly as the invention prompt is (C3, R5).

Same discipline as ``test_prompt.py`` and for the same reason: a recorded
capture is keyed by this prompt's hash (D-LLM), so a builder that moved without
anyone noticing would strand every mining fixture at once.
"""

from __future__ import annotations

from isekai_oracle.contract.common import MotifKind, Verb
from isekai_oracle.invention.prompt import MINED_MOTIF_FIELDS, build_mining_prompt, motif_grammar_excerpt

SUMMARY = "verbs\ndodge: 12\nstrike: 9\n\nsequences\ndodge→strike: 7"

EXISTING = ["dodge_then_strike", "parry_then_strike"]


class TestMotifGrammarExcerpt:
    def test_it_enumerates_every_pattern_kind(self) -> None:
        excerpt = motif_grammar_excerpt()

        for kind in MotifKind:
            assert kind.value in excerpt

    def test_it_enumerates_all_thirteen_verbs(self) -> None:
        """D-VERBS: the model invents motifs over a fixed vocabulary, never new verbs."""
        verbs = motif_grammar_excerpt()["verbs"]

        assert verbs == sorted(verb.value for verb in Verb)

    def test_it_is_deterministic(self) -> None:
        assert motif_grammar_excerpt() == motif_grammar_excerpt()

    def test_gaps_and_spans_count_the_bodys_own_turns(self) -> None:
        """D-WALL: a mined gap or span is a number of the acting body's turns, never milliseconds."""
        excerpt = motif_grammar_excerpt()

        for kind in (MotifKind.SEQUENCE, MotifKind.SOCIAL):
            pattern = excerpt[kind.value]["pattern"]
            assert "max_gap_ms" not in pattern
            assert "the body's own turns" in pattern["max_gap_turns"]
        frequency = excerpt[MotifKind.FREQUENCY.value]["pattern"]
        assert "span_ms" not in frequency
        assert "the body's own turns" in frequency["span_turns"]

    def test_a_motif_names_no_window_of_its_own(self) -> None:
        """#442: the window is derived from the gap or span, so the model is never asked for one."""
        excerpt = motif_grammar_excerpt()

        assert "window_ticks" not in excerpt["shared"]
        assert "window_ticks" not in MINED_MOTIF_FIELDS


class TestBuildMiningPrompt:
    def test_it_is_deterministic(self) -> None:
        assert build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING) == build_mining_prompt(
            SUMMARY, existing_motif_ids=EXISTING
        )

    def test_existing_ids_render_sorted_regardless_of_input_order(self) -> None:
        forward = build_mining_prompt(SUMMARY, existing_motif_ids=["a_motif", "b_motif", "c_motif"])
        shuffled = build_mining_prompt(SUMMARY, existing_motif_ids=["c_motif", "a_motif", "b_motif"])

        assert forward == shuffled

    def test_the_summary_is_carried_whole(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)

        assert SUMMARY in prompt

    def test_the_existing_motif_ids_are_named(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)

        for motif_id in EXISTING:
            assert motif_id in prompt

    def test_the_instruction_names_exactly_the_five_top_level_keys(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)

        instruction = prompt.split("## Your answer\n", 1)[1]
        for field in MINED_MOTIF_FIELDS:
            assert f'"{field}"' in instruction

    def test_the_instruction_says_the_window_is_implied_by_the_gap_or_span(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)

        instruction = prompt.split("## Your answer\n", 1)[1]
        assert "window_ticks" not in prompt
        assert "implied by its gap or span" in instruction

    def test_the_instruction_forbids_prose_and_fences(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)

        instruction = prompt.split("## Your answer\n", 1)[1]
        assert "no prose" in instruction
        assert "no code fence" in instruction

    def test_a_different_summary_builds_a_different_prompt(self) -> None:
        """A capture is keyed by hash, so two windows must not collide onto one fixture."""
        first = build_mining_prompt(SUMMARY, existing_motif_ids=EXISTING)
        second = build_mining_prompt(SUMMARY + "\nsprint: 4", existing_motif_ids=EXISTING)

        assert first != second

    def test_an_actor_with_no_motifs_yet_renders_a_named_absence(self) -> None:
        prompt = build_mining_prompt(SUMMARY, existing_motif_ids=[])

        assert "dodge_then_strike" not in prompt
