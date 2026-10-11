"""One floor's slice of the previous run, as the stair section's body (RFC 0010 A3, #531).

``floor_section`` is what the persona, replacement, conversation and floor-name
prompts are handed: S2's slice with its own heading line removed, because the
prompt wraps the body under that heading itself. It says nothing -- ``None``,
never an empty string -- when there is no previous run or the run never
touched the floor, so a prompt built from it is byte-identical to rotation
zero's.
"""

from __future__ import annotations

import itertools

import pytest

from isekai_oracle.contract.common import Verb
from isekai_oracle.domain.run_record import Fact, PersonaKilled, RiteGranted, VerbUsed
from isekai_oracle.motifs import run_summary
from isekai_oracle.motifs.run_summary import HEADING, floor_section, render_record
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
