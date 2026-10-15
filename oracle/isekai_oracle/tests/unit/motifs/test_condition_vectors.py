"""The shared Condition tree held to the golden vectors the game's evaluator reads (RFC 0012 B7).

``contract/fixtures/condition_vectors/01_vectors.json`` is read by both
runtimes: ``game/tests/test_condition_vectors.gd`` runs ``MotifMatcher`` over
it, splitting each ctx into the event ctx and the world, and this suite runs
``motifs/conditions.py`` over the same flat ctx, unsplit -- the oracle's one
mapping equals the game's event ctx union its world. A change to either
evaluator that the other does not share fails on one side (D-SPLIT). Every
expected value was derived by hand from the grammar, not from either
evaluator's output.
"""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from isekai_oracle.contract.common import (
    EVENT_CONDITION_FIELDS,
    RESOLUTION_CONDITION_FIELDS,
    WORLD_CONDITION_FIELDS,
    Condition,
    ConditionOp,
    LeafCondition,
    condition_leaves,
    refuse_resolution_fields,
    refuse_world_fields,
)
from isekai_oracle.motifs.conditions import evaluate_condition
from isekai_oracle.tests.helpers.contract_fixtures import (
    CONDITION_VECTOR_FILE,
    CONDITION_VECTORS_DIR,
    ConditionVector,
    condition_vectors,
)
from isekai_oracle.tests.unit.motifs.test_conditions import CONDITION_ADAPTER

PLACEMENT_WHERE = "where"
PLACEMENT_WHEN = "when"
PLACEMENT_BOTH = "both"
EQUALITY_OPS = frozenset({ConditionOp.EQ, ConditionOp.NE, ConditionOp.IN})
ORDERING_OPS = frozenset({ConditionOp.LT, ConditionOp.LE, ConditionOp.GT, ConditionOp.GE})
ALL_FIELDS = EVENT_CONDITION_FIELDS | RESOLUTION_CONDITION_FIELDS | WORLD_CONDITION_FIELDS
VECTORS = condition_vectors()


def _parsed(vector: ConditionVector) -> Condition:
    return CONDITION_ADAPTER.validate_python(vector.condition)


def _is_ordered(field: str) -> bool:
    """Whether ``field`` holds an ordering op, asked of the leaf model rather than restated here."""
    try:
        LeafCondition.model_validate({"field": field, "op": ConditionOp.LT.value, "value": 0})
    except ValidationError:
        return False
    return True


def _held_ops(field: str) -> frozenset[ConditionOp]:
    return EQUALITY_OPS | ORDERING_OPS if _is_ordered(field) else EQUALITY_OPS


def _leaf_fields(vector: ConditionVector) -> set[str]:
    return {leaf.field for leaf in condition_leaves(_parsed(vector))}


def test_the_directory_holds_exactly_the_one_file() -> None:
    assert sorted(p.name for p in CONDITION_VECTORS_DIR.iterdir()) == [CONDITION_VECTOR_FILE]


def test_every_case_id_is_unique() -> None:
    ids = [vector.id for vector in VECTORS]
    assert len(ids) == len(set(ids))


@pytest.mark.parametrize("vector", VECTORS, ids=lambda vector: vector.id)
def test_every_case_is_legal_in_its_placement(vector: ConditionVector) -> None:
    condition = _parsed(vector)
    if vector.placement in {PLACEMENT_WHERE, PLACEMENT_BOTH}:
        refuse_world_fields(condition)
    if vector.placement in {PLACEMENT_WHEN, PLACEMENT_BOTH}:
        refuse_resolution_fields(condition)
    assert vector.placement in {PLACEMENT_WHERE, PLACEMENT_WHEN, PLACEMENT_BOTH}


@pytest.mark.parametrize("vector", VECTORS, ids=lambda vector: vector.id)
def test_the_placement_is_the_one_its_leaves_force(vector: ConditionVector) -> None:
    fields = _leaf_fields(vector)
    if fields & WORLD_CONDITION_FIELDS:
        expected = PLACEMENT_WHEN
    elif fields & RESOLUTION_CONDITION_FIELDS:
        expected = PLACEMENT_WHERE
    else:
        expected = PLACEMENT_BOTH
    assert vector.placement == expected


@pytest.mark.parametrize("vector", VECTORS, ids=lambda vector: vector.id)
def test_every_case_is_the_oracle_verdict(vector: ConditionVector) -> None:
    assert evaluate_condition(_parsed(vector), vector.ctx) is vector.expect


def test_every_field_is_covered_under_every_op_it_holds() -> None:
    seen: dict[str, set[ConditionOp]] = {field: set() for field in ALL_FIELDS}
    for vector in VECTORS:
        for leaf in condition_leaves(_parsed(vector)):
            seen[leaf.field].add(leaf.op)
    for field in sorted(ALL_FIELDS):
        assert seen[field] == _held_ops(field), field


def test_every_field_has_a_true_and_a_false_leaf_case() -> None:
    verdicts: dict[str, set[bool]] = {field: set() for field in ALL_FIELDS}
    for vector in VECTORS:
        condition = _parsed(vector)
        if isinstance(condition, LeafCondition):
            verdicts[condition.field].add(vector.expect)
    for field in sorted(ALL_FIELDS):
        assert verdicts[field] == {True, False}, field


def test_an_absent_world_datum_is_false_under_every_op() -> None:
    absent = [
        vector
        for vector in VECTORS
        if isinstance(_parsed(vector), LeafCondition)
        and _leaf_fields(vector) <= WORLD_CONDITION_FIELDS
        and not set(vector.ctx) & WORLD_CONDITION_FIELDS
    ]
    assert {leaf.op for vector in absent for leaf in condition_leaves(_parsed(vector))} == set(ConditionOp)
    assert all(vector.expect is False for vector in absent)


def test_ne_and_not_eq_differ_on_an_absent_world_datum() -> None:
    by_id = {vector.id: vector for vector in VECTORS}
    ids = [vector.id for vector in VECTORS]
    ne, not_eq = by_id["absent_world_ne_is_false"], by_id["absent_world_not_eq_is_true"]
    assert ids.index(not_eq.id) == ids.index(ne.id) + 1
    assert ne.condition == {"field": "terrain", "op": "ne", "value": "heat"}
    assert not_eq.condition == {"not": {"field": "terrain", "op": "eq", "value": "heat"}}
    assert ne.ctx == not_eq.ctx
    assert "terrain" not in ne.ctx
    assert (ne.expect, not_eq.expect) == (False, True)


def test_the_three_shipped_wheres_are_tagged_on_both_sides_of_their_boundary() -> None:
    tagged: dict[str, set[bool]] = {}
    for vector in VECTORS:
        if vector.motif is not None:
            tagged.setdefault(vector.motif, set()).add(vector.expect)
    assert tagged == {
        "crowd_intimidate": {True, False},
        "dodge_low_hp": {True, False},
        "jump_over_sweep": {True, False},
    }
