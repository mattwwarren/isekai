"""The exporter's row for a two-parent fusion job (RFC 0015 A5, R3).

A fusion's budget is not ``compute_budget(tier, len(lineage))``: the lineage is
two longer than the elder's, so the plain formula would overspend both parents.
The export therefore reports the budget depth in ``lineage_depth`` and hands the
re-judge the same override, so a failed or rejected fusion re-judges against the
budget it was held to. ``judge_reply`` is replaced by a recorder, so nothing here
simulates a fight or reaches a model (D-LLM).
"""

from __future__ import annotations

import pytest

from isekai_oracle.invention import export_calls
from isekai_oracle.invention.evaluation import JudgeContext
from isekai_oracle.models.model_call import ModelCallKind, ModelCallOutcome
from isekai_oracle.skills.budget import compute_budget, fusion_basis
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.export_calls import (
    REPLY,
    _call,
    _job,
    golden_joins,
    stub_judge,
)

ELDER_DOC = make_skill_doc(id="skill:elder", lineage=["skill:root"])
YOUNGER_DOC = make_skill_doc(id="skill:younger", lineage=["skill:a", "skill:b", "skill:c"])
ELDER_CROSSING = {"difficulty_tier": 3}
YOUNGER_CROSSING = {"difficulty_tier": 1}


@pytest.fixture
def contexts(monkeypatch: pytest.MonkeyPatch) -> list[JudgeContext]:
    seen: list[JudgeContext] = []

    def record(raw: str, context: JudgeContext) -> dict[str, object]:
        seen.append(context)
        return stub_judge(raw, context)

    monkeypatch.setattr(export_calls, "judge_reply", record)
    return seen


def _fusion_join(
    *, parent: dict[str, object] | None = ELDER_DOC, second: dict[str, object] | None = YOUNGER_DOC
) -> export_calls.CallJoin:
    return export_calls.CallJoin(
        call=_call(7, ModelCallKind.EVOLUTION, ModelCallOutcome.OK, REPLY),
        job=_job(tier=3, parent_skill_id="skill:elder", second_parent_skill_id="skill:younger"),
        parent=parent,
        prompt_chars=1500,
        final_attempt=True,
        second_parent=second,
        parent_crossing=ELDER_CROSSING,
        second_parent_crossing=YOUNGER_CROSSING,
    )


def test_fusion_join_exports_lineage_depth_as_the_budget_depth(contexts: list[JudgeContext]) -> None:
    [row] = export_calls.rows_from([_fusion_join()])

    basis = fusion_basis([(3, 1), (1, 3)])
    assert basis == (3, 1)
    assert row["lineage_depth"] == basis[1]
    assert contexts[0].budget_depth == basis[1]
    assert contexts[0].lineage == ("skill:root", "skill:elder", "skill:younger")
    assert compute_budget(*basis) == compute_budget(3, 1)
    assert row["rejudge_skipped"] is None


@pytest.mark.parametrize("missing", ["parent", "second"])
def test_fusion_join_with_a_parent_gone_is_lineage_not_recorded(missing: str) -> None:
    join = _fusion_join(parent=None) if missing == "parent" else _fusion_join(second=None)

    [row] = export_calls.rows_from([join])

    assert row["lineage_depth"] is None
    assert row["rejudge_skipped"] == "lineage not recorded"


def test_single_parent_join_is_unchanged(contexts: list[JudgeContext]) -> None:
    joins = golden_joins()
    evolution = joins[2]
    held = export_calls.CallJoin(
        call=evolution.call,
        job=_job(parent_skill_id="skill:elder", balance_code="balance_accepted"),
        parent=ELDER_DOC,
        prompt_chars=evolution.prompt_chars,
        final_attempt=True,
    )

    [row] = export_calls.rows_from([held])

    assert row["lineage_depth"] == 2
    assert contexts[0].lineage == ("skill:root", "skill:elder")
    assert contexts[0].budget_depth is None
