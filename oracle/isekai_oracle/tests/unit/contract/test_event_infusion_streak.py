"""Infusion, fallback and streak on the event: ``ctx.infused_type``, ``ctx.fallback``, ``ctx.streak`` (RFC 0015 S3).

All three are optional and never null. ``fallback`` is ``const true``: the only
way to say the fallback pool did not pay is to omit it. ``streak`` is a strict
non-negative integer with no cap. Beside ``test_event_body_pool.py``, for the
same reason: the sweep in ``test_fixtures.py`` proves the schema and the models
agree on each fixture's verdict, not which key a refusal names or what an
emitted event dumps.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import (
    EVENT_CTX_FALLBACK_FIELD,
    EVENT_CTX_INFUSED_TYPE_FIELD,
    EVENT_CTX_STREAK_FIELD,
    DamageType,
)
from isekai_oracle.contract.event import Event
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.events import make_ctx, make_event

FIXTURES = Path(__file__).resolve().parents[2] / "fixtures"

NEW_FIELDS = (EVENT_CTX_INFUSED_TYPE_FIELD, EVENT_CTX_FALLBACK_FIELD, EVENT_CTX_STREAK_FIELD)

VALID_FIXTURES = (
    "16_infused_type_strike.json",
    "17_fallback_only.json",
    "18_streak_only.json",
    "19_infusion_fallback_streak.json",
)
INVALID_FIXTURES = (
    "16_infused_type_null.json",
    "17_fallback_null.json",
    "18_streak_null.json",
    "19_infused_type_unknown.json",
    "20_fallback_false.json",
    "21_streak_negative.json",
    "22_streak_fractional.json",
    "23_fallback_not_boolean.json",
)


@pytest.mark.parametrize("field", NEW_FIELDS)
def test_each_field_is_optional_and_not_required(field: str) -> None:
    schema = validate.load_schema("event")["$defs"]["event_ctx"]

    assert field in schema["properties"]
    assert field not in schema["required"]


def test_the_schema_pins_streak_as_a_non_negative_integer_and_fallback_as_const_true() -> None:
    properties = validate.load_schema("event")["$defs"]["event_ctx"]["properties"]

    assert properties[EVENT_CTX_STREAK_FIELD]["type"] == "integer"
    assert properties[EVENT_CTX_STREAK_FIELD]["minimum"] == 0
    assert "maximum" not in properties[EVENT_CTX_STREAK_FIELD]
    assert properties[EVENT_CTX_FALLBACK_FIELD]["const"] is True
    assert properties[EVENT_CTX_INFUSED_TYPE_FIELD]["$ref"] == "common.json#/$defs/damage_type"


@pytest.mark.parametrize("field", NEW_FIELDS)
def test_a_null_is_refused_as_absent_not_null(field: str) -> None:
    with pytest.raises(ValidationError, match=f"{field} must be omitted, not null"):
        make_ctx(**{field: None})


def test_fallback_accepts_true() -> None:
    assert make_ctx(**{EVENT_CTX_FALLBACK_FIELD: True}).fallback is True


@pytest.mark.parametrize("value", [False, 1, "true", 0])
def test_fallback_refuses_anything_but_true(value: object) -> None:
    with pytest.raises(ValidationError, match="fallback must be true"):
        make_ctx(**{EVENT_CTX_FALLBACK_FIELD: value})


@pytest.mark.parametrize("value", [0, 5, 6, 1000])
def test_streak_accepts_any_non_negative_integer_uncapped(value: int) -> None:
    assert make_ctx(**{EVENT_CTX_STREAK_FIELD: value}).streak == value


def test_streak_six_still_stamps_six() -> None:
    dumped = make_ctx(**{EVENT_CTX_STREAK_FIELD: 6}).model_dump(mode="json")

    assert dumped["streak"] == 6


@pytest.mark.parametrize("value", [-1, 1.5, True, 1.0, "1"])
def test_streak_refuses_a_negative_a_fraction_a_bool_a_float_and_a_string(value: object) -> None:
    with pytest.raises(ValidationError):
        make_ctx(**{EVENT_CTX_STREAK_FIELD: value})


@pytest.mark.parametrize("damage_type", list(DamageType))
def test_infused_type_accepts_every_damage_type(damage_type: DamageType) -> None:
    assert make_ctx(**{EVENT_CTX_INFUSED_TYPE_FIELD: damage_type.value}).infused_type == damage_type


def test_infused_type_accepts_dark_and_light() -> None:
    assert make_ctx(**{EVENT_CTX_INFUSED_TYPE_FIELD: "dark"}).infused_type == DamageType("dark")
    assert make_ctx(**{EVENT_CTX_INFUSED_TYPE_FIELD: "light"}).infused_type == DamageType("light")


@pytest.mark.parametrize("value", ["magic", "", "Heat"])
def test_infused_type_refuses_an_unknown_damage_type(value: str) -> None:
    with pytest.raises(ValidationError):
        make_ctx(**{EVENT_CTX_INFUSED_TYPE_FIELD: value})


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


@pytest.mark.parametrize("name", INVALID_FIXTURES)
def test_new_invalid_event_fixtures_are_refused_by_the_model(name: str) -> None:
    document = doc_fixture("event", "invalid", name)

    with pytest.raises(ValidationError):
        validate.round_trip("event", document)


def test_a_stored_window_dict_carrying_the_fields_validates() -> None:
    stored = doc_fixture("event", "valid", "19_infusion_fallback_streak.json")

    event = Event.model_validate(json.loads(json.dumps(stored)))

    assert event.ctx.infused_type == DamageType("chill")
    assert event.ctx.fallback is True
    assert event.ctx.streak == 2


def test_the_replay_events_carry_none_of_the_new_keys() -> None:
    replay = json.loads((FIXTURES / "motif_replay" / "events.json").read_text(encoding="utf-8"))

    assert replay
    for event in replay:
        for field in NEW_FIELDS:
            assert field not in event["ctx"]
