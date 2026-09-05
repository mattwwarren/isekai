"""Evaluate a contract ``Condition`` tree against one event's context snapshot.

``Condition`` is shared with ``Effect.when``, so this evaluator is deliberately
free of motif vocabulary: it reads a flat mapping and returns a verdict. An
unknown field, an ordering comparison against a non-number, or a membership test
against a scalar all evaluate to ``False`` rather than raising -- a motif is a
predicate over gameplay, and a context that simply does not carry the field has
not satisfied it.
"""

from __future__ import annotations

import operator
from collections.abc import Callable, Collection, Mapping
from typing import Any

from isekai_oracle.contract.common import (
    AllCondition,
    AnyCondition,
    Condition,
    ConditionOp,
    LeafCondition,
    NotCondition,
)

_ORDERINGS: dict[ConditionOp, Callable[[Any, Any], bool]] = {
    ConditionOp.LT: operator.lt,
    ConditionOp.LE: operator.le,
    ConditionOp.GT: operator.gt,
    ConditionOp.GE: operator.ge,
}


def evaluate_condition(condition: Condition, ctx: Mapping[str, Any]) -> bool:
    if isinstance(condition, AllCondition):
        return all(evaluate_condition(branch, ctx) for branch in condition.all)
    if isinstance(condition, AnyCondition):
        return any(evaluate_condition(branch, ctx) for branch in condition.any)
    if isinstance(condition, NotCondition):
        return not evaluate_condition(condition.not_, ctx)
    return _evaluate_leaf(condition, ctx)


def _evaluate_leaf(leaf: LeafCondition, ctx: Mapping[str, Any]) -> bool:
    if leaf.field not in ctx:
        return False
    actual = ctx[leaf.field]

    if leaf.op is ConditionOp.EQ:
        return bool(actual == leaf.value)
    if leaf.op is ConditionOp.NE:
        return bool(actual != leaf.value)
    if leaf.op is ConditionOp.IN:
        return _is_collection(leaf.value) and actual in leaf.value
    return _is_number(actual) and _is_number(leaf.value) and _ORDERINGS[leaf.op](actual, leaf.value)


def _is_number(value: object) -> bool:
    return isinstance(value, int | float) and not isinstance(value, bool)


def _is_collection(value: object) -> bool:
    return isinstance(value, Collection) and not isinstance(value, str | bytes)
