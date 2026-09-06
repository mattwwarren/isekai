"""``simulate`` is the Monte Carlo wrapper: same seed in, same SimResult out (D-SIM)."""

from __future__ import annotations

import random

import pytest

from isekai_oracle.balance import fight, policies, stats
from isekai_oracle.tests.helpers.effects import make_simple, make_skill

TRIALS = 120


def test_the_same_seed_reproduces_the_same_result() -> None:
    first = fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS)
    second = fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS)

    assert first == second


def test_a_different_seed_is_allowed_to_diverge() -> None:
    first = fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS)
    second = fight.simulate(None, "dodge_strike", tier=1, seed=8, n=TRIALS)

    assert (first.wins, first.losses, first.yields) != (second.wins, second.losses, second.yields)


def test_a_skill_reproduces_too() -> None:
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.4)])
    first = fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)
    second = fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)

    assert first == second


def test_every_trial_lands_in_exactly_one_outcome_bucket() -> None:
    result = fight.simulate(None, "talker", tier=1, seed=3, n=TRIALS)

    assert result.wins + result.losses + result.yields == result.trials == TRIALS


def test_win_rate_counts_a_yield_as_a_win() -> None:
    result = fight.simulate(None, "talker", tier=1, seed=3, n=TRIALS)

    assert result.win_rate == pytest.approx((result.wins + result.yields) / TRIALS)


def test_a_stronger_strike_changes_the_outcome() -> None:
    baseline = fight.simulate(None, "dodge_strike", tier=2, seed=11, n=TRIALS)
    buffed = fight.simulate(
        make_skill([make_simple(target="verb.strike.power", op="set", value=60.0)]),
        "dodge_strike",
        tier=2,
        seed=11,
        n=TRIALS,
    )

    assert buffed.win_rate > baseline.win_rate


def test_mean_rounds_is_the_mean_of_the_underlying_fights() -> None:
    arena = stats.arena_for(None, tier=1)
    rng = random.Random(7)
    expected = [fight.fight(arena, policies.dodge_strike, rng.random)[1] for _ in range(TRIALS)]

    result = fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS)

    assert result.mean_rounds == pytest.approx(sum(expected) / TRIALS)


def test_an_unknown_policy_name_is_refused() -> None:
    with pytest.raises(KeyError):
        fight.simulate(None, "no_such_policy", tier=0, seed=1, n=1)
