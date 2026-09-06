"""The prompt the model sees is a pinned artefact, not an incidental string.

A recorded fixture is keyed by the prompt's hash (D-LLM), so an unintended
change to the builder silently invalidates every capture. The snapshot below is
what makes that change a test failure instead.
"""

from __future__ import annotations

from pathlib import Path

from isekai_oracle.invention.prompt import build_prompt, effect_grammar_excerpt
from isekai_oracle.skills import clamps
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import make_prompt_input

SNAPSHOT_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "invention" / "prompt_snapshot.txt"

EXISTING_SKILLS = [
    make_skill(name="Answering Step", flavor="The roll is already a swing."),
    make_skill(name="Second Wind", flavor="Breath returns before the guard does."),
]


class TestEffectGrammarExcerpt:
    def test_every_clamped_target_path_carries_its_range(self) -> None:
        targets = effect_grammar_excerpt()["simple"]["targets"]

        for path, clamp in clamps.CLAMPS.items():
            assert targets[path]["add"] == list(clamp.add)
            if clamp.mul is None:
                assert "mul" not in targets[path]
            else:
                assert targets[path]["mul"] == list(clamp.mul)

    def test_the_compositional_effects_carry_their_own_constants(self) -> None:
        excerpt = effect_grammar_excerpt()

        assert excerpt["chain"]["window_ms"] == list(clamps.CHAIN_WINDOW_MS_CLAMP)
        assert excerpt["convert"]["ratio"] == list(clamps.CONVERT_RATIO_CLAMP)
        assert excerpt["aura"]["radius"] == list(clamps.AURA_RADIUS_CLAMP)
        assert excerpt["aura"]["disposition_delta"] == list(clamps.AURA_DISPOSITION_DELTA_CLAMP)

    def test_it_is_deterministic(self) -> None:
        assert effect_grammar_excerpt() == effect_grammar_excerpt()


class TestBuildPrompt:
    def test_it_matches_the_pinned_snapshot(self) -> None:
        prompt = build_prompt(make_prompt_input(existing_skills=EXISTING_SKILLS))

        assert prompt == SNAPSHOT_PATH.read_text()

    def test_it_is_deterministic(self) -> None:
        prompt_input = make_prompt_input(existing_skills=EXISTING_SKILLS)

        assert build_prompt(prompt_input) == build_prompt(prompt_input)

    def test_an_actor_with_no_skills_yet_renders_a_named_absence(self) -> None:
        prompt = build_prompt(make_prompt_input(existing_skills=[]))

        assert "They have no skills yet." in prompt
        assert "Answering Step" not in prompt

    def test_existing_skills_are_rendered_by_name_and_flavor(self) -> None:
        prompt = build_prompt(make_prompt_input(existing_skills=EXISTING_SKILLS))

        assert "Answering Step: The roll is already a swing." in prompt
        assert "Second Wind: Breath returns before the guard does." in prompt

    def test_the_pipeline_owned_fields_are_refused_to_the_model(self) -> None:
        prompt = build_prompt(make_prompt_input())

        for owned in ("id", "trigger", "lineage", "provenance", "proficiency"):
            assert owned in prompt.split("Do not invent")[-1]

    def test_the_motif_document_is_carried_whole(self) -> None:
        prompt = build_prompt(make_prompt_input())

        assert '"id": "dodge_then_strike"' in prompt
        assert '"kind": "sequence"' in prompt


PARENT = make_skill(id="skill:parent", name="Answering Step", flavor="The roll is already a swing.")

HEADINGS_WITHOUT_PARENT = [
    "The world",
    "The pattern they played",
    "Their derived attributes",
    "Skills they already have",
    "The effect grammar you may speak",
    "Your answer",
]

EVOLUTION_HEADING = "The skill you are evolving"


def _headings(prompt: str) -> list[str]:
    """Section titles in order, split on the separator ``build_prompt`` joins with."""
    return [chunk.split("\n", 1)[0] for chunk in prompt.split("\n\n## ")[1:]]


class TestEvolutionSection:
    """A6 evolves an existing skill, so the prompt gains a parent -- but only then."""

    def test_no_parent_is_byte_identical_to_the_pinned_snapshot(self) -> None:
        """The recorded captures are keyed by prompt hash; a grant prompt must not move."""
        prompt = build_prompt(make_prompt_input(existing_skills=EXISTING_SKILLS))

        assert prompt == SNAPSHOT_PATH.read_text()

    def test_no_parent_renders_no_evolution_section(self) -> None:
        prompt = build_prompt(make_prompt_input())

        assert _headings(prompt) == HEADINGS_WITHOUT_PARENT

    def test_a_parent_inserts_the_section_after_the_existing_skills(self) -> None:
        prompt = build_prompt(make_prompt_input(parent=PARENT))

        headings = _headings(prompt)
        assert EVOLUTION_HEADING in headings
        assert headings.index(EVOLUTION_HEADING) == headings.index("Skills they already have") + 1
        assert headings.index(EVOLUTION_HEADING) == headings.index("The effect grammar you may speak") - 1

    def test_the_parents_document_is_carried_into_the_section(self) -> None:
        prompt = build_prompt(make_prompt_input(parent=PARENT))

        section = prompt.split(f"## {EVOLUTION_HEADING}\n", 1)[1].split("\n\n## ", 1)[0]
        assert '"id": "skill:parent"' in section
        assert '"name": "Answering Step"' in section

    def test_it_is_deterministic(self) -> None:
        prompt_input = make_prompt_input(parent=PARENT)

        assert build_prompt(prompt_input) == build_prompt(prompt_input)
