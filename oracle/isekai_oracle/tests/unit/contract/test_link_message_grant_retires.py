"""``grant.retires``, the parents a fused skill's grant removes from the ledger (RFC 0015 S4).

``retires`` (proposal D-FUSE, not yet in ARCHITECTURE.md) is optional and never
null: one or two unique skill ids the game removes from the actor's ledger when
it applies the grant, atomically with the child. A grant that names its own
``skill.id`` in it is refused (``GRANT_RETIRES_SELF``); JSON Schema cannot
compare two fields, so that rule is the model's and its fixture lives in the
flat ``contract/fixtures/grant_retires_self/`` directory, judged by name and not
by the matrix.

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import (
    GRANT_RETIRES_DUPLICATE,
    GRANT_RETIRES_SELF,
    MAX_GRANT_RETIRES,
    GrantPayload,
)
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, GrantMessage
from isekai_oracle.tests.helpers.contract_fixtures import (
    GRANT_RETIRES_SELF_DIR,
    GRANT_RETIRES_SELF_FILE,
    grant_retires_self_fixture,
    link_message_def,
    link_message_fixture,
    payload_of,
    refusal,
)

GRANT_WITH_RETIRES = "138_grant_retires_both_parents.json"
GRANT_RETIRES_EVOLVE_PARENT = "171_grant_retires_evolve_parent.json"
SHIPPED_GRANT = "04_grant.json"
RETIRES_LOC = ("payload", "retires")
INVALID_RETIRES = {
    "165_grant_retires_empty.json": "too_short",
    "166_grant_retires_null.json": "value_error",
    "167_grant_retires_three.json": "too_long",
    "168_grant_retires_duplicate.json": GRANT_RETIRES_DUPLICATE,
}


def test_the_grant_that_retires_both_parents_parses_and_round_trips_byte_for_byte() -> None:
    fixture = link_message_fixture("valid", GRANT_WITH_RETIRES)

    message = LINK_MESSAGE_ADAPTER.validate_python(fixture)
    round_tripped = validate.round_trip("link_message", fixture)
    check = validate.check_document("link_message", round_tripped)

    assert isinstance(message, GrantMessage)
    assert message.payload.retires == ["skill:tide-step", "skill:answering-cut"]
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert round_tripped == fixture


def test_the_grant_that_retires_one_evolved_parent_parses_and_round_trips_byte_for_byte() -> None:
    # The grant that answers the pick of an evolve upgrade (RFC 0017 S1): one id, the parent it replaces.
    fixture = link_message_fixture("valid", GRANT_RETIRES_EVOLVE_PARENT)

    message = LINK_MESSAGE_ADAPTER.validate_python(fixture)
    round_tripped = validate.round_trip("link_message", fixture)
    check = validate.check_document("link_message", round_tripped)

    assert isinstance(message, GrantMessage)
    assert message.payload.retires == ["skill:held-look"]
    assert message.payload.retires == message.payload.skill.lineage[-1:]
    assert message.payload.skill.id not in message.payload.retires
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert round_tripped == fixture


def test_a_grant_without_retires_dumps_no_key() -> None:
    fixture = link_message_fixture("valid", SHIPPED_GRANT)

    assert "retires" not in payload_of(validate.round_trip("link_message", fixture))
    assert GrantPayload.model_fields["retires"].default is None


@pytest.mark.parametrize(("name", "error_type"), list(INVALID_RETIRES.items()))
def test_an_invalid_retires_is_refused_on_both_sides_and_the_model_says_why(name: str, error_type: str) -> None:
    assert refusal(GrantMessage, "link_message", name) == [(error_type, RETIRES_LOC)]
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


def test_a_null_retires_is_refused_as_absent_not_null() -> None:
    with pytest.raises(ValidationError) as caught:
        GrantMessage.model_validate(link_message_fixture("invalid", "166_grant_retires_null.json"))

    assert "retires must be omitted, not null" in caught.value.errors()[0]["msg"]


def test_retires_is_bounded_to_one_or_two_ids() -> None:
    retires = link_message_def("grant")["properties"]
    assert isinstance(retires, dict)
    schema = retires["retires"]
    assert isinstance(schema, dict)

    assert MAX_GRANT_RETIRES == schema["maxItems"] == 2
    assert schema["minItems"] == 1
    assert schema["uniqueItems"] is True


def test_the_grant_model_and_schema_name_the_same_fields_and_require_the_same_ones() -> None:
    schema = link_message_def("grant")
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert set(properties) == set(GrantPayload.model_fields) == {"actor", "skill", "motif", "retires"}
    assert set(required) == {name for name, field in GrantPayload.model_fields.items() if field.is_required()}
    assert set(required) == {"actor", "skill"}
    assert schema["additionalProperties"] is False


def test_a_grant_retiring_its_own_skill_is_refused_by_the_model_only() -> None:
    frame = grant_retires_self_fixture(GRANT_RETIRES_SELF_FILE)

    with pytest.raises(ValidationError) as caught:
        GrantMessage.model_validate(frame)

    assert [(error["type"], tuple(error["loc"])) for error in caught.value.errors()] == [
        (GRANT_RETIRES_SELF, ("payload",))
    ]
    check = validate.check_document("link_message", frame)
    # Why the fixture is flat: the schema cannot compare two fields, so it accepts the frame.
    assert check.schema_valid
    assert not check.pydantic_valid


def test_the_grant_retires_self_directory_holds_only_the_self_retire() -> None:
    assert sorted(path.name for path in GRANT_RETIRES_SELF_DIR.iterdir()) == [GRANT_RETIRES_SELF_FILE]
