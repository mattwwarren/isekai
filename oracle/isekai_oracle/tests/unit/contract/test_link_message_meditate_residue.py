"""A ``meditate`` frame reports how much exhaustion it cleared and what remained (RFC 0006 A3).

Today the game clears exhaustion in full, so ``exhaustion_residue`` is always
``0.0`` on the wire; the shape does not assume so, because B4 replaces the full
clear with one to the refresh frame's depth figure. Both figures are required
percents -- the same 0..100 scale ``EventCtx.exhaustion`` already uses -- so an
old three-field frame is refused rather than read as a clear of nothing.

These sit beside ``test_fixtures.py``'s generic sweep for the same reason
``test_link_message_calm.py`` does: the sweep proves the schema and the models
agree on every fixture's verdict, and says nothing about which figures survive.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import MeditatePayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

RESIDUE_FIELDS = ("exhaustion_cleared", "exhaustion_residue")
PAYLOAD: dict[str, JsonValue] = {
    "actor": "player:1",
    "floor": 3,
    "t_ms": 412600,
    "exhaustion_cleared": 60.0,
    "exhaustion_residue": 15.0,
}


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    """The payload of a meditate frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def test_the_schema_and_the_model_name_the_same_meditate_fields() -> None:
    schema_properties = set(validate.load_schema("link_message")["$defs"]["meditate"]["properties"])

    assert schema_properties == set(MeditatePayload.model_fields), "the schema and the pydantic model disagree"


def test_exhaustion_cleared_and_residue_are_required() -> None:
    required = validate.load_schema("link_message")["$defs"]["meditate"]["required"]

    for field in RESIDUE_FIELDS:
        assert field in required, f"{field} must be required: an absent figure would read as a clear of nothing"


@pytest.mark.parametrize("field", RESIDUE_FIELDS)
def test_exhaustion_cleared_and_residue_are_bounded_percents(field: str) -> None:
    properties = validate.load_schema("link_message")["$defs"]["meditate"]["properties"]

    assert properties[field] == {"type": "number", "minimum": 0, "maximum": 100}


def test_a_meditate_frame_round_trips_its_residue_figures() -> None:
    document = link_message_fixture("valid", "32_meditate_with_residue.json")

    payload = _payload_of(validate.round_trip("link_message", document))

    assert payload["exhaustion_cleared"] == 60.0
    assert payload["exhaustion_residue"] == 15.0


def test_the_full_clear_meditate_frame_reports_no_residue() -> None:
    """Today's game behaviour, pinned: every meditation is a full clear, so nothing remains."""
    document = link_message_fixture("valid", "14_meditate.json")

    payload = _payload_of(validate.round_trip("link_message", document))

    assert payload["exhaustion_residue"] == 0.0


@pytest.mark.parametrize("field", RESIDUE_FIELDS)
@pytest.mark.parametrize("value", [-1.0, 100.5, "deep"], ids=["negative", "over_a_hundred", "not_a_number"])
def test_an_out_of_range_residue_figure_is_refused(field: str, value: float | str) -> None:
    with pytest.raises(ValidationError):
        MeditatePayload.model_validate({**PAYLOAD, field: value})


@pytest.mark.parametrize("field", RESIDUE_FIELDS)
def test_a_meditate_missing_a_residue_figure_is_refused(field: str) -> None:
    with pytest.raises(ValidationError):
        MeditatePayload.model_validate({key: value for key, value in PAYLOAD.items() if key != field})


@pytest.mark.parametrize(
    "name",
    ["31_meditate_missing_exhaustion_cleared.json", "32_meditate_negative_exhaustion_residue.json"],
)
def test_the_invalid_residue_fixtures_are_refused_by_both_validators(name: str) -> None:
    path = next(p for p in validate.iter_fixtures("link_message", "invalid") if p.name == name)

    check = validate.check_fixture("link_message", path)

    assert not check.schema_valid, f"{name} should fail the schema"
    assert not check.pydantic_valid, f"{name} should fail the model"
