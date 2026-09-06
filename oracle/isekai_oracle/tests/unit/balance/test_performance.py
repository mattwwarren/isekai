"""R3's budget: a thousand fights is a plain loop until it stops being fast enough."""

from __future__ import annotations

import time

import pytest

from isekai_oracle.balance import fight

BUDGET_S = 2.0


@pytest.mark.slow
def test_a_thousand_fights_finish_inside_the_budget() -> None:
    started = time.perf_counter()
    result = fight.simulate(None, "dodge_strike", tier=0, seed=1, n=1000)
    elapsed = time.perf_counter() - started

    assert result.trials == 1000
    assert elapsed < BUDGET_S
