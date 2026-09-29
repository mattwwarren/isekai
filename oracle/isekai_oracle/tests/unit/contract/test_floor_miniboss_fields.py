"""Floor five's bravest and the boss's name ride the floor document (D-BRAVEST, D-TAUNT, RFC 0008 S1).

A miniboss floor event may carry ``name``, ``will_max`` and ``motif_id``; a
boss entry may carry ``name``. Every one of them is optional -- the generators
fill none of them until later tickets, and ``test_document.py`` round-trips
their output through the schema on every run -- and none is ever ``null``,
the way every other optional on the contract is absent rather than null (#104).

The three miniboss fields belong to ``kind: miniboss`` and nothing else, so an
event of any other kind naming one is refused on both sides. That rule has no
invalid fixture: the ``floor/invalid`` set is kept to whole-document mistakes,
so the refusal is proven here against in-memory documents instead.
"""

from __future__ import annotations

import json

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import Boss, Floor, FloorEvent

MINIBOSS_FIELDS = {"name", "will_max", "motif_id"}
EVENT_REQUIRED_FIELDS = {"id", "room", "kind", "title", "text"}
BOSS_REQUIRED_FIELDS = {"room", "archetype", "telegraph_tier", "hp_max", "will_max"}
MINIBOSS: dict[str, JsonValue] = {
    "id": "event:5:0",
    "room": "room:6",
    "kind": "miniboss",
    "title": "A Name in the Dark",
    "text": "A smaller tyrant has claimed this room.",
    "name": "Halbrec",
    "will_max": 90,
    "motif_id": "dodge_burst",
}
BOSS: dict[str, JsonValue] = {
    "room": "room:5",
    "archetype": "the-choirmaster",
    "telegraph_tier": 4,
    "hp_max": 480,
    "will_max": 280,
}


def _floor_fixture(name: str) -> dict[str, JsonValue]:
    path = next(p for p in validate.iter_fixtures("floor", "valid") if p.name == name)
    document = validate.strip_underscore_keys(json.loads(path.read_text()))
    assert isinstance(document, dict)
    return document


def _events_of(document: JsonValue) -> list[JsonValue]:
    assert isinstance(document, dict)
    events = document["events"]
    assert isinstance(events, list)
    return events


def _boss_of(document: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(document, dict)
    boss = document["boss"]
    assert isinstance(boss, dict)
    return boss


@pytest.mark.parametrize(("definition", "model"), [("floor_event", FloorEvent), ("boss", Boss)])
def test_the_schema_and_the_model_name_the_same_fields(definition: str, model: type[FloorEvent] | type[Boss]) -> None:
    schema = validate.load_schema("floor")["$defs"][definition]

    assert set(schema["properties"]) == set(model.model_fields), f"the schema and the model disagree on {definition}"


def test_the_miniboss_fields_are_optional() -> None:
    schema = validate.load_schema("floor")["$defs"]

    assert set(schema["floor_event"]["properties"]) >= MINIBOSS_FIELDS
    assert set(schema["floor_event"]["required"]) == EVENT_REQUIRED_FIELDS
    assert "name" in schema["boss"]["properties"]
    assert set(schema["boss"]["required"]) == BOSS_REQUIRED_FIELDS


def test_a_named_willed_motif_bearing_miniboss_is_accepted() -> None:
    event = FloorEvent.model_validate(MINIBOSS)

    assert (event.name, event.will_max, event.motif_id) == ("Halbrec", 90, "dodge_burst")


def test_floor_fives_bravest_round_trips() -> None:
    fixture = _floor_fixture("05_miniboss_bravest.json")

    dumped = validate.round_trip("floor", fixture)

    assert dumped == fixture
    [event] = _events_of(dumped)
    assert isinstance(event, dict)
    assert set(event) == EVENT_REQUIRED_FIELDS | MINIBOSS_FIELDS


def test_a_miniboss_omitting_its_fields_dumps_without_them() -> None:
    bare = {key: value for key, value in MINIBOSS.items() if key not in MINIBOSS_FIELDS}

    dumped = validate.round_trip("floor", {**_floor_fixture("05_miniboss_bravest.json"), "events": [bare]})

    [event] = _events_of(dumped)
    assert isinstance(event, dict)
    assert set(event) == EVENT_REQUIRED_FIELDS


@pytest.mark.parametrize("field", sorted(MINIBOSS_FIELDS))
def test_an_explicit_null_miniboss_field_is_refused(field: str) -> None:
    """Pydantic would accept a null into ``X | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        FloorEvent.model_validate({**MINIBOSS, field: None})


@pytest.mark.parametrize("field", sorted(MINIBOSS_FIELDS))
def test_a_miniboss_field_on_another_kind_is_refused_on_both_sides(field: str) -> None:
    shop = {key: value for key, value in MINIBOSS.items() if key not in MINIBOSS_FIELDS}
    shop = {**shop, "kind": "shop", field: MINIBOSS[field]}

    with pytest.raises(ValidationError, match="only a miniboss event"):
        FloorEvent.model_validate(shop)

    check = validate.check_document("floor", {**_floor_fixture("05_miniboss_bravest.json"), "events": [shop]})
    assert not check.schema_valid, f"the schema accepted {field} on a shop event"
    assert not check.pydantic_valid, f"the model accepted {field} on a shop event"


def test_a_boss_entry_carrying_its_name_round_trips() -> None:
    fixture = _floor_fixture("02_deeper_floor.json")

    dumped = validate.round_trip("floor", fixture)

    assert _boss_of(dumped)["name"] == "Ossery"
    assert set(_boss_of(dumped)) == BOSS_REQUIRED_FIELDS | {"name"}


def test_a_boss_entry_without_a_name_dumps_without_the_key() -> None:
    assert "name" not in Boss.model_validate(BOSS).model_dump(mode="json")


def test_an_explicit_null_boss_name_is_refused() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        Boss.model_validate({**BOSS, "name": None})


@pytest.mark.parametrize(
    ("model", "document"),
    [(FloorEvent, {**MINIBOSS, "name": "N" * 41}), (Boss, {**BOSS, "name": "N" * 41})],
)
def test_a_name_longer_than_a_personas_is_refused(
    model: type[FloorEvent] | type[Boss], document: dict[str, JsonValue]
) -> None:
    with pytest.raises(ValidationError, match="at most 40 characters"):
        model.model_validate(document)


class TestFloorEventLookup:
    """``Floor.event`` is the join a bravest's actor id resolves through (D-BRAVEST, RFC 0008 A3)."""

    def test_floor_event_looks_up_a_known_miniboss_by_id(self) -> None:
        floor = Floor.model_validate(_floor_fixture("05_miniboss_bravest.json"))

        event = floor.event("event:5:0")

        assert event is not None
        assert (event.name, event.will_max, event.motif_id) == ("Halbrec", 90, "dodge_burst")

    def test_floor_event_returns_none_for_an_unknown_id(self) -> None:
        floor = Floor.model_validate(_floor_fixture("05_miniboss_bravest.json"))

        assert floor.event("event:5:9") is None
