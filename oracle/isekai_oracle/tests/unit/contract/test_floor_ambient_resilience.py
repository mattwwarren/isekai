"""A floor may carry a standing ``ambient`` and a ``resilience`` (RFC 0012 proposal, S4).

``ambient`` is ``damage_type`` and ``intensity`` together: a type from the
closed five, reserved ``dark`` and ``light`` included, and a whole number from
1 to 100 on the world scale. ``resilience`` is one whole number from 0 to 100 on
the same scale, not a per-type map, and 0 is legal. Each is optional, the two
are independent, and neither is ever null, so a floor without them dumps
exactly as it did before they existed. Nothing generates either yet.

An intensity off its scale and a resilience off its scale are refused with two
distinct pydantic error types, ``ambient_intensity_outside_scale`` and
``resilience_outside_scale``, at the full ``loc`` of the offending key. These
are raised in ``contract/floor.py`` only, the S2 precedent: a Skill cannot carry
a floor, so the skill validator has nothing to map. These sit beside
``test_fixtures.py``'s sweep, which proves only that the schema and the models
agree on each fixture's verdict, not which error a refusal raised.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import WORLD_INTENSITY_MIN, WORLD_SCALE_MAX, WORLD_SCALE_MIN, DamageType
from isekai_oracle.contract.floor import (
    AMBIENT_INTENSITY_OUTSIDE_SCALE,
    RESILIENCE_OUTSIDE_SCALE,
    Ambient,
    Floor,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.unit.contract.test_floor_stat_block import _with_events

WORLD_BLOCK_FIELDS = {"ambient", "resilience"}
AMBIENT_FIELDS = {"damage_type", "intensity"}
BOTH = "11_ambient_and_resilience.json"
AMBIENT_ONLY = "12_ambient_only.json"
RESILIENCE_ONLY = "13_resilience_only.json"
AT_UPPER_BOUNDS = "14_ambient_and_resilience_at_upper_bounds.json"
NO_BOSS = "04_no_boss.json"
VALID = [BOTH, AMBIENT_ONLY, RESILIENCE_ONLY, AT_UPPER_BOUNDS]
AMBIENT: dict[str, JsonValue] = {"damage_type": "shock", "intensity": 40}

CODED_FIXTURES = [
    ("33_ambient_intensity_above_scale.json", AMBIENT_INTENSITY_OUTSIDE_SCALE, ("ambient", "intensity")),
    ("34_ambient_intensity_zero.json", AMBIENT_INTENSITY_OUTSIDE_SCALE, ("ambient", "intensity")),
    ("35_resilience_above_scale.json", RESILIENCE_OUTSIDE_SCALE, ("resilience",)),
    ("36_resilience_negative.json", RESILIENCE_OUTSIDE_SCALE, ("resilience",)),
]
SHAPE_ERROR_FIXTURES = [
    ("30_ambient_missing_intensity.json", "missing", ("ambient", "intensity")),
    ("31_ambient_missing_damage_type.json", "missing", ("ambient", "damage_type")),
    ("32_ambient_unknown_damage_type.json", "enum", ("ambient", "damage_type")),
    ("38_ambient_unknown_key.json", "extra_forbidden", ("ambient", "radius")),
    ("39_resilience_not_whole.json", "int_type", ("resilience",)),
]


def _floor(**blocks: JsonValue) -> dict[str, JsonValue]:
    """The no-boss floor with the given world blocks laid over it."""
    return {**_with_events(NO_BOSS), **blocks}


def test_the_schema_and_the_model_name_the_same_fields() -> None:
    schema = validate.load_schema("floor")
    ambient = schema["$defs"]["ambient"]

    assert set(schema["properties"]) == set(Floor.model_fields)
    assert set(schema["properties"]) >= WORLD_BLOCK_FIELDS
    assert not WORLD_BLOCK_FIELDS & set(schema["required"]), "ambient and resilience are optional"
    assert not any(Floor.model_fields[field].is_required() for field in WORLD_BLOCK_FIELDS)
    assert set(ambient["properties"]) == set(Ambient.model_fields) == AMBIENT_FIELDS
    assert set(ambient["required"]) == AMBIENT_FIELDS, "both keys together"
    assert ambient["additionalProperties"] is False


def test_the_schema_holds_the_oracle_constants() -> None:
    """The bounds live in three places; this ties the schema's copy to the oracle's (the matrix ties the game's)."""
    floor = validate.load_schema("floor")
    common = validate.load_schema("common")["$defs"]
    ambient = floor["$defs"]["ambient"]["properties"]

    assert floor["properties"]["ambient"]["$ref"] == "#/$defs/ambient"
    assert floor["properties"]["resilience"]["$ref"] == "common.json#/$defs/world_scale"
    assert ambient["damage_type"]["$ref"] == "common.json#/$defs/damage_type"
    assert ambient["intensity"]["$ref"] == "common.json#/$defs/world_intensity"
    assert (common["world_scale"]["minimum"], common["world_scale"]["maximum"]) == (WORLD_SCALE_MIN, WORLD_SCALE_MAX)
    assert common["world_intensity"]["allOf"][1] == {"minimum": WORLD_INTENSITY_MIN}
    assert (WORLD_SCALE_MIN, WORLD_INTENSITY_MIN, WORLD_SCALE_MAX) == (0, 1, 100)


@pytest.mark.parametrize(("name", "code", "loc"), CODED_FIXTURES)
def test_a_value_off_its_scale_is_refused_with_its_own_code(name: str, code: str, loc: tuple[int | str, ...]) -> None:
    assert refusal(Floor, "floor", name) == [(code, loc)]


def test_the_two_codes_differ() -> None:
    assert AMBIENT_INTENSITY_OUTSIDE_SCALE == "ambient_intensity_outside_scale"
    assert RESILIENCE_OUTSIDE_SCALE == "resilience_outside_scale"
    assert AMBIENT_INTENSITY_OUTSIDE_SCALE != RESILIENCE_OUTSIDE_SCALE


@pytest.mark.parametrize(("name", "expected_type", "loc"), SHAPE_ERROR_FIXTURES)
def test_a_malformed_block_is_refused_as_a_shape_error_not_a_scale_error(
    name: str, expected_type: str, loc: tuple[int | str, ...]
) -> None:
    assert refusal(Floor, "floor", name) == [(expected_type, loc)]


def test_an_empty_ambient_is_refused_for_both_missing_keys() -> None:
    assert sorted(refusal(Floor, "floor", "37_ambient_empty_object.json")) == [
        ("missing", ("ambient", "damage_type")),
        ("missing", ("ambient", "intensity")),
    ]


@pytest.mark.parametrize("field", sorted(WORLD_BLOCK_FIELDS))
def test_an_explicit_null_is_refused_naming_the_rule(field: str) -> None:
    """Pydantic would accept a null into ``X | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="omitted, not null"):
        Floor.model_validate(_floor(**{field: None}))


@pytest.mark.parametrize("name", ["28_ambient_null.json", "29_resilience_null.json"])
def test_a_null_fixture_is_refused_on_both_sides_naming_the_rule(name: str) -> None:
    check = validate.check_document("floor", doc_fixture("floor", "invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"
    assert check.detail is not None
    assert "omitted, not null" in check.detail


@pytest.mark.parametrize("name", VALID)
def test_a_floor_carrying_the_blocks_is_valid_on_both_sides_and_round_trips(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", document) == document


def test_a_zero_resilience_is_kept_on_the_dump() -> None:
    """The serializer drops only ``None``, so 0 is present on the wire, not mistaken for absent."""
    dumped = validate.round_trip("floor", doc_fixture("floor", "valid", RESILIENCE_ONLY))

    assert isinstance(dumped, dict)
    assert dumped["resilience"] == 0
    assert "ambient" not in dumped


def test_a_floor_without_the_blocks_dumps_without_them() -> None:
    document = _with_events(NO_BOSS)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert isinstance(dumped, dict)
    assert not WORLD_BLOCK_FIELDS & set(dumped)


@pytest.mark.parametrize("damage_type", [member.value for member in DamageType])
def test_every_damage_type_is_a_legal_ambient_type(damage_type: str) -> None:
    """``dark`` and ``light`` included, as a ``resist`` key is."""
    floor = Floor.model_validate(_floor(ambient={"damage_type": damage_type, "intensity": 40}))

    assert floor.ambient == Ambient(damage_type=DamageType(damage_type), intensity=40)
    check = validate.check_document("floor", _floor(ambient={"damage_type": damage_type, "intensity": 40}))
    assert check.schema_valid, check.detail


@pytest.mark.parametrize(
    "blocks",
    [
        {"ambient": {**AMBIENT, "intensity": WORLD_INTENSITY_MIN}},
        {"ambient": {**AMBIENT, "intensity": WORLD_SCALE_MAX}},
        {"resilience": WORLD_SCALE_MIN},
        {"resilience": WORLD_SCALE_MAX},
    ],
    ids=["intensity-min", "intensity-max", "resilience-min", "resilience-max"],
)
def test_a_value_at_either_end_of_its_scale_is_accepted(blocks: dict[str, JsonValue]) -> None:
    check = validate.check_document("floor", _floor(**blocks))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize(
    "blocks",
    [
        {"ambient": {**AMBIENT, "intensity": True}},
        {"ambient": {**AMBIENT, "intensity": "40"}},
        {"resilience": True},
        {"resilience": "60"},
    ],
    ids=["intensity-bool", "intensity-string", "resilience-bool", "resilience-string"],
)
def test_an_integer_that_is_not_an_integer_is_refused_by_both_validators(blocks: dict[str, JsonValue]) -> None:
    """Strict on the model, so the schema, the model and the game agree on a bool or a numeric string."""
    check = validate.check_document("floor", _floor(**blocks))

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_the_blocks_survive_the_dump_and_revalidate_writers_use() -> None:
    """``generation_job_service._apply_name`` re-validates ``model_dump() | {"name": ...}``; a 0 must survive it."""
    floor = Floor.model_validate(doc_fixture("floor", "valid", BOTH))
    resilient = Floor.model_validate(doc_fixture("floor", "valid", RESILIENCE_ONLY))

    named = Floor.model_validate(floor.model_dump() | {"name": "The Floor of Lamps"})
    named_zero = Floor.model_validate(resilient.model_dump() | {"name": "The Floor of Lamps"})

    assert named.ambient == floor.ambient
    assert named.resilience == floor.resilience == 60
    assert named_zero.resilience == 0
    assert named_zero.ambient is None
