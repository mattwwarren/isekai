"""The rotation prompt is pinned whole-string to a dated snapshot (RFC 0010 A5, #533).

A sibling of ``test_account_prompt.py`` and read the same way: the shared
``read_prompt_snapshot`` splits ``fixtures/floor_gen/rotation_prompt_snapshot.txt``,
a header-commented record of the prompt built for a fixed input that the Lore
0002 entry of 2026-10-11 ("the rotation grammar") quotes. Every input here
passes its own ``world_flavor``, so nothing read from settings reaches the
snapshot.

Whole-string equality pins the text this ticket wrote. It is not a lore
compliance check: the compliance read is the dated entry in
``docs/lore/0002-the-prompt-register.md``.
"""

from __future__ import annotations

import dataclasses
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.rotation import ROSTER_SHIFT_LIMIT
from isekai_oracle.core.config import settings
from isekai_oracle.domain.run_record import Fact, PersonaKilled, VerbUsed
from isekai_oracle.floors.rotation_moves import MOVE_BUDGET
from isekai_oracle.invention.client import LiveModelClient, RecordedModelClient, prompt_key, rotation_model_options
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.prompt import (
    ROTATION_VOICE,
    STAIR_RECORD_HEADING,
    RotationPromptInput,
    build_rotation_prompt,
)
from isekai_oracle.invention.schema import rotation_output_schema
from isekai_oracle.motifs.run_summary import record_section
from isekai_oracle.services import generation_job_service
from isekai_oracle.tests.helpers.invention import (
    ROTATION_FORMAT_SENTENCE_START,
    SNAPSHOT_FLAVOR,
    prompt_system_and_user,
    read_prompt_snapshot,
)
from isekai_oracle.tests.helpers.run_records import make_previous_run

SNAPSHOT_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "floor_gen" / "rotation_prompt_snapshot.txt"

FLOOR = 3

STAIR_FACTS: tuple[Fact, ...] = (
    VerbUsed(floor=FLOOR, verb=Verb.PERSUADE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    PersonaKilled(floor=FLOOR, persona_id=f"persona:{FLOOR}:0", name="Mara", killer="Old Tam"),
)

STAIR_BODY = """deepest floor: 3
floors entered: 3
cleared on the way down: none

verbs
persuade: 1
strike: 2

split
strike: 2
social: 1

killed
floor 3: Mara (by Old Tam)"""
"""The whole-run body the snapshot quotes, the account prompt's: the record's whole run, not A3's floor slice."""

SNAPSHOT_INPUT = RotationPromptInput(world_flavor=SNAPSHOT_FLAVOR, stair_record=STAIR_BODY, max_moves=MOVE_BUDGET)


def _messages(prompt_input: RotationPromptInput = SNAPSHOT_INPUT) -> tuple[str, str]:
    return prompt_system_and_user(build_rotation_prompt(prompt_input))


class TestTheSnapshot:
    def test_the_system_message_matches_the_snapshot_whole(self) -> None:
        system, _ = _messages()

        assert system == read_prompt_snapshot(SNAPSHOT_PATH)[0]

    def test_the_user_message_matches_the_snapshot_whole(self) -> None:
        _, user = _messages()

        assert user == read_prompt_snapshot(SNAPSHOT_PATH)[1]

    def test_it_is_deterministic(self) -> None:
        assert build_rotation_prompt(SNAPSHOT_INPUT) == build_rotation_prompt(SNAPSHOT_INPUT)

    def test_the_rotation_prompt_hash_is_pinned(self) -> None:
        """RFC 0013 S2: the literal key, measured before the ``answer`` op landed, which must not move it."""
        assert prompt_key(build_rotation_prompt(SNAPSHOT_INPUT)) == "4cf0466f3dddcb06"

    def test_the_snapshots_stair_body_is_what_the_renderer_makes(self) -> None:
        """The pin cannot drift from ``run_summary``: its body is ``record_section`` of the stated facts."""
        assert record_section(make_previous_run(STAIR_FACTS, deepest_floor=FLOOR)) == STAIR_BODY


class TestItsShape:
    def test_the_world_is_said_once_and_the_order_is_voice_world_record_format(self) -> None:
        system, user = _messages()

        assert (system + user).count("## The world") == 1
        assert system.count(f"## {STAIR_RECORD_HEADING}") == 1
        assert STAIR_RECORD_HEADING not in user
        assert (
            system.index(ROTATION_VOICE)
            < system.index(f"## The world\n{SNAPSHOT_FLAVOR}")
            < system.index(f"## {STAIR_RECORD_HEADING}\n{STAIR_BODY}")
            < system.index(ROTATION_FORMAT_SENTENCE_START)
        )

    def test_the_user_message_has_no_heading(self) -> None:
        _, user = _messages()

        assert [line for line in user.splitlines() if line.startswith("## ")] == []

    def test_the_format_sentence_names_both_ops_the_clamp_and_the_budget(self) -> None:
        system, _ = _messages()

        assert system.count(ROTATION_FORMAT_SENTENCE_START) == 1
        assert '"op": "roster_mix"' in system
        assert '"op": "add_standing"' in system
        assert f"<number from -{ROSTER_SHIFT_LIMIT} to {ROSTER_SHIFT_LIMIT}>" in system
        assert f"a list of at most {MOVE_BUDGET} entries" in system

    def test_the_budget_is_formatted_from_the_input(self) -> None:
        system, _ = _messages(dataclasses.replace(SNAPSHOT_INPUT, max_moves=3))

        assert "a list of at most 3 entries" in system

    def test_no_response_schema_rides_in_the_prompt(self) -> None:
        """A schema-violating reply must reach the validator, not become a ``ModelOutputError`` in the client."""
        assert prompt_response_format(build_rotation_prompt(SNAPSHOT_INPUT)) is None


@pytest.mark.parametrize(
    "change",
    [
        {"world_flavor": "The descent is a stack of stone floors."},
        {"stair_record": "deepest floor: 4"},
        {"max_moves": 1},
    ],
)
def test_changing_any_one_input_changes_the_prompt_hash(change: dict[str, Any]) -> None:
    changed = dataclasses.replace(SNAPSHOT_INPUT, **change)

    assert prompt_key(build_rotation_prompt(changed)) != prompt_key(build_rotation_prompt(SNAPSHOT_INPUT))


class TestTheRequestOptions:
    def test_the_response_format_carries_the_derived_rotation_schema(self) -> None:
        options = rotation_model_options(MOVE_BUDGET)

        response_format = options["response_format"]
        assert isinstance(response_format, dict)
        assert response_format["type"] == "json_schema"
        assert response_format["json_schema"]["name"] == "rotation_moves"
        assert response_format["json_schema"]["strict"] is True
        assert response_format["json_schema"]["schema"] == rotation_output_schema(MOVE_BUDGET)

    def test_it_keeps_the_non_thinking_profile(self) -> None:
        options = rotation_model_options(MOVE_BUDGET)

        assert options["reasoning_effort"] == "none"
        assert options["max_tokens"] == 256

    def test_the_rotation_jobs_live_client_is_built_with_them(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Built, never called (D-LLM): the client a live rotation job would ask through carries these options."""
        monkeypatch.setattr(settings, "oracle_model_mode", "live")
        monkeypatch.setattr(settings, "oracle_model_base_url", "http://example.test/v1")

        client = generation_job_service.default_rotation_model_client()

        assert isinstance(client, LiveModelClient)
        assert client.request_options == rotation_model_options(MOVE_BUDGET)

    def test_in_recorded_mode_it_is_the_recorded_client(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_model_mode", "recorded")

        assert isinstance(generation_job_service.default_rotation_model_client(), RecordedModelClient)
