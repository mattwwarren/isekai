"""The clash on the event: ``ctx.met_by``, ``ctx.pressure`` and ``ctx.opening`` (RFC 0020 S2, proposal D-CLASHFIELDS).

All three are optional and never null. ``opening`` is ``const true``: the only
way to say no opening was spent is to omit it. ``pressure`` is a finite number
at or above 0 with no cap. Beside ``test_event_infusion_streak.py``, for the
same reason: the sweep in ``test_fixtures.py`` proves the schema and the models
agree on each fixture's verdict, not which key a refusal names or what an
emitted event dumps.
"""

from __future__ import annotations

import json
import math

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import (
    EVENT_CTX_MET_BY_FIELD,
    EVENT_CTX_OPENING_FIELD,
    EVENT_CTX_PRESSURE_FIELD,
    MetBy,
)
from isekai_oracle.contract.event import Event
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.events import make_ctx, make_event

NEW_FIELDS = (EVENT_CTX_MET_BY_FIELD, EVENT_CTX_PRESSURE_FIELD, EVENT_CTX_OPENING_FIELD)

VALID_FIXTURES = (
    "20_clash_counter_pressure.json",
    "21_clash_opening_spent.json",
    "22_clash_dodge.json",
)
INVALID_FIXTURES = (
    ("24_met_by_null.json", EVENT_CTX_MET_BY_FIELD),
    ("25_met_by_unknown.json", EVENT_CTX_MET_BY_FIELD),
    ("26_pressure_null.json", EVENT_CTX_PRESSURE_FIELD),
    ("27_pressure_negative.json", EVENT_CTX_PRESSURE_FIELD),
    ("28_pressure_not_number.json", EVENT_CTX_PRESSURE_FIELD),
    ("29_opening_null.json", EVENT_CTX_OPENING_FIELD),
    ("30_opening_false.json", EVENT_CTX_OPENING_FIELD),
    ("31_opening_not_boolean.json", EVENT_CTX_OPENING_FIELD),
)


@pytest.mark.parametrize("field", NEW_FIELDS)
def test_each_field_is_optional_and_not_required(field: str) -> None:
    schema = validate.load_schema("event")["$defs"]["event_ctx"]

    assert field in schema["properties"]
    assert field not in schema["required"]


def test_the_schema_pins_each_fields_type() -> None:
    properties = validate.load_schema("event")["$defs"]["event_ctx"]["properties"]

    assert properties[EVENT_CTX_MET_BY_FIELD]["$ref"] == "common.json#/$defs/met_by"
    assert properties[EVENT_CTX_PRESSURE_FIELD]["type"] == "number"
    assert properties[EVENT_CTX_PRESSURE_FIELD]["minimum"] == 0
    assert "maximum" not in properties[EVENT_CTX_PRESSURE_FIELD]
    assert properties[EVENT_CTX_OPENING_FIELD]["const"] is True


def test_met_by_mirrors_the_schema_enum() -> None:
    assert validate.load_schema("common")["$defs"]["met_by"]["enum"] == [member.value for member in MetBy]


@pytest.mark.parametrize("field", NEW_FIELDS)
def test_a_null_is_refused_as_absent_not_null(field: str) -> None:
    with pytest.raises(ValidationError, match=f"{field} must be omitted, not null"):
        make_ctx(**{field: None})


@pytest.mark.parametrize("value", ["none", "block", "dodge", "counter"])
def test_met_by_accepts_the_four_members(value: str) -> None:
    assert make_ctx(**{EVENT_CTX_MET_BY_FIELD: value}).met_by == MetBy(value)


@pytest.mark.parametrize("value", ["parry", "", "Dodge", True])
def test_met_by_refuses_anything_else(value: object) -> None:
    with pytest.raises(ValidationError):
        make_ctx(**{EVENT_CTX_MET_BY_FIELD: value})


@pytest.mark.parametrize("value", [0, 0.0, 1, 1.3, 40.5])
def test_pressure_accepts_any_finite_number_at_or_above_zero(value: float) -> None:
    assert make_ctx(**{EVENT_CTX_PRESSURE_FIELD: value}).pressure == value


@pytest.mark.parametrize("value", [True, "1.3", -0.1, math.nan, math.inf])
def test_pressure_refuses_a_bool_a_string_a_negative_and_a_non_finite(value: object) -> None:
    with pytest.raises(ValidationError):
        make_ctx(**{EVENT_CTX_PRESSURE_FIELD: value})


def test_opening_accepts_true() -> None:
    assert make_ctx(**{EVENT_CTX_OPENING_FIELD: True}).opening is True


@pytest.mark.parametrize("value", [False, 1, "true", 0])
def test_opening_refuses_anything_but_true(value: object) -> None:
    with pytest.raises(ValidationError, match="opening must be true"):
        make_ctx(**{EVENT_CTX_OPENING_FIELD: value})


def test_an_event_without_the_fields_dumps_without_the_keys() -> None:
    dumped = make_event().model_dump(mode="json")

    for field in NEW_FIELDS:
        assert field not in dumped["ctx"]


def test_an_event_ctx_without_the_fields_dumps_byte_identical_to_its_input() -> None:
    document = doc_fixture("event", "valid", "10_strike_typed.json")
    dumped = validate.round_trip("event", document)

    assert isinstance(dumped, dict)
    assert json.dumps(dumped["ctx"], sort_keys=True) == json.dumps(document["ctx"], sort_keys=True)


@pytest.mark.parametrize("name", VALID_FIXTURES)
def test_new_valid_event_fixtures_round_trip(name: str) -> None:
    document = doc_fixture("event", "valid", name)
    dumped = validate.round_trip("event", document)

    assert isinstance(dumped, dict)
    assert dumped["ctx"] == document["ctx"]


@pytest.mark.parametrize(("name", "field"), INVALID_FIXTURES)
def test_new_invalid_event_fixtures_are_refused_at_their_field(name: str, field: str) -> None:
    document = doc_fixture("event", "invalid", name)

    with pytest.raises(ValidationError) as caught:
        Event.model_validate(document)

    assert {error["loc"][:2] for error in caught.value.errors()} == {("ctx", field)}
    assert not any(error["type"] == "extra_forbidden" for error in caught.value.errors())
