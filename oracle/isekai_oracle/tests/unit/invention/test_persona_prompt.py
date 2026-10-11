"""The persona line prompt is pinned whole-string to a dated snapshot (RFC 0010 S3, #528).

A sibling of ``test_prompt.py``, not part of it. That suite pins the invention
prompt to ``fixtures/invention/prompt_snapshot.txt`` as the raw ``isekai-chat-v1``
envelope, and checks the spoken-line prompts (backfill, taunt) by section. This
one pins the persona prompt's two messages, split with ``prompt_messages``, to
``fixtures/floor_gen/persona_prompt_snapshot.txt``: a header-commented file that
is also the dated record the Lore 0002 entry cites, so it is readable as text
rather than as one JSON line. The package's autouse ``pinned_world_flavor``
still applies, but every input here passes its own ``world_flavor``, so nothing
read from settings reaches the snapshot. ``persona_prompt_stair_snapshot.txt``
pins the same prompt with a floor's slice of the previous run (RFC 0010 A3,
#531); both are read by the shared ``read_prompt_snapshot``.

Whole-string equality pins the text this ticket wrote. It is not a lore
compliance check: Lore 0002 says no test asserts a prompt obeys the lore page,
and the compliance read is the dated entry in ``docs/lore/0002-the-prompt-register.md``.
"""

from __future__ import annotations

import dataclasses
import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.invention.client import PERSONA_MODEL_OPTIONS, prompt_key
from isekai_oracle.invention.prompt import NPC_VOICE, STAIR_RECORD_HEADING, PersonaPromptInput, build_persona_prompt
from isekai_oracle.tests.helpers.invention import FORMAT_SENTENCE_START, prompt_system_and_user, read_prompt_snapshot

FLOOR_GEN_FIXTURES = Path(__file__).resolve().parents[2] / "fixtures" / "floor_gen"
SNAPSHOT_PATH = FLOOR_GEN_FIXTURES / "persona_prompt_snapshot.txt"
STAIR_SNAPSHOT_PATH = FLOOR_GEN_FIXTURES / "persona_prompt_stair_snapshot.txt"

SNAPSHOT_FLAVOR = "The descent is a stack of stone floors. Light comes from lamps someone else lit."

SNAPSHOT_INPUT = PersonaPromptInput(
    name="Oreni",
    archetype="lamplighter",
    disposition=0.25,
    room_kind="chamber",
    world_flavor=SNAPSHOT_FLAVOR,
)

STAIR_BODY = """floor 3 (the deepest yet)

verbs
persuade: 1
strike: 2

killed
Mara (by Old Tam)"""
"""A floor's slice as ``run_summary.floor_section`` renders it; ``test_floor_section.py`` pins the same text."""

STAIR_INPUT = dataclasses.replace(SNAPSHOT_INPUT, stair_record=STAIR_BODY)

SPEAKER_HEADING = "## Who is speaking\n"
STAIR_SECTION_HEADING = f"## {STAIR_RECORD_HEADING}"


def _snapshot(path: Path = SNAPSHOT_PATH) -> tuple[str, str]:
    return read_prompt_snapshot(path)


def _messages(prompt_input: PersonaPromptInput = SNAPSHOT_INPUT) -> tuple[str, str]:
    return prompt_system_and_user(build_persona_prompt(prompt_input))


def _speaker(user: str) -> dict[str, Any]:
    """The ``Who is speaking`` JSON body, which is the last section of the user message."""
    start = user.index(SPEAKER_HEADING)
    parsed: dict[str, Any] = json.loads(user[start + len(SPEAKER_HEADING) :])
    return parsed


class TestTheSnapshot:
    def test_the_system_message_matches_the_snapshot_whole(self) -> None:
        system, _ = _messages()

        assert system == _snapshot()[0]

    def test_the_user_message_matches_the_snapshot_whole(self) -> None:
        _, user = _messages()

        assert user == _snapshot()[1]

    def test_it_is_deterministic(self) -> None:
        assert build_persona_prompt(SNAPSHOT_INPUT) == build_persona_prompt(SNAPSHOT_INPUT)


class TestItsShape:
    def test_the_speaker_carries_exactly_four_keys(self) -> None:
        _, user = _messages()

        assert set(_speaker(user)) == {"archetype", "disposition", "name", "room_kind"}

    def test_the_user_message_has_one_heading_and_it_is_the_speaker(self) -> None:
        _, user = _messages()

        headings = [line for line in user.splitlines() if line.startswith("## ")]
        assert headings == ["## Who is speaking"]

    def test_the_world_is_said_once_in_the_system_message(self) -> None:
        system, user = _messages()

        assert system.count(f"## The world\n{SNAPSHOT_FLAVOR}") == 1
        assert SNAPSHOT_FLAVOR not in user

    def test_the_system_message_opens_on_the_npc_voice_and_keeps_its_order(self) -> None:
        """NPC voice, then the world, then the format sentence; with no record, nothing between them."""
        system, _ = _messages()

        assert system.startswith(NPC_VOICE)
        assert system.index(NPC_VOICE) < system.index("## The world") < system.index(FORMAT_SENTENCE_START)
        assert STAIR_RECORD_HEADING not in system

    @pytest.mark.parametrize("prompt_input", [SNAPSHOT_INPUT, STAIR_INPUT], ids=["no-record", "record"])
    @pytest.mark.parametrize("absent", ["rumor", "record", "died", "dead", '"floor"', "stair"])
    def test_the_user_message_carries_no_rumor_record_floor_number_or_death(
        self, prompt_input: PersonaPromptInput, absent: str
    ) -> None:
        """The record travels in the system message after the world, never in the user message (RFC 0010 A3)."""
        _, user = _messages(prompt_input)

        assert absent not in user.lower()
        assert user == _messages(SNAPSHOT_INPUT)[1]


class TestTheStairRecord:
    """RFC 0010 A3: from rotation one, the floor's slice of the previous run is one more system section."""

    def test_the_system_message_matches_the_stair_snapshot_whole(self) -> None:
        system, _ = _messages(STAIR_INPUT)

        assert system == _snapshot(STAIR_SNAPSHOT_PATH)[0]

    def test_the_user_message_matches_the_stair_snapshot_whole(self) -> None:
        _, user = _messages(STAIR_INPUT)

        assert user == _snapshot(STAIR_SNAPSHOT_PATH)[1]

    def test_the_user_message_is_byte_identical_to_the_prompt_without_a_record(self) -> None:
        """R4: no instruction line and no user-message line is added; only the section is."""
        assert _messages(STAIR_INPUT)[1] == _messages(SNAPSHOT_INPUT)[1]

    def test_the_section_is_said_once_after_the_world_and_before_the_format_sentence(self) -> None:
        system, user = _messages(STAIR_INPUT)

        assert system.count(STAIR_SECTION_HEADING) == 1
        assert STAIR_SECTION_HEADING not in user
        assert (
            system.index("## The world")
            < system.index(f"{STAIR_SECTION_HEADING}\n{STAIR_BODY}")
            < system.index(FORMAT_SENTENCE_START)
        )

    def test_no_record_builds_the_s3_snapshot_byte_for_byte(self) -> None:
        assert build_persona_prompt(dataclasses.replace(STAIR_INPUT, stair_record=None)) == build_persona_prompt(
            SNAPSHOT_INPUT
        )

    def test_the_record_changes_the_prompt_hash(self) -> None:
        assert prompt_key(build_persona_prompt(STAIR_INPUT)) != prompt_key(build_persona_prompt(SNAPSHOT_INPUT))


@pytest.mark.parametrize(
    "change",
    [
        {"name": "Tamsin"},
        {"archetype": "bell-carrier"},
        {"disposition": -0.5},
        {"room_kind": "shrine"},
        {"world_flavor": "The descent is a stack of stone floors."},
    ],
)
def test_changing_any_one_input_changes_the_prompt_hash(change: dict[str, Any]) -> None:
    changed = dataclasses.replace(SNAPSHOT_INPUT, **change)

    assert prompt_key(build_persona_prompt(changed)) != prompt_key(build_persona_prompt(SNAPSHOT_INPUT))


def test_the_model_options_ask_for_one_text_line_under_its_own_schema_name() -> None:
    response_format = PERSONA_MODEL_OPTIONS["response_format"]
    assert isinstance(response_format, dict)
    json_schema = response_format["json_schema"]

    assert json_schema["name"] == "persona_line"
    assert json_schema["schema"]["required"] == ["text"]
    assert json_schema["schema"]["additionalProperties"] is False
