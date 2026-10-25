"""Read a pre-A6 model reply as the contract now spells it (RFC 0012 A6, #686). Test-only.

The committed captures under ``docs/evaluations/**`` are dated evidence, so
they keep the ``window_ms`` and millisecond ``duration`` their model wrote. A
test that re-judges one runs it through ``upgrade_legacy_reply`` first, with the
same rule migration ``a6d3f9c1b724`` applies to stored skills: ``max(1,
ceil(ms / 700))`` turns, a duration capped at the contract's 100.

They also keep any ``hp_pct`` threshold written as a fraction (D-PCT, RFC 0013
S3, #795). ``upgrade_legacy_reply`` reads one with the rule migration
``d8a2f4c6b150`` applies to stored skills, offered candidates and mined motifs:
inside every effect's ``when``, at any depth, an ``hp_pct`` value strictly
between 0 and 1 (scalar or ``in`` item) becomes ``round(value * 100)`` and a
negative one becomes 0. A bool is not a number and is left alone.

Only the JSON span changes. The span is found exactly as production finds it
(``invention.parse.strip_wrapper``'s fence and brace search), and any fence or
prose around it is kept byte for byte: ``judge_reply`` judges the generation
layer on the reply as sent, so a fenced or prose-wrapped reply must stay
generation-schema-invalid. A reply with nothing to convert, or one that does not
parse, comes back unchanged.
"""

from __future__ import annotations

import json
from collections.abc import Iterable, Mapping
from typing import Any, TypeGuard

from pydantic import JsonValue

from isekai_oracle.contract.common import DURATION_TURNS_MAX, PCT_MAX
from isekai_oracle.invention.parse import _FENCE, strip_wrapper

MS_PER_TURN = 700
"""D-COOLDOWN's rule, reused by RFC 0012 A6: 700 ms to the turn, rounded up, at least one."""


def ms_to_turns(ms: int) -> int:
    """``max(1, ceil(ms / 700))`` in integer arithmetic, for a non-negative ``ms``."""
    return max(1, (ms + MS_PER_TURN - 1) // MS_PER_TURN)


def _is_ms(value: JsonValue) -> TypeGuard[int]:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _percent_threshold(value: JsonValue) -> JsonValue:
    """Migration ``d8a2f4c6b150``'s rule for one threshold: a fraction to a percent, a negative to 0."""
    if not isinstance(value, int | float) or isinstance(value, bool):
        return value
    if value < 0:
        return 0
    if 0 < value < 1:
        return round(value * PCT_MAX)
    return value


def _upgrade_condition(node: JsonValue) -> JsonValue:
    """A ``when`` tree with every ``hp_pct`` threshold read as a percent; any other node as it was."""
    if not isinstance(node, dict):
        return node
    for key in ("all", "any"):
        branches = node.get(key)
        if isinstance(branches, list):
            return node | {key: [_upgrade_condition(branch) for branch in branches]}
    if "not" in node:
        return node | {"not": _upgrade_condition(node["not"])}
    if node.get("field") == "hp_pct" and "value" in node:
        value = node["value"]
        converted = (
            [_percent_threshold(item) for item in value] if isinstance(value, list) else _percent_threshold(value)
        )
        return node | {"value": converted}
    return node


def _upgrade_effect(effect: dict[str, JsonValue]) -> dict[str, JsonValue]:
    """One effect with its legacy time key and its ``hp_pct`` thresholds converted; anything else as it was."""
    upgraded = _upgrade_time(effect)
    when = upgraded.get("when")
    if when is not None:
        upgraded = upgraded | {"when": _upgrade_condition(when)}
    return upgraded


def _upgrade_time(effect: dict[str, JsonValue]) -> dict[str, JsonValue]:
    """One effect with its legacy time key converted in place in the key order; anything else as it was."""
    window = effect.get("window_ms")
    if effect.get("form") == "chain" and _is_ms(window):
        return {
            ("window_turns" if key == "window_ms" else key): (ms_to_turns(window) if key == "window_ms" else value)
            for key, value in effect.items()
        }
    duration = effect.get("duration")
    if "form" not in effect and _is_ms(duration):
        return effect | {"duration": {"turns": min(DURATION_TURNS_MAX, ms_to_turns(duration))}}
    return effect


def _upgrade(value: JsonValue) -> JsonValue:
    """Every ``effects`` list in a parsed document, at any depth, with each dict element upgraded."""
    if isinstance(value, dict):
        upgraded: dict[str, JsonValue] = {key: _upgrade(child) for key, child in value.items()}
        effects = upgraded.get("effects")
        if isinstance(effects, list):
            upgraded["effects"] = [
                _upgrade_effect(effect) if isinstance(effect, dict) else effect for effect in effects
            ]
        return upgraded
    if isinstance(value, list):
        return [_upgrade(child) for child in value]
    return value


def _json_span(reply: str) -> tuple[int, int] | None:
    """Where ``strip_wrapper`` cuts the JSON object out of ``reply``, as offsets into ``reply``.

    The offsets repeat ``strip_wrapper``'s own search over ``_FENCE``, and the
    span is checked against what ``strip_wrapper`` returns, so production
    stays the one definition of where the object is.
    """
    try:
        expected = strip_wrapper(reply)
    except ValueError:
        return None
    fenced = _FENCE.search(reply)
    offset, candidate = (fenced.start("body"), fenced.group("body")) if fenced else (0, reply)
    start = offset + candidate.find("{")
    end = offset + candidate.rfind("}") + 1
    assert reply[start:end] == expected, "the span must be the one strip_wrapper reads"
    return start, end


def upgrade_legacy_reply(reply: str) -> str:
    """``reply`` with legacy time in turns and fractional ``hp_pct`` thresholds as percents; the wrapper untouched."""
    span = _json_span(reply)
    if span is None:
        return reply
    start, end = span
    try:
        document = json.loads(reply[start:end])
    except json.JSONDecodeError:
        return reply
    upgraded = _upgrade(document)
    if upgraded == document:
        return reply
    indent = 2 if "\n" in reply[start:end] else None
    return reply[:start] + json.dumps(upgraded, ensure_ascii=False, indent=indent) + reply[end:]


def upgrade_legacy_rows(rows: Iterable[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Each capture row with its ``response`` upgraded; a row whose ``response`` is not text passes through."""
    upgraded: list[dict[str, Any]] = []
    for row in rows:
        response = row.get("response")
        copy = dict(row)
        if isinstance(response, str):
            copy["response"] = upgrade_legacy_reply(response)
        upgraded.append(copy)
    return upgraded
