"""R3's budget: a thousand fights is a plain loop until it stops being fast enough.

The budget is CPU seconds on purpose (#426). The gate runs under pytest-xdist on
a host that also runs other workers, so wall-clock time measures the scheduler,
not the loop. The gate also runs under coverage tracing, which makes the loop
several times slower than uncovered (about 0.5 CPU seconds uncovered on a
workstation).

The budget is sized from CI measurements under coverage on the 2-vCPU runner
(#463), not from local runs. CPU time does not hide runner-speed variance: the
runner comes in two flavors, about 1.5 CPU seconds per attempt when the oracle
suite takes about 270s and about 3.2 CPU seconds (at most 3.26) when it takes
400-440s. 2.0 seconds left no headroom for the slow flavor. The budget is twice
the slowest attempt seen, and one attempt under budget out of a few passes.

It is an order-of-magnitude tripwire, not a micro-benchmark: a real regression
of ten times the loop's cost is over budget on every attempt, and a failure
reports each attempt's CPU seconds so the next resize starts from data.
"""

from __future__ import annotations

import time
from collections.abc import Callable

import pytest

from isekai_oracle.balance import check, fight
from isekai_oracle.tests.helpers.effects import make_simple, make_skill

BUDGET_S = 7.0
ATTEMPTS = 3


def _cpu_seconds_per_attempt(work: Callable[[], object], budget_s: float, attempts: int) -> list[float]:
    """CPU seconds of each run of ``work``, stopping at the first under ``budget_s``.

    The run fits the budget exactly when the last entry is under ``budget_s``.
    """
    if attempts < 1:
        msg = f"attempts must be at least 1, got {attempts}"
        raise ValueError(msg)
    spent: list[float] = []
    for _ in range(attempts):
        started = time.process_time()
        work()
        spent.append(time.process_time() - started)
        if spent[-1] < budget_s:
            break
    return spent


def _overrun_message(spent: list[float], budget_s: float) -> str:
    """The failure message: every attempt's CPU seconds, so a failure is sizeable."""
    seconds = ", ".join(f"{s:.2f}" for s in spent)
    return f"{len(spent)} attempts over {budget_s:.1f}s CPU budget: {seconds}"


def _burn_cpu(seconds: float) -> None:
    end = time.process_time() + seconds
    while time.process_time() < end:
        pass


def test_cpu_clock_ignores_time_spent_waiting() -> None:
    spent = _cpu_seconds_per_attempt(lambda: time.sleep(0.3), budget_s=0.1, attempts=1)

    assert len(spent) == 1
    assert spent[-1] < 0.1


def test_cpu_clock_counts_time_spent_computing() -> None:
    spent = _cpu_seconds_per_attempt(lambda: _burn_cpu(0.05), budget_s=0.02, attempts=1)

    assert spent[-1] >= 0.02


def test_a_noisy_attempt_is_forgiven_but_a_sustained_overrun_is_not() -> None:
    calls = 0

    def noisy_once() -> None:
        nonlocal calls
        calls += 1
        if calls == 1:
            _burn_cpu(0.05)

    spent = _cpu_seconds_per_attempt(noisy_once, budget_s=0.02, attempts=3)

    assert len(spent) == 2
    assert spent[-1] < 0.02

    calls = 0

    def always_slow() -> None:
        nonlocal calls
        calls += 1
        _burn_cpu(0.05)

    spent = _cpu_seconds_per_attempt(always_slow, budget_s=0.02, attempts=3)

    assert len(spent) == 3
    assert all(s >= 0.02 for s in spent)
    assert calls == 3


def test_every_attempt_is_reported_when_none_fits() -> None:
    spent = _cpu_seconds_per_attempt(lambda: _burn_cpu(0.05), budget_s=0.02, attempts=2)

    assert len(spent) == 2
    assert all(isinstance(s, float) for s in spent)


def test_zero_attempts_is_rejected() -> None:
    with pytest.raises(ValueError, match="attempts"):
        _cpu_seconds_per_attempt(lambda: None, budget_s=1.0, attempts=0)


def test_the_budget_message_names_every_attempt() -> None:
    message = _overrun_message([7.51, 7.4, 7.62], 7.0)

    assert message == "3 attempts over 7.0s CPU budget: 7.51, 7.40, 7.62"


@pytest.mark.slow
def test_a_thousand_fights_finish_inside_the_budget() -> None:
    results: list[fight.SimResult] = []

    def work() -> None:
        results.append(fight.simulate(None, "dodge_strike", tier=0, seed=1, n=1000))

    spent = _cpu_seconds_per_attempt(work, BUDGET_S, ATTEMPTS)

    assert spent[-1] < BUDGET_S, _overrun_message(spent, BUDGET_S)
    assert results
    assert all(r.trials == 1000 for r in results)


HP_LOW = {"field": "hp_pct", "op": "lt", "value": 40}
HISTORY_KEY_CEILING = 10_000
"""Measured at 465 to 2,484 distinct round contexts per ``(policy, tier)``; ten thousand is a loud tripwire."""


@pytest.mark.slow
def test_a_thousand_gated_fights_finish_inside_the_budget() -> None:
    """RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md: the per-round gate's own cost."""
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.5, when=HP_LOW)])
    results: list[fight.SimResult] = []

    def work() -> None:
        results.append(fight.simulate(skill, "dodge_strike", tier=0, seed=1, n=1000))

    spent = _cpu_seconds_per_attempt(work, BUDGET_S, ATTEMPTS)

    assert spent[-1] < BUDGET_S, _overrun_message(spent, BUDGET_S)
    assert all(r.trials == 1000 for r in results)


@pytest.mark.slow
def test_a_cold_hold_fraction_finishes_inside_the_budget() -> None:
    """A cache miss runs both hold policies' baselines once; the history stays small."""
    condition = make_simple(when=HP_LOW).when
    assert condition is not None

    def work() -> None:
        check.clear_hold_fraction_caches()
        check.hold_fraction(condition, 0)

    spent = _cpu_seconds_per_attempt(work, BUDGET_S, ATTEMPTS)

    assert spent[-1] < BUDGET_S, _overrun_message(spent, BUDGET_S)
    for policy in check.HOLD_POLICIES:
        assert 0 < len(check._history(policy, 0)) < HISTORY_KEY_CEILING
