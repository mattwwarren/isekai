"""The test-only upgrader that reads a pre-A6 reply in turns (RFC 0012 A6, #686).

It converts exactly the two legacy keys, by migration ``a6d3f9c1b724``'s rule,
and every fractional or negative ``hp_pct`` threshold in a ``when``, by
migration ``d8a2f4c6b150``'s (D-PCT, #795), and nothing else: a fence or prose
around the object stays byte for byte, so a re-judged reply keeps its
generation-schema verdict, and a row with no reply text is passed through as
``_rejudge`` expects.
"""

from __future__ import annotations

import json
from typing import Any

import pytest
from pydantic import JsonValue

from isekai_oracle.invention.parse import strip_wrapper
from isekai_oracle.tests.helpers.legacy_effects import ms_to_turns, upgrade_legacy_reply, upgrade_legacy_rows

LEGACY = {
    "name": "Undertow",
    "effects": [
        {"form": "chain", "from": "dodge", "to": "strike", "window_ms": 900},
        {"target": "verb.strike.power", "op": "mul", "value": 1.2, "when": None, "duration": 2500},
        {"target": "verb.block.cost", "op": "add", "value": -1.0, "when": None, "duration": "instant"},
        {"form": "convert", "from": "hp", "to": "will", "ratio": 0.15},
    ],
}
UPGRADED_EFFECTS = [
    {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 2},
    {"target": "verb.strike.power", "op": "mul", "value": 1.2, "when": None, "duration": {"turns": 4}},
    {"target": "verb.block.cost", "op": "add", "value": -1.0, "when": None, "duration": "instant"},
    {"form": "convert", "from": "hp", "to": "will", "ratio": 0.15},
]


def _effects(reply: str) -> list[dict[str, Any]]:
    effects: list[dict[str, Any]] = json.loads(strip_wrapper(reply))["effects"]
    return effects


@pytest.mark.parametrize(
    ("ms", "turns"),
    [(0, 1), (600, 1), (700, 1), (701, 2), (900, 2), (1500, 3), (2000, 3), (2500, 4)],
)
def test_the_conversion_table(ms: int, turns: int) -> None:
    assert ms_to_turns(ms) == turns


def test_a_bare_reply_converts_both_keys_and_keeps_every_other() -> None:
    upgraded = upgrade_legacy_reply(json.dumps(LEGACY))

    assert _effects(upgraded) == UPGRADED_EFFECTS
    assert json.loads(upgraded)["name"] == "Undertow"
    assert list(_effects(upgraded)[0]) == ["form", "from", "to", "window_turns"], "the key keeps its place"


def test_the_upgrade_is_idempotent_on_the_new_shape() -> None:
    once = upgrade_legacy_reply(json.dumps(LEGACY))

    assert upgrade_legacy_reply(once) == once


def test_a_reply_with_nothing_to_convert_is_returned_byte_for_byte() -> None:
    reply = '{"name": "Plain",  "effects": [{"duration": "while"}]}'

    assert upgrade_legacy_reply(reply) is reply


@pytest.mark.parametrize(
    ("before", "after"),
    [
        ("Here you go:\n```json\n", "\n```\nEnjoy."),
        ("```\n", "\n```"),
        ("The skill is ", " and that is all."),
    ],
    ids=["fenced-json-with-prose", "bare-fence", "prose-only"],
)
def test_the_wrapper_around_the_object_is_kept_byte_for_byte(before: str, after: str) -> None:
    upgraded = upgrade_legacy_reply(before + json.dumps(LEGACY, indent=2) + after)

    assert upgraded.startswith(before)
    assert upgraded.endswith(after)
    assert _effects(upgraded) == UPGRADED_EFFECTS


def test_a_fenced_reply_stays_unparseable_as_bare_json() -> None:
    """``judge_reply``'s generation layer reads the reply as sent: a fenced reply must stay invalid there."""
    upgraded = upgrade_legacy_reply("```json\n" + json.dumps(LEGACY) + "\n```")

    with pytest.raises(json.JSONDecodeError):
        json.loads(upgraded)


def test_a_long_duration_is_capped_at_the_contract_max() -> None:
    reply = json.dumps({"effects": [{"target": "verb.strike.power", "duration": 100000}]})

    assert _effects(upgrade_legacy_reply(reply))[0]["duration"] == {"turns": 100}


@pytest.mark.parametrize(
    "effect",
    [
        {"form": "chain", "window_ms": True},
        {"form": "chain", "window_ms": 600.0},
        {"form": "chain", "window_ms": -1},
        {"target": "verb.strike.power", "duration": True},
        {"target": "verb.strike.power", "duration": 1500.0},
        {"target": "verb.strike.power", "duration": None},
        {"form": "aura", "duration": 1500},
    ],
    ids=["bool-window", "float-window", "negative-window", "bool-duration", "float-duration", "null", "formed"],
)
def test_a_value_that_is_not_a_millisecond_count_is_left_alone(effect: dict[str, Any]) -> None:
    reply = json.dumps({"effects": [effect]})

    assert upgrade_legacy_reply(reply) is reply


@pytest.mark.parametrize("reply", ["not json at all", "{ broken json", "```json\n{ also broken\n```", ""])
def test_unparseable_text_is_returned_unchanged(reply: str) -> None:
    assert upgrade_legacy_reply(reply) == reply


def test_rows_upgrade_only_the_response_text() -> None:
    reply = json.dumps(LEGACY)
    rows: list[dict[str, Any]] = [
        {"prompt_hash": "abc", "motif_id": "motif:x", "response": reply, "finish_reason": "stop"},
        {"prompt_hash": "def", "motif_id": "motif:y", "response": None, "finish_reason": "length"},
    ]

    upgraded = upgrade_legacy_rows(rows)

    assert _effects(upgraded[0]["response"]) == UPGRADED_EFFECTS
    assert {key: value for key, value in upgraded[0].items() if key != "response"} == {
        key: value for key, value in rows[0].items() if key != "response"
    }
    assert upgraded[1] == rows[1], "a row with no reply text passes through untouched"
    assert rows[0]["response"] == reply, "the input rows are not mutated"


def _hp(op: str, value: JsonValue) -> dict[str, JsonValue]:
    return {"field": "hp_pct", "op": op, "value": value}


def _conditional(when: JsonValue, **extra: JsonValue) -> dict[str, JsonValue]:
    return {"target": "verb.dodge.power", "op": "add", "value": 1, "when": when, "duration": "instant", **extra}


def _whens(reply: str) -> list[Any]:
    return [effect.get("when") for effect in _effects(reply)]


@pytest.mark.parametrize(
    ("before", "after"),
    [
        (0.5, 50),
        (0.25, 25),
        (0.004, 0),
        (-5, 0),
        (-0.0001, 0),
        ([10, 0.25, -5, 0], [10, 25, 0, 0]),
    ],
    ids=str,
)
def test_a_fraction_becomes_a_percent_and_a_negative_becomes_0(before: JsonValue, after: JsonValue) -> None:
    """Migration ``d8a2f4c6b150``'s rule (D-PCT, #795), read into a dated capture."""
    op = "in" if isinstance(before, list) else "ge"
    reply = json.dumps({"effects": [_conditional(_hp(op, before))]})

    assert _whens(upgrade_legacy_reply(reply)) == [_hp(op, after)]


@pytest.mark.parametrize("value", [0, 0.0, 1, 30, 100, 150, True, "low", [0, 1, 100]], ids=str)
def test_a_percent_or_a_non_number_is_left_alone(value: JsonValue) -> None:
    op = "in" if isinstance(value, list) else "lt"
    reply = json.dumps({"effects": [_conditional(_hp(op, value))]})

    assert upgrade_legacy_reply(reply) is reply


def test_hp_pct_is_converted_at_any_depth_and_in_an_aura_when() -> None:
    nested: JsonValue = {
        "all": [{"any": [_hp("lt", 0.3), {"not": _hp("ge", 0.2)}]}, {"field": "mana_pct", "op": "lt", "value": 0.5}]
    }
    aura = {"form": "aura", "radius": 120, "disposition_delta": -0.3, "when": _hp("gt", -5)}
    reply = json.dumps({"effects": [_conditional(nested), aura]})

    assert _whens(upgrade_legacy_reply(reply)) == [
        {"all": [{"any": [_hp("lt", 30), {"not": _hp("ge", 20)}]}, {"field": "mana_pct", "op": "lt", "value": 0.5}]},
        _hp("gt", 0),
    ]


@pytest.mark.parametrize("field", ["mana_pct", "exhaustion", "target_will_pct"])
def test_only_hp_pct_is_converted(field: str) -> None:
    reply = json.dumps({"effects": [_conditional({"field": field, "op": "lt", "value": 0.5})]})

    assert upgrade_legacy_reply(reply) is reply


def test_a_timed_effect_gets_both_conversions() -> None:
    reply = json.dumps({"effects": [_conditional(_hp("lt", 0.5)) | {"duration": 1500}]})

    (effect,) = _effects(upgrade_legacy_reply(reply))
    assert effect["duration"] == {"turns": 3}
    assert effect["when"] == _hp("lt", 50)


def test_the_threshold_conversion_keeps_the_wrapper_and_is_idempotent() -> None:
    before, after = "Here you go:\n```json\n", "\n```\nEnjoy."
    once = upgrade_legacy_reply(before + json.dumps({"effects": [_conditional(_hp("lt", 0.5))]}, indent=2) + after)

    assert once.startswith(before)
    assert once.endswith(after)
    assert _whens(once) == [_hp("lt", 50)]
    assert upgrade_legacy_reply(once) == once
