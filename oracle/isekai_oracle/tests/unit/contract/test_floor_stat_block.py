"""A spawn, a persona and a boss may carry an attribute block and a resist map (RFC 0012 S2).

``attributes`` is all six of ``dex``, ``str``, ``wis``, ``cha``, ``con`` and
``lck`` together, each a whole number on the 0..100 scale. ``resist`` maps a
``damage_type`` to a number in the closed range -1..1: negative is a weakness,
and damage of that type is multiplied by one minus it. Both keys are optional
and never null on all three carriers, so a document without them dumps exactly
as it did before they existed.

A value off the scale and a value out of the range are refused with two
distinct pydantic error types, ``attribute_outside_scale`` and
``resist_outside_range``, at the full ``loc`` of the offending key, so a caller
can tell the two apart without reading the message. These sit beside
``test_fixtures.py``'s sweep, which proves only that the schema and the models
agree on each fixture's verdict, not which error a refusal raised.
"""

from __future__ import annotations

import copy
import math

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ATTRIBUTES, DamageType
from isekai_oracle.contract.floor import (
    ATTRIBUTE_OUTSIDE_SCALE,
    ATTRIBUTE_SCALE_MAX,
    ATTRIBUTE_SCALE_MIN,
    RESIST_MAX,
    RESIST_MIN,
    RESIST_OUTSIDE_RANGE,
    AttributeBlock,
    Boss,
    Floor,
    Persona,
    Spawn,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture

STAT_BLOCK_FIELDS = {"attributes", "resist"}
CARRIERS: list[tuple[str, type[Spawn] | type[Persona] | type[Boss]]] = [
    ("spawn", Spawn),
    ("persona", Persona),
    ("boss", Boss),
]
WITH_BLOCK = "09_hostile_attributes_and_resist.json"
AT_BOUNDS = "10_stat_block_at_its_bounds.json"
NO_BOSS = "04_no_boss.json"
PERSONAS_AND_BOSS = "03_with_personas_and_rumors.json"
SIX: dict[str, JsonValue] = {"dex": 50, "str": 50, "wis": 50, "cha": 50, "con": 50, "lck": 50}

OUTSIDE_SCALE_FIXTURES = [
    ("18_spawn_attribute_above_scale.json", ("spawns", 0, "attributes", "str")),
    ("19_persona_attribute_below_scale.json", ("personas", 0, "attributes", "dex")),
]
OUTSIDE_RANGE_FIXTURES = [
    ("24_spawn_resist_above_range.json", ("spawns", 0, "resist", "heat")),
    ("25_boss_resist_below_range.json", ("boss", "resist", "heat")),
]


def _with_events(name: str) -> dict[str, JsonValue]:
    """A valid fixture in the serializer's shape: ``events`` is always emitted, so one lacking it gains ``[]``."""
    return {**doc_fixture("floor", "valid", name), "events": []}


def _carrier(definition: str) -> dict[str, JsonValue]:
    """One bare spawn, persona or boss from a valid fixture, deep-copied so a case cannot leak into the next."""
    document = _with_events(PERSONAS_AND_BOSS)
    plural = {"spawn": "spawns", "persona": "personas"}
    if definition == "boss":
        carrier = document["boss"]
    else:
        entries = document[plural[definition]]
        assert isinstance(entries, list)
        carrier = entries[0]
    assert isinstance(carrier, dict)
    return copy.deepcopy(carrier)


def _entries(document: JsonValue, key: str) -> list[dict[str, JsonValue]]:
    assert isinstance(document, dict)
    entries = document[key]
    assert isinstance(entries, list)
    return [entry for entry in entries if isinstance(entry, dict)]


def _refusal(name: str) -> list[tuple[str, tuple[int | str, ...]]]:
    """Every pydantic error a whole invalid fixture draws, as ``(type, loc)``."""
    with pytest.raises(ValidationError) as caught:
        Floor.model_validate(doc_fixture("floor", "invalid", name))
    return [(error["type"], tuple(error["loc"])) for error in caught.value.errors()]


@pytest.mark.parametrize(("definition", "model"), CARRIERS)
def test_the_schema_and_the_model_name_the_same_fields(
    definition: str, model: type[Spawn] | type[Persona] | type[Boss]
) -> None:
    schema = validate.load_schema("floor")["$defs"][definition]

    assert set(schema["properties"]) == set(model.model_fields), f"the schema and the model disagree on {definition}"
    assert set(schema["properties"]) >= STAT_BLOCK_FIELDS
    assert not STAT_BLOCK_FIELDS & set(schema["required"]), f"attributes and resist are optional on {definition}"
    assert not any(model.model_fields[field].is_required() for field in STAT_BLOCK_FIELDS)


def test_the_schema_and_the_model_name_the_same_six_attributes() -> None:
    block = validate.load_schema("floor")["$defs"]["attribute_block"]

    assert tuple(AttributeBlock.model_fields) == ATTRIBUTES, "the six are the credit engine's six, in its order"
    assert set(block["properties"]) == set(AttributeBlock.model_fields)
    assert set(block["required"]) == set(AttributeBlock.model_fields)
    assert block["additionalProperties"] is False


def test_the_schema_holds_the_oracle_constants() -> None:
    """The bounds live in three places; this ties the schema's copy to the oracle's (the matrix ties the game's)."""
    defs = validate.load_schema("floor")["$defs"]
    score = defs["attribute_score"]
    amount = defs["resist"]["additionalProperties"]

    assert score["type"] == "integer"
    assert (score["minimum"], score["maximum"]) == (ATTRIBUTE_SCALE_MIN, ATTRIBUTE_SCALE_MAX)
    assert amount["type"] == "number"
    assert (amount["minimum"], amount["maximum"]) == (RESIST_MIN, RESIST_MAX)


def test_resist_keys_are_the_damage_type_vocabulary() -> None:
    resist = validate.load_schema("floor")["$defs"]["resist"]
    ref = resist["propertyNames"]["$ref"]

    assert ref == "common.json#/$defs/damage_type"
    target = validate.load_schema("common")["$defs"]["damage_type"]["enum"]
    assert set(target) == {member.value for member in DamageType}


@pytest.mark.parametrize("name", [WITH_BLOCK, AT_BOUNDS])
def test_a_floor_carrying_blocks_is_valid_on_both_sides_and_round_trips(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", document) == document


def test_every_block_in_the_with_fixture_survives_intact() -> None:
    dumped = validate.round_trip("floor", doc_fixture("floor", "valid", WITH_BLOCK))

    hostile, oreni_spawn, vess_spawn = _entries(dumped, "spawns")
    oreni, vess = _entries(dumped, "personas")
    assert isinstance(dumped, dict)
    boss = dumped["boss"]
    assert isinstance(boss, dict)
    assert hostile["attributes"] == {"dex": 40, "str": 70, "wis": 30, "cha": 20, "con": 60, "lck": 50}
    assert hostile["resist"] == {"heat": 0.5, "chill": -0.5}
    assert oreni_spawn["resist"] == {"shock": 0.25}
    assert oreni["resist"] == {"chill": 0.25, "shock": -0.25}
    assert boss["attributes"] == {"dex": 60, "str": 90, "wis": 70, "cha": 50, "con": 85, "lck": 40}
    assert boss["resist"] == {"heat": 0.75, "chill": -0.25}
    assert not STAT_BLOCK_FIELDS & set(vess_spawn)
    assert not STAT_BLOCK_FIELDS & set(vess)


def test_a_spawn_without_the_block_dumps_without_it() -> None:
    document = doc_fixture("floor", "valid", NO_BOSS)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert all(not STAT_BLOCK_FIELDS & set(spawn) for spawn in _entries(dumped, "spawns"))


def test_a_persona_and_a_boss_without_the_block_dump_without_it() -> None:
    document = _with_events(PERSONAS_AND_BOSS)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert all(not STAT_BLOCK_FIELDS & set(persona) for persona in _entries(dumped, "personas"))
    assert isinstance(dumped, dict)
    boss = dumped["boss"]
    assert isinstance(boss, dict)
    assert not STAT_BLOCK_FIELDS & set(boss)


@pytest.mark.parametrize(("name", "loc"), OUTSIDE_SCALE_FIXTURES)
def test_an_attribute_off_the_scale_is_refused_with_its_own_code(name: str, loc: tuple[int | str, ...]) -> None:
    assert _refusal(name) == [(ATTRIBUTE_OUTSIDE_SCALE, loc)]
    assert ATTRIBUTE_OUTSIDE_SCALE == "attribute_outside_scale"


@pytest.mark.parametrize(("name", "loc"), OUTSIDE_RANGE_FIXTURES)
def test_a_resist_out_of_range_is_refused_with_its_own_code(name: str, loc: tuple[int | str, ...]) -> None:
    assert _refusal(name) == [(RESIST_OUTSIDE_RANGE, loc)]
    assert RESIST_OUTSIDE_RANGE == "resist_outside_range"


def test_the_two_codes_differ_and_an_unknown_resist_key_is_neither() -> None:
    [(unknown_type, unknown_loc)] = _refusal("26_persona_resist_unknown_type.json")

    assert ATTRIBUTE_OUTSIDE_SCALE != RESIST_OUTSIDE_RANGE
    assert unknown_type == "enum"
    assert unknown_type not in {ATTRIBUTE_OUTSIDE_SCALE, RESIST_OUTSIDE_RANGE}
    assert unknown_loc[:3] == ("personas", 0, "resist")


@pytest.mark.parametrize(
    ("name", "expected_type"),
    [
        ("20_boss_attribute_not_whole.json", "int_from_float"),
        ("21_spawn_attributes_missing_a_key.json", "missing"),
        ("23_spawn_attribute_unknown_key.json", "extra_forbidden"),
    ],
)
def test_a_malformed_block_is_refused_as_a_shape_error_not_a_scale_error(name: str, expected_type: str) -> None:
    [(error_type, _loc)] = _refusal(name)

    assert error_type == expected_type


@pytest.mark.parametrize(("definition", "model"), CARRIERS)
@pytest.mark.parametrize("field", sorted(STAT_BLOCK_FIELDS))
def test_an_explicit_null_block_is_refused(
    definition: str, model: type[Spawn] | type[Persona] | type[Boss], field: str
) -> None:
    """Pydantic would accept a null into ``X | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="omitted, not null"):
        model.model_validate({**_carrier(definition), field: None})


@pytest.mark.parametrize("name", ["22_spawn_attributes_null.json", "27_spawn_resist_null.json"])
def test_a_null_fixture_is_refused_on_both_sides_naming_the_rule(name: str) -> None:
    check = validate.check_document("floor", doc_fixture("floor", "invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"
    assert check.detail is not None
    assert "omitted, not null" in check.detail


@pytest.mark.parametrize("damage_type", [member.value for member in DamageType])
def test_every_damage_type_is_a_legal_resist_key(damage_type: str) -> None:
    """``dark`` and ``light`` included: reserved binds what A2 derives, not what the contract accepts."""
    for definition, model in CARRIERS:
        carrier = model.model_validate({**_carrier(definition), "resist": {damage_type: -0.5}})
        assert carrier.resist == {DamageType(damage_type): -0.5}


@pytest.mark.parametrize("value", [ATTRIBUTE_SCALE_MIN, ATTRIBUTE_SCALE_MAX])
def test_an_attribute_at_either_end_of_the_scale_is_accepted(value: int) -> None:
    block = AttributeBlock.model_validate({**SIX, "lck": value})

    assert block.lck == value


@pytest.mark.parametrize("value", [RESIST_MIN, 0.0, RESIST_MAX])
def test_a_resist_at_either_end_of_the_range_is_accepted(value: float) -> None:
    spawn = Spawn.model_validate({**_carrier("spawn"), "resist": {"heat": value}})

    assert spawn.resist == {DamageType.HEAT: value}


def test_a_nan_resist_is_refused_as_out_of_range() -> None:
    """JSON cannot carry NaN, but a Python caller can; the range is written so NaN fails it."""
    with pytest.raises(ValidationError) as caught:
        Spawn.model_validate({**_carrier("spawn"), "resist": {"heat": math.nan}})

    assert [error["type"] for error in caught.value.errors()] == [RESIST_OUTSIDE_RANGE]


def test_an_empty_resist_map_is_kept() -> None:
    spawn = Spawn.model_validate({**_carrier("spawn"), "resist": {}})

    assert spawn.resist == {}
    assert spawn.model_dump(mode="json")["resist"] == {}


def test_blocks_survive_the_dump_and_revalidate_writers_use() -> None:
    """The persona-text job, the floor-name job and the backfill each re-validate ``model_dump() | {...}``.

    ``generation_job_service._apply`` and ``backfill_service`` run the persona
    shape, ``generation_job_service._apply_name`` the floor shape; a
    Python-mode dump keeps ``DamageType`` members as keys, and they must
    validate again, or a job would refuse or strip a block A2 wrote.
    """
    floor = Floor.model_validate(doc_fixture("floor", "valid", WITH_BLOCK))
    persona = floor.personas[0]
    assert persona.attributes is not None
    assert persona.resist is not None

    rewritten = Persona.model_validate(persona.model_dump() | {"text": "A new line."})
    replacement = Persona.model_validate(persona.model_dump() | {"text": "A replacement's line."})
    named = Floor.model_validate(floor.model_dump() | {"name": "The Floor of Lamps"})

    for revalidated in (rewritten, replacement):
        assert revalidated.attributes == persona.attributes
        assert revalidated.resist == persona.resist
    assert named.spawns == floor.spawns
    assert named.personas == floor.personas
    assert named.boss == floor.boss
