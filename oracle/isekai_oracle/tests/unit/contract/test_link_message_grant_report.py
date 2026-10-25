"""What the game did with one ``grant`` frame: the ``grant_report`` frame (#786).

``grant_report`` travels game-to-oracle only, and it is not an Event: it never
reaches credit or motif detection. It names the grant it reports on by
``actor``, ``skill_id`` and ``grant_seq`` (the oracle's own outbound ``seq`` of
the grant frame, named apart from ``ack.payload.seq``'s watermark), says
``applied`` or ``refused``, and carries a closed ``reason`` exactly when the
outcome is ``refused``, never null. JSON Schema states the reason rule with
``if``/``then``/``else``; the model enforces it by name
(``grant_report_reason_missing``, ``grant_report_reason_unexpected``).

These sit beside ``test_fixtures.py``'s sweep, which proves only that the
schema and the models agree on each fixture's verdict.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER, GrantReportMessage, LinkMessage
from isekai_oracle.contract.link_report import (
    GRANT_REPORT_OUTCOMES,
    GRANT_REPORT_REASON_MISSING,
    GRANT_REPORT_REASON_UNEXPECTED,
    GRANT_REPORT_REASONS,
    GrantReportPayload,
)
from isekai_oracle.tests.helpers.contract_fixtures import (
    grant_report_frame,
    link_message_fixture,
    payload_of,
    refusal,
)

GRANT_REPORT_FIELDS = {"actor", "skill_id", "grant_seq", "outcome", "reason"}
GRANT_REPORT_REQUIRED = {"actor", "skill_id", "grant_seq", "outcome"}
OUTCOMES = ["applied", "refused"]
REASONS = ["frame_invalid", "apply_failed", "motif_refused"]
VALID_GRANT_REPORTS = [
    "77_grant_report_applied.json",
    "78_grant_report_refused_frame_invalid.json",
    "79_grant_report_refused_motif_refused.json",
    "80_grant_report_refused_apply_failed.json",
]
INVALID_GRANT_REPORTS = [
    "118_grant_report_outcome_unknown.json",
    "119_grant_report_refused_without_reason.json",
    "120_grant_report_applied_with_reason.json",
    "121_grant_report_reason_unknown.json",
    "122_grant_report_reason_null.json",
    "123_grant_report_actor_missing.json",
    "124_grant_report_skill_id_empty.json",
    "125_grant_report_grant_seq_zero.json",
    "126_grant_report_grant_seq_missing.json",
    "127_grant_report_unknown_key.json",
]
ACTOR = "player:1"
SKILL_ID = "skill:mined-1"


def _grant_report_schema() -> dict[str, JsonValue]:
    schema: dict[str, JsonValue] = validate.load_schema("link_message")["$defs"]["grant_report"]
    return schema


def _property(name: str) -> dict[str, JsonValue]:
    properties = _grant_report_schema()["properties"]
    assert isinstance(properties, dict)
    definition = properties[name]
    assert isinstance(definition, dict)
    return definition


def _payload(**fields: JsonValue) -> dict[str, JsonValue]:
    return {"actor": ACTOR, "skill_id": SKILL_ID, "grant_seq": 12, **fields}


def test_the_schema_and_the_model_name_the_same_fields() -> None:
    schema = _grant_report_schema()
    properties = schema["properties"]
    required = schema["required"]
    assert isinstance(properties, dict)
    assert isinstance(required, list)

    assert set(properties) == set(GrantReportPayload.model_fields) == GRANT_REPORT_FIELDS
    assert set(required) == GRANT_REPORT_REQUIRED, "reason is required only on a refusal"
    assert {name for name, field in GrantReportPayload.model_fields.items() if field.is_required()} == (
        GRANT_REPORT_REQUIRED
    )
    assert schema["additionalProperties"] is False


def test_the_closed_vocabularies_are_the_same_on_both_sides() -> None:
    assert _property("outcome")["enum"] == OUTCOMES == list(GRANT_REPORT_OUTCOMES)
    assert _property("reason")["enum"] == REASONS == list(GRANT_REPORT_REASONS)
    grant_seq = _property("grant_seq")
    assert grant_seq["type"] == "integer"
    assert grant_seq["minimum"] == 1


def test_grant_report_is_the_last_link_message_type_and_a_union_member() -> None:
    schema = validate.load_schema("link_message")
    branches = [branch["if"]["properties"]["type"]["const"] for branch in schema["allOf"]]

    assert schema["properties"]["type"]["enum"][-1] == "grant_report"
    assert "grant_report" in branches
    union = get_args(get_args(LinkMessage)[0])
    assert GrantReportMessage in union
    assert len(union) == len(schema["properties"]["type"]["enum"]) == 17


def test_the_schema_states_the_reason_rule_with_if_then_else() -> None:
    rules = _grant_report_schema()["allOf"]

    assert rules == [
        {
            "if": {"properties": {"outcome": {"const": "refused"}}, "required": ["outcome"]},
            "then": {"required": ["reason"]},
            "else": {"not": {"required": ["reason"]}},
        }
    ]


def test_an_applied_report_with_a_reason_is_refused_by_name() -> None:
    with pytest.raises(ValidationError) as caught:
        GrantReportPayload.model_validate(_payload(outcome="applied", reason="frame_invalid"))

    assert [error["type"] for error in caught.value.errors()] == [GRANT_REPORT_REASON_UNEXPECTED]


def test_a_refused_report_without_a_reason_is_refused_by_name() -> None:
    with pytest.raises(ValidationError) as caught:
        GrantReportPayload.model_validate(_payload(outcome="refused"))

    assert [error["type"] for error in caught.value.errors()] == [GRANT_REPORT_REASON_MISSING]


def test_an_explicit_null_reason_is_refused() -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        GrantReportPayload.model_validate(_payload(outcome="refused", reason=None))


def test_the_named_refusals_are_what_the_invalid_fixtures_draw() -> None:
    missing = refusal(GrantReportMessage, "link_message", "119_grant_report_refused_without_reason.json")
    unexpected = refusal(GrantReportMessage, "link_message", "120_grant_report_applied_with_reason.json")

    assert missing == [(GRANT_REPORT_REASON_MISSING, ("payload",))]
    assert unexpected == [(GRANT_REPORT_REASON_UNEXPECTED, ("payload",))]


@pytest.mark.parametrize("name", VALID_GRANT_REPORTS)
def test_a_grant_report_frame_round_trips(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    assert isinstance(LINK_MESSAGE_ADAPTER.validate_python(fixture), GrantReportMessage)
    assert validate.round_trip("link_message", fixture) == fixture


def test_an_applied_report_dumps_without_a_reason_key() -> None:
    payload = payload_of(validate.round_trip("link_message", link_message_fixture("valid", VALID_GRANT_REPORTS[0])))

    assert "reason" not in payload
    assert payload["outcome"] == "applied"


@pytest.mark.parametrize("name", INVALID_GRANT_REPORTS)
def test_an_invalid_grant_report_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


@pytest.mark.parametrize("reason", [None, *REASONS])
def test_the_frame_builder_is_valid_on_both_sides(reason: str | None) -> None:
    frame = grant_report_frame(4, "player:7", "skill:other", 99, reason)

    check = validate.check_document("link_message", frame)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    payload = payload_of(frame)
    assert (payload["actor"], payload["skill_id"], payload["grant_seq"], frame["seq"]) == (
        "player:7",
        "skill:other",
        99,
        4,
    )
    assert payload["outcome"] == ("applied" if reason is None else "refused")
    assert payload.get("reason") == reason


def test_the_schema_carries_the_semantic_sentences() -> None:
    description = _grant_report_schema()["description"]
    assert isinstance(description, str)

    assert "Game-to-oracle only, and not an Event" in description
    assert "`reason` is present exactly when `outcome` is `refused`, and never null" in description
    grant_seq = _property("grant_seq")["description"]
    assert isinstance(grant_seq, str)
    assert "Named `grant_seq`, not `seq`" in grant_seq
