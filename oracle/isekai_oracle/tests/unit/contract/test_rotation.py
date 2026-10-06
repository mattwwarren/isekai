"""The rotation grammar: the only vocabulary a turn of the wheel may use to grow the stair (RFC 0010 S1).

A reply is ``{"moves": [...]}``: each move an enumerated ``op`` with clamped
parameters, and anything outside the grammar refuses the whole reply. Two ops
ship, ``roster_mix`` and ``add_standing``; five candidates are refused by name.
``shift`` and the move ``floor`` are typed strictly on the model side, because
``validate.check_document`` validates in lax mode and a lax ``float`` would take
the string ``"0.1"`` that the schema and the game both refuse.
"""

from __future__ import annotations

import copy
from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN
from isekai_oracle.contract.rotation import ROSTER_SHIFT_LIMIT, AddStanding, RosterMix, Rotation
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture

OPS = {"roster_mix", "add_standing"}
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
        definition["properties"]["op"]["const"] for definition in defs.values() if "properties" in definition
    }
    model_ops = {get_args(model.model_fields["op"].annotation)[0] for model in (RosterMix, AddStanding)}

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
