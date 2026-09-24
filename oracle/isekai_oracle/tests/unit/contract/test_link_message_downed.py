"""The downed state's two frames and the death that ends it (D-DOWNED, D-DEATH, RFC 0006 S2).

``downed`` says a body's HP reached zero and it is downed rather than dead, and
which of the run's downings this is (D-RATCHET); ``panel_resolved`` says which
of the five options it then took, how that option resolved, what paid for it
(D-SACRIFICE, RFC 0007 S1), and what it cost in the payer's own units. The death
that ends a downed state is the ordinary ``death`` frame. It now carries RFC 0007
S2's optional ``kept_skill``, but that growth is unrelated to the pairing these
tests cover, so the only thing tying the two together on the wire is stream
order plus ``actor`` -- and a contract cannot cross-validate two frames, which
is exactly why the fixtures
come in matched pairs and the linkage is asserted here rather than in a schema.

These tests sit beside ``test_fixtures.py``'s generic sweep for
``test_link_message_calm.py``'s reason: the sweep proves both validators reach
the same verdict on every fixture and says nothing about *why* one was refused.
An option outside the closed set has to be refused for being outside the set,
not for some unrelated key, or the fixture proves nothing about the grammar.
"""

from __future__ import annotations

from typing import get_args

import pytest
from pydantic import BaseModel, JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DownedOption
from isekai_oracle.contract.link_message import (
    LINK_MESSAGE_ADAPTER,
    DeathPayload,
    DownedPayload,
    LinkMessage,
    PanelResolvedPayload,
)
from isekai_oracle.tests.helpers.contract_fixtures import (
    DOWNED_FIXTURE,
    PANEL_FIXTURE,
    downed_sequence,
    link_message_fixture,
)

DOWNED_OPTIONS = {"struggle", "aggress", "escape", "call_out", "let_go"}
PAID_WITH = {"hp_max", "skill", "scar"}
DEATH_REQUIRED_FIELDS = {"actor", "floor", "killer", "t_ms"}
OPTIONAL_DEATH_FIELDS = {"kept_skill", "epoch"}
OPTIONAL_DOWNED_FIELDS = {"downing_ordinal"}
OPTIONAL_PANEL_FIELDS = {"paid_with", "skill_id", "epoch"}
BELOW_MINIMUM = "is less than the minimum of 0"
NOT_IN_THE_SET = "is not one of"
SKILL_ID_REQUIRED = "'skill_id' is a required property"
SKILL_ID_FORBIDDEN = "should not be valid under"


def _payload_of(document: dict[str, JsonValue]) -> dict[str, JsonValue]:
    """One frame's payload, narrowed from ``JsonValue`` for the assertions."""
    payload = document["payload"]
    assert isinstance(payload, dict)
    return payload


def _with_payload_field(kind: str, name: str, field: str, value: JsonValue) -> dict[str, JsonValue]:
    """A fixture frame with one payload field replaced, for the cases no fixture carries."""
    document = link_message_fixture(kind, name)
    _payload_of(document)[field] = value
    return document


def _link_message_types() -> set[str]:
    """The ``type`` literal of every member of the discriminated union.

    ``LinkMessage`` is an ``Annotated`` union, so the first ``get_args`` peels
    the annotation off and the second names the members.
    """
    members = get_args(get_args(LinkMessage)[0])
    names: set[str] = set()
    for member in members:
        (literal,) = get_args(member.model_fields["type"].annotation)
        names.add(str(literal))
    return names


def test_the_schema_and_the_model_name_the_same_downed_fields() -> None:
    downed_schema = validate.load_schema("link_message")["$defs"]["downed"]

    assert set(downed_schema["properties"]) == set(DownedPayload.model_fields)
    assert set(downed_schema["required"]) == set(DownedPayload.model_fields) - OPTIONAL_DOWNED_FIELDS, (
        "every downed field but the downing ordinal is required"
    )
    assert downed_schema["additionalProperties"] is False


def test_the_schema_and_the_model_name_the_same_panel_resolved_fields() -> None:
    panel_schema = validate.load_schema("link_message")["$defs"]["panel_resolved"]

    assert set(panel_schema["properties"]) == set(PanelResolvedPayload.model_fields)
    assert set(panel_schema["required"]) == set(PanelResolvedPayload.model_fields) - OPTIONAL_PANEL_FIELDS, (
        "every panel field but the payer, its skill and the game's epoch is required"
    )
    assert panel_schema["additionalProperties"] is False


def test_the_downed_panel_is_a_closed_set_of_five() -> None:
    """let_go is the fifth answer (RFC 0007); the fallthrough when none is payable is still death (D-DEATH)."""
    schema_enum = set(validate.load_schema("common")["$defs"]["downed_option"]["enum"])

    assert schema_enum == DOWNED_OPTIONS


def test_what_pays_for_an_option_is_a_closed_set_of_three() -> None:
    """The ceiling, a skill's proficiency, or a scar (D-SACRIFICE); embers are not a general sacrifice."""
    schema_enum = set(validate.load_schema("common")["$defs"]["paid_with"]["enum"])

    assert schema_enum == PAID_WITH


def test_the_type_enum_names_exactly_the_union_members() -> None:
    """The schema's type list and the pydantic union are two enumerations of one set; nothing guarded them before."""
    schema_types = set(validate.load_schema("link_message")["properties"]["type"]["enum"])

    assert schema_types == _link_message_types()


@pytest.mark.parametrize("option", list(DownedOption), ids=lambda option: str(option.value))
def test_a_downed_sequence_validates_on_both_validators(option: DownedOption) -> None:
    """downed, then the panel resolution, then the death -- for each of the five options."""
    for frame in downed_sequence(option.value):
        check = validate.check_document("link_message", frame)

        assert check.schema_valid, f"{frame['type']} ({option.value}) fails the schema: {check.detail}"
        assert check.pydantic_valid, f"{frame['type']} ({option.value}) fails the models: {check.detail}"


@pytest.mark.parametrize("option", list(DownedOption), ids=lambda option: str(option.value))
def test_a_downed_sequence_survives_the_round_trip(option: DownedOption) -> None:
    """What the oracle emits has to be what it accepts, the same gap #104 opened on a grant."""
    for frame in downed_sequence(option.value):
        check = validate.check_document("link_message", validate.round_trip("link_message", frame))

        assert check.schema_valid, f"{frame['type']} ({option.value}) fails the schema after a round trip"
        assert check.pydantic_valid, f"{frame['type']} ({option.value}) fails the models after a round trip"


LINKED_PAIRS = [
    (DOWNED_FIXTURE, "30_death_after_downed.json"),
    ("24_downed_by_self.json", "31_death_after_downed_by_self.json"),
]


@pytest.mark.parametrize(("downed_name", "death_name"), LINKED_PAIRS)
def test_the_death_that_ends_a_downed_state_carries_its_downed_by_as_the_killer(
    downed_name: str, death_name: str
) -> None:
    """The one cross-frame claim the contract cannot make, so a fixture pair makes it instead."""
    downed = _payload_of(link_message_fixture("valid", downed_name))
    death = _payload_of(link_message_fixture("valid", death_name))

    assert death["killer"] == downed["downed_by"]
    assert death["actor"] == downed["actor"]
    assert death["floor"] == downed["floor"]


def test_a_bleed_downs_a_body_by_its_own_id() -> None:
    """A bodily-harm bleed has no other attacker, so the killer recorded is self (D-BLEED)."""
    downed = _payload_of(link_message_fixture("valid", "24_downed_by_self.json"))
    death = _payload_of(link_message_fixture("valid", "31_death_after_downed_by_self.json"))

    assert downed["downed_by"] == downed["actor"]
    assert death["killer"] == death["actor"]


PINNED_INVALID: list[tuple[str, type[BaseModel], tuple[str, ...], str]] = [
    ("24_panel_option_outside_the_set.json", PanelResolvedPayload, ("option",), NOT_IN_THE_SET),
    ("25_panel_option_call_out_with_a_space.json", PanelResolvedPayload, ("option",), NOT_IN_THE_SET),
    ("26_panel_option_is_a_verb.json", PanelResolvedPayload, ("option",), NOT_IN_THE_SET),
    ("28_panel_outcome_outside_the_set.json", PanelResolvedPayload, ("outcome",), NOT_IN_THE_SET),
    ("30_death_with_panel_option.json", DeathPayload, ("panel_option",), "Additional properties are not allowed"),
    ("33_panel_skill_missing_skill_id.json", PanelResolvedPayload, (), SKILL_ID_REQUIRED),
    ("34_panel_skill_id_without_skill_paid_with.json", PanelResolvedPayload, (), SKILL_ID_FORBIDDEN),
    ("35_panel_paid_with_outside_the_set.json", PanelResolvedPayload, ("paid_with",), NOT_IN_THE_SET),
    ("36_downed_downing_ordinal_zero.json", DownedPayload, ("downing_ordinal",), "is less than the minimum of 1"),
]


@pytest.mark.parametrize(("name", "model", "loc", "fragment"), PINNED_INVALID)
def test_a_pinned_invalid_fixture_is_refused_for_its_own_reason(
    name: str, model: type[BaseModel], loc: tuple[str, ...], fragment: str
) -> None:
    """Both validators refuse it, the schema names the grammar it broke, and both models name the field."""
    document = link_message_fixture("invalid", name)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    assert fragment in (check.detail or ""), f"{name}: refused for the wrong reason ({check.detail})"

    with pytest.raises(ValidationError) as payload_error:
        model.model_validate(_payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == loc

    with pytest.raises(ValidationError) as frame_error:
        LINK_MESSAGE_ADAPTER.validate_python(document)
    assert frame_error.value.errors()[0]["loc"] == (document["type"], "payload", *loc)


@pytest.mark.parametrize(
    ("option", "fragment"),
    [("Struggle", NOT_IN_THE_SET), ("", NOT_IN_THE_SET), (None, "is not of type 'string'")],
    ids=["capitalized", "empty", "null"],
)
def test_an_option_the_fixtures_do_not_carry_is_refused_naming_option(option: JsonValue, fragment: str) -> None:
    """A non-string option trips ``type`` before ``enum``, because ``type`` precedes it in the schema."""
    document = _with_payload_field("valid", PANEL_FIXTURE, "option", option)

    with pytest.raises(ValidationError) as payload_error:
        PanelResolvedPayload.model_validate(_payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == ("option",)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    assert fragment in (check.detail or ""), f"option {option!r}: refused for the wrong reason ({check.detail})"


IN_MEMORY_FIELDS: list[tuple[type[BaseModel], str, str, JsonValue, str]] = [
    (PanelResolvedPayload, PANEL_FIXTURE, "outcome", "died", NOT_IN_THE_SET),
    (PanelResolvedPayload, PANEL_FIXTURE, "cost", -1, BELOW_MINIMUM),
    (PanelResolvedPayload, PANEL_FIXTURE, "hp_max", -1, BELOW_MINIMUM),
    (DownedPayload, DOWNED_FIXTURE, "hp_max", -1, BELOW_MINIMUM),
    (DownedPayload, DOWNED_FIXTURE, "downing_ordinal", -1, "is less than the minimum of 1"),
    (DownedPayload, DOWNED_FIXTURE, "downing_ordinal", 1.5, "is not of type 'integer'"),
    (DownedPayload, DOWNED_FIXTURE, "downing_ordinal", None, "is not of type 'integer'"),
    (PanelResolvedPayload, PANEL_FIXTURE, "paid_with", None, "is not of type 'string'"),
    (PanelResolvedPayload, PANEL_FIXTURE, "paid_with", "Skill", NOT_IN_THE_SET),
    (PanelResolvedPayload, "34_panel_paid_with_skill.json", "skill_id", "", "should be non-empty"),
    (PanelResolvedPayload, "34_panel_paid_with_skill.json", "skill_id", None, "is not of type 'string'"),
]


@pytest.mark.parametrize(("model", "name", "field", "value", "fragment"), IN_MEMORY_FIELDS)
def test_a_field_outside_its_grammar_is_refused_naming_that_field(
    model: type[BaseModel], name: str, field: str, value: JsonValue, fragment: str
) -> None:
    document = _with_payload_field("valid", name, field, value)

    with pytest.raises(ValidationError) as payload_error:
        model.model_validate(_payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == (field,)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert fragment in (check.detail or ""), f"{field}={value!r}: refused for the wrong reason ({check.detail})"


PAID_WITH_FIXTURES = [
    ("33_panel_paid_with_hp_max.json", "hp_max"),
    ("34_panel_paid_with_skill.json", "skill"),
    ("35_panel_paid_with_scar.json", "scar"),
]


@pytest.mark.parametrize(("name", "payer"), PAID_WITH_FIXTURES)
def test_a_panel_paid_with_each_source_validates_and_round_trips(name: str, payer: str) -> None:
    """RFC 0007 S1: each payer validates on both sides and survives the oracle's own serializer unchanged."""
    document = link_message_fixture("valid", name)
    assert _payload_of(document)["paid_with"] == payer

    check = validate.check_document("link_message", document)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail

    dumped = validate.round_trip("link_message", document)
    assert dumped == document, "the payer and its skill must come back exactly as they went out"


def test_a_skill_payment_names_the_skill_that_paid() -> None:
    payload = PanelResolvedPayload.model_validate(
        _payload_of(link_message_fixture("valid", "34_panel_paid_with_skill.json"))
    )

    assert payload.skill_id == "skill:answering-step"


def test_a_let_go_validates_and_round_trips() -> None:
    """RFC 0007 S1: let_go is the fifth option, pays nothing, and is not coupled to any payer."""
    document = link_message_fixture("valid", "36_panel_let_go.json")

    check = validate.check_document("link_message", document)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("link_message", document) == document


def test_a_panel_with_no_payer_named_is_paid_from_the_ceiling() -> None:
    """Absent means hp_max, so a pre-RFC-0007 frame keeps validating and goes back out without the key."""
    document = link_message_fixture("valid", PANEL_FIXTURE)
    assert "paid_with" not in _payload_of(document)

    payload = PanelResolvedPayload.model_validate(_payload_of(document))
    assert payload.paid_with is None
    assert validate.round_trip("link_message", document) == document


def test_a_skill_id_on_a_panel_that_names_no_payer_is_refused() -> None:
    """The symmetric half of the pairing, for the implicit ceiling: no payer named means no skill paid."""
    document = link_message_fixture("valid", PANEL_FIXTURE)
    _payload_of(document)["skill_id"] = "skill:answering-step"

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    assert SKILL_ID_FORBIDDEN in (check.detail or ""), check.detail


@pytest.mark.parametrize(("name", "ordinal"), [(DOWNED_FIXTURE, 1), ("24_downed_by_self.json", 4)])
def test_a_downed_frame_carries_its_downing_ordinal_through_the_round_trip(name: str, ordinal: int) -> None:
    """RFC 0007 S1: the run's downing count rides the downed frame and comes back unchanged."""
    document = link_message_fixture("valid", name)

    payload = DownedPayload.model_validate(_payload_of(document))
    assert payload.downing_ordinal == ordinal
    assert validate.round_trip("link_message", document) == document


def test_a_downed_frame_without_an_ordinal_still_validates_and_goes_out_without_one() -> None:
    """Absent means not yet counted: live traffic from a game without the ratchet keeps validating."""
    document = link_message_fixture("valid", DOWNED_FIXTURE)
    del _payload_of(document)["downing_ordinal"]

    check = validate.check_document("link_message", document)
    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("link_message", document) == document


def test_the_death_frame_is_frozen_except_for_kept_skill_and_epoch() -> None:
    """A death from downed is the ordinary death frame; its shape is frozen and this is the pin.

    RFC 0007 S2's optional ``kept_skill`` and #335's optional ``epoch`` are the
    two fields it has grown, and neither grew for this pairing -- one for the
    kept-skill death path, one for replay dedup across a game restart: nothing
    the downed state reports rides the death frame.
    """
    death_schema = validate.load_schema("link_message")["$defs"]["death"]

    assert set(death_schema["properties"]) == DEATH_REQUIRED_FIELDS | OPTIONAL_DEATH_FIELDS
    assert set(death_schema["required"]) == DEATH_REQUIRED_FIELDS
    assert death_schema["additionalProperties"] is False
    assert set(DeathPayload.model_fields) == DEATH_REQUIRED_FIELDS | OPTIONAL_DEATH_FIELDS


def test_the_existing_death_fixture_still_passes() -> None:
    check = validate.check_document("link_message", link_message_fixture("valid", "05_death.json"))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
