"""The run's record as one bounded prompt section (RFC 0010 D-MEMORY).

The first case is the grammar: one small record and the exact text it
renders to. Everything after it is a property of that grammar -- sorted, cut,
sliced, and never carrying a build.
"""

from __future__ import annotations

import ast
import itertools
import json
from pathlib import Path

from isekai_oracle.contract.common import DamageType, SocialBreakState, Verb
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import (
    BravestBested,
    Fact,
    PersonaKilled,
    RiteGranted,
    RunRecord,
    VerbUsed,
)
from isekai_oracle.floors import layout, rotation_moves, rumors
from isekai_oracle.motifs import run_summary
from isekai_oracle.motifs.run_summary import (
    HEADING,
    RECORD_LIMIT_CHARS,
    SHAPED_HEADING,
    SHAPED_LIMIT_CHARS,
    SLICE_LIMIT_CHARS,
    render_record,
    shaped_section,
)
from isekai_oracle.tests.helpers.run_records import fold_facts, make_previous_run, shaped, weighted_kill

WORKED_FACTS: tuple[Fact, ...] = (
    VerbUsed(floor=1, verb=Verb.STRIKE, break_state=None),
    VerbUsed(floor=1, verb=Verb.STRIKE, break_state=None),
    VerbUsed(floor=2, verb=Verb.PERSUADE, break_state=SocialBreakState.YIELD),
    VerbUsed(floor=2, verb=Verb.DODGE, break_state=None),
    PersonaKilled(floor=2, persona_id="persona:2:0", name="Mara", killer="player"),
    RiteGranted(skill_id="skill:a", name="Answering Step", motif="dodge_then_strike"),
    BravestBested(floor=2, event_id="event:2:0", name="Hesk", path="yield"),
)

WORKED_RENDER = """What has happened on this stair
deepest floor: 2
floors entered: 1, 2
cleared on the way down: 1

verbs
dodge: 1
persuade: 1
strike: 2

split
strike: 2
social: 1

breaks
yield: 1

killed
floor 2: Mara (by player)

rites
Answering Step (dodge_then_strike)

bravest
floor 2: Hesk (yield)"""

WORKED_SLICE = """What has happened on this stair
floor 1 (cleared on the way down)

verbs
strike: 2"""

INVENTION_PACKAGE = Path(__file__).resolve().parents[3] / "invention"

ORACLE_PACKAGE = Path(__file__).resolve().parents[3]

SHAPED_FACTS: tuple[Fact, ...] = (
    *shaped(3, "shock"),
    *shaped(1, "heat", times=5),
    *shaped(1, "chill", times=2),
)

SHAPED_RENDER = """What was shaped on this stair

floor 1
chill: 2
heat: 5

floor 3
shock: 1"""


def test_the_worked_example_renders_exactly() -> None:
    assert render_record(fold_facts(WORKED_FACTS), deepest_floor=2) == WORKED_RENDER


def test_the_worked_example_slices_exactly() -> None:
    assert render_record(fold_facts(WORKED_FACTS), deepest_floor=2, floor=1) == WORKED_SLICE


def test_the_limits_are_the_named_defaults() -> None:
    assert (RECORD_LIMIT_CHARS, SLICE_LIMIT_CHARS) == (1500, 600)
    assert SLICE_LIMIT_CHARS < RECORD_LIMIT_CHARS


def test_the_same_record_built_in_any_order_renders_byte_identically() -> None:
    expected = render_record(fold_facts(WORKED_FACTS), deepest_floor=2)

    for permutation in itertools.permutations(WORKED_FACTS):
        assert render_record(fold_facts(list(permutation)), deepest_floor=2) == expected


def test_a_json_round_trip_renders_byte_identically() -> None:
    record = fold_facts(WORKED_FACTS)

    assert render_record(json.loads(json.dumps(record)), deepest_floor=2) == render_record(record, deepest_floor=2)


def _large_record() -> RunRecord:
    facts: list[Fact] = []
    for floor in range(40):
        facts += [VerbUsed(floor=floor, verb=verb, break_state=None) for verb in Verb]
        facts.append(PersonaKilled(floor=floor, persona_id=f"persona:{floor}:0", name="A" * 40, killer="player"))
    facts += [RiteGranted(skill_id=f"skill:{index}", name="R" * 40, motif="m" * 40) for index in range(40)]
    return fold_facts(facts)


def test_the_whole_section_is_cut_at_its_limit() -> None:
    rendered = render_record(_large_record())

    assert len(rendered) == RECORD_LIMIT_CHARS
    assert rendered.startswith(HEADING)


def test_a_slice_is_cut_at_its_own_limit() -> None:
    facts: list[Fact] = [
        PersonaKilled(floor=3, persona_id=f"persona:3:{index:02d}", name="B" * 40, killer="player")
        for index in range(run_record.MAX_KILLED_PER_FLOOR)
    ]

    assert len(render_record(fold_facts(facts), floor=3)) == SLICE_LIMIT_CHARS


def test_an_explicit_limit_wins() -> None:
    assert len(render_record(_large_record(), limit_chars=100)) == 100


def test_a_slice_holds_only_its_own_floor() -> None:
    rendered = render_record(fold_facts(WORKED_FACTS), deepest_floor=2, floor=2)

    assert rendered.startswith(f"{HEADING}\nfloor 2 (the deepest yet)\n")
    assert "Mara (by player)" in rendered
    assert "Hesk (yield)" in rendered
    assert "strike" not in rendered
    assert "floor 1" not in rendered
    # Rites are the run's, not a floor's.
    assert "Answering Step" not in rendered


def test_a_slice_of_a_floor_never_entered_says_so() -> None:
    assert render_record(fold_facts(WORKED_FACTS), floor=7) == f"{HEADING}\nfloor 7 (not entered)"


def test_the_section_never_carries_a_build() -> None:
    rendered = render_record(fold_facts(WORKED_FACTS), deepest_floor=2)

    for forbidden in ("effect", "proficiency", "skill_json"):
        assert forbidden not in rendered


def test_an_empty_record_renders_the_heading_only() -> None:
    assert render_record(run_record.empty_record()) == HEADING
    assert render_record({}) == HEADING


def test_unnamed_bodies_are_rendered_without_an_id() -> None:
    record = fold_facts(
        [
            PersonaKilled(floor=1, persona_id="persona:1:0", name=None, killer="enemy"),
            BravestBested(floor=1, event_id="event:1:0", name=None, path="death"),
        ]
    )

    rendered = render_record(record)

    assert "floor 1: an unnamed persona (by enemy)" in rendered
    assert "floor 1: an unnamed bravest (death)" in rendered
    assert "persona:1:0" not in rendered
    assert "event:1:0" not in rendered


def test_the_deepest_floor_is_the_deeper_of_the_row_and_the_record() -> None:
    record = fold_facts([VerbUsed(floor=3, verb=Verb.DODGE, break_state=None)])

    assert "deepest floor: 3" in render_record(record, deepest_floor=1)
    assert "deepest floor: 6" in render_record(record, deepest_floor=6)


def _imports_and_attributes(path: Path) -> tuple[set[str], set[str]]:
    tree = ast.parse(path.read_text())
    imported: set[str] = set()
    attributes: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and node.module is not None:
            imported.add(node.module)
            imported.update(f"{node.module}.{alias.name}" for alias in node.names)
        elif isinstance(node, ast.Import):
            imported.update(alias.name for alias in node.names)
        elif isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            attributes.add(f"{node.value.id}.{node.attr}")
    return imported, attributes


def test_the_invention_package_never_reads_the_record() -> None:
    """D-MEMORY: the record is never shown to the invention prompt.

    Held by construction rather than by convention: no module of the invention
    package imports the renderer, and none reaches for a run's row.
    """
    sources = sorted(INVENTION_PACKAGE.glob("*.py"))
    assert sources, INVENTION_PACKAGE

    for source in sources:
        imported, attributes = _imports_and_attributes(source)
        assert run_summary.__name__ not in imported, source
        assert f"{run_summary.__name__}.render_record" not in imported, source
        assert f"{run_summary.__name__}.shaped_section" not in imported, source
        assert "run_summary.shaped_section" not in attributes, source
        assert "run_service.get_run" not in attributes, source
        assert "isekai_oracle.services.run_service.get_run" not in imported, source


class TestShapedSection:
    """What a run shaped, as its own section (RFC 0012 proposal A8), wired into the rotation prompt by A9 (#705)."""

    def test_the_worked_example_renders_exactly(self) -> None:
        assert shaped_section(make_previous_run(SHAPED_FACTS)) == SHAPED_RENDER

    def test_the_heading_and_limit_are_the_named_constants(self) -> None:
        assert (SHAPED_HEADING, SHAPED_LIMIT_CHARS) == ("What was shaped on this stair", 600)

    def test_no_previous_run_is_no_section(self) -> None:
        assert shaped_section(None) is None

    def test_an_empty_record_is_no_section(self) -> None:
        assert shaped_section(make_previous_run()) is None

    def test_a_record_with_facts_but_nothing_shaped_is_no_section(self) -> None:
        assert shaped_section(make_previous_run(WORKED_FACTS, deepest_floor=2)) is None

    def test_floors_ascend_by_number_and_types_by_name(self) -> None:
        previous = make_previous_run([*shaped(10, "shock"), *shaped(9, "heat"), *shaped(9, "chill"), *shaped(2)])

        rendered = shaped_section(previous)

        assert rendered == "\n\n".join(
            [SHAPED_HEADING, "floor 2\nheat: 1", "floor 9\nchill: 1\nheat: 1", "floor 10\nshock: 1"]
        )

    def test_a_full_record_is_cut_mid_block_and_loses_its_deepest_floors(self) -> None:
        """``summary.bounded`` slices hard: the cut lands inside floor 10's block, mid-line."""
        facts = [fact for floor in range(20) for member in DamageType for fact in shaped(floor, member.value)]

        rendered = shaped_section(make_previous_run(facts))

        assert rendered is not None
        assert len(rendered) == SHAPED_LIMIT_CHARS
        assert rendered.startswith(f"{SHAPED_HEADING}\n\nfloor 0\n")
        assert rendered.endswith("\n\nfloor 10\nchill: 1\ndark: 1\nheat: 1\nlight: 1\nshock:")
        for deeper in range(11, 20):
            assert f"floor {deeper}" not in rendered

    def test_the_same_shapings_in_any_order_render_byte_identically(self) -> None:
        facts = (*SHAPED_FACTS[:4], *shaped(10, "light"), *shaped(9, "dark"), *shaped(1, "chill"))
        expected = shaped_section(make_previous_run(facts))

        for permutation in itertools.permutations(facts):
            assert shaped_section(make_previous_run(permutation)) == expected

    def test_a_reordering_json_round_trip_renders_byte_identically(self) -> None:
        """JSONB does not keep key order; ``sort_keys`` reorders the way it can (``"10"`` before ``"9"``)."""
        previous = make_previous_run([*SHAPED_FACTS, *shaped(10, "light"), *shaped(9, "dark")])
        reloaded = run_record.PreviousRun(
            run_id=previous.run_id,
            deepest_floor=previous.deepest_floor,
            record=run_record.load(json.loads(json.dumps(previous.record, sort_keys=True))),
        )

        assert list(reloaded.record["shaped"]) != list(previous.record["shaped"])
        assert shaped_section(reloaded) == shaped_section(previous)

    def test_the_record_sections_ignore_what_was_shaped(self) -> None:
        """No existing prompt moves: the record and floor sections render as though nothing was shaped."""
        plain = make_previous_run(WORKED_FACTS, deepest_floor=2)
        with_shaped = make_previous_run([*WORKED_FACTS, *SHAPED_FACTS], deepest_floor=2)

        assert "shaped" in with_shaped.record
        assert render_record(with_shaped.record, deepest_floor=2) == render_record(plain.record, deepest_floor=2)
        assert run_summary.record_section(with_shaped) == run_summary.record_section(plain)
        for floor in (1, 2, 3):
            assert run_summary.floor_section(with_shaped, floor) == run_summary.floor_section(plain, floor)

    def test_only_the_rotation_job_calls_it(self) -> None:
        """A9 (#705) wires it in one place, the rotation job, beside ``stair_record``; no other module names it."""
        own = Path(run_summary.__file__).resolve()
        callers = [
            source.relative_to(ORACLE_PACKAGE).as_posix()
            for source in sorted(ORACLE_PACKAGE.rglob("*.py"))
            if "tests" not in source.relative_to(ORACLE_PACKAGE).parts
            and source.resolve() != own
            and "shaped_section" in source.read_text()
        ]

        assert callers == ["services/generation_job_service.py"]

    def test_without_its_heading_it_is_the_body_alone(self) -> None:
        previous = make_previous_run(SHAPED_FACTS)

        body = shaped_section(previous, heading=False)

        assert body == "floor 1\nchill: 2\nheat: 5\n\nfloor 3\nshock: 1"
        assert body == SHAPED_RENDER.removeprefix(f"{SHAPED_HEADING}\n\n")

    def test_without_its_heading_nothing_shaped_is_still_no_section(self) -> None:
        assert shaped_section(None, heading=False) is None
        assert shaped_section(make_previous_run(), heading=False) is None
        assert shaped_section(make_previous_run(WORKED_FACTS, deepest_floor=2), heading=False) is None

    def test_without_its_heading_a_full_record_takes_the_same_cut(self) -> None:
        facts = [fact for floor in range(20) for member in DamageType for fact in shaped(floor, member.value)]
        previous = make_previous_run(facts)

        whole = shaped_section(previous)
        body = shaped_section(previous, heading=False)

        assert whole is not None
        assert body is not None
        assert body == whole.removeprefix(f"{SHAPED_HEADING}\n\n")
        assert len(body) == SHAPED_LIMIT_CHARS - len(f"{SHAPED_HEADING}\n\n")


KILL_FACTS: tuple[Fact, ...] = (
    *weighted_kill(1, Verb.STRIKE, "heat", overkill=3.7),
    *weighted_kill(2, Verb.STRIKE, overkill=9.0, times=2),
    *weighted_kill(2, Verb.INTIMIDATE, "shock", overkill=1.0),
    *weighted_kill(9, Verb.PARRY, "chill", overkill=2.5),
)
"""Kills on floors the worked record entered (1, 2) and on one it never did (9)."""

RUMOR_SEED = 17


class TestWeightedKillsDoNotRender:
    """What a run's player killed (RFC 0013 A3, D-KILLS) reaches no D-MEMORY reader: every rendering is byte-identical."""

    def test_the_record_and_its_slices_render_as_though_nothing_was_killed(self) -> None:
        plain = fold_facts(WORKED_FACTS)
        with_kills = fold_facts([*WORKED_FACTS, *KILL_FACTS])

        assert "weighted_kills" in with_kills
        assert render_record(with_kills, deepest_floor=2) == render_record(plain, deepest_floor=2) == WORKED_RENDER
        for floor in (0, 1, 2, 3, 9):
            assert render_record(with_kills, deepest_floor=2, floor=floor) == render_record(
                plain, deepest_floor=2, floor=floor
            )

    def test_every_section_and_every_record_reader_ignores_the_kills(self) -> None:
        plain = make_previous_run(WORKED_FACTS, deepest_floor=2)
        with_kills = make_previous_run([*WORKED_FACTS, *SHAPED_FACTS[:1], *KILL_FACTS], deepest_floor=2)
        plain_shaped = make_previous_run([*WORKED_FACTS, *SHAPED_FACTS[:1]], deepest_floor=2)

        assert run_summary.record_section(with_kills) == run_summary.record_section(plain)
        for floor in (0, 1, 2, 3, 9):
            assert run_summary.floor_section(with_kills, floor) == run_summary.floor_section(plain, floor)
        assert run_summary.shaped_section(with_kills) == run_summary.shaped_section(plain_shaped)
        assert run_summary.shaped_section(with_kills, heading=False) == run_summary.shaped_section(
            plain_shaped, heading=False
        )
        assert rotation_moves.record_lineages(with_kills.record) == rotation_moves.record_lineages(plain.record)
        assert rotation_moves.record_shaped_floors(with_kills.record) == rotation_moves.record_shaped_floors(
            plain_shaped.record
        )
        for floor in (1, 2, 9):
            pool = rumors.generate_rumor_pool(
                floor, RUMOR_SEED, None, layout.generate_layout(floor, RUMOR_SEED).rooms
            )
            assert rumors.mint_record_rumors(pool, floor, RUMOR_SEED, with_kills) == rumors.mint_record_rumors(
                pool, floor, RUMOR_SEED, plain
            )

    def test_a_record_that_only_killed_renders_as_an_empty_record(self) -> None:
        previous = make_previous_run(KILL_FACTS)

        assert render_record(previous.record) == render_record(run_record.empty_record()) == HEADING
        assert run_summary.record_section(previous) == run_summary.record_section(make_previous_run())
        assert run_summary.shaped_section(previous) is None
        assert previous.has_facts is False
