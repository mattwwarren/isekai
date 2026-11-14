"""What each side of the link can read, advertised on ``hello`` (RFC 0012 proposal, #739).

``hello.capabilities`` is optional and never null: an array of the closed enum
``$defs/capability``, exactly ``shape_effect``, ``world_shaped``,
``mined_motif`` (#781), ``skill_proficiency`` (#784), ``grant_report``
(#786), ``offer_entries`` (RFC 0015 S4), ``offer_upgrade`` (RFC 0017 S1) and
``skill_xp`` (RFC 0017 A2), with at least one member and no repeat. Absent is the only way to advertise
nothing. Each side lists what it can read: the game
``shape_effect``, ``mined_motif`` and ``skill_proficiency``, the oracle
``world_shaped``; the game also lists ``grant_report``, the one member that
names what it will send, and ``offer_entries``; ``offer_upgrade`` is listed
from the game build that renders an upgrade candidate (RFC 0017 B1), and
``skill_xp``, a refresh's skill XP, from the game build that reads one (B1,
#1066). Each refusal
draws its own pydantic error type, so a caller can tell a null from an empty
list from an unknown member.

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_capability import (
    CAPABILITIES_EMPTY,
    CAPABILITIES_NOT_A_LIST,
    CAPABILITIES_NULL,
    CAPABILITY_DUPLICATE,
    CAPABILITY_ERROR_TYPES,
    CAPABILITY_GRANT_REPORT,
    CAPABILITY_MINED_MOTIF,
    CAPABILITY_OFFER_ENTRIES,
    CAPABILITY_OFFER_UPGRADE,
    CAPABILITY_SHAPE_EFFECT,
    CAPABILITY_SKILL_PROFICIENCY,
    CAPABILITY_SKILL_XP,
    CAPABILITY_UNKNOWN,
    CAPABILITY_WORLD_SHAPED,
    Capability,
)
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, AckMessage, HelloMessage
from isekai_oracle.contract.link_session import HelloPayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of, refusal

CAPABILITIES_LOC = ("payload", "capabilities")
VALID_HELLOS: dict[str, list[str]] = {
    "65_hello_with_capabilities.json": ["shape_effect"],
    "66_hello_with_oracle_capabilities.json": ["world_shaped"],
    "67_hello_with_both_capabilities.json": ["shape_effect", "world_shaped"],
    "69_hello_with_game_capabilities.json": ["shape_effect", "mined_motif"],
    "74_hello_with_game_capabilities_proficiency.json": ["shape_effect", "mined_motif", "skill_proficiency"],
    "76_hello_with_game_capabilities_grant_report.json": [
        "shape_effect",
        "mined_motif",
        "skill_proficiency",
        "grant_report",
    ],
    "137_hello_with_game_capabilities_offer_entries.json": [
        "shape_effect",
        "mined_motif",
        "skill_proficiency",
        "grant_report",
        "offer_entries",
    ],
    "170_hello_with_game_capabilities_offer_upgrade.json": [
        "shape_effect",
        "mined_motif",
        "skill_proficiency",
        "grant_report",
        "offer_entries",
        "offer_upgrade",
    ],
    "194_hello_with_game_capabilities_skill_xp.json": [
        "shape_effect",
        "mined_motif",
        "skill_proficiency",
        "grant_report",
        "offer_entries",
        "offer_upgrade",
        "skill_xp",
    ],
}
INVALID_HELLOS: dict[str, str] = {
    "98_hello_capabilities_null.json": CAPABILITIES_NULL,
    "99_hello_capabilities_unknown_member.json": CAPABILITY_UNKNOWN,
    "100_hello_capabilities_duplicate.json": CAPABILITY_DUPLICATE,
    "101_hello_capabilities_not_a_list.json": CAPABILITIES_NOT_A_LIST,
    "102_hello_capabilities_empty.json": CAPABILITIES_EMPTY,
    "103_hello_capabilities_member_not_a_string.json": CAPABILITY_UNKNOWN,
    "107_hello_capabilities_misspelt_member.json": CAPABILITY_UNKNOWN,
    "116_hello_capabilities_misspelt_skill_proficiency.json": CAPABILITY_UNKNOWN,
    "117_hello_capabilities_misspelt_grant_report.json": CAPABILITY_UNKNOWN,
    "164_hello_capabilities_misspelt_offer_entries.json": CAPABILITY_UNKNOWN,
    "176_hello_capabilities_misspelt_offer_upgrade.json": CAPABILITY_UNKNOWN,
    "198_hello_capabilities_misspelt_skill_xp.json": CAPABILITY_UNKNOWN,
}
ACK_WITH_CAPABILITIES = "104_ack_capabilities_unknown_key.json"


def _hello_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["hello"]
    return schema


def _capabilities_property() -> dict[str, JsonValue]:
    properties = _hello_schema()["properties"]
    assert isinstance(properties, dict)
    capabilities = properties["capabilities"]
    assert isinstance(capabilities, dict)
    return capabilities


def test_the_schema_and_the_model_both_name_capabilities_as_optional() -> None:
    schema = _hello_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert "capabilities" in properties
    assert "capabilities" in HelloPayload.model_fields
    assert "capabilities" not in required
    assert not HelloPayload.model_fields["capabilities"].is_required()
    assert schema["additionalProperties"] is False


def test_the_capability_enum_is_closed_and_the_same_on_both_sides() -> None:
    enum = validate.load_schema("link_message")["$defs"]["capability"]["enum"]

    assert (
        set(enum)
        == set(get_args(Capability))
        == {
            "shape_effect",
            "world_shaped",
            "mined_motif",
            "skill_proficiency",
            "grant_report",
            "offer_entries",
            "offer_upgrade",
            "skill_xp",
        }
    )
    assert len(enum) == len(get_args(Capability))
    assert {
        CAPABILITY_SHAPE_EFFECT,
        CAPABILITY_WORLD_SHAPED,
        CAPABILITY_MINED_MOTIF,
        CAPABILITY_SKILL_PROFICIENCY,
        CAPABILITY_GRANT_REPORT,
        CAPABILITY_OFFER_ENTRIES,
        CAPABILITY_OFFER_UPGRADE,
        CAPABILITY_SKILL_XP,
    } == set(enum)
    assert enum == [
        "shape_effect",
        "world_shaped",
        "mined_motif",
        "skill_proficiency",
        "grant_report",
        "offer_entries",
        "offer_upgrade",
        "skill_xp",
    ]


def test_an_unknown_member_names_the_closed_set_verbatim() -> None:
    with pytest.raises(ValidationError) as caught:
        HelloPayload.model_validate({"world": "world-1", "last_ack": 0, "capabilities": ["skill_proficiencies"]})

    (error,) = caught.value.errors()
    assert error["type"] == CAPABILITY_UNKNOWN
    assert error["msg"] == (
        "capabilities may name only shape_effect, world_shaped, mined_motif, skill_proficiency, grant_report, "
        "offer_entries, offer_upgrade and skill_xp"
    )


def test_the_schema_refuses_an_empty_list_and_a_repeat() -> None:
    capabilities = _capabilities_property()

    assert capabilities["type"] == "array"
    assert capabilities["items"] == {"$ref": "#/$defs/capability"}
    assert capabilities["minItems"] == 1
    assert capabilities["uniqueItems"] is True


@pytest.mark.parametrize(("name", "expected"), list(VALID_HELLOS.items()))
def test_a_hello_advertising_capabilities_parses_to_the_list(name: str, expected: list[str]) -> None:
    fixture = link_message_fixture("valid", name)

    message = LINK_MESSAGE_ADAPTER.validate_python(fixture)

    assert isinstance(message, HelloMessage)
    assert message.payload.capabilities == expected
    assert payload_of(validate.round_trip("link_message", fixture))["capabilities"] == expected


def test_a_hello_without_the_field_advertises_nothing_and_dumps_no_null() -> None:
    message = HelloMessage.model_validate(link_message_fixture("valid", "01_hello.json"))

    assert message.payload.capabilities is None
    assert "capabilities" not in message.payload.model_dump(mode="json")
    dumped = payload_of(validate.round_trip("link_message", link_message_fixture("valid", "01_hello.json")))
    assert "capabilities" not in dumped


def test_a_valid_hello_dumps_its_capabilities_and_no_null() -> None:
    message = HelloMessage.model_validate(link_message_fixture("valid", "65_hello_with_capabilities.json"))

    dumped = message.payload.model_dump(mode="json")

    assert dumped["capabilities"] == ["shape_effect"]
    assert None not in dumped.values()


@pytest.mark.parametrize(("name", "code"), list(INVALID_HELLOS.items()))
def test_each_invalid_capabilities_fixture_draws_its_own_error_type(name: str, code: str) -> None:
    assert refusal(HelloMessage, "link_message", name) == [(code, CAPABILITIES_LOC)]


@pytest.mark.parametrize("name", [*INVALID_HELLOS, ACK_WITH_CAPABILITIES])
def test_an_invalid_capabilities_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


def test_capabilities_on_an_ack_is_an_extra_key() -> None:
    assert refusal(AckMessage, "link_message", ACK_WITH_CAPABILITIES) == [("extra_forbidden", CAPABILITIES_LOC)]
    with pytest.raises(ValidationError) as caught:
        LINK_MESSAGE_ADAPTER.validate_python(link_message_fixture("invalid", ACK_WITH_CAPABILITIES))
    assert [error["type"] for error in caught.value.errors()] == ["extra_forbidden"]


def test_the_five_codes_are_distinct_and_are_the_capability_error_types() -> None:
    codes = [CAPABILITIES_NULL, CAPABILITIES_NOT_A_LIST, CAPABILITIES_EMPTY, CAPABILITY_UNKNOWN, CAPABILITY_DUPLICATE]

    assert len(set(codes)) == len(codes)
    assert frozenset(codes) == CAPABILITY_ERROR_TYPES


@pytest.mark.parametrize(
    ("value", "code"),
    [
        (None, CAPABILITIES_NULL),
        ("shape_effect", CAPABILITIES_NOT_A_LIST),
        ({"shape_effect": True}, CAPABILITIES_NOT_A_LIST),
        ([], CAPABILITIES_EMPTY),
        (["telepathy"], CAPABILITY_UNKNOWN),
        ([7], CAPABILITY_UNKNOWN),
        ([None], CAPABILITY_UNKNOWN),
        (["world_shaped", "world_shaped"], CAPABILITY_DUPLICATE),
        (["telepathy", "telepathy"], CAPABILITY_UNKNOWN),
    ],
    ids=["null", "string", "object", "empty", "unknown", "number", "null-member", "repeat", "unknown-before-repeat"],
)
def test_the_payload_refuses_with_one_code_per_case(value: object, code: str) -> None:
    with pytest.raises(ValidationError) as caught:
        HelloPayload.model_validate({"world": "world-1", "last_ack": 0, "capabilities": value})

    assert [(error["type"], tuple(error["loc"])) for error in caught.value.errors()] == [(code, ("capabilities",))]
