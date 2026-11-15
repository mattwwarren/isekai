"""A persona-free floor is a legal floor everywhere a persona is read (#1045).

Under the decade allotment most floors hold no persona. These tests build real
persona-free floors (found from ``curves.persona_floors``, never hard-coded
floor numbers) and pin three things: the document still satisfies both
validators; the allotment moves nothing but personas and their spawns; and the
D-BRAVEST and fill-on-read paths work with an empty persona list.
"""

from __future__ import annotations

from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import FloorEventKind
from isekai_oracle.contract.floor import Floor
from isekai_oracle.floors import curves, fill, rumors
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count, persona_free_floor
from isekai_oracle.tests.unit.floors.conftest import SEED, _build, _first_seed_with_a_miniboss

ROTATION = 0
FREE_FLOORS = [persona_free_floor(SEED, ROTATION, decade) for decade in (0, 1)]


@pytest.mark.parametrize("floor", FREE_FLOORS)
def test_a_persona_free_floor_satisfies_both_validators(floor: int, source: RecordedPersonaSource) -> None:
    document = _build(floor, source)

    check = validate.check_document("floor", document.model_dump(mode="json"))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert document.personas == []


@pytest.mark.parametrize("floor", FREE_FLOORS)
def test_no_spawn_names_a_persona_and_no_persona_holds_a_rumor_on_a_free_floor(
    floor: int, source: RecordedPersonaSource
) -> None:
    document = _build(floor, source)

    assert all(spawn.persona_id is None for spawn in document.spawns)
    assert not any(persona.rumors for persona in document.personas)


@pytest.mark.parametrize("floor", FREE_FLOORS)
def test_the_allotment_moves_only_personas_and_their_spawns(
    floor: int, source: RecordedPersonaSource, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Rooms, edges, events, boss and hostile spawns are the same with or without personas.

    Rumors are not: they follow the carrier (RFC 0019 A3), so only the forced build holds any.
    """
    real = _build(floor, source)
    fixed_persona_count(monkeypatch, 2)
    forced = _build(floor, source)

    def without_people(doc: Floor) -> dict[str, Any]:
        dump = doc.model_dump(mode="json")
        dump.pop("personas")
        dump.pop("rumors")
        dump["spawns"] = [spawn for spawn in dump["spawns"] if spawn["persona_id"] is None]
        return dump

    assert len(forced.personas) == 2
    assert without_people(real) == without_people(forced)
    assert real.rumors == []
    assert len(forced.rumors) == curves.rumor_count(floor)


def test_a_free_floor_holds_no_rumor_under_the_allotment(source: RecordedPersonaSource) -> None:
    document = _build(FREE_FLOORS[0], source)

    assert document.personas == []
    assert document.rumors == []


def test_d_bravest_is_named_on_a_persona_free_miniboss_floor(source: RecordedPersonaSource) -> None:
    seed = _first_seed_with_a_miniboss(5, source)
    document = _build(5, source, seed=seed)

    [bravest] = [event for event in document.events if event.kind is FloorEventKind.MINIBOSS]

    assert document.personas == []
    assert bravest.name in rumors.NAMES
    assert bravest.will_max == curves.miniboss_will_max(5)


def test_fill_on_read_fills_a_bravest_on_a_floor_with_no_personas(source: RecordedPersonaSource) -> None:
    seed = _first_seed_with_a_miniboss(5, source)
    document = _build(5, source, seed=seed)
    stored = document.model_dump(mode="json")
    [miniboss] = [event for event in stored["events"] if event["kind"] == FloorEventKind.MINIBOSS.value]
    miniboss.pop("name", None)
    miniboss.pop("will_max", None)

    filled, _changed, _extra = fill.fill_missing_fields(stored, seed, 5)

    [restored] = [event for event in filled["events"] if event["kind"] == FloorEventKind.MINIBOSS.value]
    assert filled["personas"] == []
    assert restored["name"] in rumors.NAMES
    assert restored["will_max"] == curves.miniboss_will_max(5)
