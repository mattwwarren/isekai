"""``death.overkill``, ``death.verb`` and ``death.damage_type`` (RFC 0013 S1, D-OVERKILL).

Every hostile death is reported with the killing blow's ``overkill`` -- its
damage over the HP the body had before it, never below 1.0, computed once by the
authority at the death edge -- its ``verb`` and, for a typed kill, its
``damage_type``. The schema requires ``overkill`` and ``verb`` on a new message;
the oracle's model alone leaves both optional, so a frame from a game build that
predates RFC 0013 still ingests during a rolling deploy. That split is why no
invalid fixture omits either key: the shared matrix would call such a frame
invalid while the model called it valid. The leniency is pinned here, at the
model, instead.

These tests sit beside ``test_fixtures.py``'s generic sweep for
``test_link_message_kept_skills.py``'s reason: the sweep proves both validators
reach the same verdict on every fixture and says nothing about *why* a frame
was refused.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_death import BOUGHT_SLOT_FIELD, KEPT_SKILLS_FIELD, DeathPayload
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER
from isekai_oracle.tests.helpers.contract_fixtures import (
    DEATH,
    DEATH_OPTIONAL_FIELDS,
    DEATH_REQUIRED_FIELDS,
    LEGACY_DEATH,
    link_message_fixture,
    payload_of,
)

OVERKILL_FIELDS = ("overkill", "verb", "damage_type")
NOT_NULL = "must be omitted, not null"
VERBS: list[str] = validate.load_schema("common")["$defs"]["verb"]["enum"]
NEW_VALID = [
    "70_death_overkill_untyped.json",
    "71_death_overkill_typed.json",
    "72_death_overkill_exact.json",
]


def _death_frame(**payload: JsonValue) -> dict[str, JsonValue]:
    """A whole death frame around ``DEATH`` plus the given keys, for the cases no fixture carries."""
    return {"type": "death", "seq": 12, "payload": {**DEATH, **payload}}


def _death_schema() -> dict[str, JsonValue]:
    death: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["death"]
    return death


def _properties() -> dict[str, JsonValue]:
    properties = _death_schema()["properties"]
    assert isinstance(properties, dict)
    return properties


def _description(definition: JsonValue) -> str:
    assert isinstance(definition, dict)
    description = definition["description"]
    assert isinstance(description, str)
    return description


def test_the_schema_declares_the_three_new_death_fields() -> None:
    assert set(OVERKILL_FIELDS) <= set(_properties())


def test_the_schema_requires_the_original_four_and_the_overkill_pair() -> None:
    required = _death_schema()["required"]
    assert isinstance(required, list)

    assert set(required) == DEATH_REQUIRED_FIELDS
    assert "damage_type" not in required, "an untyped kill carries no damage_type"


def test_overkill_is_a_number_of_at_least_one() -> None:
    overkill = _properties()["overkill"]
    assert isinstance(overkill, dict)

    assert overkill["type"] == "number"
    assert overkill["minimum"] == 1.0
    assert "maximum" not in overkill, "the record's cap is the oracle's tuning, not the wire's"


def test_verb_and_damage_type_are_bare_refs_to_the_shared_vocabularies() -> None:
    properties = _properties()

    assert properties["verb"] == {"$ref": "common.json#/$defs/verb"}
    assert properties["damage_type"] == {"$ref": "common.json#/$defs/damage_type"}


def test_the_overkill_description_says_who_computes_it() -> None:
    description = _description(_properties()["overkill"])

    assert "never below 1.0" in description
    assert "computed once by the authority" in description
    assert "a remote client never computes it" in description


@pytest.mark.parametrize(
    "phrase",
    [
        "Every hostile death is reported",
        "not only a persona-backed one's and not only the bravest's",
        "never below 1.0, computed once by the authority (D-AUTH) at the death edge",
        "a remote client never computes it",
        "absent for an untyped kill and never null",
        "a game from before RFC 0013 sends neither `overkill` nor `verb`",
    ],
)
def test_the_death_description_states_the_new_keys_meaning(phrase: str) -> None:
    assert phrase in _description(_death_schema())


def test_the_schema_and_the_model_name_the_same_death_fields() -> None:
    assert set(_properties()) == set(DeathPayload.model_fields)
    assert set(DeathPayload.model_fields) == DEATH_REQUIRED_FIELDS | DEATH_OPTIONAL_FIELDS


def test_a_death_from_before_rfc_0013_still_validates_on_the_oracle_side() -> None:
    """The model is lenient on purpose: installed game builds cannot be forced to upgrade."""
    death = DeathPayload.model_validate(LEGACY_DEATH)

    assert death.overkill is None
    assert death.verb is None
    assert death.damage_type is None


def test_a_death_from_before_rfc_0013_dumps_without_the_new_keys() -> None:
    """Absent stays absent through the serializer, never becoming a ``null``."""
    dumped = DeathPayload.model_validate(LEGACY_DEATH).model_dump(mode="json")

    for field in OVERKILL_FIELDS:
        assert field not in dumped


def test_the_schema_refuses_a_death_from_before_rfc_0013() -> None:
    """The other half of the split: the schema requires the pair on a new message."""
    check = validate.check_document("link_message", {"type": "death", "seq": 12, "payload": dict(LEGACY_DEATH)})

    assert check.schema_valid is False
    assert check.pydantic_valid is True


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("overkill", 0.99),
        ("overkill", None),
        ("overkill", "3.0"),
        ("overkill", True),
        ("verb", None),
        ("verb", "fireball"),
        ("damage_type", None),
        ("damage_type", "acid"),
    ],
)
def test_the_model_refuses_a_malformed_field(field: str, value: JsonValue) -> None:
    with pytest.raises(ValidationError) as caught:
        DeathPayload.model_validate({**DEATH, field: value})

    error = caught.value.errors()[0]
    assert error["loc"] == (field,)
    if value is None:
        assert NOT_NULL in error["msg"]


@pytest.mark.parametrize("value", [2, 1.0])
def test_the_model_accepts_a_whole_number_and_the_inclusive_floor(value: int | float) -> None:
    death = DeathPayload.model_validate({**DEATH, "overkill": value})

    assert death.overkill == float(value)


def test_a_json_integer_overkill_parses_as_a_float() -> None:
    death = DeathPayload.model_validate_json('{"actor": "a", "floor": 0, "killer": "b", "t_ms": 0, "overkill": 2}')

    assert death.overkill == 2.0


@pytest.mark.parametrize("verb", VERBS)
def test_every_verb_is_a_legal_killing_verb(verb: str) -> None:
    check = validate.check_document("link_message", _death_frame(verb=verb))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("damage_type", ["dark", "light"])
def test_a_reserved_damage_type_is_accepted_on_both_sides(damage_type: str) -> None:
    check = validate.check_document("link_message", _death_frame(damage_type=damage_type))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("name", NEW_VALID)
def test_a_new_valid_death_round_trips_unchanged(name: str) -> None:
    """Unchanged but for ``kept_skills`` and ``bought_slot``, which go out at their defaults as they always have."""
    document = link_message_fixture("valid", name)
    expected = {**document, "payload": {**payload_of(document), KEPT_SKILLS_FIELD: [], BOUGHT_SLOT_FIELD: False}}

    check = validate.check_document("link_message", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("link_message", document) == expected


def test_the_typed_kill_carries_its_type_and_the_untyped_one_none() -> None:
    typed = payload_of(validate.round_trip("link_message", link_message_fixture("valid", NEW_VALID[1])))
    untyped = payload_of(validate.round_trip("link_message", link_message_fixture("valid", NEW_VALID[0])))

    assert typed["damage_type"] == "heat"
    assert "damage_type" not in untyped


PINNED_INVALID: list[tuple[str, str, str, str]] = [
    (
        "100_death_overkill_below_one.json",
        "overkill",
        "0.99 is less than the minimum of 1.0",
        "greater than or equal to 1",
    ),
    ("101_death_overkill_null.json", "overkill", "None is not of type 'number'", NOT_NULL),
    ("102_death_overkill_not_a_number.json", "overkill", "'3.0' is not of type 'number'", "a valid number"),
    ("103_death_verb_unknown.json", "verb", "'fireball' is not one of", "Input should be 'dodge'"),
    ("104_death_verb_null.json", "verb", "None is not of type 'string'", NOT_NULL),
    ("105_death_damage_type_null.json", "damage_type", "None is not of type 'string'", NOT_NULL),
    ("106_death_damage_type_unknown.json", "damage_type", "'acid' is not one of", "Input should be 'heat'"),
]


@pytest.mark.parametrize(("name", "field", "schema_fragment", "pydantic_fragment"), PINNED_INVALID)
def test_a_new_invalid_death_is_refused_for_its_own_key_on_each_side(
    name: str, field: str, schema_fragment: str, pydantic_fragment: str
) -> None:
    """Each validator names the rule it holds, so a fixture refused for some unrelated key proves nothing."""
    document = link_message_fixture("invalid", name)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    schema_detail, _, pydantic_detail = (check.detail or "").partition("; pydantic: ")
    assert schema_fragment in schema_detail, f"{name}: the schema refused it for the wrong reason ({check.detail})"
    assert pydantic_fragment in pydantic_detail, f"{name}: the model refused it for the wrong reason ({check.detail})"

    with pytest.raises(ValidationError) as payload_error:
        DeathPayload.model_validate(payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == (field,)

    with pytest.raises(ValidationError) as frame_error:
        LINK_MESSAGE_ADAPTER.validate_python(document)
    assert frame_error.value.errors()[0]["loc"] == ("death", "payload", field)
