"""A floor may carry ``pool_on_defeat``, its defeat shares (RFC 0015 S2, proposal D-DEFEATPAY).

``pool_on_defeat`` is an object of two keys, ``body`` and ``mana``, each a number
on the closed 0..1 range, both required when the object is present. It is
optional and never null: absent means no refund, and ``0`` is a legal present
share. A share off its range is refused with ``defeat_share_outside_range`` at
the full ``loc`` of the share. An unknown key, a null object and a null share
reuse the generic shape errors. Strict on the model, so a bool and a numeric
string are refused, as the schema refuses them. Nothing here reads the shares;
their generator is tested in ``test_pool_on_defeat_generation.py``.
"""

from __future__ import annotations

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import (
    DEFEAT_SHARE_OUTSIDE_RANGE,
    POOL_ON_DEFEAT_FIELD,
    Floor,
    PoolOnDefeat,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.unit.contract.test_floor_stat_block import _with_events

NO_BOSS = "04_no_boss.json"
DEFEAT_FIELD = POOL_ON_DEFEAT_FIELD
VALID_SHARES = "16_pool_on_defeat.json"
VALID_AT_BOUNDS = "17_pool_on_defeat_at_bounds.json"
VALID = [VALID_SHARES, VALID_AT_BOUNDS]
SHARE_KEYS = ("body", "mana")
OUT_OF_RANGE = [1.5, -0.5, 2, -1, 1.01, -0.01]


def _floor(**blocks: JsonValue) -> dict[str, JsonValue]:
    """The no-boss floor with the given world blocks laid over it."""
    return {**_with_events(NO_BOSS), **blocks}


def test_the_schema_and_the_model_name_the_same_field() -> None:
    schema = validate.load_schema("floor")
    shares = schema["$defs"][DEFEAT_FIELD]

    assert DEFEAT_FIELD in schema["properties"]
    assert DEFEAT_FIELD in Floor.model_fields
    assert DEFEAT_FIELD not in schema["required"], "optional on the floor"
    assert not Floor.model_fields[DEFEAT_FIELD].is_required()
    assert shares["required"] == list(SHARE_KEYS), "both keys together"
    assert shares["additionalProperties"] is False
    assert set(shares["properties"]) == set(PoolOnDefeat.model_fields) == set(SHARE_KEYS)


def test_the_code_is_its_own_and_differs_from_the_scale_codes() -> None:
    assert DEFEAT_SHARE_OUTSIDE_RANGE == "defeat_share_outside_range"
    assert DEFEAT_SHARE_OUTSIDE_RANGE not in {"ambient_intensity_outside_scale", "resilience_outside_scale"}


@pytest.mark.parametrize(
    ("name", "key"),
    [("44_pool_on_defeat_body_above_one.json", "body"), ("45_pool_on_defeat_mana_below_zero.json", "mana")],
)
def test_a_share_off_its_range_is_refused_with_its_own_code_at_its_key(name: str, key: str) -> None:
    assert refusal(Floor, "floor", name) == [(DEFEAT_SHARE_OUTSIDE_RANGE, (DEFEAT_FIELD, key))]


def test_an_unknown_key_is_refused_as_an_extra_key() -> None:
    assert refusal(Floor, "floor", "46_pool_on_defeat_unknown_key.json") == [
        ("extra_forbidden", (DEFEAT_FIELD, "spirit"))
    ]


@pytest.mark.parametrize(
    ("name", "key"),
    [
        ("48_pool_on_defeat_null_share.json", "mana"),
        ("50_pool_on_defeat_string_share.json", "body"),
        ("51_pool_on_defeat_boolean_share.json", "body"),
    ],
)
def test_a_null_string_or_boolean_share_is_refused_as_a_float_type(name: str, key: str) -> None:
    assert refusal(Floor, "floor", name) == [("float_type", (DEFEAT_FIELD, key))]


def test_an_empty_object_is_refused_for_both_missing_keys() -> None:
    assert sorted(refusal(Floor, "floor", "49_pool_on_defeat_empty_object.json")) == [
        ("missing", (DEFEAT_FIELD, "body")),
        ("missing", (DEFEAT_FIELD, "mana")),
    ]


def test_an_explicit_null_is_refused_naming_the_rule() -> None:
    """Pydantic would accept a null into ``X | None``; the validator closes the gap."""
    with pytest.raises(ValidationError, match="omitted, not null"):
        Floor.model_validate(_floor(**{DEFEAT_FIELD: None}))


def test_a_null_fixture_is_refused_on_both_sides_naming_the_rule() -> None:
    check = validate.check_document("floor", doc_fixture("floor", "invalid", "47_pool_on_defeat_null.json"))

    assert not check.schema_valid, "the schema accepted a null pool_on_defeat"
    assert not check.pydantic_valid, "the model accepted a null pool_on_defeat"
    assert check.detail is not None
    assert "omitted, not null" in check.detail


@pytest.mark.parametrize("name", VALID)
def test_a_valid_fixture_is_valid_on_both_sides_and_round_trips(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", document) == document


def test_a_zero_share_is_kept_on_the_dump() -> None:
    """The serializer drops only ``None``, so ``{body: 0, mana: 1}`` stays present, not mistaken for absent."""
    dumped = validate.round_trip("floor", doc_fixture("floor", "valid", VALID_AT_BOUNDS))

    assert isinstance(dumped, dict)
    assert dumped[DEFEAT_FIELD] == {"body": 0, "mana": 1}


def test_a_floor_without_the_shares_dumps_without_them() -> None:
    document = _with_events(NO_BOSS)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert isinstance(dumped, dict)
    assert DEFEAT_FIELD not in dumped


@pytest.mark.parametrize("key", SHARE_KEYS)
@pytest.mark.parametrize("value", OUT_OF_RANGE)
def test_a_share_outside_its_range_is_refused_by_both_validators(key: str, value: float) -> None:
    shares: dict[str, JsonValue] = {"body": 0.5, "mana": 0.3, key: value}

    check = validate.check_document("floor", _floor(**{DEFEAT_FIELD: shares}))

    assert not check.schema_valid, f"the schema accepted {key}={value}"
    assert not check.pydantic_valid, f"the model accepted {key}={value}"


@pytest.mark.parametrize("key", SHARE_KEYS)
@pytest.mark.parametrize("value", [True, "0.5"])
def test_a_bool_or_numeric_string_share_is_refused_by_both_validators(key: str, value: JsonValue) -> None:
    shares: dict[str, JsonValue] = {"body": 0.5, "mana": 0.3, key: value}

    check = validate.check_document("floor", _floor(**{DEFEAT_FIELD: shares}))

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_an_absent_share_object_is_not_backfilled_on_the_model() -> None:
    """Absent means no refund: building the model from a floor without the key leaves the field None."""
    floor = Floor.model_validate(_with_events(NO_BOSS))

    assert floor.pool_on_defeat is None
