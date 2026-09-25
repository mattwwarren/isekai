"""A ``hello`` may carry the taunts fired for the bodies it names (D-TAUNT, RFC 0008 S1).

``taunts`` is optional the way ``actors`` is: absent and empty are one answer,
"no taunt has fired", so they collapse to one Python value and an absent list
goes out as an empty one, never as a ``null``.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import HelloPayload, Taunt
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

TAUNT_FIELDS = {"actor", "floor", "boss_name", "text"}
TAUNT: dict[str, JsonValue] = {
    "actor": "player:1",
    "floor": 5,
    "boss_name": "Ossery",
    "text": "So the bravest fell to you.",
}


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def test_the_schema_and_the_model_name_the_same_taunt_fields() -> None:
    schema = validate.load_schema("link_message")["$defs"]

    assert set(schema["taunt"]["properties"]) == set(Taunt.model_fields) == TAUNT_FIELDS
    assert set(schema["taunt"]["required"]) == TAUNT_FIELDS
    assert "taunts" in schema["hello"]["properties"]
    assert "taunts" not in schema["hello"]["required"]


def test_a_hello_carrying_taunts_round_trips_them() -> None:
    fixture = link_message_fixture("valid", "41_hello_with_taunts.json")

    payload = _payload_of(validate.round_trip("link_message", fixture))

    assert payload["taunts"] == _payload_of(fixture)["taunts"]


@pytest.mark.parametrize("name", ["01_hello.json", "19_hello_with_actors.json"])
def test_a_hello_without_taunts_dumps_an_empty_list_the_schema_accepts(name: str) -> None:
    """Absent and empty are one answer, so absent goes out as ``[]`` exactly as ``actors`` does -- never ``null``."""
    dumped = validate.round_trip("link_message", link_message_fixture("valid", name))

    assert _payload_of(dumped)["taunts"] == []
    check = validate.check_document("link_message", dumped)
    assert check.schema_valid, check.detail


def test_a_hello_parsed_without_taunts_holds_an_empty_list() -> None:
    assert HelloPayload.model_validate({"world": "world-1", "last_ack": 0}).taunts == []


@pytest.mark.parametrize(
    ("field", "value"),
    [("actor", ""), ("boss_name", ""), ("text", ""), ("text", "x" * 401), ("floor", -1)],
)
def test_a_taunt_breaking_its_grammar_is_refused_on_both_sides(field: str, value: JsonValue) -> None:
    fixture = link_message_fixture("valid", "41_hello_with_taunts.json")
    _payload_of(fixture)["taunts"] = [{**TAUNT, field: value}]

    check = validate.check_document("link_message", fixture)

    assert not check.schema_valid, f"the schema accepted a taunt with {field}={value!r}"
    assert not check.pydantic_valid, f"the model accepted a taunt with {field}={value!r}"


def test_a_taunt_with_an_unknown_key_is_refused() -> None:
    with pytest.raises(ValidationError):
        Taunt.model_validate({**TAUNT, "floor_name": "the Descent"})
