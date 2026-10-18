"""Effect time is counted in turns (RFC 0012 A6, #686; RFC 0012 proposal D-TICKS, not yet in ARCHITECTURE.md).

A simple effect's ``duration`` is ``"instant"``, ``"while"`` or ``{"turns": n}``,
``n`` a whole number from 1 to 100 and never null; a bare integer is refused on
its type, so a stale millisecond value can never be read as turns. A chain's
``window_ms`` is ``window_turns``, a whole number from 1. Both validators judge
each case the same way; ``test_fixtures.py``'s sweep covers the golden fixtures
and this suite the shapes between them.
"""

from __future__ import annotations

import re

import pytest
from pydantic import JsonValue, ValidationError

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DURATION_TURNS_MAX, DURATION_TURNS_MIN, DurationTurns
from isekai_oracle.contract.effect import ChainEffect, SimpleEffect
from isekai_oracle.skills import clamps
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture, refusal
from isekai_oracle.tests.helpers.effects import CHAIN_DEFAULTS, SIMPLE_DEFAULTS

README = validate.CONTRACT_ROOT / "README.md"
STALE_README_PHRASE = '`"while"` or milliseconds'
DURATION_TICKS_BULLET = "- `duration_ticks`"

LEGAL_DURATIONS: list[JsonValue] = ["instant", "while", {"turns": 1}, {"turns": 100}]
ILLEGAL_DURATIONS: list[JsonValue] = [
    0,
    1500,
    {"turns": 0},
    {"turns": 101},
    {"turns": 3, "extra": 1},
    {"turns": None},
    {"turns": 1.5},
    {"turns": True},
    {},
]
ILLEGAL_DURATION_IDS = [
    "bare-zero",
    "bare-1500",
    "turns-zero",
    "turns-101",
    "extra-key",
    "turns-null",
    "turns-float",
    "turns-bool",
    "empty-object",
]


def _simple(duration: JsonValue) -> dict[str, JsonValue]:
    document: dict[str, JsonValue] = {**SIMPLE_DEFAULTS, "op": "mul", "duration": duration}
    return document


def _chain(**overrides: JsonValue) -> dict[str, JsonValue]:
    document: dict[str, JsonValue] = {**CHAIN_DEFAULTS, "form": "chain", **overrides}
    return document


@pytest.mark.parametrize("duration", LEGAL_DURATIONS, ids=["instant", "while", "one-turn", "contract-max"])
def test_a_legal_duration_is_valid_on_both_sides(duration: JsonValue) -> None:
    check = validate.check_document("effect", _simple(duration))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail


@pytest.mark.parametrize("duration", ILLEGAL_DURATIONS, ids=ILLEGAL_DURATION_IDS)
def test_an_illegal_duration_is_refused_on_both_sides(duration: JsonValue) -> None:
    check = validate.check_document("effect", _simple(duration))

    assert not check.schema_valid
    assert not check.pydantic_valid


@pytest.mark.parametrize("duration", ILLEGAL_DURATIONS, ids=ILLEGAL_DURATION_IDS)
def test_the_simple_effect_model_refuses_an_illegal_duration(duration: JsonValue) -> None:
    with pytest.raises(ValidationError):
        SimpleEffect.model_validate(_simple(duration))


def test_a_turn_count_round_trips_as_the_object_form() -> None:
    effect = SimpleEffect.model_validate(_simple({"turns": 4}))

    assert effect.duration == DurationTurns(turns=4)
    assert effect.model_dump(mode="json", by_alias=True)["duration"] == {"turns": 4}


def test_a_bare_integer_is_refused_on_its_type_not_read_as_turns() -> None:
    """A stale ``1500`` would otherwise mean 1500 turns; the fixture names the rule."""
    errors = refusal(SimpleEffect, "effect", "23_simple_duration_legacy_integer.json")

    assert errors
    assert all(loc[0] == "duration" for _type, loc in errors)


def test_a_window_in_turns_is_valid_on_both_sides() -> None:
    check = validate.check_document("effect", _chain(window_turns=1))

    assert check.schema_valid, check.detail
    assert check.pydantic_valid, check.detail
    assert ChainEffect.model_validate(_chain(window_turns=3)).window_turns == 3


def test_window_turns_is_required() -> None:
    document = _chain()
    del document["window_turns"]

    check = validate.check_document("effect", document)
    assert not check.schema_valid
    assert not check.pydantic_valid
    with pytest.raises(ValidationError) as caught:
        ChainEffect.model_validate(document)
    assert ("missing", ("window_turns",)) in [(error["type"], tuple(error["loc"])) for error in caught.value.errors()]


def test_window_ms_is_an_unknown_key() -> None:
    errors = refusal(ChainEffect, "effect", "22_chain_window_ms_legacy_key.json")

    assert ("extra_forbidden", ("window_ms",)) in errors
    assert ("missing", ("window_turns",)) in errors


def test_a_zero_window_is_refused() -> None:
    assert refusal(ChainEffect, "effect", "21_chain_window_turns_zero.json") == [
        ("greater_than_equal", ("window_turns",))
    ]


@pytest.mark.parametrize("value", [True, 1.0, 1.5, "1"], ids=["bool", "whole-float", "float", "string"])
def test_window_turns_is_a_strict_integer(value: JsonValue) -> None:
    with pytest.raises(ValidationError) as caught:
        ChainEffect.model_validate(_chain(window_turns=value))

    assert [error["type"] for error in caught.value.errors()] == ["int_type"]


@pytest.mark.parametrize("value", [True, 1.5, "1"], ids=["bool", "float", "string"])
def test_the_schema_refuses_a_non_integer_window(value: JsonValue) -> None:
    check = validate.check_document("effect", _chain(window_turns=value))

    assert not check.schema_valid
    assert not check.pydantic_valid


def test_the_schema_holds_the_oracle_constants() -> None:
    """The bounds live in three places; this ties the schema's copy to the oracle's (the matrix ties the game's)."""
    duration = validate.load_schema("common")["$defs"]["duration"]
    window = validate.load_schema("effect")["$defs"]["chain_effect"]

    assert duration["oneOf"][0] == {"type": "string", "enum": ["instant", "while"]}
    turns_branch = duration["oneOf"][1]
    assert turns_branch["type"] == "object"
    assert turns_branch["required"] == ["turns"]
    assert turns_branch["additionalProperties"] is False
    turns = turns_branch["properties"]["turns"]
    assert (turns["type"], turns["minimum"], turns["maximum"]) == ("integer", DURATION_TURNS_MIN, DURATION_TURNS_MAX)
    assert (DURATION_TURNS_MIN, DURATION_TURNS_MAX) == (1, 100)
    assert window["properties"]["window_turns"] == {"type": "integer", "minimum": 1}
    assert "window_turns" in window["required"]
    assert "window_ms" not in window["properties"]


def test_the_duration_description_names_turns() -> None:
    description = validate.load_schema("common")["$defs"]["duration"]["description"]

    assert description == (
        "\"instant\", \"while\", or {\"turns\": n}: n whole turns of the acting body's own, from 1 to 100."
    )


def _keys(value: JsonValue) -> list[str]:
    if isinstance(value, dict):
        return [key for key, child in value.items() for key in (key, *_keys(child))]
    if isinstance(value, list):
        return [key for child in value for key in _keys(child)]
    return []


def test_the_effect_schema_carries_no_millisecond_unit() -> None:
    """``link_message.json`` and ``common.json`` keep their wall-clock fields; this scan is the effect's own."""
    effect_text = (validate.SCHEMA_DIR / "effect.json").read_text()
    duration = validate.load_schema("common")["$defs"]["duration"]

    assert not [key for key in _keys(validate.load_schema("effect")) if key.endswith("_ms")]
    assert "millisecond" not in effect_text.lower()
    assert not [key for key in _keys(duration) if key.endswith("_ms")]
    assert "millisecond" not in str(duration).lower()


def test_the_shape_duration_description_points_at_the_turn_form() -> None:
    description = validate.load_schema("effect")["$defs"]["shape_duration_ticks"]["description"]

    assert '{"turns": n}' in description
    assert "milliseconds" not in description


def _duration_ticks_bullet(lines: list[str]) -> list[str]:
    start = next(index for index, line in enumerate(lines) if line.startswith(DURATION_TICKS_BULLET))
    end = next(index for index in range(start + 1, len(lines)) if re.match(r"^\s*- ", lines[index]))
    return lines[start:end]


def test_the_readme_drops_the_stale_millisecond_duration() -> None:
    """Scoped to the stale phrase and the one bullet: the README keeps ``latency_ms`` and says "never in milliseconds"."""
    text = README.read_text()
    bullet = _duration_ticks_bullet(text.splitlines())

    assert STALE_README_PHRASE not in text
    assert bullet
    assert not [line for line in bullet if "millisecond" in line.lower()]


def test_the_oracle_clamps_sit_inside_the_contract_bounds() -> None:
    assert clamps.CHAIN_WINDOW_TURNS_CLAMP == (1, 3)
    assert clamps.DURATION_TURNS_CLAMP == (1, 10)
    assert clamps.CHAIN_WINDOW_TURNS_CLAMP[0] >= 1
    assert DURATION_TURNS_MIN <= clamps.DURATION_TURNS_CLAMP[0] <= clamps.DURATION_TURNS_CLAMP[1] <= DURATION_TURNS_MAX


@pytest.mark.parametrize(
    ("name", "turns"),
    [("18_simple_duration_turns.json", 3), ("19_simple_duration_turns_at_contract_max.json", 100)],
)
def test_the_valid_duration_fixtures_hold_a_turn_count(name: str, turns: int) -> None:
    effect = SimpleEffect.model_validate(doc_fixture("effect", "valid", name))

    assert effect.duration == DurationTurns(turns=turns)
    assert effect.when is None


@pytest.mark.parametrize(
    ("name", "loc"),
    [
        ("24_simple_duration_turns_zero.json", ("duration", "DurationTurns", "turns")),
        ("25_simple_duration_turns_above_max.json", ("duration", "DurationTurns", "turns")),
        ("26_simple_duration_turns_extra_key.json", ("duration", "DurationTurns", "extra")),
        ("27_simple_duration_turns_null.json", ("duration", "DurationTurns", "turns")),
    ],
)
def test_an_invalid_turn_count_is_refused_at_the_turns_key(name: str, loc: tuple[str, ...]) -> None:
    assert loc in [error_loc for _type, error_loc in refusal(SimpleEffect, "effect", name)]
