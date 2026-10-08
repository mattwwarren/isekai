"""``death.kept_skills`` and ``death.bought_slot`` (RFC 0011 (proposed)): what a dying body keeps, and the buy.

``kept_skills`` names the skills the dying body keeps into its next run, each at
the proficiency it held (D-DEATH): unique ids, at most ``MAX_KEPT_SKILLS``, in
the order the player named them. ``bought_slot`` says the body is paying to keep
one more skill than the slots it holds. Both are optional: absent and ``[]`` are
one answer for ``kept_skills``, absent and ``false`` one answer for
``bought_slot``, and neither is ever a ``null`` -- the way every other optional
on this link is absent rather than null (#104). RFC 0007 S2's single
``kept_skill`` is retired, and a frame still carrying it is refused.

These tests sit beside ``test_fixtures.py``'s generic sweep for
``test_link_message_calm.py``'s reason: the sweep proves the schema and the
models agree on every fixture's verdict, and says nothing about *which* key came
back, or *why* a frame was refused, which is the whole question here.
"""

from __future__ import annotations

import inspect

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_message import (
    BOUGHT_SLOT_FIELD,
    KEPT_SKILLS_FIELD,
    MAX_KEPT_SKILLS,
    DeathPayload,
)
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of

DEATH_REQUIRED_FIELDS = {"actor", "floor", "killer", "t_ms"}
DEATH: dict[str, JsonValue] = {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}
FIVE_IDS: list[JsonValue] = ["skill:one", "skill:two", "skill:three", "skill:four", "skill:five"]
KEEP_BY_SLOTS = "keeps the first ids named, up to the slots the body holds"
"""RFC 0011 (proposed) A2's keep rule, the one phrase the schema description and the model docstring share."""
STALE_KEEP_FIRST = "honors only the first id"


def _death_frame(**payload: JsonValue) -> dict[str, JsonValue]:
    """A whole death frame around ``DEATH`` plus the given keys, for the cases no fixture carries."""
    return {"type": "death", "seq": 28, "payload": {**DEATH, **payload}}


def _flat(text: str | None) -> str:
    """A docstring with its wrapping collapsed, so a line break cannot split an asserted phrase."""
    assert text is not None
    return " ".join(text.split())


def test_the_schema_and_the_model_name_the_same_death_fields() -> None:
    schema_properties = set(validate.load_schema("link_message")["$defs"]["death"]["properties"])

    assert schema_properties == set(DeathPayload.model_fields), "the schema and the pydantic model disagree on death"
    assert {KEPT_SKILLS_FIELD, BOUGHT_SLOT_FIELD} <= schema_properties
    assert "kept_skill" not in schema_properties
    assert "kept_skill" not in DeathPayload.model_fields


def test_only_the_original_four_fields_are_required() -> None:
    death_schema = validate.load_schema("link_message")["$defs"]["death"]

    assert set(death_schema["required"]) == DEATH_REQUIRED_FIELDS, "kept_skills and bought_slot are optional"


def test_the_schema_bounds_kept_skills_and_types_bought_slot() -> None:
    properties = validate.load_schema("link_message")["$defs"]["death"]["properties"]

    assert properties[KEPT_SKILLS_FIELD]["maxItems"] == MAX_KEPT_SKILLS
    assert properties[KEPT_SKILLS_FIELD]["uniqueItems"] is True
    assert properties[KEPT_SKILLS_FIELD]["items"] == {"type": "string", "minLength": 1}
    assert properties[BOUGHT_SLOT_FIELD] == {"type": "boolean"}


@pytest.mark.parametrize("name", ["52_death_kept_skills_empty.json", "53_death_keeps_two_with_bought_slot.json"])
def test_a_death_spelling_both_keys_round_trips_unchanged(name: str) -> None:
    document = link_message_fixture("valid", name)

    assert validate.round_trip("link_message", document) == document


def test_a_death_keeping_one_skill_dumps_it_with_the_defaults_beside_it() -> None:
    """``bought_slot`` was absent, so it goes out at its default, as ``hello``'s empty ``actors`` does."""
    document = link_message_fixture("valid", "37_death_keeps_a_skill.json")

    payload = payload_of(validate.round_trip("link_message", document))

    assert payload[KEPT_SKILLS_FIELD] == ["skill:answering-step"]
    assert payload[BOUGHT_SLOT_FIELD] is False
    assert set(payload) == DEATH_REQUIRED_FIELDS | {KEPT_SKILLS_FIELD, BOUGHT_SLOT_FIELD}


def test_a_death_omitting_both_keys_dumps_their_empty_answers() -> None:
    """Absent and ``[]`` are one answer, so the dump spells it as ``[]``; never a ``null``."""
    document = link_message_fixture("valid", "38_death_keeps_nothing.json")

    payload = payload_of(validate.round_trip("link_message", document))

    assert payload[KEPT_SKILLS_FIELD] == []
    assert payload[BOUGHT_SLOT_FIELD] is False


def test_a_death_parsed_without_either_key_holds_the_empty_answers() -> None:
    death = DeathPayload.model_validate(payload_of(link_message_fixture("valid", "38_death_keeps_nothing.json")))

    assert getattr(death, KEPT_SKILLS_FIELD) == []
    assert getattr(death, BOUGHT_SLOT_FIELD) is False


def test_the_order_the_player_named_them_in_survives() -> None:
    death = DeathPayload.model_validate({**DEATH, KEPT_SKILLS_FIELD: ["skill:b", "skill:a"]})

    assert getattr(death, KEPT_SKILLS_FIELD) == ["skill:b", "skill:a"]


def test_five_kept_skills_are_accepted_on_both_sides() -> None:
    check = validate.check_document("link_message", _death_frame(kept_skills=FIVE_IDS))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


def test_six_kept_skills_are_refused_on_both_sides() -> None:
    check = validate.check_document("link_message", _death_frame(kept_skills=[*FIVE_IDS, "skill:six"]))

    assert check.schema_valid is False
    assert check.pydantic_valid is False


@pytest.mark.parametrize("field", [KEPT_SKILLS_FIELD, BOUGHT_SLOT_FIELD])
def test_an_explicit_null_is_refused(field: str) -> None:
    """Pydantic would read a null as the default; the schema never would, so a validator closes the gap."""
    with pytest.raises(ValidationError, match="must be omitted, not null"):
        DeathPayload.model_validate({**DEATH, field: None})


def test_the_legacy_kept_skill_key_is_refused() -> None:
    """No shim: a game still sending RFC 0007 S2's single key is off-contract, not read as keeping nothing."""
    with pytest.raises(ValidationError, match="Extra inputs are not permitted"):
        DeathPayload.model_validate({**DEATH, "kept_skill": "skill:x"})


PINNED_INVALID: list[tuple[str, tuple[str | int, ...], str, str]] = [
    (
        "37_death_kept_skills_item_empty_string.json",
        (KEPT_SKILLS_FIELD, 0),
        "should be non-empty",
        "at least 1 character",
    ),
    (
        "38_death_kept_skills_null.json",
        (KEPT_SKILLS_FIELD,),
        "is not of type 'array'",
        "must be omitted, not null",
    ),
    (
        "75_death_kept_skills_duplicate_id.json",
        (KEPT_SKILLS_FIELD,),
        "non-unique",
        "must not repeat a skill id",
    ),
    ("76_death_kept_skills_six.json", (KEPT_SKILLS_FIELD,), "too long", "at most 5 items"),
    ("77_death_legacy_kept_skill.json", ("kept_skill",), "Additional properties", "Extra inputs are not permitted"),
    (
        "78_death_bought_slot_null.json",
        (BOUGHT_SLOT_FIELD,),
        "is not of type 'boolean'",
        "must be omitted, not null",
    ),
]


@pytest.mark.parametrize(("name", "loc", "schema_fragment", "pydantic_fragment"), PINNED_INVALID)
def test_a_pinned_invalid_death_is_refused_for_its_own_reason_on_each_side(
    name: str, loc: tuple[str | int, ...], schema_fragment: str, pydantic_fragment: str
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
    assert payload_error.value.errors()[0]["loc"] == loc


def test_the_schema_header_names_kept_skills() -> None:
    description = validate.load_schema("link_message")["description"]

    assert "(`kept_skills`, RFC 0011 (proposed))" in description
    assert "`kept_skill`, RFC 0007 S2" not in description


def test_the_schema_death_description_states_the_keys_meaning() -> None:
    description = validate.load_schema("link_message")["$defs"]["death"]["description"]

    assert "`kept_skills` names the skills the dying body keeps into its next run" in description
    assert "Order is significant" in description
    assert KEEP_BY_SLOTS in description
    assert STALE_KEEP_FIRST not in description
    assert "until RFC 0011 (proposed) A2" not in description
    assert (
        "`bought_slot` is true when the body is paying to keep one more skill than the slots it holds" in description
    )
    assert "refused as an unknown key" in description
    assert "the one skill the dying body keeps" not in description


def test_the_schema_downed_description_names_the_new_keys() -> None:
    description = validate.load_schema("link_message")["$defs"]["downed"]["description"]

    assert "optional `kept_skills` and `bought_slot`" in description
    assert "RFC 0007 S2's optional `kept_skill`" not in description


def test_the_model_docstring_states_the_keys_meaning() -> None:
    doc = _flat(inspect.getdoc(DeathPayload))

    assert "``kept_skills`` names the skills the dying body keeps" in doc
    assert "Order is significant" in doc
    assert "``bought_slot`` is true when the body is paying" in doc
    assert KEEP_BY_SLOTS in doc
    assert STALE_KEEP_FIRST not in doc
