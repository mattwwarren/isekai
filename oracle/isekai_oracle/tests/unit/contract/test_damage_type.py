"""``damage_type`` is the one closed type vocabulary a strike or a simple effect may carry (RFC 0012 S1, D-TYPE).

Five values, in the operator's order: ``heat``, ``chill``, ``shock``, ``dark``,
``light``. It rides a simple effect and an Event (top level, never ``ctx``),
optional and never null: absent means untyped, and an untyped document behaves
and dumps exactly as before. ``dark`` and ``light`` are reserved -- the contract
accepts them, nothing in S1 offers, derives or applies them.

These tests sit beside ``test_fixtures.py``'s generic sweep rather than inside
it: the sweep proves the schema and the models agree on every fixture's
verdict, and says nothing about the order of the set, *which* key came back, or
which error a value outside the set draws -- the whole question for a closed
vocabulary whose absence is meaningful.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.effect import SimpleEffect
from isekai_oracle.contract.event import EVENT_DAMAGE_TYPE_FIELD, Event
from isekai_oracle.contract.link_message import LINK_MESSAGE_ADAPTER
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, link_message_fixture, payload_of
from isekai_oracle.tests.helpers.effects import make_simple, make_skill
from isekai_oracle.tests.helpers.events import make_event

VALUES = ["heat", "chill", "shock", "dark", "light"]
"""The operator's list, in order; asserted literally so a reorder is a failure."""
RESERVED = ("dark", "light")
IN_SET = "heat"
OUT_OF_SET = "magic"
SIMPLE_FIXTURE = "01_simple_add.json"
STRIKE_FIXTURE = "01_strike_hit.json"
EVENT_FRAME_FIXTURE = "02_event.json"
COMPOSED_FIXTURES = ["04_chain.json", "05_convert.json", "06_aura.json"]


def test_the_vocabulary_is_the_five_in_order() -> None:
    assert EVENT_DAMAGE_TYPE_FIELD == "damage_type"
    assert [member.value for member in DamageType] == VALUES
    assert validate.load_schema("common")["$defs"]["damage_type"]["enum"] == VALUES


def test_no_member_is_called_magic_and_the_description_is_the_minimal_tag() -> None:
    description = validate.load_schema("common")["$defs"]["damage_type"]["description"]

    assert not any("magic" in member.value for member in DamageType)
    assert "closed tag" in description
    assert "not a magic category" in description
    assert "decided elsewhere" in description
    assert "`dark` and `light` are reserved" in description
    assert "not offered to the model" in description
    assert len(description) < 400


@pytest.mark.parametrize("value", VALUES)
def test_every_value_is_valid_on_a_simple_effect_and_a_strike_event(value: str) -> None:
    effect = validate.check_document("effect", doc_fixture("effect", "valid", SIMPLE_FIXTURE) | {"damage_type": value})
    event = validate.check_document("event", doc_fixture("event", "valid", STRIKE_FIXTURE) | {"damage_type": value})

    assert effect.schema_valid, effect.detail
    assert effect.pydantic_valid, effect.detail
    assert event.schema_valid, event.detail
    assert event.pydantic_valid, event.detail


@pytest.mark.parametrize("value", RESERVED)
def test_reserved_values_are_accepted_by_the_contract(value: str) -> None:
    """Reserved is not refused: the contract and stored documents take them; only exposure waits (A3)."""
    effect_doc = doc_fixture("effect", "valid", SIMPLE_FIXTURE) | {"damage_type": value}
    event_doc = doc_fixture("event", "valid", STRIKE_FIXTURE) | {"damage_type": value}
    frame = link_message_fixture("valid", EVENT_FRAME_FIXTURE)
    payload_of(frame)["damage_type"] = value

    for doc_type, document in (("effect", effect_doc), ("event", event_doc)):
        check = validate.check_document(doc_type, document)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail
    assert SimpleEffect.model_validate(effect_doc).damage_type == value
    assert Event.model_validate(event_doc).damage_type == value
    LINK_MESSAGE_ADAPTER.validate_python(frame)
    dumped = validate.round_trip("event", event_doc)
    assert isinstance(dumped, dict)
    assert dumped["damage_type"] == value


def test_a_typed_effect_round_trips_its_type() -> None:
    dumped = validate.round_trip("effect", doc_fixture("effect", "valid", SIMPLE_FIXTURE) | {"damage_type": IN_SET})

    assert isinstance(dumped, dict)
    assert dumped["damage_type"] == IN_SET


def test_untyped_documents_dump_without_the_key() -> None:
    effect = validate.round_trip("effect", doc_fixture("effect", "valid", SIMPLE_FIXTURE))
    event = make_event().model_dump(mode="json", by_alias=True)

    assert isinstance(effect, dict)
    assert "damage_type" not in effect
    assert "damage_type" not in event


def test_a_typed_strike_event_dumps_with_its_type() -> None:
    dumped = make_event(verb="strike", damage_type=IN_SET).model_dump(mode="json", by_alias=True)

    assert dumped["damage_type"] == IN_SET


def test_a_typed_effect_inside_a_skill_dumps_its_type() -> None:
    dumped = make_skill([make_simple(damage_type=IN_SET)]).model_dump(mode="json", by_alias=True)

    assert dumped["effects"][0]["damage_type"] == IN_SET


def test_a_value_outside_the_five_is_refused_on_a_simple_effect() -> None:
    """``effect.json`` is a top-level ``oneOf``, so jsonschema reports the union; pydantic names the field."""
    document = doc_fixture("effect", "valid", SIMPLE_FIXTURE) | {"damage_type": OUT_OF_SET}

    result = validate.check_document("effect", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False
    assert result.detail is not None
    assert "not valid under any of the given schemas" in result.detail
    with pytest.raises(ValidationError) as caught:
        SimpleEffect.model_validate(document)
    assert any(error["type"] == "enum" and error["loc"][-1] == "damage_type" for error in caught.value.errors())


def test_a_value_outside_the_five_is_refused_on_an_event() -> None:
    document = doc_fixture("event", "valid", STRIKE_FIXTURE) | {"damage_type": OUT_OF_SET}

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False
    assert result.detail is not None
    assert "is not one of" in result.detail
    with pytest.raises(ValidationError) as caught:
        Event.model_validate(document)
    assert any(error["type"] == "enum" and error["loc"][-1] == "damage_type" for error in caught.value.errors())


@pytest.mark.parametrize(
    ("doc_type", "fixture", "model"),
    [("effect", SIMPLE_FIXTURE, SimpleEffect), ("event", STRIKE_FIXTURE, Event)],
    ids=["effect", "event"],
)
def test_an_explicit_null_is_refused(doc_type: str, fixture: str, model: type[SimpleEffect | Event]) -> None:
    document = doc_fixture(doc_type, "valid", fixture) | {"damage_type": None}

    result = validate.check_document(doc_type, document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False
    with pytest.raises(ValidationError, match="omitted, not null"):
        model.model_validate(document)


def test_a_damage_type_inside_ctx_is_refused() -> None:
    document = doc_fixture("event", "valid", STRIKE_FIXTURE)
    ctx = document["ctx"]
    assert isinstance(ctx, dict)
    ctx["damage_type"] = IN_SET

    result = validate.check_document("event", document)

    assert result.schema_valid is False
    assert result.pydantic_valid is False


@pytest.mark.parametrize("fixture", COMPOSED_FIXTURES)
def test_a_chain_convert_or_aura_effect_has_no_such_key(fixture: str) -> None:
    result = validate.check_document("effect", doc_fixture("effect", "valid", fixture) | {"damage_type": IN_SET})

    assert result.schema_valid is False
    assert result.pydantic_valid is False


@pytest.mark.parametrize("value", VALUES)
def test_a_link_event_frame_carries_every_value(value: str) -> None:
    frame = link_message_fixture("valid", EVENT_FRAME_FIXTURE)
    payload_of(frame)["damage_type"] = value

    LINK_MESSAGE_ADAPTER.validate_python(frame)


def test_a_link_event_frame_refuses_a_value_outside_the_five_at_the_payload_field() -> None:
    """The frame reaches ``event.json`` / ``Event`` by reference, so no second edit is needed for the signal."""
    frame = link_message_fixture("valid", EVENT_FRAME_FIXTURE)
    payload_of(frame)["damage_type"] = OUT_OF_SET

    with pytest.raises(ValidationError) as caught:
        LINK_MESSAGE_ADAPTER.validate_python(frame)
    assert any(
        error["type"] == "enum" and error["loc"] == ("event", "payload", "damage_type")
        for error in caught.value.errors()
    )


class TestDisabledDamageTypes:
    """RFC 0012 A3: the contract's five types, minus the two reserved for healing and necromancy."""

    def test_dark_and_light_are_disabled(self) -> None:
        assert frozenset({DamageType.DARK, DamageType.LIGHT}) == common.DISABLED_DAMAGE_TYPES
        assert {member.value for member in common.DISABLED_DAMAGE_TYPES} == set(RESERVED)

    def test_the_enabled_complement_is_heat_chill_shock_in_contract_order(self) -> None:
        enabled = tuple(member for member in DamageType if member not in common.DISABLED_DAMAGE_TYPES)

        assert enabled == (DamageType.HEAT, DamageType.CHILL, DamageType.SHOCK)
        assert not set(enabled) & common.DISABLED_DAMAGE_TYPES
        assert set(enabled) | common.DISABLED_DAMAGE_TYPES == set(DamageType)
