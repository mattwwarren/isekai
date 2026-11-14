"""The placed attribute layer and the ``placement`` frame (RFC 0017 S3, D-PLACED).

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict. These also pin the
shapes, the ceiling's three mirrors and the exact refusals of each invalid
fixture, by pydantic error type and field.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, LinkMessage, PlacementMessage
from isekai_oracle.contract.link_placed import PLACED_CEILING, Placed, PlacedAttribute, PlacementPayload
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, link_message_def, link_message_fixture

VALID_FIXTURES = (
    "170_placement.json",
    "171_placement_at_ceiling.json",
    "172_refresh_with_placed.json",
    "173_refresh_with_attributes_and_placed.json",
    "174_refresh_placed_at_bounds.json",
    "195_placement_with_epoch.json",
)
INVALID_FIXTURES = (
    "175_placement_over_ceiling.json",
    "176_placement_unknown_attribute.json",
    "177_placement_points_zero.json",
    "178_placement_points_fractional.json",
    "179_placement_level_up_ordinal_zero.json",
    "180_placement_actor_missing.json",
    "181_placement_points_missing.json",
    "182_placement_unknown_key.json",
    "183_refresh_placed_over_ceiling.json",
    "184_refresh_placed_missing_attribute.json",
    "185_refresh_placed_unknown_attribute.json",
    "186_refresh_placed_null.json",
    "187_refresh_placed_without_actor.json",
    "188_refresh_placed_negative.json",
    "189_refresh_placed_fractional.json",
    "199_placement_epoch_null.json",
    "200_placement_epoch_empty_string.json",
)

# (error type, last loc segment) for each invalid fixture, pinned by name.
EXPECTED_REFUSALS = {
    "175_placement_over_ceiling.json": [("less_than_equal", "points")],
    "176_placement_unknown_attribute.json": [("literal_error", "attribute")],
    "177_placement_points_zero.json": [("greater_than_equal", "points")],
    "178_placement_points_fractional.json": [("int_from_float", "points")],
    "179_placement_level_up_ordinal_zero.json": [("greater_than_equal", "level_up_ordinal")],
    "180_placement_actor_missing.json": [("missing", "actor")],
    "181_placement_points_missing.json": [("missing", "points")],
    "182_placement_unknown_key.json": [("extra_forbidden", "body")],
    "183_refresh_placed_over_ceiling.json": [("less_than_equal", "dex")],
    "184_refresh_placed_missing_attribute.json": [("missing", "con")],
    "185_refresh_placed_unknown_attribute.json": [("extra_forbidden", "luck")],
    "186_refresh_placed_null.json": [("value_error", "placed")],
    "187_refresh_placed_without_actor.json": [("value_error", "payload")],
    "188_refresh_placed_negative.json": [("greater_than_equal", "str")],
    "189_refresh_placed_fractional.json": [("int_from_float", "con")],
    "199_placement_epoch_null.json": [("value_error", "epoch")],
    "200_placement_epoch_empty_string.json": [("string_too_short", "epoch")],
}
PLACEMENT_REQUIRED = {"actor", "attribute", "points", "level_up_ordinal"}


def _obj(value: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(value, dict)
    return value


def _names(value: JsonValue) -> set[str]:
    assert isinstance(value, list)
    return {str(item) for item in value}


def _refusals(name: str) -> list[tuple[str, str]]:
    with pytest.raises(ValidationError) as caught:
        LINK_MESSAGE_ADAPTER.validate_python(doc_fixture("link_message", "invalid", name))
    return [(error["type"], str(error["loc"][-1])) for error in caught.value.errors()]


def test_placement_payload_matches_its_schema_definition() -> None:
    definition = link_message_def("placement")

    assert set(_obj(definition["properties"])) == set(PlacementPayload.model_fields)
    assert _names(definition["required"]) == PLACEMENT_REQUIRED
    assert "epoch" in _obj(definition["properties"])
    assert "epoch" not in _names(definition["required"])
    assert definition["additionalProperties"] is False


def test_a_placement_without_an_epoch_round_trips_with_no_epoch_key() -> None:
    document = link_message_fixture("valid", "170_placement.json")
    message = LINK_MESSAGE_ADAPTER.validate_python(document)

    assert isinstance(message, PlacementMessage)
    assert message.payload.epoch is None
    assert "epoch" not in _obj(_obj(validate.round_trip("link_message", document))["payload"])


def test_a_null_epoch_is_refused_as_must_be_omitted() -> None:
    fields = {"actor": "player:1", "attribute": "dex", "points": 1, "level_up_ordinal": 1, "epoch": None}
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        PlacementPayload.model_validate(fields)


def test_a_placement_with_an_epoch_carries_the_four_fields_and_the_epoch() -> None:
    document = link_message_fixture("valid", "195_placement_with_epoch.json")

    assert validate.round_trip("link_message", document) == document
    assert set(_obj(document["payload"])) == PLACEMENT_REQUIRED | {"epoch"}


def test_placed_matches_its_schema_definition_and_the_six_attributes() -> None:
    definition = link_message_def("placed")

    assert set(_obj(definition["properties"])) == set(Placed.model_fields) == set(common.ATTRIBUTES)
    assert _names(definition["required"]) == set(common.ATTRIBUTES)
    assert definition["additionalProperties"] is False


def test_the_attribute_vocabulary_is_the_same_on_both_sides() -> None:
    assert get_args(PlacedAttribute) == common.ATTRIBUTES
    assert _names(link_message_def("placement_attribute")["enum"]) == set(common.ATTRIBUTES)


def test_the_placeholder_ceiling_is_one_value_in_every_mirror() -> None:
    schema_ceiling = link_message_def("placed_points")["maximum"]
    points_ceiling = _obj(_obj(link_message_def("placement")["properties"])["points"])["maximum"]

    assert PLACED_CEILING == schema_ceiling == points_ceiling == 20


def test_placement_is_a_link_message_type_and_a_union_member() -> None:
    schema = validate.load_schema("link_message")
    branches = [branch["if"]["properties"]["type"]["const"] for branch in schema["allOf"]]

    assert schema["properties"]["type"]["enum"][-1] == "placement"
    assert "placement" in branches
    union = get_args(get_args(LinkMessage)[0])
    assert PlacementMessage in union
    assert len(union) == len(schema["properties"]["type"]["enum"]) == 18


def test_refresh_declares_placed_as_optional_and_dependent_on_actor() -> None:
    refresh = link_message_def("refresh")

    assert _obj(refresh["properties"])["placed"] == {"$ref": "#/$defs/placed"}
    assert _names(_obj(refresh["dependentRequired"])["placed"]) == {"actor"}
    assert "placed" not in _names(refresh["required"])


@pytest.mark.parametrize("name", VALID_FIXTURES)
def test_valid_fixture_round_trips_with_no_key_lost(name: str) -> None:
    document = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", document) == document


@pytest.mark.parametrize("name", INVALID_FIXTURES)
def test_invalid_fixture_is_refused_by_the_expected_field(name: str) -> None:
    assert _refusals(name) == EXPECTED_REFUSALS[name]


def test_placed_at_the_ceiling_passes_and_past_it_is_refused() -> None:
    assert Placed(dex=PLACED_CEILING, str=0, wis=0, cha=0, con=0, lck=0).dex == PLACED_CEILING
    with pytest.raises(ValidationError):
        Placed(dex=PLACED_CEILING + 1, str=0, wis=0, cha=0, con=0, lck=0)
