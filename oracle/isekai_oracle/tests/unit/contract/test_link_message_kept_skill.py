"""``death.kept_skill`` is the one skill a dying body keeps into its next run (D-DEATH, RFC 0007 S2).

It is optional: a body that had nothing left to pay with keeps nothing, and
"nothing kept" is spelled by leaving the key out, never by a ``null`` -- the
way every other optional on this link is absent rather than null (#104).

These tests sit beside ``test_fixtures.py``'s generic sweep for
``test_link_message_calm.py``'s reason: the sweep proves the schema and the
models agree on every fixture's verdict, and says nothing about *which* key came
back, which is the whole question for a field whose absence is meaningful.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import DeathPayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture

DEATH_REQUIRED_FIELDS = {"actor", "floor", "killer", "t_ms"}
DEATH: dict[str, JsonValue] = {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}


def _payload_of(document: JsonValue) -> dict[str, JsonValue]:
    """The payload of a death frame, narrowed from ``JsonValue`` for the assertions."""
    assert isinstance(document, dict)
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def test_the_schema_and_the_model_name_the_same_death_fields() -> None:
    schema_properties = set(validate.load_schema("link_message")["$defs"]["death"]["properties"])

    assert schema_properties == set(DeathPayload.model_fields), "the schema and the pydantic model disagree on death"
    assert "kept_skill" in schema_properties


def test_only_the_original_four_fields_are_required() -> None:
    death_schema = validate.load_schema("link_message")["$defs"]["death"]

    assert set(death_schema["required"]) == DEATH_REQUIRED_FIELDS
    assert "kept_skill" not in death_schema["required"], "kept_skill is optional; requiring it breaks old frames"


def test_a_death_carrying_kept_skill_round_trips_it() -> None:
    document = link_message_fixture("valid", "37_death_keeps_a_skill.json")

    payload = _payload_of(validate.round_trip("link_message", document))

    assert payload["kept_skill"] == "skill:answering-step"
    assert set(payload) == DEATH_REQUIRED_FIELDS | {"kept_skill"}


def test_a_death_omitting_kept_skill_dumps_without_the_key() -> None:
    """Absent must stay absent through the serializer, never become a ``null`` the game reads as a skill."""
    document = link_message_fixture("valid", "38_death_keeps_nothing.json")

    payload = _payload_of(validate.round_trip("link_message", document))

    assert set(payload) == DEATH_REQUIRED_FIELDS
    assert "kept_skill" not in payload


def test_a_death_parsed_without_kept_skill_holds_none() -> None:
    document = link_message_fixture("valid", "38_death_keeps_nothing.json")

    death = DeathPayload.model_validate(_payload_of(document))

    assert death.kept_skill is None


def test_an_explicit_null_kept_skill_is_refused() -> None:
    """Pydantic would accept a null into ``str | None``; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        DeathPayload.model_validate({**DEATH, "kept_skill": None})


def test_an_empty_kept_skill_is_refused() -> None:
    """Refused for being empty, not for being an unknown key -- or the fixture proves nothing about the grammar."""
    check = validate.check_document(
        "link_message", link_message_fixture("invalid", "37_death_kept_skill_empty_string.json")
    )

    assert not check.schema_valid, "the schema accepted an empty kept_skill"
    assert not check.pydantic_valid, "the model accepted an empty kept_skill"
    assert check.detail is not None
    assert "should be non-empty" in check.detail
    assert "at least 1 character" in check.detail


def test_a_null_kept_skill_fixture_is_refused_on_both_sides() -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", "38_death_kept_skill_null.json"))

    assert not check.schema_valid, "the schema accepted a null kept_skill"
    assert not check.pydantic_valid, "the model accepted a null kept_skill"
    assert check.detail is not None
    assert "must be omitted, not null" in check.detail
