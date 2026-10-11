"""The floor-name prompt is pinned whole-string to a dated snapshot (RFC 0010 A3, #531).

A sibling of ``test_persona_prompt.py`` and read the same way: the shared
``read_prompt_snapshot`` splits ``fixtures/floor_gen/floor_name_prompt_snapshot.txt``,
a header-commented record of the prompt built for a fixed input that the Lore
0002 entry of 2026-10-11 quotes. Every input here passes its own
``world_flavor``, so nothing read from settings reaches the snapshot.

Whole-string equality pins the text this ticket wrote. It is not a lore
compliance check: the compliance read is the dated entry in
``docs/lore/0002-the-prompt-register.md``.
"""

from __future__ import annotations

import dataclasses
import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN
from isekai_oracle.invention.client import PERSONA_MODEL_OPTIONS, prompt_key
from isekai_oracle.invention.prompt import (
    FLOOR_NAME_VOICE,
    STAIR_RECORD_HEADING,
    FloorNamePromptInput,
    build_floor_name_prompt,
)
from isekai_oracle.tests.helpers.invention import FORMAT_SENTENCE_START, prompt_system_and_user, read_prompt_snapshot

SNAPSHOT_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "floor_gen" / "floor_name_prompt_snapshot.txt"

SNAPSHOT_FLAVOR = "The descent is a stack of stone floors. Light comes from lamps someone else lit."

STAIR_BODY = """floor 3 (the deepest yet)

verbs
persuade: 1
strike: 2

killed
Mara (by Old Tam)"""

SNAPSHOT_INPUT = FloorNamePromptInput(world_flavor=SNAPSHOT_FLAVOR, floor=3, stair_record=STAIR_BODY)

WHICH_FLOOR_HEADING = "## Which floor\n"


def _messages(prompt_input: FloorNamePromptInput = SNAPSHOT_INPUT) -> tuple[str, str]:
    return prompt_system_and_user(build_floor_name_prompt(prompt_input))


def _which_floor(user: str) -> dict[str, Any]:
    """The ``Which floor`` JSON body, which is the last section of the user message."""
    start = user.index(WHICH_FLOOR_HEADING)
    parsed: dict[str, Any] = json.loads(user[start + len(WHICH_FLOOR_HEADING) :])
    return parsed


class TestTheSnapshot:
    def test_the_system_message_matches_the_snapshot_whole(self) -> None:
        system, _ = _messages()

        assert system == read_prompt_snapshot(SNAPSHOT_PATH)[0]

    def test_the_user_message_matches_the_snapshot_whole(self) -> None:
        _, user = _messages()

        assert user == read_prompt_snapshot(SNAPSHOT_PATH)[1]

    def test_it_is_deterministic(self) -> None:
        assert build_floor_name_prompt(SNAPSHOT_INPUT) == build_floor_name_prompt(SNAPSHOT_INPUT)


class TestItsShape:
    def test_the_world_is_said_once_and_the_section_follows_it(self) -> None:
        system, user = _messages()

        assert (system + user).count("## The world") == 1
        assert system.count(f"## {STAIR_RECORD_HEADING}") == 1
        assert (
            system.index(FLOOR_NAME_VOICE)
            < system.index(f"## The world\n{SNAPSHOT_FLAVOR}")
            < system.index(f"## {STAIR_RECORD_HEADING}\n{STAIR_BODY}")
            < system.index(FORMAT_SENTENCE_START)
        )

    def test_the_user_message_names_the_floor_and_nothing_else_as_data(self) -> None:
        _, user = _messages()

        assert [line for line in user.splitlines() if line.startswith("## ")] == ["## Which floor"]
        assert _which_floor(user) == {"floor": 3}

    def test_the_format_sentence_bounds_the_name_to_a_persona_names_length(self) -> None:
        system, _ = _messages()

        assert PERSONA_NAME_MAX_LEN == 40
        assert f"one name of at most {PERSONA_NAME_MAX_LEN} characters" in system


@pytest.mark.parametrize(
    "change",
    [
        {"world_flavor": "The descent is a stack of stone floors."},
        {"floor": 4},
        {"stair_record": "floor 3 (the deepest yet)"},
    ],
)
def test_changing_any_one_input_changes_the_prompt_hash(change: dict[str, Any]) -> None:
    changed = dataclasses.replace(SNAPSHOT_INPUT, **change)

    assert prompt_key(build_floor_name_prompt(changed)) != prompt_key(build_floor_name_prompt(SNAPSHOT_INPUT))


def test_the_reply_is_the_one_key_text_family() -> None:
    """R5: the floor name rides the persona line's ``{"text": ...}`` schema; its bound is checked after the call."""
    system, _ = _messages()
    response_format = PERSONA_MODEL_OPTIONS["response_format"]
    assert isinstance(response_format, dict)
    schema = response_format["json_schema"]["schema"]

    assert system.count(FORMAT_SENTENCE_START) == 1
    assert schema["required"] == ["text"]
    assert set(schema["properties"]) == {"text"}
