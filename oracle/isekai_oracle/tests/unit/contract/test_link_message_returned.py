"""``returned``: a body walked back up out of the Descent and ended its run alive (D-RETURN, RFC 0008 S1).

It mirrors ``death`` without ``killer``: the actor, the deepest floor it
reached, and the sending game process's optional ``epoch`` (#335), which is
absent rather than null for ``test_link_message_epoch.py``'s reason. These sit
beside ``test_fixtures.py``'s generic sweep because the sweep proves only that
the schema and the models agree on each fixture's verdict, not why.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import ReturnedPayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

EPOCH = "epoch:abc123"
RETURNED_REQUIRED_FIELDS = {"actor", "deepest_floor"}
RETURNED: dict[str, JsonValue] = {"actor": "player:1", "deepest_floor": 7}


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def test_the_schema_and_the_model_name_the_same_fields() -> None:
    schema = validate.load_schema("link_message")["$defs"]["returned"]

    assert set(schema["properties"]) == set(ReturnedPayload.model_fields)
    assert set(schema["required"]) == RETURNED_REQUIRED_FIELDS, "epoch is optional, as on death"


def test_returned_is_a_link_message_type() -> None:
    assert "returned" in validate.load_schema("link_message")["properties"]["type"]["enum"]


def test_a_returned_frame_without_epoch_dumps_without_the_key() -> None:
    payload = _payload_of(validate.round_trip("link_message", link_message_fixture("valid", "42_returned.json")))

    assert payload == RETURNED


def test_a_returned_frame_carrying_epoch_round_trips_it() -> None:
    payload = _payload_of(
        validate.round_trip("link_message", link_message_fixture("valid", "43_returned_with_epoch.json"))
    )

    assert payload == {**RETURNED, "epoch": EPOCH}


def test_a_returned_frame_parsed_without_epoch_holds_none() -> None:
    assert ReturnedPayload.model_validate(RETURNED).epoch is None


def test_an_explicit_null_epoch_is_refused() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        ReturnedPayload.model_validate({**RETURNED, "epoch": None})


def test_an_empty_epoch_is_refused_on_both_sides() -> None:
    check = validate.check_document(
        "link_message", link_message_fixture("invalid", "43_returned_epoch_empty_string.json")
    )

    assert not check.schema_valid, "the schema accepted an empty epoch"
    assert not check.pydantic_valid, "the model accepted an empty epoch"
    assert check.detail is not None
    assert "should be non-empty" in check.detail
    assert "at least 1 character" in check.detail


def test_a_null_epoch_fixture_is_refused_on_both_sides() -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", "44_returned_epoch_null.json"))

    assert not check.schema_valid, "the schema accepted a null epoch"
    assert not check.pydantic_valid, "the model accepted a null epoch"
    assert check.detail is not None
    assert "must be omitted, not null" in check.detail


def test_a_negative_deepest_floor_is_refused() -> None:
    with pytest.raises(ValidationError):
        ReturnedPayload.model_validate({**RETURNED, "deepest_floor": -1})
