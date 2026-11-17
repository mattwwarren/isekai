"""The fusion prompt and its one recorded reply (RFC 0015 A5, proposal D-FUSE).

A fusion prompt is the single-parent prompt plus one section, built only when
``PromptInput.second_parent`` is set. The single-parent prompt is pinned by a
literal key so the extension cannot move it, and the fusion prompt by another,
so the one new fixture is filed under a key the test recomputes.
"""

from __future__ import annotations

import dataclasses
import json
from pathlib import Path

import pytest

from isekai_oracle.contract.common import EffectOp
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service
from isekai_oracle.invention.client import FIXTURE_DIR, RecordedModelClient, prompt_key
from isekai_oracle.invention.messages import prompt_messages
from isekai_oracle.invention.parse import strip_wrapper
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.skills.budget import fusion_basis
from isekai_oracle.tests.helpers.effects import make_simple, make_skill
from isekai_oracle.tests.helpers.invention import (
    WORLD_FLAVOR,
    make_crossing,
    make_fusion_prompt_input,
    make_prompt_input,
)

SINGLE_PARENT = make_skill(id="skill:parent", name="Answering Step", flavor="The roll is already a swing.")
SINGLE_PARENT_KEY = "da96c14003abe404"
"""``prompt_key`` of the A4 single-parent prompt, pinned on the unmodified tree (Phase 0 of the #979 plan)."""

ELDER = make_skill(
    id="skill:fuse:elder",
    name="Answering Step",
    flavor="The roll is already a swing.",
    lineage=["skill:fuse:root"],
)
YOUNGER = make_skill(
    [make_simple(target="verb.block.cost", op=EffectOp.ADD, value=-1.0)],
    id="skill:fuse:younger",
    name="Held Breath",
    flavor="The breath before the blow settles the hand.",
)
FUSION_KEY = "d66692d0a55b9867"
FUSION_FIXTURE = FIXTURE_DIR / f"{FUSION_KEY}.json"
FUSION_HEADING = "The skill it is fusing with"
EVOLUTION_HEADING = "The skill you are evolving"

SECOND_PARENT_TEXT = (
    "The skill above is not evolving alone. The player used it together with this one so often "
    "that the two grew into each other, and the one above is the older. "
    "Invent one skill that carries both ideas, grown -- not a copy of either, and not an unrelated skill."
)


def _fusion_prompt() -> str:
    return build_prompt(make_fusion_prompt_input(elder=ELDER, younger=YOUNGER, world_flavor=WORLD_FLAVOR))


def _user(prompt: str) -> str:
    return str(prompt_messages(prompt)[1]["content"])


def _headings(prompt: str) -> list[str]:
    return [line[3:] for line in _user(prompt).splitlines() if line.startswith("## ")]


def test_single_parent_prompt_is_byte_identical() -> None:
    prompt = build_prompt(make_prompt_input(parent=SINGLE_PARENT, world_flavor=WORLD_FLAVOR))

    assert prompt_key(prompt) == SINGLE_PARENT_KEY
    assert FUSION_HEADING not in _headings(prompt)


def test_second_parent_none_builds_the_same_prompt_as_before() -> None:
    plain = make_prompt_input(parent=SINGLE_PARENT, world_flavor=WORLD_FLAVOR)

    explicit = dataclasses.replace(plain, second_parent=None)

    assert build_prompt(explicit) == build_prompt(plain)


def test_fusion_prompt_renders_one_extra_section_after_the_parent_section() -> None:
    single = build_prompt(make_prompt_input(existing_skills=[ELDER, YOUNGER], parent=ELDER, world_flavor=WORLD_FLAVOR))
    fusion = _fusion_prompt()

    headings = _headings(fusion)
    assert headings == [*_headings(single), FUSION_HEADING]
    assert headings.index(FUSION_HEADING) == headings.index(EVOLUTION_HEADING) + 1


def test_fusion_prompt_snapshot_key_is_pinned() -> None:
    assert prompt_key(_fusion_prompt()) == FUSION_KEY


def test_the_second_parent_section_text_is_pinned() -> None:
    section = _user(_fusion_prompt()).split(f"## {FUSION_HEADING}\n", 1)[1]

    text, document = section.split("\n", 1)

    assert text == SECOND_PARENT_TEXT
    assert json.loads(document)["id"] == "skill:fuse:younger"


def test_a_typed_damage_type_on_the_second_parent_is_stripped_while_none_is_offered() -> None:
    typed = make_skill([make_simple(damage_type="heat")], id="skill:fuse:typed", name="Kindled", flavor="Warm.")
    assert settings.typed_effects is False

    prompt = build_prompt(make_fusion_prompt_input(elder=ELDER, younger=typed, world_flavor=WORLD_FLAVOR))

    second = _user(prompt).split(f"## {FUSION_HEADING}\n", 1)[1]
    assert "damage_type" not in second


@pytest.mark.asyncio
# #1181: rejected under the post-#1171 simulator until the bands are recalibrated.
async def test_fusion_fixture_is_recorded_and_answers_the_fusion_prompt() -> None:
    assert json.loads(FUSION_FIXTURE.read_text())["prompt"] == _fusion_prompt()
    key_tier = 1
    basis_tier, basis_depth = fusion_basis([(key_tier, len(ELDER.lineage)), (key_tier, len(YOUNGER.lineage))])

    raw = await RecordedModelClient().complete(_fusion_prompt())
    outcome = service._judge(
        raw,
        make_crossing(difficulty_tier=basis_tier),
        "sha256:0000000000000000",
        service._Ancestry(parent=ELDER, second_parent=YOUNGER, budget_depth=basis_depth),
    )

    # The fixture still validates as an answer to the fusion prompt; the balance
    # check now refuses it at tier 1 (measured lift 0.215, balance_dominant).
    assert outcome.document is not None
    assert outcome.skill is None
    assert outcome.message == "balance_dominant/0.2150"


def test_fusion_fixture_reply_is_fenced_so_the_frozen_budget_fixture_set_is_unchanged() -> None:
    response = json.loads(FUSION_FIXTURE.read_text())["response"]

    assert "```" in response
    with pytest.raises(json.JSONDecodeError):
        json.loads(response)
    assert "effects" in json.loads(strip_wrapper(response))


def test_the_fixture_directory_holds_the_fusion_fixture_under_its_key() -> None:
    assert FUSION_FIXTURE.is_file()
    assert Path(FUSION_FIXTURE).stem == prompt_key(json.loads(FUSION_FIXTURE.read_text())["prompt"])
