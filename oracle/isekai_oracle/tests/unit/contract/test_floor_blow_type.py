"""A spawn may carry the damage type its blows carry (RFC 0014 S2, D-BLOWTYPE proposal).

``blow_type`` is one of the five ``damage_type`` values, ``dark`` and ``light``
included and inert. It is a spawn's alone: a persona and a boss are closed
models and refuse it. It is optional and never null, so a floor without it
dumps exactly as it did before the key existed.

Three refusals, each pinned by its own pydantic error type so a caller can tell
them apart without reading a message: ``enum`` for an unknown value,
``value_error`` for an explicit null, ``extra_forbidden`` for the key on a
persona or the boss.
"""

from __future__ import annotations

import copy

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.floor import BLOW_TYPE_FIELD, Floor
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal

NO_BOSS = "04_no_boss.json"
WITH_BLOCKS = "09_hostile_attributes_and_resist.json"
EACH_OF_FIVE = f"15_spawn_{BLOW_TYPE_FIELD}_each_of_five.json"
UNKNOWN = f"40_spawn_{BLOW_TYPE_FIELD}_unknown.json"
NULL = f"41_spawn_{BLOW_TYPE_FIELD}_null.json"
ON_PERSONA = f"42_persona_{BLOW_TYPE_FIELD}.json"
ON_BOSS = f"43_boss_{BLOW_TYPE_FIELD}.json"
NEW_VALID = {EACH_OF_FIVE}
NEW_INVALID = {UNKNOWN, NULL, ON_PERSONA, ON_BOSS}
NULL_MESSAGE = f"Value error, {BLOW_TYPE_FIELD} must be omitted, not null: absent means an untyped blow"


def _entries(document: JsonValue, key: str) -> list[dict[str, JsonValue]]:
    assert isinstance(document, dict)
    entries = document[key]
    assert isinstance(entries, list)
    return [entry for entry in entries if isinstance(entry, dict)]


def _with_spawn_key(name: str, index: int, value: JsonValue) -> dict[str, JsonValue]:
    """A deep copy of a valid floor with ``blow_type`` set on one spawn."""
    document = copy.deepcopy(doc_fixture("floor", "valid", name))
    _entries(document, "spawns")[index][BLOW_TYPE_FIELD] = value
    return document


@pytest.mark.parametrize("value", [member.value for member in DamageType])
def test_every_damage_type_is_a_legal_blow_type(value: str) -> None:
    """``dark`` and ``light`` included: reserved binds what is derived, not what the contract accepts."""
    document = _with_spawn_key(NO_BOSS, 0, value)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", document) == document


def test_the_each_of_five_fixture_is_valid_on_both_sides_and_round_trips() -> None:
    document = doc_fixture("floor", "valid", EACH_OF_FIVE)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    dumped = validate.round_trip("floor", document)
    assert dumped == document
    assert [spawn[BLOW_TYPE_FIELD] for spawn in _entries(dumped, "spawns")] == [member.value for member in DamageType]


def test_a_neutral_spawn_may_carry_the_key() -> None:
    """A neutral spawn is still a spawn: the key is inert there and no conditional rule refuses it."""
    document = doc_fixture("floor", "valid", WITH_BLOCKS)
    assert _entries(document, "spawns")[1]["actor_kind"] == "neutral"
    typed = _with_spawn_key(WITH_BLOCKS, 1, "heat")

    check = validate.check_document("floor", typed)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", typed) == typed


def test_an_unknown_value_is_refused_as_an_enum_error() -> None:
    assert refusal(Floor, "floor", UNKNOWN) == [("enum", ("spawns", 0, BLOW_TYPE_FIELD))]


def test_a_null_is_refused_naming_the_rule() -> None:
    assert refusal(Floor, "floor", NULL) == [("value_error", ("spawns", 0, BLOW_TYPE_FIELD))]
    with pytest.raises(ValidationError) as caught:
        Floor.model_validate(doc_fixture("floor", "invalid", NULL))
    assert [error["msg"] for error in caught.value.errors()] == [NULL_MESSAGE]
    check = validate.check_document("floor", doc_fixture("floor", "invalid", NULL))
    assert check.schema_valid is False, "the schema has no null branch"


def test_a_persona_and_a_boss_refuse_the_key_as_an_extra() -> None:
    assert refusal(Floor, "floor", ON_PERSONA) == [("extra_forbidden", ("personas", 0, BLOW_TYPE_FIELD))]
    assert refusal(Floor, "floor", ON_BOSS) == [("extra_forbidden", ("boss", BLOW_TYPE_FIELD))]


def test_the_three_refusal_codes_are_pairwise_distinct() -> None:
    codes = [
        refusal(Floor, "floor", UNKNOWN)[0][0],
        refusal(Floor, "floor", NULL)[0][0],
        refusal(Floor, "floor", ON_PERSONA)[0][0],
    ]

    assert sorted(codes) == ["enum", "extra_forbidden", "value_error"]


@pytest.mark.parametrize("name", [NO_BOSS, "01_basic.json"])
def test_a_spawn_without_the_key_dumps_without_it(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert all(BLOW_TYPE_FIELD not in spawn for spawn in _entries(dumped, "spawns"))


def test_no_other_fixture_mentions_the_key() -> None:
    """Every fixture that predates the key is byte-identical to before: none of them names it."""
    for kind, new in (("valid", NEW_VALID), ("invalid", NEW_INVALID)):
        for path in validate.iter_fixtures("floor", kind):
            if path.name in new:
                continue
            assert BLOW_TYPE_FIELD not in path.read_text(), f"{path.name} names {BLOW_TYPE_FIELD}"


def test_the_schema_puts_the_key_on_a_spawn_only() -> None:
    defs = validate.load_schema("floor")["$defs"]

    blow_type = dict(defs["spawn"]["properties"][BLOW_TYPE_FIELD])
    assert blow_type.pop("description")
    assert blow_type == {"$ref": "common.json#/$defs/damage_type"}
    assert BLOW_TYPE_FIELD not in defs["spawn"]["required"]
    assert defs["spawn"]["additionalProperties"] is False
    assert BLOW_TYPE_FIELD not in defs["persona"]["properties"]
    assert BLOW_TYPE_FIELD not in defs["boss"]["properties"]
