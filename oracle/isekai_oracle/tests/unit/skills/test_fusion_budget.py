"""The budget a fusion is judged against (RFC 0015 A5, proposal D-FUSE).

A fused skill's lineage is longer than either parent's, so the plain
``compute_budget(tier, len(lineage))`` would let the child out-spend both. The
fusion's budget is therefore carried as an explicit ``(tier, depth)`` basis: the
pair of the parent with the larger budget, so the child is never allowed more
than the larger parent and the budget is never read off two different parents.
"""

from __future__ import annotations

import dataclasses

from isekai_oracle.invention.evaluation import JudgeContext, judge_reply
from isekai_oracle.skills import budget, validator
from isekai_oracle.skills.budget import compute_budget, fusion_basis
from isekai_oracle.tests.helpers.effects import make_simple, make_skill_doc
from isekai_oracle.tests.helpers.invention import model_reply

OVER_BUDGET = [
    make_simple(target="verb.strike.power", op="mul", value=2.5),
    make_simple(target="verb.block.cost", op="add", value=-10.0),
    make_simple(target="verb.parry.power", op="add", value=8.0),
    make_simple(target="verb.dodge.cost", op="add", value=-8.0),
    make_simple(target="verb.sprint.power", op="mul", value=2.4),
    make_simple(target="verb.dodge.power", op="mul", value=2.4),
]
"""An effect set that spends more than any budget the cases below allow, so scaling is exercised."""

DOMINATED = [(3, 2), (1, 0)]
"""One parent has both the higher tier and the deeper lineage."""
CROSSWISE = [(3, 0), (1, 2)]
"""One parent has the higher tier, the other the deeper lineage: max/max would be (3, 2) and overspend both."""


def _larger_budget(parents: list[tuple[int, int]]) -> float:
    return max(compute_budget(tier, depth) for tier, depth in parents)


def test_fusion_basis_is_the_larger_budget_parents_tier_and_depth() -> None:
    assert fusion_basis(DOMINATED) == (3, 2)
    assert fusion_basis(list(reversed(DOMINATED))) == (3, 2)
    assert fusion_basis([(2, 1), (2, 1)]) == (2, 1)


def test_fusion_basis_takes_the_first_parent_on_a_tie() -> None:
    tied = [(2, 0), (0, 4)]

    assert compute_budget(*tied[0]) == compute_budget(*tied[1])
    assert fusion_basis(tied) == (2, 0)
    assert fusion_basis(list(reversed(tied))) == (0, 4)


def test_fusion_basis_crosswise_parents_never_exceeds_the_larger_parent_budget() -> None:
    tier, depth = fusion_basis(CROSSWISE)

    assert (tier, depth) == (3, 0)
    assert compute_budget(tier, depth) == _larger_budget(CROSSWISE)
    assert compute_budget(max(t for t, _ in CROSSWISE), max(d for _, d in CROSSWISE)) > _larger_budget(CROSSWISE)


def test_plain_formula_on_fused_lineage_exceeds_both_parents() -> None:
    """R3's premise: the child's own lineage is two longer than the elder's, so the plain budget overspends."""
    elder = (2, 1)
    younger = (2, 1)
    fused_depth = elder[1] + 2

    assert compute_budget(elder[0], fused_depth) > _larger_budget([elder, younger])


def test_fused_power_total_is_at_most_max_parent_budget() -> None:
    for parents in (DOMINATED, CROSSWISE):
        tier, depth = fusion_basis(parents)

        result = validator.validate(make_skill_doc(OVER_BUDGET), difficulty_tier=tier, lineage_depth=depth)

        assert result.accepted is not None
        assert result.scaled_by < 1.0
        assert result.power_total <= _larger_budget(parents)
        assert budget.power_total(OVER_BUDGET, tier=tier) > _larger_budget(parents)


def test_judge_reply_engine_budget_uses_the_budget_depth_override() -> None:
    reply = model_reply(OVER_BUDGET)
    context = JudgeContext(
        motif_id="motif:dodge-then-strike",
        prompt_hash="sha256:0000000000000000",
        name="fusion",
        lineage=("skill:a", "skill:b", "skill:c"),
        difficulty_tier=3,
        budget_depth=1,
    )

    judged = judge_reply(reply, context)

    assert judged["engine_budget"] == compute_budget(3, 1)
    plain = dataclasses.replace(context, budget_depth=None)
    assert judge_reply(reply, plain)["engine_budget"] == compute_budget(3, 3)


def test_a_fused_childs_next_evolve_budget_steps_up_from_the_fusion_budget() -> None:
    """The elder dominates here, so the child's lineage (the elder's depth plus two) is deeper than the basis."""
    elder = (1, 1)
    younger = (1, 0)
    basis = fusion_basis([elder, younger])
    fused_lineage_len = elder[1] + 2

    assert basis == elder
    assert compute_budget(basis[0], fused_lineage_len) > compute_budget(*basis)
