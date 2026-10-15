"""The shared Condition tree, evaluated against one event's context snapshot."""

from __future__ import annotations

from typing import Any

import pytest
from pydantic import TypeAdapter, ValidationError

from isekai_oracle.contract.common import Condition, ConditionOp, LeafCondition
from isekai_oracle.motifs.conditions import evaluate_condition
from isekai_oracle.tests.helpers.events import make_ctx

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


def test_a_known_field_absent_from_ctx_is_false_not_an_error() -> None:
    assert not _evaluate({"field": "target_will_pct", "op": "lt", "value": 10})
    assert not _evaluate({"field": "target_will_pct", "op": "ne", "value": 10})


@pytest.mark.parametrize(
    "doc",
    [
        {"field": "will_pct", "op": "lt", "value": 10},
        {"field": "target_kind", "op": "lt", "value": 3},
        {"field": "target_kind", "op": "in", "value": 3},
        {"field": "target_kind", "op": "in", "value": "hostile-and-friendly"},
    ],
    ids=["unknown field", "ordering on an enum", "scalar membership", "string membership"],
)
def test_a_leaf_the_contract_refuses_never_reaches_the_evaluator(doc: dict[str, Any]) -> None:
    """Validation is the gate (RFC 0012 S3); the evaluator's defensive cases below are reached only by construction."""
    with pytest.raises(ValidationError):
        CONDITION_ADAPTER.validate_python(doc)


def _constructed(field: str, op: ConditionOp, value: object) -> bool:
    """Evaluate a leaf built without validation, the only way an untyped one exists now."""
    return evaluate_condition(LeafCondition.model_construct(field=field, op=op, value=value), CTX)


def test_an_unknown_field_still_evaluates_false() -> None:
    assert not _constructed("will_pct", ConditionOp.LT, 10)


def test_ordering_against_a_non_number_is_false() -> None:
    assert not _constructed("target_kind", ConditionOp.LT, 3)


def test_membership_against_a_non_collection_is_false() -> None:
    assert not _constructed("target_kind", ConditionOp.IN, 3)


def test_membership_treats_a_string_as_a_scalar() -> None:
    assert not _constructed("target_kind", ConditionOp.IN, "hostile-and-friendly")


@pytest.mark.parametrize(
    "doc",
    [
        {"field": "social_break", "op": "eq", "value": "yield"},
        {"field": "red", "op": "ne", "value": None},
    ],
    ids=["social_break", "red"],
)
def test_a_resolution_field_validates_and_matches_the_dumped_ctx(doc: dict[str, Any]) -> None:
    """What ``evaluators.py`` hands a ``where``: the ctx dump, which carries both exactly when set."""
    ctx = make_ctx(social_break="yield", red={"deficit_pct": 10, "chance": 0.5, "success": True})

    assert evaluate_condition(CONDITION_ADAPTER.validate_python(doc), ctx.model_dump(mode="json"))
    assert not evaluate_condition(CONDITION_ADAPTER.validate_python(doc), make_ctx().model_dump(mode="json"))


def test_membership_over_a_list_valued_field() -> None:
    assert _evaluate({"field": "last_verbs", "op": "eq", "value": ["dodge", None, None]})
