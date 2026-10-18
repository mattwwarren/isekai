"""``resist_applied``: the resistance that scaled a landed typed strike's HP damage (RFC 0012 B4, D-TYPE).

Optional and never null, a number in the resistance range -1 to 1, top level
and never in ``ctx``, and only beside a ``damage_type`` (the schema's
``dependentRequired``). The authority stamps it from the same clamped value
its damage multiplier used, so it is ``0.0`` when the target's table names no
entry, and leaves it off an untyped strike and every strike that did not
land. D-TYPE is an RFC 0012 proposal, not yet in ARCHITECTURE.md.

Beside ``test_fixtures.py``'s sweep for the same reason ``test_damage_type.py``
is: the sweep proves the schema and the models agree on each fixture's verdict,
not which error a refusal draws or what an emitted event dumps.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle import contract
from isekai_oracle.contract import validate
from isekai_oracle.contract.event import EVENT_RESIST_APPLIED_FIELD, Event
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, link_message_fixture, payload_of
from isekai_oracle.tests.helpers.events import make_event

RESISTED_FIXTURE = "11_strike_typed_resisted.json"
MISSED_FIXTURE = "12_strike_typed_missed.json"
UNTYPED_FIXTURE = "01_strike_hit.json"
EVENT_FRAME_FIXTURE = "02_event.json"
IN_RANGE = (-1.0, -0.5, 0.0, 0.5, 1.0)
OUT_OF_RANGE = (-1.5, 1.5)


def test_the_field_is_named_and_re_exported() -> None:
    assert EVENT_RESIST_APPLIED_FIELD == "resist_applied"
    assert contract.EVENT_RESIST_APPLIED_FIELD == EVENT_RESIST_APPLIED_FIELD
    assert "EVENT_RESIST_APPLIED_FIELD" in contract.__all__


def test_a_landed_typed_strike_round_trips_its_resistance() -> None:
    document = doc_fixture("event", "valid", RESISTED_FIXTURE)

    event = Event.model_validate(document)
    dumped = validate.round_trip("event", document)

    assert event.resist_applied == 0.5
    assert isinstance(dumped, dict)
    assert dumped[EVENT_RESIST_APPLIED_FIELD] == 0.5
    assert dumped["damage_type"] == "heat"


@pytest.mark.parametrize("value", IN_RANGE)
def test_every_value_in_the_resistance_range_is_accepted(value: float) -> None:
    document = doc_fixture("event", "valid", RESISTED_FIXTURE) | {EVENT_RESIST_APPLIED_FIELD: value}

    result = validate.check_document("event", document)

    assert result.schema_valid, result.detail
    assert result.pydantic_valid, result.detail


def test_a_typed_strike_that_missed_dumps_without_the_key() -> None:
    dumped = validate.round_trip("event", doc_fixture("event", "valid", MISSED_FIXTURE))

    assert isinstance(dumped, dict)
    assert dumped["damage_type"] == "heat"
    assert EVENT_RESIST_APPLIED_FIELD not in dumped


def test_an_untyped_event_dumps_without_the_key() -> None:
    fixture = validate.round_trip("event", doc_fixture("event", "valid", UNTYPED_FIXTURE))
    built = make_event(verb="strike").model_dump(mode="json", by_alias=True)

    assert isinstance(fixture, dict)
    assert EVENT_RESIST_APPLIED_FIELD not in fixture
    assert EVENT_RESIST_APPLIED_FIELD not in built


def test_a_built_typed_event_dumps_its_resistance() -> None:
    dumped = make_event(verb="strike", damage_type="heat", resist_applied=-0.5).model_dump(mode="json", by_alias=True)

    assert dumped[EVENT_RESIST_APPLIED_FIELD] == -0.5


def test_an_explicit_null_is_refused() -> None:
    document = doc_fixture("event", "valid", RESISTED_FIXTURE) | {EVENT_RESIST_APPLIED_FIELD: None}

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False
    with pytest.raises(ValidationError, match="omitted, not null"):
        Event.model_validate(document)


@pytest.mark.parametrize("value", OUT_OF_RANGE)
def test_a_value_outside_the_resistance_range_is_refused(value: float) -> None:
    document = doc_fixture("event", "valid", RESISTED_FIXTURE) | {EVENT_RESIST_APPLIED_FIELD: value}

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False
    with pytest.raises(ValidationError) as caught:
        Event.model_validate(document)
    assert any(error["loc"] == (EVENT_RESIST_APPLIED_FIELD,) for error in caught.value.errors())


def test_a_resistance_without_a_type_is_refused() -> None:
    document = doc_fixture("event", "valid", RESISTED_FIXTURE)
    del document["damage_type"]

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.detail is not None
    assert "'damage_type' is a dependency of 'resist_applied'" in result.detail
    assert result.pydantic_valid is False
    with pytest.raises(ValidationError, match="requires damage_type"):
        Event.model_validate(document)


def test_a_resistance_inside_ctx_is_refused() -> None:
    document = doc_fixture("event", "valid", UNTYPED_FIXTURE)
    ctx = document["ctx"]
    assert isinstance(ctx, dict)
    ctx[EVENT_RESIST_APPLIED_FIELD] = 0.5

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False


def test_a_link_event_frame_carries_it() -> None:
    frame = link_message_fixture("valid", EVENT_FRAME_FIXTURE)
    payload = payload_of(frame)
    payload["damage_type"] = "heat"
    payload[EVENT_RESIST_APPLIED_FIELD] = 0.5

    LINK_MESSAGE_ADAPTER.validate_python(frame)


def test_a_link_event_frame_refuses_it_without_a_type() -> None:
    frame = link_message_fixture("valid", EVENT_FRAME_FIXTURE)
    payload = payload_of(frame)
    payload.pop("damage_type", None)
    payload[EVENT_RESIST_APPLIED_FIELD] = 0.5

    with pytest.raises(ValidationError, match="requires damage_type"):
        LINK_MESSAGE_ADAPTER.validate_python(frame)
