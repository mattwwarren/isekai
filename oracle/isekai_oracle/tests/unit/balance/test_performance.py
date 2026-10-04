"""R3's budget: a thousand fights is a plain loop until it stops being fast enough.

The budget is CPU seconds on purpose (#426). The gate runs under pytest-xdist on
a host that also runs other workers, so wall-clock time measures the scheduler,
not the loop. The gate also runs under coverage tracing, which makes the loop
about five times slower than uncovered, so a single attempt has thin headroom
against SMT and frequency noise: one attempt under budget out of a few passes.
"""

from __future__ import annotations

import time
from collections.abc import Callable

import pytest

from isekai_oracle.balance import fight

BUDGET_S = 2.0
ATTEMPTS = 3


def _fits_budget(work: Callable[[], object], budget_s: float, attempts: int) -> bool:
    """True as soon as one run of ``work`` takes under ``budget_s`` CPU seconds."""
    for _ in range(attempts):
        started = time.process_time()
        work()
        if time.process_time() - started < budget_s:
            return True
    return False


def _burn_cpu(seconds: float) -> None:
    end = time.process_time() + seconds
    while time.process_time() < end:
        pass


def test_cpu_clock_ignores_time_spent_waiting() -> None:
    assert _fits_budget(lambda: time.sleep(0.3), budget_s=0.1, attempts=1)


def test_cpu_clock_counts_time_spent_computing() -> None:
    assert not _fits_budget(lambda: _burn_cpu(0.05), budget_s=0.02, attempts=1)


def test_a_noisy_attempt_is_forgiven_but_a_sustained_overrun_is_not() -> None:
    calls = 0

    def noisy_once() -> None:
        nonlocal calls
        calls += 1
        if calls == 1:
            _burn_cpu(0.05)

    assert _fits_budget(noisy_once, budget_s=0.02, attempts=3)

    calls = 0

    def always_slow() -> None:
        nonlocal calls
        calls += 1
        _burn_cpu(0.05)

    assert not _fits_budget(always_slow, budget_s=0.02, attempts=3)
    assert calls == 3


@pytest.mark.slow
def test_a_thousand_fights_finish_inside_the_budget() -> None:
    results: list[fight.SimResult] = []

    def work() -> None:
        results.append(fight.simulate(None, "dodge_strike", tier=0, seed=1, n=1000))

    assert _fits_budget(work, BUDGET_S, ATTEMPTS)
    assert results
    assert all(r.trials == 1000 for r in results)
