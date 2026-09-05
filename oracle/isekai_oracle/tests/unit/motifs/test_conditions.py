"""The shared Condition tree, evaluated against one event's context snapshot."""

from __future__ import annotations

from typing import Any

import pytest
from pydantic import TypeAdapter

from isekai_oracle.contract.common import Condition
from isekai_oracle.motifs.conditions import evaluate_condition

CONDITION_ADAPTER: TypeAdapter[Condition] = TypeAdapter(Condition)

CTX: dict[str, Any] = {
    "hp_pct": 20.0,
    "enemies_in_range": 3,
    "target_kind": "hostile",
    "telegraph_tier": 2,
    "last_verbs": ["dodge", None, None],
}


def _evaluate(doc: dict[str, Any]) -> bool:
    return evaluate_condition(CONDITION_ADAPTER.validate_python(doc), CTX)


LEAF_CASES: list[tuple[str, dict[str, Any], bool]] = [
    ("lt true", {"field": "hp_pct", "op": "lt", "value": 25}, True),
    ("lt false", {"field": "hp_pct", "op": "lt", "value": 20}, False),
    ("le true", {"field": "hp_pct", "op": "le", "value": 20}, True),
    ("le false", {"field": "hp_pct", "op": "le", "value": 19}, False),
    ("gt true", {"field": "enemies_in_range", "op": "gt", "value": 2}, True),
    ("gt false", {"field": "enemies_in_range", "op": "gt", "value": 3}, False),
    ("ge true", {"field": "enemies_in_range", "op": "ge", "value": 3}, True),
    ("ge false", {"field": "enemies_in_range", "op": "ge", "value": 4}, False),
    ("eq true", {"field": "target_kind", "op": "eq", "value": "hostile"}, True),
    ("eq false", {"field": "target_kind", "op": "eq", "value": "friendly"}, False),
    ("ne true", {"field": "target_kind", "op": "ne", "value": "friendly"}, True),
    ("ne false", {"field": "target_kind", "op": "ne", "value": "hostile"}, False),
    ("in true", {"field": "target_kind", "op": "in", "value": ["hostile", "neutral"]}, True),
    ("in false", {"field": "target_kind", "op": "in", "value": ["friendly"]}, False),
]


@pytest.mark.parametrize("case", LEAF_CASES, ids=lambda case: case[0])
def test_every_operator(case: tuple[str, dict[str, Any], bool]) -> None:
    _label, doc, expected = case

    assert _evaluate(doc) is expected


def test_all_requires_every_branch() -> None:
    assert _evaluate(
        {"all": [{"field": "hp_pct", "op": "lt", "value": 25}, {"field": "telegraph_tier", "op": "ge", "value": 2}]}
    )
    assert not _evaluate(
        {"all": [{"field": "hp_pct", "op": "lt", "value": 25}, {"field": "telegraph_tier", "op": "ge", "value": 3}]}
    )


def test_any_requires_one_branch() -> None:
    assert _evaluate(
        {"any": [{"field": "hp_pct", "op": "gt", "value": 90}, {"field": "telegraph_tier", "op": "eq", "value": 2}]}
    )
    assert not _evaluate(
        {"any": [{"field": "hp_pct", "op": "gt", "value": 90}, {"field": "telegraph_tier", "op": "eq", "value": 3}]}
    )


def test_not_inverts() -> None:
    assert _evaluate({"not": {"field": "enemies_in_range", "op": "eq", "value": 0}})
    assert not _evaluate({"not": {"field": "enemies_in_range", "op": "eq", "value": 3}})


def test_nested_combinators() -> None:
    doc = {
        "all": [
            {"field": "hp_pct", "op": "lt", "value": 25},
            {
                "any": [
                    {"field": "enemies_in_range", "op": "ge", "value": 3},
                    {"field": "telegraph_tier", "op": "eq", "value": 9},
                ]
            },
            {"not": {"field": "target_kind", "op": "eq", "value": "friendly"}},
        ]
    }

    assert _evaluate(doc)


def test_an_absent_field_is_false_not_an_error() -> None:
    assert not _evaluate({"field": "will_pct", "op": "lt", "value": 10})
    assert not _evaluate({"field": "will_pct", "op": "ne", "value": 10})


def test_ordering_against_a_non_number_is_false() -> None:
    assert not _evaluate({"field": "target_kind", "op": "lt", "value": 3})


def test_membership_against_a_non_collection_is_false() -> None:
    assert not _evaluate({"field": "target_kind", "op": "in", "value": 3})


def test_membership_treats_a_string_as_a_scalar() -> None:
    assert not _evaluate({"field": "target_kind", "op": "in", "value": "hostile-and-friendly"})


def test_membership_over_a_list_valued_field() -> None:
    assert _evaluate({"field": "last_verbs", "op": "eq", "value": ["dodge", None, None]})
