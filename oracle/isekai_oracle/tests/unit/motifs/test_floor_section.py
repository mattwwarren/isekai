"""The previous run as the stair section's body: one floor's slice (RFC 0010 A3, #531) or the whole run (A4, #532).

``floor_section`` is what the persona, replacement, conversation and floor-name
prompts are handed: S2's slice with its own heading line removed, because the
prompt wraps the body under that heading itself. It says nothing -- ``None``,
never an empty string -- when there is no previous run or the run never
touched the floor, so a prompt built from it is byte-identical to rotation
zero's.

``record_section`` is what the account prompt is handed (RFC 0010 A4): the
whole run's record with its heading line removed, and ``None`` when there is
no previous run or the rendering is the bare heading.
"""

from __future__ import annotations

import itertools

import pytest

from isekai_oracle.contract.common import Verb
from isekai_oracle.domain.run_record import Fact, PersonaKilled, RiteGranted, VerbUsed
from isekai_oracle.motifs import run_summary
from isekai_oracle.motifs.run_summary import HEADING, floor_section, record_section, render_record
from isekai_oracle.tests.helpers.run_records import make_previous_run

FLOOR = 3

STAIR_FACTS: tuple[Fact, ...] = (
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.PERSUADE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    PersonaKilled(floor=FLOOR, persona_id=f"persona:{FLOOR}:0", name="Mara", killer="Old Tam"),
    RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike"),
)

STAIR_BODY = """floor 3 (the deepest yet)

verbs
persuade: 1
strike: 2

killed
Mara (by Old Tam)"""
"""The body the Lore 0002 check (2026-10-11) and the stair snapshots quote."""


class TestNothingToSay:
    def test_no_previous_run_has_no_section(self) -> None:
        assert floor_section(None, FLOOR) is None

    def test_an_empty_record_has_no_section(self) -> None:
        assert floor_section(make_previous_run(deepest_floor=FLOOR), FLOOR) is None

    def test_a_rite_only_record_has_no_section(self) -> None:
        previous = make_previous_run([RiteGranted(skill_id="skill:a", name="Answering Step", motif="m")])

        assert floor_section(previous, 0) is None

    def test_a_floor_the_run_never_reached_has_no_section(self) -> None:
        previous = make_previous_run(STAIR_FACTS)

        assert floor_section(previous, FLOOR + 1) is None


class TestATouchedFloor:
    def test_it_is_the_slice_body(self) -> None:
        assert floor_section(make_previous_run(STAIR_FACTS), FLOOR) == STAIR_BODY

    def test_it_is_never_empty(self) -> None:
        section = floor_section(make_previous_run([VerbUsed(floor=0, verb=Verb.DODGE, break_state=None)]), 0)

        assert isinstance(section, str)
        assert section

    def test_it_is_the_rendered_slice_with_its_own_heading_stripped(self) -> None:
        previous = make_previous_run(STAIR_FACTS)
        rendered = render_record(previous.record, deepest_floor=previous.deepest_floor, floor=FLOOR)

        section = floor_section(previous, FLOOR)

        assert rendered.startswith(f"{HEADING}\n")
        assert section == rendered.removeprefix(f"{HEADING}\n")
        assert section is not None
        assert HEADING not in section
        assert section.startswith(f"floor {FLOOR} (")

    def test_it_is_cut_to_the_slice_bound_less_the_heading(self) -> None:
        kills = [
            PersonaKilled(
                floor=FLOOR,
                persona_id=f"persona:{FLOOR}:{index}",
                name=f"Somebody Long-Named {index:02d}",
                killer="player",
            )
            for index in range(32)
        ]

        section = floor_section(make_previous_run(kills), FLOOR)

        assert section is not None
        assert len(section) <= run_summary.SLICE_LIMIT_CHARS - len(HEADING) - 1

    @pytest.mark.parametrize("absent", ["effect", "proficiency", "skill_json", "Answering Step"])
    def test_it_carries_no_build_and_no_rite(self, absent: str) -> None:
        section = floor_section(make_previous_run(STAIR_FACTS), FLOOR)

        assert section is not None
        assert absent not in section

    def test_it_is_byte_identical_across_fold_order(self) -> None:
        sections = {floor_section(make_previous_run(order), FLOOR) for order in itertools.permutations(STAIR_FACTS)}

        assert sections == {STAIR_BODY}


WHOLE_FACTS: tuple[Fact, ...] = (
    VerbUsed(floor=FLOOR, verb=Verb.PERSUADE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    VerbUsed(floor=FLOOR, verb=Verb.STRIKE, break_state=None),
    PersonaKilled(floor=FLOOR, persona_id=f"persona:{FLOOR}:0", name="Mara", killer="Old Tam"),
)

WHOLE_BODY = """deepest floor: 3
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
"""The whole-run body ``account_prompt_snapshot.txt`` and the Lore 0002 check (2026-10-11, the account) quote."""


class TestRecordSection:
    """RFC 0010 A4: the whole previous run as the account prompt's stair section, or ``None``."""

    def test_no_previous_run_has_no_section(self) -> None:
        assert record_section(None) is None

    def test_a_bare_heading_has_no_section(self) -> None:
        """An empty record at depth zero renders exactly ``HEADING``: never the heading text, never ``""``."""
        previous = make_previous_run(deepest_floor=0)

        assert render_record(previous.record, deepest_floor=0) == HEADING
        assert record_section(previous) is None

    def test_a_depth_only_record_says_how_deep_the_run_went(self) -> None:
        """Intentional (RFC 0010 Epic III): where the last run went past five, the account says so.

        ``PreviousRun.has_facts`` governs rumors only, not the account, so a
        record with nothing in it but a depth still has a section.
        """
        previous = make_previous_run(deepest_floor=6)

        assert not previous.has_facts
        assert record_section(previous) == "deepest floor: 6\nfloors entered: none\ncleared on the way down: none"

    def test_a_rite_only_record_opens_on_its_rites_with_no_leading_newline(self) -> None:
        previous = make_previous_run([RiteGranted(skill_id="skill:a", name="Answering Step", motif="m")])

        section = record_section(previous)

        assert section is not None
        assert section.startswith("rites")
        assert not section.startswith("\n")
        assert HEADING not in section

    def test_it_is_the_whole_run_body_with_the_heading_line_removed(self) -> None:
        previous = make_previous_run(WHOLE_FACTS, deepest_floor=FLOOR)
        rendered = render_record(previous.record, deepest_floor=previous.deepest_floor)

        section = record_section(previous)

        assert section == WHOLE_BODY
        assert rendered == f"{HEADING}\n{WHOLE_BODY}"
        assert section.startswith(f"deepest floor: {FLOOR}")

    def test_it_never_exceeds_the_record_bound_less_the_heading_line(self) -> None:
        kills = [
            PersonaKilled(
                floor=floor,
                persona_id=f"persona:{floor}:{index}",
                name=f"Somebody Long-Named {floor:02d}-{index:02d}",
                killer="player",
            )
            for floor in range(1, 9)
            for index in range(8)
        ]

        section = record_section(make_previous_run(kills, deepest_floor=8))

        assert section is not None
        assert len(section) <= run_summary.RECORD_LIMIT_CHARS - len(HEADING) - 1

    def test_it_is_byte_identical_for_one_record_and_across_fold_order(self) -> None:
        sections = {
            record_section(make_previous_run(order, deepest_floor=FLOOR))
            for order in itertools.permutations(WHOLE_FACTS)
        }

        assert sections == {WHOLE_BODY}
