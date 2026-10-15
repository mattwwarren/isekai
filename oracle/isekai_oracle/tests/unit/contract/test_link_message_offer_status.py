"""Where one offer stands while the game waits for it: the ``offer_status`` frame (RFC 0012 S5).

``offer_status`` travels oracle-to-game only. It names the offer the game asked
for, the stage that offer's generation has reached (``queued``, ``thinking`` or
``validating``; an answered offer has none, because the answer is the ``offer``
frame itself), and optionally ``latency_ms``: the oracle's bounded, rolling
observed latency of finished generations, in whole milliseconds, from 0 to
``MAX_OFFER_STATUS_LATENCY_MS``. That figure is absent, never null, until a
generation has finished, and it is presentation only (D-WALL).

These sit beside ``test_fixtures.py``'s generic sweep because the sweep proves
only that the schema and the models agree on each fixture's verdict, not why.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import (
    MAX_OFFER_STATUS_LATENCY_MS,
    OfferStatusPayload,
    OfferStatusState,
)
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of

OFFER_ID = "9b1f2c7a-0d64-4d1e-8a3b-5c7e2f409a11"
OFFER_STATUS_FIELDS = {"offer_id", "state", "latency_ms"}
OFFER_STATUS_REQUIRED = {"offer_id", "state"}
STATES = {"queued", "thinking", "validating"}
CEILING_MS = 600_000
STATUS: dict[str, JsonValue] = {"offer_id": OFFER_ID, "state": "thinking"}
VALID_OFFER_STATUS = [
    "55_offer_status_queued.json",
    "56_offer_status_thinking.json",
    "57_offer_status_validating.json",
    "58_offer_status_queued_with_latency.json",
    "59_offer_status_thinking_with_latency.json",
    "60_offer_status_validating_latency_zero.json",
    "61_offer_status_latency_at_ceiling.json",
]
VALID_WITHOUT_LATENCY = VALID_OFFER_STATUS[:3]
INVALID_OFFER_STATUS = [
    "81_offer_status_state_unknown.json",
    "82_offer_status_offer_id_empty.json",
    "83_offer_status_state_missing.json",
    "84_offer_status_offer_id_missing.json",
    "85_offer_status_latency_negative.json",
    "86_offer_status_latency_null.json",
    "87_offer_status_latency_fractional.json",
    "88_offer_status_unknown_key.json",
    "89_offer_status_latency_above_ceiling.json",
]


def _offer_status_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["offer_status"]
    return schema


def _latency_schema() -> dict[str, JsonValue]:
    properties = _offer_status_schema()["properties"]
    assert isinstance(properties, dict)
    latency = properties["latency_ms"]
    assert isinstance(latency, dict)
    return latency


def _frame(**payload: JsonValue) -> dict[str, JsonValue]:
    return {"type": "offer_status", "seq": 44, "payload": {**STATUS, **payload}}


def test_the_schema_and_the_model_name_the_same_offer_status_fields() -> None:
    schema = _offer_status_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert set(properties) == set(OfferStatusPayload.model_fields) == OFFER_STATUS_FIELDS
    assert set(required) == OFFER_STATUS_REQUIRED, "latency_ms is optional"
    assert schema["additionalProperties"] is False


def test_offer_status_is_a_link_message_type() -> None:
    assert "offer_status" in validate.load_schema("link_message")["properties"]["type"]["enum"]


def test_the_states_are_queued_thinking_and_validating_only() -> None:
    """There is no terminal state: the answer is the ``offer`` frame itself."""
    properties = _offer_status_schema()["properties"]
    assert isinstance(properties, dict)
    state = properties["state"]
    assert isinstance(state, dict)
    enum = state["enum"]
    assert isinstance(enum, list)

    assert set(enum) == STATES
    assert set(get_args(OfferStatusState)) == STATES
    for value in STATES:
        assert OfferStatusPayload.model_validate({**STATUS, "state": value}).state == value


def test_the_latency_is_a_whole_millisecond_figure_from_zero_to_the_ceiling() -> None:
    latency = _latency_schema()
    description = latency["description"]
    assert isinstance(description, str)

    assert latency["type"] == "integer"
    assert latency["minimum"] == 0
    assert latency["maximum"] == MAX_OFFER_STATUS_LATENCY_MS == CEILING_MS
    assert "600000" in description


@pytest.mark.parametrize("name", VALID_OFFER_STATUS)
def test_an_offer_status_frame_round_trips(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", fixture) == fixture


@pytest.mark.parametrize("name", VALID_WITHOUT_LATENCY)
def test_an_offer_status_without_latency_dumps_without_the_key(name: str) -> None:
    """Absent goes out as absent, never as a null: no generation has finished yet."""
    payload = payload_of(validate.round_trip("link_message", link_message_fixture("valid", name)))

    assert "latency_ms" not in payload


@pytest.mark.parametrize("name", INVALID_OFFER_STATUS)
def test_an_invalid_offer_status_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


def test_an_explicit_null_latency_is_refused() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        OfferStatusPayload.model_validate({**STATUS, "latency_ms": None})


@pytest.mark.parametrize("value", [True, "1500"], ids=["bool", "string"])
def test_a_latency_that_is_not_an_integer_is_refused_by_both_validators(value: JsonValue) -> None:
    """Strict on the model, so the schema, the model and the game agree on a bool or a numeric string."""
    with pytest.raises(ValidationError):
        OfferStatusPayload.model_validate({**STATUS, "latency_ms": value})
    check = validate.check_document("link_message", _frame(latency_ms=value))
    assert not check.schema_valid
    assert not check.pydantic_valid


@pytest.mark.parametrize("value", [0, CEILING_MS])
def test_a_latency_at_either_bound_is_accepted_by_both_validators(value: int) -> None:
    assert OfferStatusPayload.model_validate({**STATUS, "latency_ms": value}).latency_ms == value
    check = validate.check_document("link_message", _frame(latency_ms=value))
    assert check.schema_valid
    assert check.pydantic_valid


@pytest.mark.parametrize("value", [-1, CEILING_MS + 1])
def test_a_latency_past_either_bound_is_refused_by_both_validators(value: int) -> None:
    with pytest.raises(ValidationError):
        OfferStatusPayload.model_validate({**STATUS, "latency_ms": value})
    check = validate.check_document("link_message", _frame(latency_ms=value))
    assert not check.schema_valid
    assert not check.pydantic_valid
