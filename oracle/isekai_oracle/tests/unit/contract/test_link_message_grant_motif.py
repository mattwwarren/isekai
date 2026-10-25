"""A ``grant`` that carries the document of its mined trigger (#781).

``grant.motif`` is optional and never null: present only when the skill's
trigger is a model-mined motif (an id beginning ``mined:``) and the game listed
``mined_motif`` on its ``hello``, so the game can evaluate a motif it has never
seen (D-PREDICT). It is a motif the contract accepts, dumped with ``by_alias``
so a ``not`` condition keeps its ``not`` key, and its ``id`` equals
``skill.trigger``. JSON Schema cannot compare two fields, so that last rule is
the model's (``GRANT_MOTIF_ID_MISMATCH``) and its fixture lives in the flat
``contract/fixtures/grant_motif/`` directory, judged by name, not by the matrix.

``68_grant_with_mined_motif.json``'s document is the repo's recorded
placeholder mining reply after the pipeline's prefix and compile dump; the pin
below holds it there. These sit beside ``test_fixtures.py``'s sweep, which
proves only that the schema and the models agree on each fixture's verdict.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import GRANT_MOTIF_ID_MISMATCH, GrantPayload
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, GrantMessage
from isekai_oracle.contract.motif import ContextMotif
from isekai_oracle.tests.helpers.contract_fixtures import (
    GRANT_MOTIF_DIR,
    GRANT_MOTIF_ID_MISMATCH_FILE,
    doc_fixture,
    grant_motif_fixture,
    link_message_fixture,
    payload_of,
    refusal,
)
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document

GRANT_WITH_MOTIF = "68_grant_with_mined_motif.json"
HELLO_WITH_GAME_CAPABILITIES = "69_hello_with_game_capabilities.json"
GRANT_MOTIF_NULL = "105_grant_motif_null.json"
GRANT_MOTIF_UNKNOWN_KIND = "106_grant_motif_unknown_kind.json"
SHIPPED_GRANT = "04_grant.json"
MOTIF_LOC = ("payload", "motif")


def _grant_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["grant"]
    return schema


def _mined_context_motif() -> dict[str, JsonValue]:
    """``02_context.json``, the one motif fixture whose ``where`` holds a ``not``, under a ``mined:`` id."""
    motif = doc_fixture("motif", "valid", "02_context.json")
    motif["id"] = "mined:dodge_under_quarter_hp"
    return motif


@pytest.mark.parametrize("name", [GRANT_WITH_MOTIF, HELLO_WITH_GAME_CAPABILITIES])
def test_the_new_valid_frames_parse_and_round_trip(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    LINK_MESSAGE_ADAPTER.validate_python(fixture)
    check = validate.check_document("link_message", validate.round_trip("link_message", fixture))

    # What the oracle emits is what both validators accept, not only what it reads.
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_a_grant_carrying_a_motif_round_trips_byte_for_byte() -> None:
    fixture = link_message_fixture("valid", GRANT_WITH_MOTIF)

    assert validate.round_trip("link_message", fixture) == fixture


def test_a_grant_carrying_a_motif_dumps_it_beside_the_skill() -> None:
    message = GrantMessage.model_validate(link_message_fixture("valid", GRANT_WITH_MOTIF))

    assert message.payload.motif is not None
    assert message.payload.motif.id == message.payload.skill.trigger == MINED_MOTIF_ID
    dumped = payload_of(validate.round_trip("link_message", link_message_fixture("valid", GRANT_WITH_MOTIF)))
    assert set(dumped) == {"actor", "skill", "motif"}


def test_a_grant_without_a_motif_dumps_no_motif_key() -> None:
    message = GrantMessage.model_validate(link_message_fixture("valid", SHIPPED_GRANT))

    assert message.payload.motif is None
    assert "motif" not in message.payload.model_dump(mode="json", by_alias=True)
    dumped = payload_of(validate.round_trip("link_message", link_message_fixture("valid", SHIPPED_GRANT)))
    assert set(dumped) == {"actor", "skill"}


def test_a_not_condition_in_the_motif_dumps_as_not() -> None:
    motif = _mined_context_motif()
    skill = payload_of(link_message_fixture("valid", GRANT_WITH_MOTIF))["skill"]
    assert isinstance(skill, dict)
    skill["trigger"] = motif["id"]

    payload = GrantPayload.model_validate({"actor": "player:1", "skill": skill, "motif": motif})
    dumped = payload.model_dump(mode="json", by_alias=True)

    assert isinstance(payload.motif, ContextMotif)
    assert dumped["motif"] == motif
    assert "not_" not in str(dumped["motif"])


def test_a_null_motif_is_refused_as_absent_not_null() -> None:
    assert refusal(GrantMessage, "link_message", GRANT_MOTIF_NULL) == [("value_error", MOTIF_LOC)]
    with pytest.raises(ValidationError) as caught:
        GrantMessage.model_validate(link_message_fixture("invalid", GRANT_MOTIF_NULL))
    assert "motif must be omitted, not null" in caught.value.errors()[0]["msg"]


def test_a_motif_of_an_unknown_kind_is_refused() -> None:
    assert refusal(GrantMessage, "link_message", GRANT_MOTIF_UNKNOWN_KIND) == [("union_tag_invalid", MOTIF_LOC)]


@pytest.mark.parametrize("name", [GRANT_MOTIF_NULL, GRANT_MOTIF_UNKNOWN_KIND])
def test_an_invalid_motif_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


def test_a_motif_whose_id_is_not_the_trigger_is_refused_by_the_model_only() -> None:
    frame = grant_motif_fixture(GRANT_MOTIF_ID_MISMATCH_FILE)

    with pytest.raises(ValidationError) as caught:
        GrantMessage.model_validate(frame)

    assert [(error["type"], tuple(error["loc"])) for error in caught.value.errors()] == [
        (GRANT_MOTIF_ID_MISMATCH, ("payload",))
    ]
    check = validate.check_document("link_message", frame)
    # Why the fixture is flat: the schema cannot compare two fields, so it accepts the frame.
    assert check.schema_valid
    assert not check.pydantic_valid


def test_the_grant_motif_directory_holds_only_the_mismatch() -> None:
    assert sorted(path.name for path in GRANT_MOTIF_DIR.iterdir()) == [GRANT_MOTIF_ID_MISMATCH_FILE]


def test_the_fixture_motif_is_the_recorded_reply_as_the_pipeline_stores_it() -> None:
    """The independence pin: fixture 68's document is the repo's recorded placeholder mining reply."""
    assert payload_of(link_message_fixture("valid", GRANT_WITH_MOTIF))["motif"] == mined_motif_document()


def test_the_schema_and_the_model_both_describe_the_motif() -> None:
    schema = _grant_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)
    motif = properties["motif"]
    assert isinstance(motif, dict)

    assert motif["$ref"] == "motif.json"
    assert isinstance(motif["description"], str)
    assert motif["description"]
    assert "motif" not in required
    assert schema["additionalProperties"] is False
    assert not GrantPayload.model_fields["motif"].is_required()
    assert GrantPayload.__doc__ is not None
    assert "GRANT_MOTIF_ID_MISMATCH" in GrantPayload.__doc__
