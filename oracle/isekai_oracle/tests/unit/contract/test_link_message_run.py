"""The run, named and closed on the wire, and the world's account on ``hello`` (RFC 0010 S1).

``hello.run`` names the run the connecting game is in, and ``hello.account`` is
the world's one paragraph for the turn it was written at. Both are optional and
never null -- absent, the way every other optional on this link is (#104).
``run_ended`` closes a run however it ends: ``death`` or ``returned``, and
never the oracle's own ``abandoned``, which does not travel. Unlike ``death``'s,
its ``epoch`` is required, because the game buffers the frame and resends the
identical one.

These sit beside ``test_fixtures.py``'s generic sweep because the sweep proves
only that the schema and the models agree on each fixture's verdict, not why.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_report import RunEndedPayload
from isekai_oracle.contract.link_session import MAX_ACCOUNT_TEXT_LEN, MAX_HELLO_ACTORS, Account, HelloPayload
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of

RUN = "run:epoch:abc123:7"
EPOCH = "epoch:abc123"
HELLO_REQUIRED_FIELDS = {"world", "last_ack"}
HELLO_RUN_FIELDS = {"run", "account"}
ACCOUNT_FIELDS = {"rotation", "text"}
RUN_ENDED_FIELDS = {"run", "reason", "deepest_floor", "actors", "epoch"}
WIRE_REASONS = {"death", "returned"}
HELLO: dict[str, JsonValue] = {"world": "world-1", "last_ack": 0}
RUN_ENDED: dict[str, JsonValue] = {
    "run": RUN,
    "reason": "death",
    "deepest_floor": 7,
    "actors": ["player:1"],
    "epoch": EPOCH,
}
VALID_HELLOS = [
    "46_hello_with_run.json",
    "47_hello_with_account.json",
    "48_hello_with_run_and_account.json",
]
VALID_RUN_ENDED = [
    "49_run_ended_death.json",
    "50_run_ended_returned.json",
    "51_run_ended_eight_actors.json",
]


def test_the_schema_and_the_model_name_the_same_hello_fields() -> None:
    schema = validate.load_schema("link_message")["$defs"]["hello"]

    assert set(schema["properties"]) == set(HelloPayload.model_fields)
    assert set(schema["properties"]) >= HELLO_RUN_FIELDS
    assert set(schema["required"]) == HELLO_REQUIRED_FIELDS, "run and account are optional"


def test_the_schema_and_the_model_name_the_same_account_fields() -> None:
    schema = validate.load_schema("link_message")["$defs"]["account"]

    assert set(schema["properties"]) == set(Account.model_fields) == ACCOUNT_FIELDS
    assert set(schema["required"]) == ACCOUNT_FIELDS
    assert schema["additionalProperties"] is False


def test_the_schema_and_the_model_name_the_same_run_ended_fields() -> None:
    schema = validate.load_schema("link_message")["$defs"]["run_ended"]

    assert set(schema["properties"]) == set(RunEndedPayload.model_fields) == RUN_ENDED_FIELDS
    assert set(schema["required"]) == RUN_ENDED_FIELDS, "every run_ended field is required, epoch included"
    assert schema["additionalProperties"] is False


def test_run_ended_is_a_link_message_type() -> None:
    assert "run_ended" in validate.load_schema("link_message")["properties"]["type"]["enum"]


def test_the_wire_reasons_are_death_and_returned_only() -> None:
    """``abandoned`` is the oracle's own close for a run a dead process left open; it never travels."""
    schema = validate.load_schema("link_message")["$defs"]["run_ended"]

    assert set(schema["properties"]["reason"]["enum"]) == WIRE_REASONS
    for reason in WIRE_REASONS:
        assert RunEndedPayload.model_validate({**RUN_ENDED, "reason": reason}).reason == reason
    with pytest.raises(ValidationError):
        RunEndedPayload.model_validate({**RUN_ENDED, "reason": "abandoned"})


def test_the_run_ended_actors_items_are_non_empty_strings() -> None:
    schema = validate.load_schema("link_message")["$defs"]["run_ended"]
    actors = schema["properties"]["actors"]

    assert actors["items"] == {"type": "string", "minLength": 1}
    assert actors["minItems"] == 1
    assert actors["maxItems"] == MAX_HELLO_ACTORS


@pytest.mark.parametrize("name", VALID_HELLOS)
def test_a_hello_carrying_run_or_account_round_trips(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    dumped = validate.round_trip("link_message", fixture)

    assert payload_of(dumped) == {"actors": [], "taunts": [], **payload_of(fixture)}


@pytest.mark.parametrize("name", VALID_RUN_ENDED)
def test_a_run_ended_frame_round_trips(name: str) -> None:
    fixture = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", fixture) == fixture


@pytest.mark.parametrize("name", ["01_hello.json", "19_hello_with_actors.json"])
def test_a_hello_without_run_or_account_dumps_without_either_key(name: str) -> None:
    """Absent goes out as absent, never as a null; ``actors`` and ``taunts`` still collapse to ``[]``."""
    payload = payload_of(validate.round_trip("link_message", link_message_fixture("valid", name)))

    assert not HELLO_RUN_FIELDS & set(payload)
    assert payload["actors"] == payload_of(link_message_fixture("valid", name)).get("actors", [])
    assert payload["taunts"] == []


def test_a_hello_parsed_without_run_or_account_holds_none() -> None:
    hello = HelloPayload.model_validate(HELLO)

    assert (hello.run, hello.account) == (None, None)


@pytest.mark.parametrize("field", sorted(HELLO_RUN_FIELDS))
def test_an_explicit_null_run_or_account_is_refused(field: str) -> None:
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        HelloPayload.model_validate({**HELLO, field: None})


@pytest.mark.parametrize("name", ["56_hello_run_null.json", "57_hello_account_null.json"], ids=["run", "account"])
def test_a_null_run_or_account_fixture_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"
    assert check.detail is not None
    assert "must be omitted, not null" in check.detail


def test_account_text_is_bounded_at_six_hundred_characters() -> None:
    at_limit: dict[str, JsonValue] = {"rotation": 0, "text": "a" * MAX_ACCOUNT_TEXT_LEN}
    over: dict[str, JsonValue] = {"rotation": 0, "text": "a" * (MAX_ACCOUNT_TEXT_LEN + 1)}

    assert Account.model_validate(at_limit).text == at_limit["text"]
    with pytest.raises(ValidationError, match="at most 600 characters"):
        Account.model_validate(over)
    assert validate.check_document("link_message", _hello_frame(account=at_limit)).schema_valid
    over_check = validate.check_document("link_message", _hello_frame(account=over))
    assert not over_check.schema_valid
    assert not over_check.pydantic_valid


def test_the_too_long_account_fixture_is_refused_on_both_sides() -> None:
    check = validate.check_document(
        "link_message", link_message_fixture("invalid", "61_hello_account_text_too_long.json")
    )

    assert not check.schema_valid
    assert not check.pydantic_valid
    assert check.detail is not None
    assert "at most 600 characters" in check.detail


@pytest.mark.parametrize("reason", ["abandoned", "quit"])
def test_a_reason_outside_the_wire_set_is_refused_naming_the_reason(reason: str) -> None:
    fixture = {"abandoned": "64_run_ended_reason_abandoned.json", "quit": "65_run_ended_reason_quit.json"}[reason]

    check = validate.check_document("link_message", link_message_fixture("invalid", fixture))

    assert not check.schema_valid, f"the schema accepted reason {reason}"
    assert not check.pydantic_valid, f"the model accepted reason {reason}"
    assert check.detail is not None
    assert f"'{reason}' is not one of ['death', 'returned']" in check.detail
    assert "Input should be 'death' or 'returned'" in check.detail


@pytest.mark.parametrize(
    "name",
    [
        "67_run_ended_epoch_missing.json",
        "68_run_ended_epoch_empty_string.json",
        "69_run_ended_run_missing.json",
        "70_run_ended_run_empty_string.json",
    ],
)
def test_a_run_ended_missing_or_emptying_run_or_epoch_is_refused_on_both_sides(name: str) -> None:
    check = validate.check_document("link_message", link_message_fixture("invalid", name))

    assert not check.schema_valid, f"the schema accepted {name}"
    assert not check.pydantic_valid, f"the model accepted {name}"


def test_an_epoch_is_required_on_run_ended() -> None:
    with pytest.raises(ValidationError, match="Field required"):
        RunEndedPayload.model_validate({key: value for key, value in RUN_ENDED.items() if key != "epoch"})


def test_an_empty_string_actor_is_refused_on_both_sides() -> None:
    check = validate.check_document(
        "link_message", link_message_fixture("invalid", "74_run_ended_actor_empty_string.json")
    )

    assert not check.schema_valid, "the schema accepted an empty-string actor"
    assert not check.pydantic_valid, "the model accepted an empty-string actor"
    assert check.detail is not None
    assert "should be non-empty" in check.detail
    assert "at least 1 character" in check.detail


@pytest.mark.parametrize("count", [0, MAX_HELLO_ACTORS + 1])
def test_run_ended_actors_are_one_to_eight(count: int) -> None:
    actors: list[JsonValue] = [f"player:{index}" for index in range(1, count + 1)]

    with pytest.raises(ValidationError):
        RunEndedPayload.model_validate({**RUN_ENDED, "actors": actors})


def _hello_frame(**extra: JsonValue) -> dict[str, JsonValue]:
    return {"type": "hello", "seq": 1, "payload": {**HELLO, **extra}}
