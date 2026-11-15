"""A ``refresh`` may carry the body's skill XP toward its next offer (RFC 0017 A2, proposal D-SKILLXP).

``skill_xp`` is one optional, never-null object ``{earned, required}``, growth on
one body, so it obliges the refresh to name its ``actor`` (R1). ``earned`` is a
whole number of at least 0 with no maximum, ``required`` a whole number of at
least 1, and no other key is legal.

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict. These also pin the
shape and the exact refusal of each invalid fixture, by pydantic error type and
field.
"""

from __future__ import annotations

import inspect

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import SKILL_XP_FIELD, RefreshPayload, SkillXp
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, link_message_def, link_message_fixture

VALID_FIXTURES = (
    "191_refresh_with_skill_xp.json",
    "192_refresh_skill_xp_earned_over_required.json",
    "193_refresh_with_slots_and_skill_xp.json",
)

# (error type, last loc segment) for each invalid fixture, pinned by name.
EXPECTED_REFUSALS = {
    "191_refresh_skill_xp_earned_negative.json": [("greater_than_equal", "earned")],
    "192_refresh_skill_xp_required_zero.json": [("greater_than_equal", "required")],
    "193_refresh_skill_xp_missing_required.json": [("missing", "required")],
    "194_refresh_skill_xp_unknown_key.json": [("extra_forbidden", "ordinal")],
    "195_refresh_skill_xp_null.json": [("value_error", "skill_xp")],
    "196_refresh_skill_xp_without_actor.json": [("value_error", "payload")],
    "197_refresh_skill_xp_fractional_earned.json": [("int_from_float", "earned")],
}


def _obj(value: JsonValue) -> dict[str, JsonValue]:
    assert isinstance(value, dict)
    return value


def _flat(text: str | None) -> str:
    """A docstring or description with its wrapping collapsed, so a line break cannot split a phrase."""
    assert text is not None
    return " ".join(text.split())


def _refusals(name: str) -> list[tuple[str, str]]:
    with pytest.raises(ValidationError) as caught:
        LINK_MESSAGE_ADAPTER.validate_python(doc_fixture("link_message", "invalid", name))
    return [(error["type"], str(error["loc"][-1])) for error in caught.value.errors()]


def _assert_resolution_wording(text: str) -> None:
    """A resolved offer consumes ``required`` and advances the ordinal; the not-yet-built wording is gone (#1140)."""
    flat = text.replace("``", "`")
    assert "a resolved offer, picked or declined, consumes the `required` in force when it opened" in flat
    assert "a resolved offer advances it by one" in flat
    assert "A4" not in text
    assert "held at 1 until" not in text


def test_skill_xp_matches_its_schema_definition() -> None:
    definition = link_message_def(SKILL_XP_FIELD)
    properties = _obj(definition["properties"])

    assert set(properties) == set(SkillXp.model_fields) == {"earned", "required"}
    assert _obj(properties["earned"]) == {"type": "integer", "minimum": 0}
    assert _obj(properties["required"]) == {"type": "integer", "minimum": 1}
    assert definition["required"] == ["earned", "required"]
    assert definition["additionalProperties"] is False


def test_refresh_declares_skill_xp_as_optional_and_dependent_on_actor() -> None:
    refresh = link_message_def("refresh")

    assert _obj(refresh["properties"])[SKILL_XP_FIELD] == {"$ref": "#/$defs/skill_xp"}
    assert _obj(refresh["dependentRequired"])[SKILL_XP_FIELD] == ["actor"]
    required = refresh["required"]
    assert isinstance(required, list)
    assert SKILL_XP_FIELD not in required
    assert RefreshPayload.model_fields[SKILL_XP_FIELD].annotation == SkillXp | None


@pytest.mark.parametrize("name", VALID_FIXTURES)
def test_valid_fixture_round_trips_with_no_key_lost(name: str) -> None:
    document = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", document) == document


@pytest.mark.parametrize("name", sorted(EXPECTED_REFUSALS))
def test_invalid_fixture_is_refused_by_the_expected_field(name: str) -> None:
    assert _refusals(name) == EXPECTED_REFUSALS[name]


@pytest.mark.parametrize("name", sorted(EXPECTED_REFUSALS))
def test_invalid_fixture_is_refused_by_the_schema_too(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert check.schema_valid is False, check.detail
    assert check.pydantic_valid is False, check.detail


def test_earned_has_no_maximum_and_may_exceed_required() -> None:
    report = SkillXp(earned=0x7FFFFFFF, required=1)

    assert report.earned > report.required
    assert "maximum" not in _obj(_obj(link_message_def(SKILL_XP_FIELD)["properties"])["earned"])


def test_the_null_and_actor_refusals_name_skill_xp() -> None:
    with pytest.raises(ValidationError) as null:
        RefreshPayload.model_validate({"floor": 1, "actor": "player:1", "skill_xp": None})
    with pytest.raises(ValidationError) as no_actor:
        RefreshPayload.model_validate({"floor": 1, "skill_xp": {"earned": 1, "required": 5}})

    assert "skills, skill_xp and taunts must be omitted, not null" in null.value.errors()[0]["msg"]
    assert "slots, skills or skill_xp names the actor they grew on" in no_actor.value.errors()[0]["msg"]


def test_the_schema_description_states_the_semantics() -> None:
    description = _flat(str(link_message_def(SKILL_XP_FIELD)["description"]))

    assert "is not capped at `required` and can exceed it" in description
    assert "the oracle never resets it" in description
    assert "the contract states no maximum" in description
    assert "stored offer ordinal" in description
    assert "so it can differ between two frames of one run" in description
    assert "Both keys are required and no other key is legal" in description
    assert "proposal D-SKILLXP, not yet in ARCHITECTURE.md" in description
    _assert_resolution_wording(description)


def test_the_model_docstring_states_the_semantics() -> None:
    doc = _flat(inspect.getdoc(SkillXp))

    assert "is not capped at ``required`` and can exceed it" in doc
    assert "the oracle never resets it" in doc
    assert "the contract states no maximum" in doc
    assert "stored offer ordinal" in doc
    assert "so it can differ between two frames of one run" in doc
    assert "Both keys are required and no other key is legal" in doc
    _assert_resolution_wording(doc)
    assert "proposal D-SKILLXP, not yet in ARCHITECTURE.md" in doc
