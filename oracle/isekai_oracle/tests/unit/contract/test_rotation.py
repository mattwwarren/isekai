"""The rotation grammar: the only vocabulary a turn of the wheel may use to grow the stair (RFC 0010 S1).

A reply is ``{"moves": [...]}``: each move an enumerated ``op`` with clamped
parameters, and anything outside the grammar refuses the whole reply. Three ops
ship, ``roster_mix``, ``add_standing`` and ``lean`` (D-LEAN in
ARCHITECTURE.md); five candidates are refused by name.
``shift`` and the move ``floor`` are typed strictly on the model side, because
``validate.check_document`` validates in lax mode and a lax ``float`` would take
the string ``"0.1"`` that the schema and the game both refuse.
"""

from __future__ import annotations

import copy
from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN
from isekai_oracle.contract.rotation import (
    LEAN_INTENSITY_MAX,
    LEAN_INTENSITY_MIN,
    LEAN_RESILIENCE_MAX,
    LEAN_RESILIENCE_MIN,
    ROSTER_SHIFT_LIMIT,
    AddStanding,
    Answer,
    Lean,
    RosterMix,
    Rotation,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture

OPS = {"roster_mix", "add_standing", "lean", "answer"}
LEAN_TAG = "RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md"
LEAN: dict[str, JsonValue] = {
    "op": "lean",
    "floor": 2,
    "ambient": {"damage_type": "heat", "intensity": 20},
    "resilience": 30,
}
SHIFT_DESCRIPTION = (
    "Positive shifts the floor's roster toward hostile; negative toward standing. "
    "The unit is a fraction of the roster."
)
REFUSED_OPS = (
    "(1) extra rooms",
    "(2) a changed respawn timer",
    "(3) a new floor event",
    "(4) a second stair",
    "(5) a named boss lineage",
)
ACCEPTANCE_FIXTURE = "04_both_ops_inside_clamp.json"
INVALID_DETAILS = {
    "01_shift_above_clamp.json": "less than or equal to 0.25",
    "02_shift_below_clamp.json": "greater than or equal to -0.25",
    "03_op_outside_the_enum.json": "does not match any of the expected tags",
    "04_op_missing.json": "Unable to extract tag using discriminator 'op'",
    "05_extra_property_on_move.json": "Extra inputs are not permitted",
    "06_extra_top_level_property.json": "Extra inputs are not permitted",
    "07_moves_missing.json": "'moves' is a required property",
    "08_roster_mix_missing_shift.json": "Field required",
    "09_add_standing_missing_lineage.json": "Field required",
    "10_add_standing_lineage_too_long.json": "at most 40 characters",
    "11_add_standing_lineage_empty.json": "at least 1 character",
    "12_negative_floor.json": "greater than or equal to 0",
    "13_shift_not_a_number.json": "Input should be a valid number",
    "14_lean_ambient_type_outside_vocabulary.json": "Input should be 'heat', 'chill', 'shock', 'dark' or 'light'",
    "15_lean_intensity_above_clamp.json": "less than or equal to 40",
    "16_lean_intensity_below_clamp.json": "greater than or equal to 1",
    "17_lean_resilience_above_clamp.json": "less than or equal to 70",
    "18_lean_resilience_below_clamp.json": "greater than or equal to 0",
    "19_lean_with_neither_field.json": "needs ambient or resilience",
    "20_lean_ambient_partial.json": "Field required",
    "21_lean_ambient_extra_key.json": "Extra inputs are not permitted",
    "22_lean_resilience_null.json": "must be omitted, not null",
    "23_lean_intensity_not_a_whole_number.json": "Input should be a valid integer",
    "24_answer_strength_above_clamp.json": "less than or equal to 3",
    "25_answer_strength_below_clamp.json": "greater than or equal to 1",
    "26_answer_strength_not_a_whole_number.json": "Input should be a valid integer",
    "27_answer_verb_outside_the_thirteen.json": "Input should be 'dodge', 'strike'",
    "28_answer_attribute_outside_the_six.json": "Input should be 'dex', 'str'",
    "29_answer_damage_type_outside_vocabulary.json": "Input should be 'heat', 'chill', 'shock', 'dark' or 'light'",
    "30_answer_damage_type_null.json": "must be omitted, not null",
    "31_answer_missing_strength.json": "Field required",
    "32_answer_carries_a_floor.json": "Extra inputs are not permitted",
}


def _with_first_move(**fields: JsonValue) -> dict[str, JsonValue]:
    """Fixture 04 with its first move (a roster_mix) edited, so a case changes exactly one field."""
    document = copy.deepcopy(doc_fixture("rotation", "valid", ACCEPTANCE_FIXTURE))
    moves = document["moves"]
    assert isinstance(moves, list)
    first = moves[0]
    assert isinstance(first, dict)
    first.update(fields)
    return document


def test_the_schema_ops_equal_the_model_ops() -> None:
    defs = validate.load_schema("rotation")["$defs"]
    schema_ops = {
        definition["properties"]["op"]["const"]
        for definition in defs.values()
        if "op" in definition.get("properties", {})
    }
    model_ops = {get_args(model.model_fields["op"].annotation)[0] for model in (RosterMix, AddStanding, Lean, Answer)}

    assert schema_ops == model_ops == OPS


def test_every_shape_is_closed() -> None:
    schema = validate.load_schema("rotation")

    assert schema["additionalProperties"] is False
    assert schema["required"] == ["moves"]
    for name, definition in schema["$defs"].items():
        if definition.get("type") == "object":
            assert definition["additionalProperties"] is False, f"{name} is not closed"


def test_the_shift_description_states_the_sign() -> None:
    shift = validate.load_schema("rotation")["$defs"]["roster_mix"]["properties"]["shift"]

    assert shift["description"] == SHIFT_DESCRIPTION


@pytest.mark.parametrize("phrase", ["point pool", "head-count", "never to a stored floor"])
def test_the_roster_mix_description_names_both_targets(phrase: str) -> None:
    assert phrase in validate.load_schema("rotation")["$defs"]["roster_mix"]["description"]


@pytest.mark.parametrize("phrase", REFUSED_OPS)
def test_the_description_names_each_refused_op(phrase: str) -> None:
    assert phrase in validate.load_schema("rotation")["description"]


def test_the_clamp_is_a_quarter_either_way() -> None:
    shift = validate.load_schema("rotation")["$defs"]["roster_mix"]["properties"]["shift"]

    assert shift["maximum"] == ROSTER_SHIFT_LIMIT
    assert shift["minimum"] == -ROSTER_SHIFT_LIMIT


def test_one_roster_mix_and_one_add_standing_validate_together() -> None:
    rotation = Rotation.model_validate(doc_fixture("rotation", "valid", ACCEPTANCE_FIXTURE))

    assert [move.op for move in rotation.moves] == ["roster_mix", "add_standing"]
    check = validate.check_document("rotation", doc_fixture("rotation", "valid", ACCEPTANCE_FIXTURE))
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("shift", [ROSTER_SHIFT_LIMIT, -ROSTER_SHIFT_LIMIT])
def test_the_clamp_edges_are_inclusive(shift: float) -> None:
    check = validate.check_document("rotation", _with_first_move(shift=shift))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("shift", [0.26, -0.26])
def test_a_shift_past_the_clamp_is_refused_on_both_sides(shift: float) -> None:
    check = validate.check_document("rotation", _with_first_move(shift=shift))

    assert not check.schema_valid
    assert not check.pydantic_valid


@pytest.mark.parametrize("value", ["0.1", True], ids=["string", "boolean"])
def test_a_shift_that_is_not_a_number_is_refused_on_both_sides(value: JsonValue) -> None:
    check = validate.check_document("rotation", _with_first_move(shift=value))

    assert not check.schema_valid, f"the schema accepted shift {value!r}"
    assert not check.pydantic_valid, f"the model accepted shift {value!r}"


def test_an_integer_shift_is_accepted_on_both_sides() -> None:
    check = validate.check_document("rotation", _with_first_move(shift=0))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("value", ["1", True], ids=["string", "boolean"])
def test_a_floor_that_is_not_an_integer_is_refused_on_both_sides(value: JsonValue) -> None:
    check = validate.check_document("rotation", _with_first_move(floor=value))

    assert not check.schema_valid, f"the schema accepted floor {value!r}"
    assert not check.pydantic_valid, f"the model accepted floor {value!r}"


def test_an_integral_float_floor_is_where_the_validators_part() -> None:
    """Recorded, not endorsed (plan A7): the schema's ``integer`` takes ``1.0``; the strict model does not.

    No fixture carries a ``1.0`` floor and the oracle's own writers emit ints, so
    no gate disagrees today. Which side moves, if one ever must, is A5's call.
    """
    check = validate.check_document("rotation", _with_first_move(floor=1.0))

    assert check.schema_valid, check.detail
    assert not check.pydantic_valid


def test_a_lineage_is_bounded_the_way_a_personas_name_is() -> None:
    at_limit: dict[str, JsonValue] = {"op": "add_standing", "floor": 4, "lineage": "L" * PERSONA_NAME_MAX_LEN}
    over: dict[str, JsonValue] = {**at_limit, "lineage": "L" * (PERSONA_NAME_MAX_LEN + 1)}

    assert validate.check_document("rotation", {"moves": [at_limit]}).pydantic_valid
    assert validate.check_document("rotation", {"moves": [at_limit]}).schema_valid
    over_check = validate.check_document("rotation", {"moves": [over]})
    assert not over_check.schema_valid
    assert not over_check.pydantic_valid
    with pytest.raises(ValidationError, match="at most 40 characters"):
        AddStanding.model_validate(over)


@pytest.mark.parametrize("name", sorted(INVALID_DETAILS))
def test_each_invalid_fixture_is_refused_on_both_sides_for_its_reason(name: str) -> None:
    check = validate.check_document("rotation", doc_fixture("rotation", "invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"
    assert check.detail is not None
    assert INVALID_DETAILS[name] in check.detail, check.detail


def test_every_invalid_fixture_has_a_stated_reason_here() -> None:
    assert {path.name for path in validate.iter_fixtures("rotation", "invalid")} == set(INVALID_DETAILS)


def _lean(**fields: JsonValue) -> dict[str, JsonValue]:
    """A one-lean rotation with ``fields`` laid over ``LEAN``; a ``None`` value is written as an explicit null."""
    return {"moves": [{**LEAN, **fields}]}


def _without(key: str) -> dict[str, JsonValue]:
    return {"moves": [{name: value for name, value in LEAN.items() if name != key}]}


class TestTheLean:
    """D-LEAN (ARCHITECTURE.md): a later floor's standing ambient and resilience."""

    def test_the_description_names_three_ops_and_the_proposal(self) -> None:
        description = validate.load_schema("rotation")["description"]

        assert "Three ops ship" in description
        assert "Two ops ship" not in description
        assert LEAN_TAG in description

    def test_the_lean_defs_carry_the_proposal_tag(self) -> None:
        defs = validate.load_schema("rotation")["$defs"]

        assert LEAN_TAG in defs["lean"]["description"]
        assert LEAN_TAG in defs["lean_ambient"]["description"]

    def test_the_intensity_constants_are_the_schemas(self) -> None:
        intensity = validate.load_schema("rotation")["$defs"]["lean_ambient"]["properties"]["intensity"]

        assert (intensity["minimum"], intensity["maximum"]) == (LEAN_INTENSITY_MIN, LEAN_INTENSITY_MAX)
        assert intensity["type"] == "integer"

    def test_the_resilience_constants_are_the_schemas(self) -> None:
        resilience = validate.load_schema("rotation")["$defs"]["lean"]["properties"]["resilience"]

        assert (resilience["minimum"], resilience["maximum"]) == (LEAN_RESILIENCE_MIN, LEAN_RESILIENCE_MAX)
        assert resilience["type"] == "integer"

    def test_the_clamps_are_tuning_inside_the_world_scale(self) -> None:
        """The lean's clamps are strict subsets of S4's bounds on a floor's ``ambient`` and ``resilience``."""
        assert common.WORLD_INTENSITY_MIN <= LEAN_INTENSITY_MIN < LEAN_INTENSITY_MAX < common.WORLD_SCALE_MAX
        assert common.WORLD_SCALE_MIN <= LEAN_RESILIENCE_MIN < LEAN_RESILIENCE_MAX < common.WORLD_SCALE_MAX

    def test_the_ambient_types_are_the_contracts(self) -> None:
        damage_type = validate.load_schema("rotation")["$defs"]["lean_ambient"]["properties"]["damage_type"]

        assert damage_type["enum"] == [member.value for member in DamageType]

    def test_the_schema_has_no_cross_file_reference(self) -> None:
        """``lean_ambient`` is redefined here rather than ``$ref``'d from ``floor.json`` or ``common.json``."""
        refs: list[str] = []

        def walk(node: object) -> None:
            if isinstance(node, dict):
                refs.extend(value for key, value in node.items() if key == "$ref" and isinstance(value, str))
                for value in node.values():
                    walk(value)
            elif isinstance(node, list):
                for value in node:
                    walk(value)

        walk(validate.load_schema("rotation"))

        assert refs
        assert all(ref.startswith("#/$defs/") for ref in refs), refs

    def test_the_shape_is_op_and_floor_with_two_optionals(self) -> None:
        lean = validate.load_schema("rotation")["$defs"]["lean"]

        assert lean["required"] == ["op", "floor"]
        assert lean["anyOf"] == [{"required": ["ambient"]}, {"required": ["resilience"]}]
        assert validate.load_schema("rotation")["$defs"]["lean_ambient"]["required"] == ["damage_type", "intensity"]

    @pytest.mark.parametrize(
        "document",
        [_lean(), _without("ambient"), _without("resilience"), _lean(resilience=0)],
        ids=["both", "resilience-only", "ambient-only", "resilience-zero"],
    )
    def test_a_lean_is_accepted_on_both_sides(self, document: dict[str, JsonValue]) -> None:
        check = validate.check_document("rotation", document)

        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    def test_resilience_zero_survives_a_round_trip(self) -> None:
        dumped = validate.round_trip("rotation", _lean(resilience=0))

        assert dumped == _lean(resilience=0)

    def test_an_absent_half_stays_absent_on_a_round_trip(self) -> None:
        assert validate.round_trip("rotation", _without("ambient")) == _without("ambient")
        assert validate.round_trip("rotation", _without("resilience")) == _without("resilience")

    @pytest.mark.parametrize("key", ["ambient", "resilience"])
    def test_a_null_is_refused_on_both_sides(self, key: str) -> None:
        check = validate.check_document("rotation", _lean(**{key: None}))

        assert not check.schema_valid, f"the schema accepted a null {key}"
        assert not check.pydantic_valid, f"the model accepted a null {key}"
        assert check.detail is not None
        assert "must be omitted, not null" in check.detail

    @pytest.mark.parametrize("value", ["10", True], ids=["string", "boolean"])
    def test_an_intensity_that_is_not_a_whole_number_is_refused_on_both_sides(self, value: JsonValue) -> None:
        check = validate.check_document("rotation", _lean(ambient={"damage_type": "heat", "intensity": value}))

        assert not check.schema_valid, f"the schema accepted intensity {value!r}"
        assert not check.pydantic_valid, f"the model accepted intensity {value!r}"

    @pytest.mark.parametrize("value", ["10", True], ids=["string", "boolean"])
    def test_a_resilience_that_is_not_a_whole_number_is_refused_on_both_sides(self, value: JsonValue) -> None:
        check = validate.check_document("rotation", _lean(resilience=value))

        assert not check.schema_valid, f"the schema accepted resilience {value!r}"
        assert not check.pydantic_valid, f"the model accepted resilience {value!r}"

    def test_an_empty_ambient_is_refused_on_both_sides(self) -> None:
        check = validate.check_document("rotation", _lean(ambient={}))

        assert not check.schema_valid
        assert not check.pydantic_valid

    def test_neither_half_is_refused_by_the_model_with_its_reason(self) -> None:
        with pytest.raises(ValidationError, match="a lean needs ambient or resilience"):
            Lean.model_validate({"op": "lean", "floor": 2})

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_a_reserved_type_is_contract_valid(self, damage_type: str) -> None:
        """The contract keeps all five; which a reply may carry is the validator's (``floors.rotation_moves``)."""
        check = validate.check_document("rotation", _lean(ambient={"damage_type": damage_type, "intensity": 5}))

        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail
