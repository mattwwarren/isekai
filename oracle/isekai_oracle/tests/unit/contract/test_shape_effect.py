"""The ``shape`` effect: a typed change to a floor's terrain that rides a verb (RFC 0012 proposal, S4).

A shape carries five keys beside its ``form``: the ``verb`` it rides, the
``damage_type`` the written cells carry (required and never null, reserved
``dark`` and ``light`` included), a ``radius`` of 1 to 12 tiles, an
``intensity`` of 1 to 100 on the world scale and a ``duration_ticks`` of 700 to
14000. It carries no ``when`` and adds no verb and no ``verb.shape.*`` target.

Each bound is refused with its own pydantic error type at the full ``loc`` of
the offending key, so a caller tells the three apart without reading the
message. The effects union is plain, and ``aura_effect.radius`` shares a key
name with a shape's, so an invalid aura, chain or convert document must draw no
shape code at all. These sit beside ``test_fixtures.py``'s sweep, which proves
only that the schema and the models agree on each fixture's verdict.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, TypeAdapter, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import (
    TARGET_PATHS,
    WORLD_INTENSITY_MIN,
    WORLD_SCALE_MAX,
    WORLD_SCALE_MIN,
    DamageType,
    EffectForm,
    Verb,
)
from isekai_oracle.contract.effect import (
    SHAPE_DURATION_OUTSIDE_RANGE,
    SHAPE_DURATION_TICKS_MAX,
    SHAPE_DURATION_TICKS_MIN,
    SHAPE_ERROR_TYPES,
    SHAPE_INTENSITY_OUTSIDE_SCALE,
    SHAPE_RADIUS_MAX,
    SHAPE_RADIUS_MIN,
    SHAPE_RADIUS_OUTSIDE_RANGE,
    Effect,
    ShapeEffect,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.helpers.effects import (
    AURA_DEFAULTS,
    CHAIN_DEFAULTS,
    CONVERT_DEFAULTS,
    SHAPE_DEFAULTS,
    make_shape,
)

SHAPE_FIELDS = {"form", "verb", "damage_type", "radius", "intensity", "duration_ticks"}
VALID_SHAPES = [
    "13_shape_at_lower_bounds.json",
    "14_shape_at_upper_bounds.json",
    "15_shape_shock.json",
    "16_shape_dark_reserved.json",
    "17_shape_light_reserved.json",
]
CODED_FIXTURES = [
    ("09_shape_radius_above_clamp.json", SHAPE_RADIUS_OUTSIDE_RANGE, ("radius",)),
    ("10_shape_radius_below_clamp.json", SHAPE_RADIUS_OUTSIDE_RANGE, ("radius",)),
    ("11_shape_intensity_above_scale.json", SHAPE_INTENSITY_OUTSIDE_SCALE, ("intensity",)),
    ("12_shape_intensity_zero.json", SHAPE_INTENSITY_OUTSIDE_SCALE, ("intensity",)),
    ("13_shape_duration_above_clamp.json", SHAPE_DURATION_OUTSIDE_RANGE, ("duration_ticks",)),
    ("14_shape_duration_below_clamp.json", SHAPE_DURATION_OUTSIDE_RANGE, ("duration_ticks",)),
]
INTEGER_FIELDS = ["radius", "intensity", "duration_ticks"]
SHAPE_OUT_OF_RANGE: dict[str, JsonValue] = {"radius": 100, "intensity": 0, "duration_ticks": 1}
"""Every shape bound broken at once, carried by a document of another form."""

_EFFECT = TypeAdapter(Effect)


def _shape_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("effect")["$defs"]["shape_effect"]
    return schema


def _error_types(document: dict[str, JsonValue]) -> set[str]:
    with pytest.raises(ValidationError) as caught:
        _EFFECT.validate_python(document)
    return {error["type"] for error in caught.value.errors()}


def test_the_schema_and_the_model_name_the_same_fields() -> None:
    schema = _shape_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert set(properties) == set(ShapeEffect.model_fields) == SHAPE_FIELDS
    assert set(required) == SHAPE_FIELDS, "every key is required, damage_type included"
    assert schema["additionalProperties"] is False
    assert list(ShapeEffect.model_fields)[0] == "form", "form first, so a field check can see whether it held"


def test_shape_is_the_fifth_effect_form() -> None:
    effect = validate.load_schema("effect")
    common = validate.load_schema("common")["$defs"]

    assert {"$ref": "#/$defs/shape_effect"} in effect["oneOf"]
    assert len(effect["oneOf"]) == 5
    assert "shape" in common["effect_form"]["enum"]
    assert EffectForm.SHAPE == "shape"


def test_the_schema_holds_the_oracle_constants() -> None:
    """The bounds live in three places; this ties the schema's copy to the oracle's (the matrix ties the game's)."""
    defs = validate.load_schema("effect")["$defs"]
    common = validate.load_schema("common")["$defs"]
    radius = defs["shape_radius_tiles"]
    duration = defs["shape_duration_ticks"]
    scale = common["world_scale"]
    intensity = common["world_intensity"]

    assert (radius["type"], radius["minimum"], radius["maximum"]) == ("integer", 1, 12)
    assert (SHAPE_RADIUS_MIN, SHAPE_RADIUS_MAX) == (1, 12)
    assert (duration["type"], duration["minimum"], duration["maximum"]) == ("integer", 700, 14000)
    assert (SHAPE_DURATION_TICKS_MIN, SHAPE_DURATION_TICKS_MAX) == (700, 14000)
    assert (scale["type"], scale["minimum"], scale["maximum"]) == ("integer", 0, 100)
    assert (WORLD_SCALE_MIN, WORLD_SCALE_MAX) == (0, 100)
    assert intensity["allOf"] == [{"$ref": "#/$defs/world_scale"}, {"minimum": 1}]
    assert WORLD_INTENSITY_MIN == 1


@pytest.mark.parametrize(
    ("field", "ref"),
    [
        ("verb", "common.json#/$defs/verb"),
        ("damage_type", "common.json#/$defs/damage_type"),
        ("intensity", "common.json#/$defs/world_intensity"),
        ("radius", "#/$defs/shape_radius_tiles"),
        ("duration_ticks", "#/$defs/shape_duration_ticks"),
    ],
)
def test_each_property_points_at_its_one_definition(field: str, ref: str) -> None:
    properties = _shape_schema()["properties"]
    assert isinstance(properties, dict)
    definition = properties[field]
    assert isinstance(definition, dict)

    assert definition["$ref"] == ref


@pytest.mark.parametrize(("name", "code", "loc"), CODED_FIXTURES)
def test_a_bound_broken_is_refused_with_its_own_code(name: str, code: str, loc: tuple[int | str, ...]) -> None:
    assert refusal(ShapeEffect, "effect", name) == [(code, loc)]


def test_the_three_codes_are_distinct_and_are_the_shape_error_types() -> None:
    assert SHAPE_RADIUS_OUTSIDE_RANGE == "shape_radius_outside_range"
    assert SHAPE_DURATION_OUTSIDE_RANGE == "shape_duration_outside_range"
    assert SHAPE_INTENSITY_OUTSIDE_SCALE == "shape_intensity_outside_scale"
    assert SHAPE_ERROR_TYPES == {
        SHAPE_RADIUS_OUTSIDE_RANGE,
        SHAPE_DURATION_OUTSIDE_RANGE,
        SHAPE_INTENSITY_OUTSIDE_SCALE,
    }
    assert {code for _name, code, _loc in CODED_FIXTURES} == SHAPE_ERROR_TYPES


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("radius", SHAPE_RADIUS_MIN),
        ("radius", SHAPE_RADIUS_MAX),
        ("intensity", WORLD_INTENSITY_MIN),
        ("intensity", WORLD_SCALE_MAX),
        ("duration_ticks", SHAPE_DURATION_TICKS_MIN),
        ("duration_ticks", SHAPE_DURATION_TICKS_MAX),
    ],
)
def test_a_value_at_either_end_of_its_range_is_accepted(field: str, value: int) -> None:
    assert getattr(make_shape(**{field: value}), field) == value


def test_a_refusal_message_names_only_the_value_and_the_bounds() -> None:
    with pytest.raises(ValidationError) as caught:
        make_shape(radius=13)

    (error,) = caught.value.errors()
    assert error["msg"] == "shape radius 13 is outside the 1..12 tile range"


@pytest.mark.parametrize("field", INTEGER_FIELDS)
@pytest.mark.parametrize("value", [True, "5", 5.0], ids=["bool", "string", "float"])
def test_an_integer_field_is_strict(field: str, value: JsonValue) -> None:
    """Lax pydantic would take each of these; the schema takes none but ``5.0``, and the oracle writes none."""
    with pytest.raises(ValidationError) as caught:
        make_shape(**{field: value})

    assert [error["type"] for error in caught.value.errors()] == ["int_type"]


@pytest.mark.parametrize("field", INTEGER_FIELDS)
@pytest.mark.parametrize("value", [True, "5"], ids=["bool", "string"])
def test_the_schema_refuses_a_bool_or_a_string_too(field: str, value: JsonValue) -> None:
    check = validate.check_document("effect", {**SHAPE_DEFAULTS, "form": "shape", field: value})

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_a_null_damage_type_is_refused_naming_the_rule() -> None:
    with pytest.raises(ValidationError, match="never null"):
        make_shape(damage_type=None)


def test_an_unknown_damage_type_is_refused_as_an_enum_error() -> None:
    assert refusal(ShapeEffect, "effect", "15_shape_unknown_damage_type.json") == [("enum", ("damage_type",))]


@pytest.mark.parametrize("damage_type", [member.value for member in DamageType])
def test_every_damage_type_is_accepted(damage_type: str) -> None:
    """``dark`` and ``light`` included: reserved binds what a later ticket derives, not what the contract accepts."""
    assert make_shape(damage_type=damage_type).damage_type == DamageType(damage_type)
    check = validate.check_document("effect", {**SHAPE_DEFAULTS, "form": "shape", "damage_type": damage_type})
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_a_shape_without_a_verb_is_refused() -> None:
    assert refusal(ShapeEffect, "effect", "17_shape_missing_verb.json") == [("missing", ("verb",))]


def test_a_shape_carrying_a_when_is_refused() -> None:
    assert refusal(ShapeEffect, "effect", "18_shape_extra_key.json") == [("extra_forbidden", ("when",))]


def test_a_shape_adds_no_verb_and_no_target() -> None:
    assert "shape" not in {verb.value for verb in Verb}
    assert not [path for path in TARGET_PATHS if path.startswith("verb.shape.")]


@pytest.mark.parametrize(
    "document",
    [
        {**AURA_DEFAULTS, "form": "aura", "when": "soon", **SHAPE_OUT_OF_RANGE},
        {**AURA_DEFAULTS, "form": "aura", "radius": 100, "disposition_delta": "far"},
        {**CHAIN_DEFAULTS, "form": "chain", **SHAPE_OUT_OF_RANGE},
        {**CONVERT_DEFAULTS, "form": "convert", **SHAPE_OUT_OF_RANGE},
    ],
    ids=["aura-carrying-shape-keys", "aura", "chain", "convert"],
)
def test_an_invalid_document_of_another_form_draws_no_shape_code(document: dict[str, JsonValue]) -> None:
    """The plain union validates every member, so a shape check runs only once ``form`` said shape."""
    types = _error_types(document)

    assert types
    assert not types & SHAPE_ERROR_TYPES


def test_an_aura_carrying_shape_keys_draws_no_shape_code() -> None:
    assert not _error_types(doc_fixture("effect", "invalid", "19_shape_form_mismatch.json")) & SHAPE_ERROR_TYPES


@pytest.mark.parametrize("name", VALID_SHAPES)
def test_a_valid_shape_is_valid_on_both_sides_and_round_trips(name: str) -> None:
    document = doc_fixture("effect", "valid", name)

    check = validate.check_document("effect", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert isinstance(_EFFECT.validate_python(document), ShapeEffect)
    assert validate.round_trip("effect", document) == document
