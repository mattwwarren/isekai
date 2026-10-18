"""The rotation prompt when the previous run shaped something (RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md).

A sibling of ``test_rotation_prompt.py``, which stays unedited: with no shaped
section the prompt is byte-identical to its snapshot, and that file's
whole-string tests are the proof. Here the same fixed input gains a shaped
section, and the whole text is pinned to
``fixtures/floor_gen/rotation_prompt_shaped_snapshot.txt``. The fixed input
and the reader are imported from the sibling, never redefined, so the two
snapshots cannot drift apart on what they share.

Whole-string equality pins the text this ticket wrote. It is not a lore
compliance check: the compliance read is the dated entry of 2026-10-18 in
``docs/lore/0002-the-prompt-register.md``.
"""

from __future__ import annotations

import dataclasses
import re

from isekai_oracle.contract.rotation import (
    LEAN_INTENSITY_MAX,
    LEAN_INTENSITY_MIN,
    LEAN_RESILIENCE_MAX,
    LEAN_RESILIENCE_MIN,
)
from isekai_oracle.invention.client import prompt_key
from isekai_oracle.invention.messages import prompt_response_format
from isekai_oracle.invention.prompt import (
    ROTATION_VOICE,
    SHAPED_RECORD_HEADING,
    STAIR_RECORD_HEADING,
    build_rotation_prompt,
)
from isekai_oracle.invention.schema import enabled_damage_types
from isekai_oracle.motifs import run_summary
from isekai_oracle.tests.helpers.invention import (
    ROTATION_FORMAT_SENTENCE_START,
    SNAPSHOT_FLAVOR,
    read_prompt_snapshot,
)
from isekai_oracle.tests.helpers.run_records import make_previous_run, shaped
from isekai_oracle.tests.unit.invention.test_rotation_prompt import (
    SNAPSHOT_INPUT,
    SNAPSHOT_PATH,
    STAIR_BODY,
    STAIR_FACTS,
    _messages,
)

SHAPED_SNAPSHOT_PATH = SNAPSHOT_PATH.with_name("rotation_prompt_shaped_snapshot.txt")

SHAPED_FACTS = (*shaped(3, "heat", times=2), *shaped(3, "shock"), *shaped(1, "chill"))

SHAPED_BODY = """floor 1
chill: 1

floor 3
heat: 2
shock: 1"""
"""The shaped section's body the snapshot quotes: ``shaped_section`` of ``SHAPED_FACTS`` without its heading."""

SHAPED_INPUT = dataclasses.replace(SNAPSHOT_INPUT, shaped_record=SHAPED_BODY)

LEAN_SENTENCE_START = 'A third kind of entry is {"op": "lean"'

BANNED_WORDS = ("magic", "element", "spell", "opposite")
RESERVED_TYPES = ('"dark"', '"light"', "dark,", "light,", "dark>", "light>")


def _shaped_messages() -> tuple[str, str]:
    return _messages(SHAPED_INPUT)


class TestTheShapedSnapshot:
    def test_the_system_message_matches_the_snapshot_whole(self) -> None:
        system, _ = _shaped_messages()

        assert system == read_prompt_snapshot(SHAPED_SNAPSHOT_PATH)[0]

    def test_the_user_message_matches_the_snapshot_whole(self) -> None:
        _, user = _shaped_messages()

        assert user == read_prompt_snapshot(SHAPED_SNAPSHOT_PATH)[1]

    def test_the_snapshots_shaped_body_is_what_the_renderer_makes(self) -> None:
        """The pin cannot drift from ``run_summary``: its body is the shaped section of the stated facts, headless."""
        previous = make_previous_run((*STAIR_FACTS, *SHAPED_FACTS), deepest_floor=3)

        assert run_summary.shaped_section(previous, heading=False) == SHAPED_BODY
        assert run_summary.record_section(previous) == STAIR_BODY

    def test_the_heading_mirrors_the_renderers(self) -> None:
        """Restated rather than imported: no module of the invention package may import the renderer (D-MEMORY)."""
        assert SHAPED_RECORD_HEADING == run_summary.SHAPED_HEADING

    def test_it_is_deterministic(self) -> None:
        assert build_rotation_prompt(SHAPED_INPUT) == build_rotation_prompt(SHAPED_INPUT)


class TestNoShapingChangesNothing:
    def test_no_shaped_record_is_the_unshaped_prompt(self) -> None:
        assert build_rotation_prompt(SNAPSHOT_INPUT) == build_rotation_prompt(
            dataclasses.replace(SNAPSHOT_INPUT, shaped_record=None)
        )

    def test_the_unshaped_prompt_still_matches_its_own_snapshot(self) -> None:
        assert _messages() == read_prompt_snapshot(SNAPSHOT_PATH)

    def test_the_unshaped_prompt_never_asks_for_a_lean(self) -> None:
        system, user = _messages()

        assert LEAN_SENTENCE_START not in system
        assert SHAPED_RECORD_HEADING not in system + user
        assert '"lean"' not in system

    def test_the_shaped_prompt_only_adds_to_the_unshaped_one(self) -> None:
        """One section before the instruction, one sentence after it, one paragraph after the task; nothing moves."""
        plain_system, plain_user = _messages()
        system, user = _shaped_messages()
        plain_head, plain_instruction = plain_system.rsplit("\n\n", 1)
        head, instruction = system.rsplit("\n\n", 1)

        assert head == f"{plain_head}\n\n## {SHAPED_RECORD_HEADING}\n{SHAPED_BODY}"
        assert instruction.startswith(f"{plain_instruction} {LEAN_SENTENCE_START}")
        assert user.startswith(plain_user + "\n\n")
        assert user.count("\n\n") == plain_user.count("\n\n") + 1


class TestItsShape:
    def test_the_order_is_voice_world_stair_shaped_format(self) -> None:
        system, user = _shaped_messages()

        assert system.count(f"## {STAIR_RECORD_HEADING}") == 1
        assert system.count(f"## {SHAPED_RECORD_HEADING}") == 1
        assert (system + user).count(SHAPED_RECORD_HEADING) == 1
        assert (
            system.index(ROTATION_VOICE)
            < system.index(f"## The world\n{SNAPSHOT_FLAVOR}")
            < system.index(f"## {STAIR_RECORD_HEADING}\n{STAIR_BODY}")
            < system.index(f"## {SHAPED_RECORD_HEADING}\n{SHAPED_BODY}")
            < system.index(ROTATION_FORMAT_SENTENCE_START)
            < system.index(LEAN_SENTENCE_START)
        )

    def test_the_lean_sentence_is_formatted_from_the_constants(self) -> None:
        system, _ = _shaped_messages()
        types = ", ".join(member.value for member in enabled_damage_types())

        assert system.count(LEAN_SENTENCE_START) == 1
        assert f"<one of {types}>" in system
        assert f"<whole number from {LEAN_INTENSITY_MIN} to {LEAN_INTENSITY_MAX}>" in system
        assert f"<whole number from {LEAN_RESILIENCE_MIN} to {LEAN_RESILIENCE_MAX}>" in system
        assert f"A lean is one of the at most {SHAPED_INPUT.max_moves} entries" in system

    def test_the_budget_is_formatted_from_the_input(self) -> None:
        system, _ = _messages(dataclasses.replace(SHAPED_INPUT, max_moves=3))

        assert "a list of at most 3 entries" in system
        assert "A lean is one of the at most 3 entries" in system

    def test_the_user_message_has_no_heading(self) -> None:
        _, user = _shaped_messages()

        assert [line for line in user.splitlines() if line.startswith("## ")] == []

    def test_no_response_schema_rides_in_the_prompt(self) -> None:
        assert prompt_response_format(build_rotation_prompt(SHAPED_INPUT)) is None

    def test_changing_the_shaped_record_changes_the_prompt_hash(self) -> None:
        changed = dataclasses.replace(SHAPED_INPUT, shaped_record="floor 2\nheat: 1")

        assert prompt_key(build_rotation_prompt(changed)) != prompt_key(build_rotation_prompt(SHAPED_INPUT))
        assert prompt_key(build_rotation_prompt(SHAPED_INPUT)) != prompt_key(build_rotation_prompt(SNAPSHOT_INPUT))


class TestTheRegister:
    """Lore 0002: the text this ticket wrote names no banned word and neither reserved type."""

    def test_no_banned_word_is_plan_authored(self) -> None:
        system, user = _shaped_messages()
        authored = system.replace(SNAPSHOT_FLAVOR, "") + "\n" + user

        for word in BANNED_WORDS:
            assert re.search(rf"\b{word}", authored, re.IGNORECASE) is None, word

    def test_neither_reserved_type_is_named(self) -> None:
        """Case-sensitive on the quoted and listed forms: the snapshot flavor's "Light comes from lamps" is not one."""
        system, user = _shaped_messages()

        for token in RESERVED_TYPES:
            assert token not in system + user, token

    def test_no_shaped_type_is_mapped_to_a_counter_type(self) -> None:
        system, user = _shaped_messages()
        authored = system.replace(SNAPSHOT_FLAVOR, "") + "\n" + user

        for phrase in ("counter", "against", "resist", "weak"):
            assert phrase not in authored.lower(), phrase
