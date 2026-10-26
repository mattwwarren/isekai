"""Row predicates and rate helpers shared by the evaluation aggregate and its trait measures.

A leaf: it imports nothing from the package, so ``evaluation_report`` and
``evaluation_traits`` both build on it without an import cycle. No network,
no database, no model client and no file IO.
"""

from __future__ import annotations

import math
from collections.abc import Callable, Iterable, Mapping, Sequence
from typing import Any

Row = Mapping[str, Any]

CONDITION_COUNT_KEY = "condition_count"
TYPED_EFFECT_COUNT_KEY = "typed_effect_count"
DRAWBACK_EFFECT_COUNT_KEY = "drawback_effect_count"
BALANCE_UNMODELED_KEY = "balance_unmodeled"

WILSON_Z = 1.959963984540054
"""Two-sided 95%."""


def wilson_interval(passed: int, evaluated: int) -> list[float] | None:
    """The Wilson score 95% interval for ``passed`` of ``evaluated``; ``None`` when nothing was evaluated."""
    if evaluated == 0:
        return None
    share = passed / evaluated
    z2 = WILSON_Z * WILSON_Z
    denominator = 1 + z2 / evaluated
    centre = (share + z2 / (2 * evaluated)) / denominator
    half = WILSON_Z * math.sqrt(share * (1 - share) / evaluated + z2 / (4 * evaluated * evaluated)) / denominator
    return [max(0.0, centre - half), min(1.0, centre + half)]


def share_block(passed: int, evaluated: int) -> dict[str, Any]:
    """``passed`` of ``evaluated`` with its rate and Wilson interval, and no all-calls rate."""
    return {
        "passed": passed,
        "evaluated": evaluated,
        "rate": passed / evaluated if evaluated else None,
        "wilson_95": wilson_interval(passed, evaluated),
    }


def rate_block(passed: int, evaluated: int, calls: int) -> dict[str, Any]:
    """``share_block`` plus the same ``passed`` over every call."""
    return {
        **share_block(passed, evaluated),
        "of_all_calls": {"passed": passed, "calls": calls, "rate": passed / calls if calls else None},
    }


def received(row: Row) -> bool:
    """Whether a reply came back; a legacy row without the key is read off its ``response``."""
    if "reply_received" in row:
        return row["reply_received"] is True
    return isinstance(row.get("response"), str)


def judged(row: Row) -> bool:
    return received(row) and not row.get("rejudge_skipped")


def is_true(row: Row, key: str) -> bool:
    return row.get(key) is True


def count(rows: Iterable[Row], predicate: Callable[[Row], bool]) -> int:
    return sum(1 for row in rows if predicate(row))


def number(value: object) -> float | None:
    return float(value) if isinstance(value, int | float) and not isinstance(value, bool) else None


def parsed(rows: Sequence[Row]) -> list[Row]:
    return [row for row in rows if judged(row) and is_true(row, "parse_ok")]


def engine_ok(rows: Sequence[Row]) -> list[Row]:
    return [row for row in parsed(rows) if is_true(row, "engine_accepted")]
