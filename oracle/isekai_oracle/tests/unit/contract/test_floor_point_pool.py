"""A hostile spawn may carry a rank, an encounter, spends, a speed and a name (RFC 0021 S1).

``rank`` and ``encounter`` travel together; ``spends`` and ``name`` need a rank,
and a ``name`` needs the ``unique`` one. ``speed`` stands alone. A floor may
state ``point_total``, the sum of rank points times ``count``. All six are
optional and never null, and only a hostile spawn carries the five.

The schema holds every structural rule. The sum and the finiteness of ``speed``
are beyond it, so only the two readers refuse those: the mutations here say
which side refuses what, because no fixture can (``test_fixtures.py`` requires
an invalid fixture to fail both).
"""

from __future__ import annotations

import copy
import math
from typing import get_args

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import (
    PERSONA_NAME_MAX_LEN,
    POINT_TOTAL_MISMATCH,
    RANK_POINTS,
    SPEND_CAPS,
    Floor,
    Rank,
    Spend,
)
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, object_entries, refusal

SPAWN_FIELDS = {"encounter", "rank", "spends", "speed", "name"}
POINT_TOTAL = "point_total"
FULL = "20_point_pool_full.json"
PARTIAL = "21_point_pool_partial.json"
ZERO = "22_point_total_zero.json"
HEAVIES, UNIQUE, UNRANKED = 0, 1, 2
"""The indexes of ``FULL``'s two heavies, its unique and its unranked husk."""

SPAWN_LOC = ("spawns", 0)
HOSTILE_ONLY = "only a hostile spawn carries encounter, rank, spends, speed or name"
PAIRED = "rank and encounter appear together or not at all"
UNIQUE_NAME = "only a unique spawn carries a name"
SPENDS_NEED_RANK = "spends needs a rank, whose points pay for them"
NULL_FIELD = "encounter, rank, spends, speed and name must be omitted, not null"

REFUSALS: list[tuple[str, str, tuple[int | str, ...], str]] = [
    ("56_spawn_encounter_null.json", "value_error", (*SPAWN_LOC, "encounter"), NULL_FIELD),
    ("57_spawn_rank_null.json", "value_error", (*SPAWN_LOC, "rank"), NULL_FIELD),
    ("58_spawn_spends_null.json", "value_error", (*SPAWN_LOC, "spends"), NULL_FIELD),
    ("59_spawn_speed_null.json", "value_error", (*SPAWN_LOC, "speed"), NULL_FIELD),
    ("60_spawn_name_null.json", "value_error", (*SPAWN_LOC, "name"), NULL_FIELD),
    ("61_floor_point_total_null.json", "value_error", (POINT_TOTAL,), "point_total must be omitted, not null"),
    ("62_spawn_rank_unknown.json", "literal_error", (*SPAWN_LOC, "rank"), "'grunt', 'heavy', 'rare' or 'unique'"),
    ("63_spawn_spend_unknown.json", "literal_error", (*SPAWN_LOC, "spends", 1), "'might'"),
    ("64_spawn_speed_zero.json", "greater_than", (*SPAWN_LOC, "speed"), "greater than 0"),
    ("65_spawn_speed_negative.json", "greater_than", (*SPAWN_LOC, "speed"), "greater than 0"),
    ("66_grunt_spends_over_budget.json", "value_error", SPAWN_LOC, "2 spends on a grunt, worth 1"),
    ("67_heavy_spends_over_budget.json", "value_error", SPAWN_LOC, "3 spends on a heavy, worth 2"),
    ("68_rare_spends_over_budget.json", "value_error", SPAWN_LOC, "4 spends on a rare, worth 3"),
    ("69_spends_three_speed.json", "value_error", SPAWN_LOC, "speed is bought 3 times, at most 2"),
    ("70_spends_two_big_blow.json", "value_error", SPAWN_LOC, "big_blow is bought 2 times, at most 1"),
    ("71_spawn_name_on_rare.json", "value_error", SPAWN_LOC, UNIQUE_NAME),
    ("72_spawn_name_without_rank.json", "value_error", SPAWN_LOC, UNIQUE_NAME),
    ("73_spawn_name_empty.json", "string_too_short", (*SPAWN_LOC, "name"), "at least 1 character"),
    ("74_spawn_name_too_long.json", "string_too_long", (*SPAWN_LOC, "name"), "at most 40 characters"),
    ("75_spawn_rank_without_encounter.json", "value_error", SPAWN_LOC, PAIRED),
    ("76_spawn_encounter_without_rank.json", "value_error", SPAWN_LOC, PAIRED),
    ("77_spawn_spends_without_rank.json", "value_error", SPAWN_LOC, SPENDS_NEED_RANK),
    ("78_spawn_encounter_empty.json", "string_too_short", (*SPAWN_LOC, "encounter"), "at least 1 character"),
    ("79_neutral_spawn_rank_and_encounter.json", "value_error", SPAWN_LOC, f"encounter, rank: {HOSTILE_ONLY}"),
    ("80_neutral_spawn_spends.json", "value_error", SPAWN_LOC, f"encounter, rank, spends: {HOSTILE_ONLY}"),
    ("81_neutral_spawn_speed.json", "value_error", SPAWN_LOC, f"speed: {HOSTILE_ONLY}"),
    ("82_neutral_spawn_name.json", "value_error", SPAWN_LOC, f"encounter, rank, name: {HOSTILE_ONLY}"),
    ("83_floor_point_total_negative.json", "greater_than_equal", (POINT_TOTAL,), "greater than or equal to 0"),
    ("84_floor_point_total_fractional.json", "int_type", (POINT_TOTAL,), "valid integer"),
    ("85_unique_spends_over_budget.json", "value_error", SPAWN_LOC, "4 spends on a unique, worth 3"),
]


def _with_spawn_key(index: int, key: str, value: JsonValue) -> dict[str, JsonValue]:
    """A deep copy of the full floor with one key of one spawn set."""
    document = copy.deepcopy(doc_fixture("floor", "valid", FULL))
    object_entries(document, "spawns")[index][key] = value
    return document


def _error_types(document: dict[str, JsonValue]) -> list[str]:
    with pytest.raises(ValidationError) as caught:
        Floor.model_validate(document)
    return [error["type"] for error in caught.value.errors()]


@pytest.mark.parametrize("name", [FULL, PARTIAL, ZERO])
def test_a_floor_carrying_the_fields_is_valid_on_both_sides_and_round_trips(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    check = validate.check_document("floor", document)

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert validate.round_trip("floor", document) == document


def test_the_full_fixture_carries_every_field() -> None:
    document = doc_fixture("floor", "valid", FULL)

    carried = {key for spawn in object_entries(document, "spawns") for key in spawn}

    assert carried >= SPAWN_FIELDS
    assert document[POINT_TOTAL] == 7


@pytest.mark.parametrize("name", ["01_basic.json", "04_no_boss.json"])
def test_a_floor_without_the_fields_dumps_without_them(name: str) -> None:
    document = doc_fixture("floor", "valid", name)

    dumped = validate.round_trip("floor", document)

    assert dumped == document
    assert isinstance(dumped, dict)
    assert POINT_TOTAL not in dumped
    assert all(not SPAWN_FIELDS & set(spawn) for spawn in object_entries(dumped, "spawns"))


def test_an_empty_spends_list_and_a_zero_total_survive_the_dump() -> None:
    """The serializer drops only ``None``: empty and zero are present values."""
    partial = validate.round_trip("floor", doc_fixture("floor", "valid", PARTIAL))
    zero = validate.round_trip("floor", doc_fixture("floor", "valid", ZERO))

    assert object_entries(partial, "spawns")[0]["spends"] == []
    assert isinstance(zero, dict)
    assert zero[POINT_TOTAL] == 0


@pytest.mark.parametrize(("name", "kind", "loc", "message"), REFUSALS, ids=[case[0] for case in REFUSALS])
def test_each_invalid_fixture_is_refused_for_its_own_reason(
    name: str, kind: str, loc: tuple[int | str, ...], message: str
) -> None:
    assert refusal(Floor, "floor", name) == [(kind, loc)]
    check = validate.check_document("floor", doc_fixture("floor", "invalid", name))
    assert not check.schema_valid, f"the schema accepted {name}"
    assert check.detail is not None
    assert message in check.detail.partition("pydantic: ")[2]


def test_two_heavies_and_a_unique_make_seven_and_unranked_entries_count_nothing() -> None:
    document = doc_fixture("floor", "valid", FULL)
    spawns = object_entries(document, "spawns")
    assert [(spawn.get("rank"), spawn["count"]) for spawn in spawns] == [
        ("heavy", 2),
        ("unique", 1),
        (None, 1),
        (None, 1),
    ]

    assert Floor.model_validate(document).point_total == 7
    more_unranked = _with_spawn_key(UNRANKED, "count", 5)
    assert Floor.model_validate(more_unranked).point_total == 7


@pytest.mark.parametrize("total", [0, 6, 8])
def test_a_wrong_total_is_refused_with_its_own_code_by_the_model_alone(total: int) -> None:
    document = {**doc_fixture("floor", "valid", FULL), POINT_TOTAL: total}

    check = validate.check_document("floor", document)

    assert check.schema_valid, "JSON Schema cannot compute the sum"
    assert _error_types(document) == [POINT_TOTAL_MISMATCH]
    assert check.detail == f"pydantic: point_total states {total}, the ranked spawns sum to 7"


def test_a_changed_count_under_a_stale_total_is_refused() -> None:
    document = _with_spawn_key(HEAVIES, "count", 3)

    assert validate.check_document("floor", document).schema_valid
    assert _error_types(document) == [POINT_TOTAL_MISMATCH]


def test_ranked_spawns_need_no_total() -> None:
    document = _with_spawn_key(HEAVIES, "count", 3)
    del document[POINT_TOTAL]

    assert Floor.model_validate(document).point_total is None


@pytest.mark.parametrize("speed", [math.inf, math.nan])
def test_a_speed_that_is_not_finite_is_refused_by_the_model(speed: float) -> None:
    """Strict JSON cannot carry either, so no fixture can; a Python caller can."""
    assert _error_types(_with_spawn_key(UNIQUE, "speed", speed)) == ["finite_number"]


@pytest.mark.parametrize(
    ("key", "value", "kind"),
    [
        ("rank", ["heavy"], "literal_error"),
        ("rank", 2, "literal_error"),
        ("spends", "might", "list_type"),
        ("spends", [1], "literal_error"),
        ("speed", "1.0", "float_type"),
        ("speed", True, "float_type"),
    ],
)
def test_a_malformed_spawn_value_is_refused_on_both_sides(key: str, value: JsonValue, kind: str) -> None:
    document = _with_spawn_key(HEAVIES, key, value)

    assert not validate.check_document("floor", document).schema_valid
    assert _error_types(document) == [kind]


@pytest.mark.parametrize("total", ["7", True])
def test_a_malformed_total_is_refused_on_both_sides(total: JsonValue) -> None:
    document = {**doc_fixture("floor", "valid", FULL), POINT_TOTAL: total}

    assert not validate.check_document("floor", document).schema_valid
    assert _error_types(document) == ["int_type"]


def test_the_schema_holds_the_oracle_constants() -> None:
    """The points and caps live in three places; this ties the schema's copy to the oracle's."""
    spawn = validate.load_schema("floor")["$defs"]["spawn"]
    properties = spawn["properties"]
    rules = spawn["allOf"]
    budgets = {
        rule["if"]["properties"]["rank"]["const"]: rule["then"]["properties"]["spends"]["maxItems"]
        for rule in rules
        if "rank" in rule.get("if", {}).get("properties", {})
    }
    caps = {
        rule["properties"]["spends"]["contains"]["const"]: rule["properties"]["spends"]["maxContains"]
        for rule in rules
        if "properties" in rule
    }

    assert set(properties["rank"]["enum"]) == set(RANK_POINTS) == set(get_args(Rank))
    assert set(properties["spends"]["items"]["enum"]) == set(get_args(Spend))
    assert budgets == {"grunt": RANK_POINTS["grunt"], "heavy": RANK_POINTS["heavy"]}
    assert properties["spends"]["maxItems"] == RANK_POINTS["rare"] == RANK_POINTS["unique"]
    assert caps == SPEND_CAPS
    assert properties["name"]["maxLength"] == PERSONA_NAME_MAX_LEN


def test_the_schema_refuses_all_five_on_a_spawn_that_is_not_hostile() -> None:
    """Rank and encounter are paired, so no fixture can put one alone on a neutral spawn."""
    rules = validate.load_schema("floor")["$defs"]["spawn"]["allOf"]

    [hostile_only] = [rule for rule in rules if "not" in rule.get("if", {})]

    assert hostile_only["then"]["properties"] == dict.fromkeys(SPAWN_FIELDS, False)


def test_a_rule_keyed_on_a_rank_never_matches_an_unranked_spawn() -> None:
    """An ``if`` over an absent key holds vacuously, so each one requires the key it tests.

    No document shows the difference: ``dependentRequired`` already refuses
    ``spends`` without a ``rank``.
    """
    rules = validate.load_schema("floor")["$defs"]["spawn"]["allOf"]

    keyed = [rule["if"] for rule in rules if "rank" in rule.get("if", {}).get("properties", {})]

    assert [condition.get("required") for condition in keyed] == [["rank"], ["rank"]]


def test_none_of_the_fields_is_required() -> None:
    schema = validate.load_schema("floor")

    assert not SPAWN_FIELDS & set(schema["$defs"]["spawn"]["required"])
    assert POINT_TOTAL not in schema["required"]
