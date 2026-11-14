"""A ``refresh`` may carry the slots the body it names holds (RFC 0011).

``slots`` is growth on one body, like ``vitals``, ``verbs``, ``attributes`` and
``backlashes``: not floor state, so a re-fetch could not recover it, and it
obliges the refresh to name its ``actor``. Its three keys travel together for
``Vitals``'s reason -- an object naming only what moved could not be told apart
from one reporting a default. Absent is the ordinary case, and an explicit
``null`` is refused on both sides the way ``backlashes: null`` already is.
"""

from __future__ import annotations

import inspect

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.link_growth import (
    SLOTS_FIELD,
    SLOTS_HELD_FIELD,
    SLOTS_NEXT_PRICE_FIELD,
    SLOTS_UNLOCKED_FIELD,
    RefreshPayload,
    Slots,
)
from isekai_oracle.tests.helpers.contract_fixtures import link_message_fixture, payload_of

VALID_FIXTURE = "54_refresh_with_slots.json"
HELD_ZERO_FIXTURE = "79_refresh_slots_held_zero.json"
WITHOUT_ACTOR_FIXTURE = "80_refresh_slots_without_actor.json"
FLOOR_REFRESH_FIXTURE = "06_refresh.json"


def _flat(text: str | None) -> str:
    """A docstring with its wrapping collapsed, so a line break cannot split an asserted phrase."""
    assert text is not None
    return " ".join(text.split())


def test_the_schema_holds_the_three_slots_keys_together() -> None:
    slots = validate.load_schema("link_message")["$defs"][SLOTS_FIELD]

    assert set(slots["required"]) == {SLOTS_HELD_FIELD, SLOTS_UNLOCKED_FIELD, SLOTS_NEXT_PRICE_FIELD}
    assert set(slots["properties"]) == set(Slots.model_fields)
    assert slots["additionalProperties"] is False
    assert slots["properties"][SLOTS_HELD_FIELD]["type"] == "integer"
    assert slots["properties"][SLOTS_HELD_FIELD]["minimum"] == 1
    assert "maximum" not in slots["properties"][SLOTS_HELD_FIELD], "the soft maximum of five is tuning, not contract"
    assert slots["properties"][SLOTS_UNLOCKED_FIELD]["type"] == "boolean"
    assert slots["properties"][SLOTS_NEXT_PRICE_FIELD]["minimum"] == 0


def test_the_refresh_carries_slots_as_optional_growth() -> None:
    refresh = validate.load_schema("link_message")["$defs"]["refresh"]

    assert refresh["properties"][SLOTS_FIELD] == {"$ref": "#/$defs/slots"}
    assert SLOTS_FIELD not in refresh["required"]
    assert refresh["dependentRequired"][SLOTS_FIELD] == ["actor"]
    assert RefreshPayload.model_fields[SLOTS_FIELD].annotation == Slots | None


def test_the_model_refuses_slots_without_an_actor() -> None:
    payload = payload_of(link_message_fixture("valid", VALID_FIXTURE))
    del payload["actor"]

    with pytest.raises(ValidationError, match="names the actor they grew on"):
        RefreshPayload.model_validate(payload)


def test_a_refresh_carrying_slots_round_trips_unchanged() -> None:
    document = link_message_fixture("valid", VALID_FIXTURE)

    assert validate.round_trip("link_message", document) == document


def test_a_refresh_without_slots_dumps_no_slots_key() -> None:
    """Absent goes out absent: a floor refresh is every refresh without one."""
    dumped = validate.round_trip("link_message", link_message_fixture("valid", FLOOR_REFRESH_FIXTURE))

    assert SLOTS_FIELD not in payload_of(dumped)


def test_an_explicit_null_slots_is_refused_on_both_sides() -> None:
    document = link_message_fixture("valid", VALID_FIXTURE)
    payload_of(document)[SLOTS_FIELD] = None

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    assert "must be omitted, not null" in (check.detail or "")


PINNED_INVALID: list[tuple[str, tuple[str, ...], str, str]] = [
    (
        HELD_ZERO_FIXTURE,
        (SLOTS_FIELD, SLOTS_HELD_FIELD),
        "is less than the minimum of 1",
        "greater than or equal to 1",
    ),
    (WITHOUT_ACTOR_FIXTURE, (), "is a dependency of", "names the actor they grew on"),
]


@pytest.mark.parametrize(("name", "loc", "schema_fragment", "pydantic_fragment"), PINNED_INVALID)
def test_a_pinned_invalid_refresh_is_refused_for_its_own_reason_on_each_side(
    name: str, loc: tuple[str, ...], schema_fragment: str, pydantic_fragment: str
) -> None:
    document = link_message_fixture("invalid", name)

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False
    assert check.pydantic_valid is False
    schema_detail, _, pydantic_detail = (check.detail or "").partition("; pydantic: ")
    assert schema_fragment in schema_detail, f"{name}: the schema refused it for the wrong reason ({check.detail})"
    assert pydantic_fragment in pydantic_detail, f"{name}: the model refused it for the wrong reason ({check.detail})"

    with pytest.raises(ValidationError) as payload_error:
        RefreshPayload.model_validate(payload_of(document))
    assert payload_error.value.errors()[0]["loc"] == loc


MUTATED_SLOTS: list[tuple[str, dict[str, JsonValue]]] = [
    ("missing_key", {SLOTS_HELD_FIELD: 2, SLOTS_UNLOCKED_FIELD: True}),
    (
        "unknown_key",
        {SLOTS_HELD_FIELD: 2, SLOTS_UNLOCKED_FIELD: True, SLOTS_NEXT_PRICE_FIELD: 30.0, "max": 5},
    ),
    (
        "negative_next_price",
        {SLOTS_HELD_FIELD: 2, SLOTS_UNLOCKED_FIELD: True, SLOTS_NEXT_PRICE_FIELD: -1.0},
    ),
    ("held_zero", {SLOTS_HELD_FIELD: 0, SLOTS_UNLOCKED_FIELD: False, SLOTS_NEXT_PRICE_FIELD: 0.0}),
]


@pytest.mark.parametrize("slots", [slots for _, slots in MUTATED_SLOTS], ids=[label for label, _ in MUTATED_SLOTS])
def test_slots_outside_their_grammar_are_refused_on_both_sides(slots: dict[str, JsonValue]) -> None:
    document = link_message_fixture("valid", VALID_FIXTURE)
    payload_of(document)[SLOTS_FIELD] = slots

    check = validate.check_document("link_message", document)

    assert check.schema_valid is False, check.detail
    assert check.pydantic_valid is False, check.detail


def test_the_schema_refresh_description_names_slots_as_growth() -> None:
    description = validate.load_schema("link_message")["$defs"]["refresh"]["description"]

    assert "`slots`, `skills`, `placed` and `skill_xp` are the exception" in description
    assert "All eight are absent" in description
    assert "any of the eight is present" in description
    assert "`taunts` is a live push" in description
    assert "All seven" not in description
    assert "any of the seven" not in description
    assert "All four" not in description
    assert "any of the four" not in description


def test_the_schema_slots_description_states_each_keys_meaning() -> None:
    description = validate.load_schema("link_message")["$defs"][SLOTS_FIELD]["description"]

    assert "`held` counts the slots the body holds" in description
    assert "has no maximum here" in description
    assert "`unlocked` is true once the body has bested floor five's bravest" in description
    assert "`next_price` is the price of the next slot, in proficiency points" in description
    assert "meaningful only when `unlocked` is true and `held` is below 5" in description


def test_the_refresh_docstring_names_slots_as_growth() -> None:
    doc = _flat(inspect.getdoc(RefreshPayload))

    assert "All eight are absent" in doc
    assert "any of those eight is present" in doc
    assert "``skill_xp``" in doc
    assert "``slots``" in doc
    assert "All seven" not in doc
    assert "those seven" not in doc
    assert "All four" not in doc
    assert "those four" not in doc


def test_the_slots_docstring_states_each_keys_meaning() -> None:
    doc = _flat(inspect.getdoc(Slots))

    assert "``held`` counts the slots the body holds" in doc
    assert "meaningful only when ``unlocked`` is true and ``held`` is below 5" in doc
