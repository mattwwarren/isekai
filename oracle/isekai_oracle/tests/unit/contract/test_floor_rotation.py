"""A floor names the turn of the wheel that generated it, and its personas name their kin (RFC 0010 S1).

``rotation`` and ``name`` ride the floor document; ``lineage`` and ``source``
ride a persona. Every one is optional and never null, the way every other
optional on the contract is absent rather than null (#104). Absent ``rotation``
means rotation zero, and the oracle omits it there, so a rotation-zero floor
dumps byte-identical to one written before the field existed. A persona's id
carries its rotation from rotation one on, ``persona:r{rotation}:{floor}:{index}``;
the floor's own id does not change.
"""

from __future__ import annotations

import re

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture

FLOOR_ROTATION_FIELDS = {"rotation", "name"}
PERSONA_ROTATION_FIELDS = {"lineage", "source"}
ROTATION_ZERO_FIXTURES = [
    "01_basic.json",
    "02_deeper_floor.json",
    "03_with_personas_and_rumors.json",
    "04_no_boss.json",
    "05_miniboss_bravest.json",
]
ROTATION_ONE_FIXTURE = "07_rotation_one_persona_ids.json"
ROTATION_ONE_PERSONA_ID = re.compile(r"^persona:r1:4:\d+$")
PERSONA: dict[str, JsonValue] = {
    "id": "persona:r1:4:0",
    "name": "Ilsabet",
    "room": "room:1",
    "archetype": "lamplighter",
    "text": "Lights the lamp Oreni kept.",
    "rumors": [],
    "disposition": 0.1,
    "will_max": 80,
    "hp_max": 50,
}


def _personas_of(document: JsonValue) -> list[dict[str, JsonValue]]:
    assert isinstance(document, dict)
    personas = document["personas"]
    assert isinstance(personas, list)
    return [persona for persona in personas if isinstance(persona, dict)]


def _floor_with(**fields: JsonValue) -> dict[str, JsonValue]:
    return {**doc_fixture("floor", "valid", "04_no_boss.json"), **fields}


def test_the_schema_and_the_model_name_the_same_floor_fields() -> None:
    schema = validate.load_schema("floor")
    properties = schema["properties"]
    required = schema["required"]

    assert set(properties) == set(Floor.model_fields)
    assert set(properties) >= FLOOR_ROTATION_FIELDS
    assert not FLOOR_ROTATION_FIELDS & set(required), "rotation and name are optional"


def test_the_schema_and_the_model_name_the_same_persona_fields() -> None:
    schema = validate.load_schema("floor")["$defs"]["persona"]

    assert set(schema["properties"]) == set(Persona.model_fields)
    assert set(schema["properties"]) >= PERSONA_ROTATION_FIELDS
    assert not PERSONA_ROTATION_FIELDS & set(schema["required"]), "lineage and source are optional"


def test_a_floor_with_rotation_and_name_validates_and_one_with_neither_does() -> None:
    named = validate.check_document("floor", _floor_with(rotation=2, name="The Lantern Stair"))
    bare = validate.check_document("floor", doc_fixture("floor", "valid", "04_no_boss.json"))

    assert named.schema_valid, named.detail
    assert named.pydantic_valid, named.detail
    assert bare.schema_valid, bare.detail
    assert bare.pydantic_valid, bare.detail


@pytest.mark.parametrize("name", ROTATION_ZERO_FIXTURES)
def test_a_rotation_zero_floor_dumps_without_rotation_or_name(name: str) -> None:
    """The oracle omits ``rotation`` at rotation zero, so the dump is byte-identical to one from before it."""
    fixture = doc_fixture("floor", "valid", name)
    before = validate.round_trip("floor", fixture)

    assert not FLOOR_ROTATION_FIELDS & set(fixture)
    assert isinstance(before, dict)
    assert not FLOOR_ROTATION_FIELDS & set(before)
    assert all(not PERSONA_ROTATION_FIELDS & set(persona) for persona in _personas_of(before))
    assert validate.round_trip("floor", before) == before


def test_an_explicit_rotation_zero_is_kept_on_the_dump() -> None:
    """Only ``None`` is dropped by the serializer; an explicit 0 is a legal document and survives."""
    dumped = validate.round_trip(
        "floor", doc_fixture("floor", "valid", "08_rotation_zero_explicit_name_at_limit.json")
    )

    assert isinstance(dumped, dict)
    assert dumped["rotation"] == 0


def test_the_rotation_one_floor_round_trips_equal_to_itself() -> None:
    fixture = doc_fixture("floor", "valid", ROTATION_ONE_FIXTURE)

    assert validate.round_trip("floor", fixture) == fixture


def test_the_rotation_one_floor_names_its_personas_by_their_rotation() -> None:
    fixture = doc_fixture("floor", "valid", ROTATION_ONE_FIXTURE)
    personas = _personas_of(fixture)
    persona_ids = {persona["id"] for persona in personas}
    spawns = fixture["spawns"]
    rumors = fixture["rumors"]
    assert isinstance(spawns, list)
    assert isinstance(rumors, list)
    rumor_ids = {rumor["id"] for rumor in rumors if isinstance(rumor, dict)}

    assert fixture["rotation"] == 1
    assert fixture["id"] == "floor:world-1:4", "the floor's own id is unchanged by rotation"
    assert all(isinstance(pid, str) and ROTATION_ONE_PERSONA_ID.match(pid) for pid in persona_ids)
    named = {spawn["persona_id"] for spawn in spawns if isinstance(spawn, dict) and spawn["persona_id"] is not None}
    assert named
    assert named <= persona_ids
    for persona in personas:
        held = persona["rumors"]
        assert isinstance(held, list)
        assert set(held) <= rumor_ids


def test_the_rotation_one_personas_carry_lineage_and_source() -> None:
    floor = Floor.model_validate(doc_fixture("floor", "valid", ROTATION_ONE_FIXTURE))
    kin = floor.persona("persona:r1:4:0")
    recorded = floor.persona("persona:r1:4:1")

    assert kin is not None
    assert recorded is not None
    assert (kin.lineage, kin.source) == ("Oreni", "model")
    assert (recorded.lineage, recorded.source) == (None, "recorded")


def test_a_floor_name_longer_than_a_personas_is_refused() -> None:
    with pytest.raises(ValidationError, match="at most 40 characters"):
        Floor.model_validate(_floor_with(name="N" * 41))

    check = validate.check_document("floor", doc_fixture("floor", "invalid", "08_floor_name_too_long.json"))
    assert not check.schema_valid
    assert not check.pydantic_valid


def test_a_lineage_longer_than_a_personas_name_is_refused() -> None:
    with pytest.raises(ValidationError, match="at most 40 characters"):
        Persona.model_validate({**PERSONA, "lineage": "L" * 41})


@pytest.mark.parametrize("field", sorted(FLOOR_ROTATION_FIELDS))
def test_an_explicit_null_floor_field_is_refused(field: str) -> None:
    """Pydantic would accept a null into ``X | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        Floor.model_validate(_floor_with(**{field: None}))


@pytest.mark.parametrize("field", sorted(PERSONA_ROTATION_FIELDS))
def test_an_explicit_null_persona_field_is_refused(field: str) -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        Persona.model_validate({**PERSONA, field: None})


@pytest.mark.parametrize(
    "name",
    [
        "09_floor_name_null.json",
        "11_floor_rotation_null.json",
        "13_persona_lineage_null.json",
        "17_persona_source_null.json",
        "53_persona_kind_null.json",
        "54_floor_respawn_after_ticks_null.json",
    ],
)
def test_a_null_fixture_is_refused_on_both_sides_naming_the_rule(name: str) -> None:
    check = validate.check_document("floor", doc_fixture("floor", "invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"
    assert check.detail is not None
    assert "must be omitted, not null" in check.detail


def test_a_source_outside_the_set_is_refused() -> None:
    with pytest.raises(ValidationError):
        Persona.model_validate({**PERSONA, "source": "hybrid"})

    source = validate.load_schema("floor")["$defs"]["persona"]["properties"]["source"]
    assert set(source["enum"]) == {"recorded", "model"}


def test_the_persona_id_description_states_both_grammars() -> None:
    """RFC 0010 A1's backfill reads the rotation off the id, so the id is not described as opaque."""
    description = validate.load_schema("floor")["$defs"]["persona"]["properties"]["id"]["description"]

    assert "persona:{floor}:{index}" in description
    assert "persona:r{rotation}:{floor}:{index}" in description
    assert "The floor's own `id` format and every event id are unchanged by rotation" in description
    assert "opaque" not in description


def test_the_descriptions_say_what_absence_means() -> None:
    persona = validate.load_schema("floor")["$defs"]["persona"]["properties"]
    floor = validate.load_schema("floor")["properties"]

    assert "treated as `recorded`" in persona["source"]["description"]
    assert "omits it at rotation zero" in floor["rotation"]["description"]
