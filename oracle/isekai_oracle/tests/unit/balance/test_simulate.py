"""``simulate`` is the Monte Carlo wrapper: same seed in, same SimResult out (D-SIM)."""

from __future__ import annotations

import random

import pytest

from isekai_oracle.balance import fight, policies, stats
from isekai_oracle.contract.common import DamageType
from isekai_oracle.tests.helpers.effects import (
    RESIST_CHILL_HALF,
    RESIST_HEAT_HALF,
    RESIST_HEAT_STRONG,
    make_simple,
    make_skill,
    typed_and_untyped,
)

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


RESIST_SEED = 20261016
RESIST_TRIALS = 400
"""A fixed seed and n for the typed-strike Monte Carlo: a quarter of each strike against the same draws."""


def test_a_typed_strike_against_a_resistant_enemy_wins_less_and_lasts_longer() -> None:
    """RFC 0012 A3 (AC2): the same draws, the same skill, an enemy that resists the strike's type."""
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.4)

    resisted = fight.simulate_arena(
        stats.arena_for([typed], 0, enemy_resist=RESIST_HEAT_STRONG), "reckless", seed=RESIST_SEED, n=RESIST_TRIALS
    )
    plain = fight.simulate(make_skill([untyped]), "reckless", tier=0, seed=RESIST_SEED, n=RESIST_TRIALS)

    assert resisted.win_rate < plain.win_rate
    assert resisted.mean_rounds > plain.mean_rounds


@pytest.mark.parametrize("enemy_resist", [None, {}], ids=["none", "empty"])
def test_no_resist_table_is_byte_identical_to_today(enemy_resist: dict[DamageType, float] | None) -> None:
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.4)])

    today = fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)
    arena = stats.arena_for(skill.effects, 1, enemy_resist=enemy_resist)

    assert fight.simulate_arena(arena, "dodge_strike", seed=7, n=TRIALS) == today


def test_simulate_scores_a_typed_skill_as_its_untyped_twin() -> None:
    """The enemy ``simulate`` (and so the balance check) fights resists nothing (R5)."""
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.4)

    assert fight.simulate(make_skill([typed]), "reckless", tier=0, seed=7, n=TRIALS) == fight.simulate(
        make_skill([untyped]), "reckless", tier=0, seed=7, n=TRIALS
    )


def test_a_typed_skill_against_an_unrelated_table_is_its_untyped_twin() -> None:
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.4)

    against = fight.simulate_arena(
        stats.arena_for([typed], 1, enemy_resist=RESIST_CHILL_HALF), "dodge_strike", seed=7, n=TRIALS
    )

    assert against == fight.simulate(make_skill([untyped]), "dodge_strike", tier=1, seed=7, n=TRIALS)


def test_a_resist_table_reproduces_under_the_same_seed() -> None:
    arena = stats.arena_for([make_simple(damage_type="heat")], 0, enemy_resist=RESIST_HEAT_HALF)

    first = fight.simulate_arena(arena, "reckless", seed=7, n=TRIALS)
    second = fight.simulate_arena(arena, "reckless", seed=7, n=TRIALS)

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
    expected = [fight.play(arena, policies.dodge_strike, rng.random)[1] for _ in range(TRIALS)]

    result = fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS)

    assert result.mean_rounds == pytest.approx(sum(expected) / TRIALS)


def test_an_unknown_policy_name_is_refused() -> None:
    with pytest.raises(KeyError):
        fight.simulate(None, "no_such_policy", tier=0, seed=1, n=1)
