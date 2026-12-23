"""``simulate`` is the Monte Carlo wrapper: same seed in, same SimResult out (D-SIM)."""

from __future__ import annotations

import dataclasses
import random

import pytest

from isekai_oracle.balance import fight, policies, stats
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.skill import Skill
from isekai_oracle.tests.helpers.clash import no_reactions
from isekai_oracle.tests.helpers.effects import (
    CON_ATTRIBUTE,
    RESIST_CHILL_HALF,
    RESIST_HEAT_HALF,
    RESIST_HEAT_STRONG,
    STR_ATTRIBUTE,
    make_simple,
    make_skill,
    opposed_arena,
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


OPPOSITION_SEED = 20261024
OPPOSITION_TRIALS = 400
"""A fixed seed and n for the opposed-strike Monte Carlo: the same draws, a stronger and a weaker strike."""


def test_no_enemy_attribute_block_is_byte_identical_to_today() -> None:
    """RFC 0013 A2: ``enemy_attributes=None`` reads no opposition, so ``simulate``'s result is unchanged."""
    skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.4)])

    today = fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)
    arena = opposed_arena(stats.NEUTRAL_ATTRIBUTE_VALUE, None, skill.effects, tier=1)

    assert arena.enemy_attributes is None
    assert fight.simulate_arena(arena, "dodge_strike", seed=7, n=TRIALS) == today


@pytest.mark.parametrize("attribute", [20.0, 50.0, 90.0])
def test_equal_str_and_con_is_the_no_block_result(monkeypatch: pytest.MonkeyPatch, attribute: float) -> None:
    """Opposition only: ``con`` moves the enemy's block odds too (RFC 0020 A2), so nothing reacts here."""
    no_reactions(monkeypatch)

    equal = fight.simulate_arena(opposed_arena(attribute, attribute), "reckless", seed=7, n=TRIALS)
    unblocked = fight.simulate_arena(opposed_arena(attribute, None), "reckless", seed=7, n=TRIALS)

    assert equal == unblocked


def test_a_strong_body_wins_more_and_faster_than_a_weak_one_against_the_same_enemy() -> None:
    """The same draws, the same body but its ``str`` against the enemy's ``con``: the gap moves the win rate.

    At tier 2 since #1258 (D-BODYFILL): with the body refilling, tier 0 saturates at 1.0.
    """
    unblocked = fight.simulate_arena(
        opposed_arena(50.0, None, tier=2), "reckless", seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS
    )
    strong = fight.simulate_arena(
        opposed_arena(50.0, 0.0, tier=2), "reckless", seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS
    )
    weak = fight.simulate_arena(
        opposed_arena(50.0, 100.0, tier=2), "reckless", seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS
    )

    assert weak.win_rate < unblocked.win_rate < strong.win_rate
    assert weak.mean_rounds > unblocked.mean_rounds > strong.mean_rounds


def test_a_gated_skill_carries_the_enemy_attribute_block_to_every_round() -> None:
    """``conditional_arenas(..., enemy_attributes=...)``'s ``base`` and ``arena_for_round`` both fight the block."""
    skill = make_skill([make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW_WHEN)])
    body = {**stats.NEUTRAL_ATTRIBUTES, STR_ATTRIBUTE: 50.0}
    sturdy = {**stats.NEUTRAL_ATTRIBUTES, CON_ATTRIBUTE: 100.0}
    blocked = stats.conditional_arenas(skill.effects, 1, body, enemy_attributes=sturdy)
    unblocked = stats.conditional_arenas(skill.effects, 1, body)
    assert blocked is not None
    assert unblocked is not None

    against = fight.simulate_arena(
        blocked.base, "reckless", seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS, per_round=blocked.arena_for_round
    )
    plain = fight.simulate_arena(
        unblocked.base, "reckless", seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS, per_round=unblocked.arena_for_round
    )

    assert plain == fight.simulate(skill, "reckless", tier=1, seed=OPPOSITION_SEED, n=OPPOSITION_TRIALS)
    assert against.win_rate < plain.win_rate
    assert against.mean_rounds > plain.mean_rounds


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


HP_LOW_WHEN = {"field": "hp_pct", "op": "lt", "value": 40}


def test_a_gated_skill_through_simulate_arena_is_simulate() -> None:
    """``simulate``'s gated path is ``simulate_arena`` over ``conditional_arenas`` with its ``per_round`` hook."""
    skill = make_skill([make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW_WHEN)])
    arenas = stats.conditional_arenas(skill.effects, 1)
    assert arenas is not None

    through = fight.simulate_arena(arenas.base, "dodge_strike", seed=7, n=TRIALS, per_round=arenas.arena_for_round)

    assert through == fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)


def test_a_gated_typed_strike_against_a_resistant_enemy_wins_less_and_lasts_longer() -> None:
    """RFC 0012 A3 with the per-round gate (D-NET): R12 types every strike, so the resist bites every round."""
    typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.4, when=HP_LOW_WHEN)
    arenas = stats.conditional_arenas([typed], 0, enemy_resist=RESIST_HEAT_STRONG)
    assert arenas is not None

    resisted = fight.simulate_arena(
        arenas.base, "reckless", seed=RESIST_SEED, n=RESIST_TRIALS, per_round=arenas.arena_for_round
    )
    plain = fight.simulate(make_skill([untyped]), "reckless", tier=0, seed=RESIST_SEED, n=RESIST_TRIALS)

    assert resisted.win_rate < plain.win_rate
    assert resisted.mean_rounds > plain.mean_rounds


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


SIXTY = {"target": "verb.strike.power", "op": "set", "value": 60.0}
LOW_MANA = {"field": "mana_pct", "op": "lt", "value": 30}
HALF_HP = {"field": "hp_pct", "op": "lt", "value": 50}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}


class TestConditionsInTheSim:
    """D-NET (ARCHITECTURE.md): a modeled ``when`` is evaluated per round."""

    @pytest.mark.parametrize(
        ("policy", "tier", "seed", "expected"),
        [
            (
                "dodge_strike",
                1,
                7,
                fight.SimResult(wins=82, losses=38, yields=0, trials=TRIALS, mean_rounds=20.783333333333335),
            ),
            (
                "talker",
                2,
                3,
                fight.SimResult(wins=0, losses=0, yields=120, trials=TRIALS, mean_rounds=13.1),
            ),
        ],
    )
    def test_the_baseline_is_unchanged(self, policy: str, tier: int, seed: int, expected: fight.SimResult) -> None:
        """Pinned on the pre-A5 loop and re-measured for RFC 0015 A1 (the body pool of 150).

        Re-measured for #1171 (D-EXHAUST): a landed enemy attack no longer adds exhaustion.
        Re-measured for #1258 (D-BODYFILL): every round refills the body (was 70/50 and 6 losses, 114 yields).
        The ``dodge_strike`` row re-measured for RFC 0020 A2 (was 102/18 in 18.62): the enemy may
        answer a strike. ``talker`` never strikes, so its row did not move.

        ``test_calibration.EXPECTED_WIN_RATES`` runs unmodified beside it.
        """
        assert fight.simulate(None, policy, tier=tier, seed=seed, n=TRIALS) == expected

    def test_with_no_reaction_odds_the_baseline_is_the_pre_clash_loop(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """RFC 0020 A2 moved nothing else: with no odds this is the ``dodge_strike`` row pinned before it."""
        no_reactions(monkeypatch)

        assert fight.simulate(None, "dodge_strike", tier=1, seed=7, n=TRIALS) == fight.SimResult(
            wins=102, losses=18, yields=0, trials=TRIALS, mean_rounds=18.616666666666667
        )

    def test_a_skill_with_no_when_is_unchanged(self) -> None:
        """Re-measured for RFC 0015 A1 (was 97/23), #1171 (was 116/4), #1258 (was 117/3) and
        RFC 0020 A2 (the same 119/1, but in 11.13 rounds).
        """
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.4)])

        assert fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS) == fight.SimResult(
            wins=119, losses=1, yields=0, trials=TRIALS, mean_rounds=12.75
        )

    def test_a_skill_with_no_when_takes_the_static_arena(self) -> None:
        skill = make_skill([make_simple(target="verb.strike.power", op="mul", value=1.4)])
        tally, rounds = fight._tally(
            stats.arena_for(skill.effects, 1), policies.dodge_strike, seed=7, n=TRIALS, per_round=None
        )

        result = fight.simulate(skill, "dodge_strike", tier=1, seed=7, n=TRIALS)

        assert (result.wins, result.losses, result.yields) == (
            tally[fight.FightOutcome.WIN],
            tally[fight.FightOutcome.LOSS],
            tally[fight.FightOutcome.YIELD],
        )
        assert result.mean_rounds == rounds / TRIALS

    def test_an_unmodeled_when_is_applied_always(self) -> None:
        conditional = make_skill([make_simple(**SIXTY, when=TERRAIN_HEAT)])
        twin = make_skill([make_simple(**SIXTY)])

        assert fight.simulate(conditional, "dodge_strike", tier=2, seed=11, n=TRIALS) == fight.simulate(
            twin, "dodge_strike", tier=2, seed=11, n=TRIALS
        )

    def test_a_modeled_when_sits_between_the_baseline_and_the_permanent_twin(self) -> None:
        """On ``hp_pct`` since RFC 0015 A1: a skill-less fight no longer drains mana, so ``mana_pct`` never gates.

        At tier 3 since #1258 (D-BODYFILL): with the body refilling, tier 2 saturates.
        """
        baseline = fight.simulate(None, "dodge_strike", tier=3, seed=11, n=TRIALS)
        gated = fight.simulate(
            make_skill([make_simple(**SIXTY, when=HALF_HP)]), "dodge_strike", tier=3, seed=11, n=TRIALS
        )
        permanent = fight.simulate(make_skill([make_simple(**SIXTY)]), "dodge_strike", tier=3, seed=11, n=TRIALS)

        assert gated != baseline
        assert gated != permanent
        assert baseline.win_rate < gated.win_rate < permanent.win_rate

    def test_a_low_mana_gate_is_inert_in_a_skill_less_fight(self) -> None:
        """RFC 0015 A1: verbs charge the body, so mana stays full and ``mana_pct lt 30`` never holds."""
        gated = fight.simulate(
            make_skill([make_simple(**SIXTY, when=LOW_MANA)]), "dodge_strike", tier=2, seed=11, n=TRIALS
        )

        assert gated == fight.simulate(None, "dodge_strike", tier=2, seed=11, n=TRIALS)

    def test_a_last_verbs_gate_is_strictly_weaker_than_its_permanent_twin(self) -> None:
        """``reckless`` strikes every round, so three straight strikes hold from round four on.

        ``test_fight.TestThePerRoundHook`` pins the same gate on a fixed roll sequence.
        """
        gate = {"field": "last_verbs", "op": "eq", "value": ["strike", "strike", "strike"]}
        gated = fight.simulate(make_skill([make_simple(**SIXTY, when=gate)]), "reckless", tier=3, seed=11, n=TRIALS)
        permanent = fight.simulate(make_skill([make_simple(**SIXTY)]), "reckless", tier=3, seed=11, n=TRIALS)

        assert gated.win_rate <= permanent.win_rate
        assert gated.mean_rounds > permanent.mean_rounds

    def test_simulate_gates_a_never_held_modeled_when_rather_than_applying_it(self) -> None:
        """The boundary R-A must not cross: applying an unmeasured condition always is ``check_balance``'s copy.

        Called directly, ``simulate`` gates every modeled ``when`` per round, so
        one that never holds in the fight never fires and equals the baseline.
        """
        never = {"field": "last_verbs", "op": "eq", "value": ["observe", "observe", "observe"]}
        skill = make_skill([make_simple(**SIXTY, when=never)])

        gated = fight.simulate(skill, "dodge_strike", tier=2, seed=11, n=TRIALS)

        assert gated == fight.simulate(None, "dodge_strike", tier=2, seed=11, n=TRIALS)
        assert gated != fight.simulate(make_skill([make_simple(**SIXTY)]), "dodge_strike", tier=2, seed=11, n=TRIALS)


def _body_max(value: float) -> Skill:
    return make_skill([make_simple(target=stats.BODY_MAX, op="set", value=value)])


class TestBodyMaxInTheSim:
    """RFC 0015 A1: ``resource.body.max`` is a live sim stat, and ``resource.mana.max`` alone is inert (D-POOLS)."""

    def test_win_rate_rises_with_the_body_pool(self) -> None:
        """Measured: 0.03 at 90, 0.28 at 150 (the base), 0.42 at 190 (seed 11, tier 2, n 120)."""
        low, base, high = (
            fight.simulate(_body_max(value), "dodge_strike", tier=2, seed=11, n=TRIALS).win_rate
            for value in (90.0, 150.0, 190.0)
        )

        assert low < base < high
        assert base == fight.simulate(None, "dodge_strike", tier=2, seed=11, n=TRIALS).win_rate

    def test_a_body_max_skill_beats_the_baseline(self) -> None:
        skill = make_skill([make_simple(target=stats.BODY_MAX, op="add", value=40.0)])

        with_skill = fight.simulate(skill, "dodge_strike", tier=2, seed=11, n=TRIALS)

        assert with_skill.win_rate > fight.simulate(None, "dodge_strike", tier=2, seed=11, n=TRIALS).win_rate

    def test_a_mana_max_skill_alone_is_exactly_the_baseline(self) -> None:
        skill = make_skill([make_simple(target="resource.mana.max", op="add", value=40.0)])

        assert fight.simulate(skill, "dodge_strike", tier=2, seed=11, n=TRIALS) == fight.simulate(
            None, "dodge_strike", tier=2, seed=11, n=TRIALS
        )

    def test_a_mana_raise_pays_for_a_skill_pour(self) -> None:
        """Measured: a 30-mana pour wins 0.03 on 100 mana and 0.20 on 140 (seed 11, tier 2, n 120)."""
        poured = dataclasses.replace(stats.arena_for(None, 2), skill_mana_cost=30.0)
        raised = dataclasses.replace(
            stats.arena_for([make_simple(target="resource.mana.max", op="add", value=40.0)], 2), skill_mana_cost=30.0
        )

        without = fight.simulate_arena(poured, "dodge_strike", seed=11, n=TRIALS)
        with_raise = fight.simulate_arena(raised, "dodge_strike", seed=11, n=TRIALS)

        assert with_raise.win_rate > without.win_rate
