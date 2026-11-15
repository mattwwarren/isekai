"""The unlock gates the wanderer budget (#1094, RFC 0019 A1, D-UNLOCK).

Rotation zero generates no persona. A rotation from one on generates its
decade allotment only when the run that turned it cleared floor ten, proven by
``PreviousRun.deepest > curves.UNLOCK_FLOOR``. Kin (``add_standing``) spend the
decade's remaining headroom, so base plus kin never exceeds two. These run on
the real curves, with no forced count.
"""

from __future__ import annotations

from typing import Any

import pytest

from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.floor import Floor
from isekai_oracle.domain.run_record import VerbUsed
from isekai_oracle.floors import curves, personas
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.helpers.persona_allotment import admitting_previous, persona_bearing_floor
from isekai_oracle.tests.helpers.run_records import make_previous_run
from isekai_oracle.tests.unit.floors.conftest import (
    FLOOR_CORPUS,
    SEED,
    SEED_CORPUS,
    _build,
    _build_remembered,
)

ROTATIONS = (0, 1, 2, 3)
DECADES = tuple(range(4))


@pytest.mark.parametrize(("deepest", "cleared"), [(0, False), (9, False), (10, False), (11, True), (25, True)])
def test_only_a_floor_past_the_unlock_floor_clears_it(deepest: int, cleared: bool) -> None:
    assert curves.clears_unlock(deepest) is cleared


def test_the_unlock_floor_is_the_first_boss_floor() -> None:
    assert curves.UNLOCK_FLOOR == curves.BOSS_FLOOR_INTERVAL


def test_no_previous_run_admits_no_one() -> None:
    assert personas.admits(None) is False


def test_a_run_that_reached_only_floor_ten_admits_no_one() -> None:
    assert personas.admits(make_previous_run(deepest_floor=10)) is False


def test_a_run_that_reached_floor_eleven_admits() -> None:
    assert personas.admits(make_previous_run(deepest_floor=11)) is True


def test_the_record_floor_admits_over_a_shallower_column() -> None:
    """``PreviousRun.deepest`` is the max of the column and the record's entered floors.

    A verb makes the record's floor entry; a weighted kill makes none, so it could not prove the floor.
    """
    entered = VerbUsed(floor=11, verb=Verb.DODGE, break_state=None)

    assert personas.admits(make_previous_run([entered], deepest_floor=3)) is True


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_a_rotation_that_is_not_admitted_holds_no_persona(seed: int) -> None:
    for rotation in ROTATIONS:
        for floor in FLOOR_CORPUS:
            assert curves.persona_count(seed, rotation, floor, admitted=False) == 0


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_rotation_zero_holds_no_persona_even_when_admitted(seed: int) -> None:
    for floor in FLOOR_CORPUS:
        assert curves.persona_count(seed, 0, floor, admitted=True) == 0


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_an_admitted_rotation_holds_its_decade_draw(seed: int) -> None:
    for rotation in ROTATIONS[1:]:
        for decade in DECADES:
            held = curves.persona_floors(seed, rotation, decade)
            first = decade * curves.DECADE_FLOORS
            counts = [curves.persona_count(seed, rotation, f, admitted=True) for f in range(first, first + 10)]
            assert counts == [int(f in held) for f in range(first, first + 10)]
            assert sum(counts) <= curves.PERSONAS_PER_DECADE_MAX


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_kin_headroom_is_zero_unless_admitted_past_rotation_zero(seed: int) -> None:
    for decade in DECADES:
        assert curves.kin_headroom(seed, 0, decade, admitted=True) == 0
        for rotation in ROTATIONS:
            assert curves.kin_headroom(seed, rotation, decade, admitted=False) == 0


@pytest.mark.parametrize("seed", SEED_CORPUS)
def test_base_plus_headroom_fills_the_decade_to_two(seed: int) -> None:
    for rotation in ROTATIONS[1:]:
        for decade in DECADES:
            base = len(curves.persona_floors(seed, rotation, decade))
            headroom = curves.kin_headroom(seed, rotation, decade, admitted=True)
            assert headroom == curves.PERSONAS_PER_DECADE_MAX - base
            assert base + headroom == curves.PERSONAS_PER_DECADE_MAX


def _without_people(document: Floor) -> dict[str, Any]:
    """The document less its personas, their spawns, their rumors and the bravest names the personas can move."""
    dump = document.model_dump(mode="json")
    dump.pop("personas")
    dump["spawns"] = [spawn for spawn in dump["spawns"] if spawn["persona_id"] is None]
    dump["events"] = [{k: v for k, v in event.items() if k != "name"} for event in dump["events"]]
    dump.pop("rumors")
    return dump


@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_rotation_zero_builds_no_persona_on_any_floor(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    assert document.personas == []
    assert all(spawn.persona_id is None for spawn in document.spawns)


@pytest.mark.parametrize("floor", FLOOR_CORPUS)
def test_the_gate_moves_only_personas_at_rotation_zero(
    floor: int, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Rooms, edges, events, hostiles and boss are what a persona-bearing build holds; rumors follow the carrier."""
    gated = _build(floor, source)
    monkeypatch.setattr(curves, "persona_count", lambda _seed, _rotation, _floor, **_gate: 1)
    peopled = _build(floor, source)

    assert len(peopled.personas) == 1
    assert _without_people(gated) == _without_people(peopled)
    assert gated.rumors == []
    assert len(peopled.rumors) == curves.rumor_count(floor)


BEARING = persona_bearing_floor(SEED, 1)


def test_a_rotation_turned_by_a_run_that_reached_floor_ten_holds_no_persona(source: RecordedPersonaSource) -> None:
    document = _build_remembered(BEARING, source, admitting_previous(10), rotation=1)

    assert document.personas == []


def test_a_rotation_turned_by_a_run_that_reached_floor_eleven_holds_its_draw(source: RecordedPersonaSource) -> None:
    for floor in range(curves.DECADE_FLOORS):
        document = _build_remembered(floor, source, admitting_previous(11), rotation=1)

        assert len(document.personas) == curves.persona_count(SEED, 1, floor, admitted=True)
    assert len(_build_remembered(BEARING, source, admitting_previous(), rotation=1).personas) == 1


def test_a_rotation_with_no_previous_run_holds_no_persona(source: RecordedPersonaSource) -> None:
    document = _build_remembered(BEARING, source, None, rotation=1)

    assert document.personas == []
