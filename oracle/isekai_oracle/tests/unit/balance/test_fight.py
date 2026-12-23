"""The abstract 1v1 round loop: hit chances, the red, and exhaustion, and the end conditions."""

from __future__ import annotations

import dataclasses
import inspect
import random
from collections.abc import Mapping

import pytest

from isekai_oracle.balance import check, clash, fight, modeled, policies, stats
from isekai_oracle.contract import validate
from isekai_oracle.contract.common import DamageType, MetBy, RedPool, Verb
from isekai_oracle.tests.helpers.clash import no_reactions
from isekai_oracle.tests.helpers.effects import (
    RESIST_CHILL_HALF,
    RESIST_HEAT_HALF,
    STR_ATTRIBUTE,
    WEAK_TO_HEAT_HALF,
    make_simple,
    opposed_arena,
)
from isekai_oracle.tests.helpers.opposition import doctored_load_schema
from isekai_oracle.tests.helpers.sim_history import make_round_context


def always(value: float) -> fight.Roll:
    return lambda: value


def sequence(*values: float) -> fight.Roll:
    """Returns each value in order; raises clearly once the test under-provisions draws."""
    it = iter(values)

    def _roll() -> float:
        try:
            return next(it)
        except StopIteration:
            message = "sequence() roll exhausted -- test under-provisioned draws"
            raise AssertionError(message) from None

    return _roll


ARENA = stats.arena_for(None, tier=0)

LANDS_UNANSWERED = 0.5
"""A draw under which a strike hits (below 0.75) and, drawn again, is met by no reaction (past these arenas' odds)."""

REGEN = stats.BODY_REGEN_PER_SECOND * stats.ROUND_MS / 1000
"""What every round gives back to the body (D-BODYFILL, #1258)."""


LastVerbs = tuple[Verb | None, Verb | None, Verb | None]


def state(last_verbs: LastVerbs | None = None, **overrides: float) -> fight.RoundState:
    base = fight.initial_state(ARENA)
    return fight.RoundState(
        player_hp=overrides.get("player_hp", base.player_hp),
        body=overrides.get("body", base.body),
        mana=overrides.get("mana", base.mana),
        enemy_hp=overrides.get("enemy_hp", base.enemy_hp),
        enemy_will=overrides.get("enemy_will", base.enemy_will),
        social_uses=int(overrides.get("social_uses", base.social_uses)),
        observed=bool(overrides.get("observed", base.observed)),
        exhaustion=overrides.get("exhaustion", base.exhaustion),
        backlash_rounds=int(overrides.get("backlash_rounds", base.backlash_rounds)),
        last_verbs=last_verbs if last_verbs is not None else base.last_verbs,
        enemy_reacted=bool(overrides.get("enemy_reacted", base.enemy_reacted)),
        opening_rounds=int(overrides.get("opening_rounds", base.opening_rounds)),
    )


def test_initial_state_reads_its_pools_off_the_stat_block() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.initial_state(arena)

    assert start.player_hp == arena.stats["resource.hp.max"]
    assert start.body == arena.stats["resource.body.max"]
    assert start.mana == arena.stats["resource.mana.max"]
    assert start.enemy_hp == stats.ENEMY_POOL
    assert start.enemy_will == stats.ENEMY_POOL


@pytest.mark.parametrize(
    ("window_ms", "telegraph_ms", "expected"),
    [
        # 260 / 550 window factor, times the tier's telegraph over the 900ms reference.
        (260.0, 900.0, 260.0 / 550.0),
        (260.0, 650.0, (260.0 / 550.0) * 650.0 / 900.0),
        (260.0, 450.0, (260.0 / 550.0) * 450.0 / 900.0),
        # A skill that buys a five-second i-frame window still cannot exceed the ceiling.
        (5000.0, 900.0, fight.PROBABILITY_CEIL),
        (0.0, 900.0, fight.PROBABILITY_FLOOR),
    ],
)
def test_dodge_avoid_chance(window_ms: float, telegraph_ms: float, expected: float) -> None:
    assert fight.dodge_avoid_chance(window_ms, telegraph_ms) == pytest.approx(expected)


@pytest.mark.parametrize(
    ("cooldown_turns", "expected"),
    [
        (1.0, 0.75),
        (2.0, 0.375),
        (0.5, fight.PROBABILITY_CEIL),
        (0.0, fight.PROBABILITY_CEIL),
        (250.0, fight.PROBABILITY_FLOOR),
    ],
)
def test_strike_hit_chance_rises_as_recovery_shortens(cooldown_turns: float, expected: float) -> None:
    assert fight.strike_hit_chance(cooldown_turns) == pytest.approx(expected)


def test_dodge_avoid_chance_rises_with_the_window_and_falls_with_the_tier() -> None:
    assert fight.dodge_avoid_chance(400.0, 900.0) > fight.dodge_avoid_chance(260.0, 900.0)
    assert fight.dodge_avoid_chance(260.0, 900.0) > fight.dodge_avoid_chance(260.0, 450.0)


@pytest.mark.parametrize(
    ("verb", "power", "expected"),
    [
        # ENEMY_DISPOSITION is -0.5: a hostile square is hard to talk round and easy to lean on.
        (Verb.PERSUADE, 10.0, 10.0 * 0.5),
        (Verb.INTIMIDATE, 14.0, 14.0 * 1.5),
        (Verb.OBSERVE, 10.0, 0.0),
    ],
)
def test_social_will_damage(verb: Verb, power: float, expected: float) -> None:
    assert fight.social_will_damage(verb, power) == pytest.approx(expected)


def test_social_will_damage_never_goes_negative() -> None:
    assert fight.social_will_damage(Verb.PERSUADE, -50.0) == 0.0


def test_a_wait_round_refills_body_and_leaves_mana_alone() -> None:
    start = state(body=0.0, mana=0.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=False)

    assert after.body == pytest.approx(REGEN)
    assert after.mana == start.mana
    assert after.player_hp == start.player_hp
    assert after.enemy_hp == start.enemy_hp
    assert after.enemy_will == start.enemy_will


def test_a_round_refills_one_turn_at_the_games_in_combat_rate() -> None:
    """D-SPLIT: 6 per second (``body_params.gd``) over one 700-tick turn (``timeline_clock.gd``)."""
    assert pytest.approx(4.2) == REGEN


def test_the_refill_climbs_through_the_red() -> None:
    after = fight.resolve_round(state(body=-2.0), ARENA, always(0.0), verb=None, telegraphed=False)

    assert after.body == pytest.approx(REGEN - 2.0)


@pytest.mark.parametrize("backlash_rounds", [0, 1])
def test_the_refill_caps_at_the_arenas_own_body_max(backlash_rounds: int) -> None:
    arena = stats.arena_for([make_simple(target="resource.body.max", op="set", value=160.0)], 0)
    start = state(body=159.0, backlash_rounds=backlash_rounds)

    after = fight.resolve_round(start, arena, always(0.0), verb=None, telegraphed=False)

    assert after.body == 160.0


def test_a_backlash_round_refills_body() -> None:
    start = state(body=0.0, mana=0.0, backlash_rounds=1)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

    assert after.body == pytest.approx(REGEN)
    assert after.mana == start.mana


def test_a_wait_round_still_takes_the_incoming_attack() -> None:
    start = state(body=0.0, mana=0.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)
    assert after.exhaustion == pytest.approx(start.exhaustion)


def test_a_landed_strike_spends_body_and_takes_enemy_hp() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(LANDS_UNANSWERED), verb=Verb.STRIKE, telegraphed=False)

    assert after.body == pytest.approx(start.body - ARENA.stats["verb.strike.cost"] + REGEN)
    assert after.mana == start.mana
    assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])


def test_a_missed_strike_costs_body_and_nothing_else() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.STRIKE, telegraphed=False)

    assert after.enemy_hp == start.enemy_hp
    assert after.body == pytest.approx(start.body - ARENA.stats["verb.strike.cost"] + REGEN)
    assert after.mana == start.mana


def test_a_successful_dodge_avoids_the_incoming_attack() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.DODGE, telegraphed=True)

    assert after.player_hp == start.player_hp
    assert after.exhaustion == start.exhaustion


def test_a_failed_dodge_still_takes_the_hit() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.DODGE, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)
    assert after.exhaustion == pytest.approx(start.exhaustion)


def test_observe_latches_the_observed_flag() -> None:
    after = fight.resolve_round(state(), ARENA, always(0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.observed is True


def test_a_social_verb_spends_will_and_counts_toward_the_alternation() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.INTIMIDATE, telegraphed=False)

    expected = fight.social_will_damage(Verb.INTIMIDATE, ARENA.stats["verb.intimidate.power"])
    assert after.enemy_will == pytest.approx(start.enemy_will - expected)
    assert after.social_uses == start.social_uses + 1


def test_enemy_hp_at_zero_is_a_win() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.RoundState(
        player_hp=100.0, body=150.0, mana=100.0, enemy_hp=1.0, enemy_will=100.0, social_uses=0, observed=False
    )

    outcome, rounds = fight.play(arena, policies.reckless, always(LANDS_UNANSWERED), start=start)

    assert outcome is fight.FightOutcome.WIN
    assert rounds == 1


def test_enemy_will_at_zero_is_a_yield() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.RoundState(
        player_hp=100.0, body=150.0, mana=100.0, enemy_hp=100.0, enemy_will=1.0, social_uses=0, observed=True
    )

    outcome, rounds = fight.play(arena, policies.talker, always(0.0), start=start)

    assert outcome is fight.FightOutcome.YIELD
    assert rounds == 1


def test_player_hp_at_zero_is_a_loss() -> None:
    arena = stats.arena_for(None, tier=3)
    start = fight.RoundState(
        player_hp=1.0, body=0.0, mana=0.0, enemy_hp=100.0, enemy_will=100.0, social_uses=0, observed=False
    )

    outcome, _ = fight.play(arena, policies.reckless, always(0.999), start=start)

    assert outcome is fight.FightOutcome.LOSS


def test_running_out_of_rounds_is_a_loss() -> None:
    # A turtle that never attacks and never fails a dodge: the only way out is the round cap.
    arena = stats.arena_for(None, tier=0)

    def turtle(obs: policies.FightObservation) -> Verb:
        return Verb.DODGE if obs.telegraphed else Verb.OBSERVE

    outcome, rounds = fight.play(arena, turtle, always(0.0))

    assert outcome is fight.FightOutcome.LOSS
    assert rounds == fight.MAX_ROUNDS


def test_the_enemy_attacks_on_a_fixed_cadence() -> None:
    telegraphs = [fight.is_telegraph_round(index) for index in range(6)]

    assert telegraphs == [False, False, True, False, False, True]


# -- D-RED: attempts past an empty pool ------------------------------------


def test_red_chance_is_a_certainty_at_zero_deficit_and_falls_to_the_floor_at_a_full_pool() -> None:
    assert fight.red_chance(0.0) == pytest.approx(1.0)
    assert fight.red_chance(100.0) == pytest.approx(fight.RED_CHANCE_FLOOR)


# -- D-ATTR: attributes govern the red ------------------------------------


def test_every_verb_is_governed_by_at_least_one_attribute() -> None:
    """D-VERBS fixes the thirteen, so the reverse lookup is total and needs no fallback."""
    assert all(fight.governing_attributes(verb) for verb in Verb)


def test_a_singly_governed_verb_names_its_one_attribute() -> None:
    assert fight.governing_attributes(Verb.STRIKE) == ("str",)
    assert fight.governing_attributes(Verb.PERSUADE) == ("cha",)


def test_deceive_is_governed_by_both_wis_and_cha() -> None:
    """The one verb two attributes claim -- a first-match lookup would silently drop one."""
    assert sorted(fight.governing_attributes(Verb.DECEIVE)) == ["cha", "wis"]


def test_a_dual_governed_verb_takes_the_mean_of_both_contributors() -> None:
    """A dual-governed verb's value is the mean: neither contributor alone can stand for it."""
    attributes = {**stats.NEUTRAL_ATTRIBUTES, "wis": 20.0, "cha": 80.0}

    value = fight.governing_attribute_value(Verb.DECEIVE, attributes)

    assert value == pytest.approx(50.0)
    assert value != pytest.approx(20.0)
    assert value != pytest.approx(80.0)


def test_neutral_attributes_leave_the_red_curve_exactly_where_d_red_put_it() -> None:
    neutral = stats.NEUTRAL_ATTRIBUTE_VALUE
    for deficit in (0.0, 25.0, 50.0, 100.0):
        assert fight.red_chance(deficit, attribute=neutral, luck=neutral) == pytest.approx(fight.red_chance(deficit))


def test_a_strong_bodys_strike_outlasts_its_charmless_persuade_in_the_red() -> None:
    """AC3, driven through the real lookup rather than around it.

    One body, two verbs: ``str`` and ``cha`` reach the curve only because
    ``governing_attribute_value`` decides which of them a verb reads, so the
    test names the verbs and lets that decide, rather than handing
    ``red_chance`` two bare floats and asserting what it was told.

    The second assertion is the acceptance criterion's own wording -- the
    strike survives a *deeper* deficit than the persuade does a shallower one,
    so any draw the persuade fails at 60 the strike still beats at 80.
    """
    body = {**stats.NEUTRAL_ATTRIBUTES, "str": 90.0, "cha": 10.0}
    luck = body["lck"]
    strike = fight.governing_attribute_value(Verb.STRIKE, body)
    persuade = fight.governing_attribute_value(Verb.PERSUADE, body)

    charmless_persuade = fight.red_chance(60.0, attribute=persuade, luck=luck)

    assert fight.red_chance(60.0, attribute=strike, luck=luck) > charmless_persuade
    assert fight.red_chance(80.0, attribute=strike, luck=luck) > charmless_persuade


def test_luck_shifts_the_whole_curve_toward_a_certainty() -> None:
    neutral = stats.NEUTRAL_ATTRIBUTE_VALUE
    for deficit in (25.0, 60.0, 100.0):
        lucky = fight.red_chance(deficit, attribute=neutral, luck=100.0)
        unlucky = fight.red_chance(deficit, attribute=neutral, luck=0.0)
        assert lucky > fight.red_chance(deficit) > unlucky


def test_no_attribute_or_luck_makes_a_red_attempt_hopeless_or_certain() -> None:
    """``RED_CHANCE_FLOOR``'s own promise, held against the widest inputs the curve takes."""
    for attribute in (0.0, 100.0):
        for luck in (0.0, 100.0):
            chance = fight.red_chance(100.0, attribute=attribute, luck=luck)
            assert fight.PROBABILITY_FLOOR <= chance < 1.0


def test_an_arena_carries_neutral_attributes_unless_told_otherwise() -> None:
    assert stats.arena_for(None, tier=0).attributes == stats.NEUTRAL_ATTRIBUTES


def test_a_lucky_arena_survives_a_red_roll_its_neutral_twin_fails() -> None:
    """The threading test: ``simulate``'s attributes have to reach ``_attempt_red``'s odds."""
    start = state(body=-150.0)
    neutral_arena = stats.arena_for(None, tier=0)
    lucky_arena = stats.arena_for(None, tier=0, attributes={**stats.NEUTRAL_ATTRIBUTES, "lck": 100.0, "str": 100.0})
    roll = fight.red_chance(100.0) + 0.01

    neutral_after = fight.resolve_round(start, neutral_arena, always(roll), verb=Verb.STRIKE, telegraphed=False)
    lucky_after = fight.resolve_round(start, lucky_arena, always(roll), verb=Verb.STRIKE, telegraphed=False)

    assert neutral_after.enemy_hp == pytest.approx(start.enemy_hp)
    assert lucky_after.enemy_hp < start.enemy_hp


def test_a_policy_can_act_past_empty_body() -> None:
    start = state(body=0.0)

    after = fight.resolve_round(start, ARENA, always(LANDS_UNANSWERED), verb=Verb.STRIKE, telegraphed=False)

    assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])
    assert after.body == pytest.approx(-ARENA.stats["verb.strike.cost"] + REGEN)
    assert after.mana == start.mana


def test_a_red_success_adds_its_cost_to_the_body_deficit() -> None:
    start = state(body=-30.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

    assert after.body == pytest.approx(start.body - ARENA.stats["verb.strike.cost"] + REGEN)


def test_the_body_deficit_is_capped_at_one_full_pool() -> None:
    start = state(body=-145.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

    assert after.body == pytest.approx(-ARENA.stats["resource.body.max"] + REGEN)


def test_a_red_failure_past_empty_body_resolves_nothing_and_raises_exhaustion() -> None:
    start = state(body=-75.0)

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.STRIKE, telegraphed=False)

    assert after.enemy_hp == start.enemy_hp
    assert after.body == pytest.approx(start.body + REGEN)
    assert after.mana == start.mana
    assert after.exhaustion == pytest.approx(fight.EXHAUSTION_GAIN_PER_RED_FAILURE)


def test_exhaustion_never_exceeds_its_maximum() -> None:
    start = state(body=-75.0, exhaustion=fight.EXHAUSTION_MAX - 1.0)

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.OBSERVE, telegraphed=False)

    assert after.exhaustion == pytest.approx(fight.EXHAUSTION_MAX)


# -- D-EXHAUST: checkpoint onset effects -----------------------------------


def test_woozy_onset_worsens_the_same_rounds_strike_chance() -> None:
    start = state(body=-15.0, exhaustion=30.0)

    after = fight.resolve_round(start, ARENA, sequence(0.1, 0.0, 0.6), verb=Verb.STRIKE, telegraphed=False)

    # roll 0.6 would hit at the un-woozied cooldown (chance 0.75) but misses at the
    # woozy-worsened one (chance 0.5) -- the red attempt still succeeded and spent the cost.
    assert after.enemy_hp == start.enemy_hp
    assert after.body == pytest.approx(start.body - ARENA.stats["verb.strike.cost"] + REGEN)


def test_the_arena_carries_strike_cooldown_in_turns_and_no_dodge_window_target() -> None:
    assert "verb.strike.cooldown_turns" in ARENA.stats
    assert "verb.strike.cooldown_ms" not in ARENA.stats
    assert "verb.dodge.window_ms" not in ARENA.stats


def test_woozy_onset_narrows_the_dodge_window_it_reads_back() -> None:
    woozy = fight._woozy_arena(ARENA)

    assert woozy.stats["_dodge_window_ms"] == pytest.approx(stats._DODGE_WINDOW_MS / fight.WOOZY_COOLDOWN_MULTIPLIER)
    assert woozy.stats["verb.strike.cooldown_turns"] == pytest.approx(
        ARENA.stats["verb.strike.cooldown_turns"] * fight.WOOZY_COOLDOWN_MULTIPLIER
    )
    assert ARENA.stats["_dodge_window_ms"] == stats._DODGE_WINDOW_MS


def test_woozy_never_triggers_below_its_checkpoint() -> None:
    start = state(body=-15.0, exhaustion=10.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.6, 0.99), verb=Verb.STRIKE, telegraphed=False)

    # Same roll 0.6 that misses under woozy now hits, since no onset roll worsened the cooldown.
    assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])


def test_steeper_odds_onset_worsens_the_reds_success_chance() -> None:
    start = state(body=-75.0, exhaustion=45.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.5), verb=Verb.OBSERVE, telegraphed=False)

    # 0.5 would succeed against the base 0.6 chance (a 50% body deficit) but fails against the steeper 0.4.
    assert after.body == pytest.approx(start.body + REGEN)
    assert after.exhaustion == pytest.approx(45.0 + fight.EXHAUSTION_GAIN_PER_RED_FAILURE)


def test_steeper_odds_never_triggers_below_its_checkpoint() -> None:
    start = state(body=-75.0, exhaustion=35.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.5), verb=Verb.OBSERVE, telegraphed=False)

    # 0.5 succeeds against the unmodified 0.6 chance -- no steeper penalty applied below checkpoint.
    assert after.body == pytest.approx(start.body - ARENA.stats["verb.observe.cost"] + REGEN)


def test_dark_energy_can_backfire_into_a_backlash() -> None:
    start = state(body=-75.0, exhaustion=65.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.0, 0.0, 0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.backlash_rounds == fight.BACKLASH_ROUNDS


def test_dark_energy_surge_grants_a_power_bonus_on_a_red_success() -> None:
    # Same attempt (woozy roll, steeper-odds roll, the success roll, then dark energy's onset
    # roll) run twice: once where the surge roll misses the onset (no surge) and once where it
    # hits and the sub-roll lands on the bonus branch (>= DARK_ENERGY_BACKFIRE_CHANCE).
    start = state(body=-75.0, exhaustion=65.0)

    baseline = fight.resolve_round(
        start, ARENA, sequence(0.0, 0.0, 0.0, 0.9, 0.0, 0.99), verb=Verb.STRIKE, telegraphed=False
    )
    surged = fight.resolve_round(
        start, ARENA, sequence(0.0, 0.0, 0.0, 0.0, 0.9, 0.0, 0.99), verb=Verb.STRIKE, telegraphed=False
    )

    base_damage = start.enemy_hp - baseline.enemy_hp
    surge_damage = start.enemy_hp - surged.enemy_hp
    assert surge_damage == pytest.approx(base_damage * fight.DARK_ENERGY_POWER_MULTIPLIER)
    assert surged.backlash_rounds == 0


def test_dark_energy_surge_can_backfire_instead_of_a_bonus() -> None:
    # The backfire sub-roll (< DARK_ENERGY_BACKFIRE_CHANCE) wins instead of the bonus -- the
    # verb still resolves at its unmultiplied power, and only the backlash lands.
    start = state(body=-75.0, exhaustion=65.0)

    after = fight.resolve_round(
        start, ARENA, sequence(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.99), verb=Verb.STRIKE, telegraphed=False
    )

    assert after.backlash_rounds == fight.BACKLASH_ROUNDS
    assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])


def test_red_failure_at_high_exhaustion_never_surges_into_dark_energy() -> None:
    # Exhaustion is past dark energy's checkpoint (60), but the attempt fails -- dark energy is
    # scoped to the success branch only, so no onset roll happens and nothing can backfire.
    start = state(body=-75.0, exhaustion=65.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.9), verb=Verb.STRIKE, telegraphed=False)

    assert after.backlash_rounds == 0
    assert after.enemy_hp == start.enemy_hp


def test_a_backlash_costs_the_policys_next_turns() -> None:
    start = state(backlash_rounds=2)

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.STRIKE, telegraphed=True)

    assert after.backlash_rounds == 1
    assert after.body == start.body
    assert after.mana == start.mana
    assert after.enemy_hp == start.enemy_hp
    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)
    assert after.exhaustion == pytest.approx(start.exhaustion)


def test_bodily_harm_deals_the_deficit_to_hp_on_a_red_failure() -> None:
    start = state(body=-75.0, exhaustion=85.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.5, 0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.body == pytest.approx(start.body + REGEN)
    assert after.player_hp == pytest.approx(start.player_hp - 75.0)


def test_a_red_failure_that_crosses_bodily_harms_checkpoint_takes_no_hp_damage_on_that_attempt() -> None:
    # 79 -> 81 through this failure's own credit. The onset rolls against the 79 the attempt began
    # with, so it is below the checkpoint and consumes no draw: the trailing 0.0 (a draw that WOULD
    # fire against the post-credit 81, odds 0.05) is never read. Draws: woozy onset, steeper-odds
    # onset, the success roll (0.9 fails at either the base 0.6 or the steeper 0.4), bodily harm.
    start = state(body=-75.0, exhaustion=fight.BODILY_HARM_ONSET - 1.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.9, 0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.body == pytest.approx(start.body + REGEN)
    assert after.exhaustion == pytest.approx(start.exhaustion + fight.EXHAUSTION_GAIN_PER_RED_FAILURE)
    assert after.exhaustion > fight.BODILY_HARM_ONSET
    assert after.player_hp == pytest.approx(start.player_hp)


def test_the_next_red_failure_past_bodily_harms_checkpoint_does_draw_it() -> None:
    # The same four draws, one failure later: at 81 the onset odds are 0.05, and 0.0 fires.
    start = state(body=-75.0, exhaustion=fight.BODILY_HARM_ONSET + 1.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.9, 0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.body == pytest.approx(start.body + REGEN)
    assert after.player_hp == pytest.approx(start.player_hp - 75.0)


def test_bodily_harms_self_damage_does_not_also_credit_exhaustion() -> None:
    # Same scenario as test_bodily_harm_deals_the_deficit_to_hp_on_a_red_failure: bodily harm's
    # self-inflicted HP loss runs through _resolve_red_failure and credits only the flat red-failure
    # gain; damage taken adds no exhaustion anywhere (D-EXHAUST).
    start = state(body=-75.0, exhaustion=85.0)

    after = fight.resolve_round(start, ARENA, sequence(0.0, 0.0, 0.5, 0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.body == pytest.approx(start.body + REGEN)
    assert after.player_hp == pytest.approx(start.player_hp - 75.0)
    assert after.exhaustion == pytest.approx(start.exhaustion + fight.EXHAUSTION_GAIN_PER_RED_FAILURE)


# -- D-EXHAUST: damage taken adds no exhaustion -----------------------------


def test_the_hits_taken_channel_is_removed_not_zeroed() -> None:
    assert not hasattr(fight, "EXHAUSTION_GAIN_PER_DAMAGE_PCT")
    assert not hasattr(fight, "_credit_damage_exhaustion")


def test_a_landed_enemy_attack_adds_no_exhaustion() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)
    assert after.exhaustion == 0.0


def test_a_hit_just_below_the_maximum_leaves_exhaustion_unchanged() -> None:
    start = state(exhaustion=fight.EXHAUSTION_MAX - 1.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)
    assert after.exhaustion == pytest.approx(start.exhaustion)


def test_fifty_red_failures_alone_reach_the_ceiling_exactly_as_before() -> None:
    # The oracle-side twin of the game's test_fifty_failures_reach_the_ceiling_exactly (D-SPLIT):
    # a run of red failures alone, with no telegraphed attack ever landing, must still reproduce
    # today's exhaustion curve exactly: a failed red roll is the only way exhaustion rises.
    current = state()
    for _ in range(50):
        current = fight._resolve_red_failure(current, always(0.999), RedPool.BODY)

    assert current.exhaustion == pytest.approx(fight.EXHAUSTION_MAX)


# -- Golden roll-order pin (D-RED, D-EXHAUST, D-SPLIT) --------------------
#
# Unlike the tests above, which each pin one property of _attempt_red in isolation through
# resolve_round, these three drive _attempt_red directly and pin the whole documented roll
# order end to end: woozy onset, steeper-odds onset, the success/failure roll, then whichever
# of dark energy (success branch) or bodily harm (failure branch) the outcome calls for. Twin
# tests live in game/tests/test_red_roll.gd under the same header.


def test_golden_red_attempt_pins_the_roll_order_on_failure() -> None:
    # Draws: 0.05 woozy (fires) -> 0.05 steeper-odds (fires, chance 0.68 -> 0.48) -> 0.55
    # success/failure roll (>= steepened 0.48 but < raw 0.68 -- fails only if steeper-odds'
    # adjustment applied before this comparison; a reorder would flip this to a success) ->
    # 0.05 bodily harm (fires, onset 0.5 at exhaustion 90 against its checkpoint 80).
    # A 60-point body deficit is 40% of the 150 pool (RFC 0015 A1): the same 0.68 the twin's
    # 40-point mana deficit read before the pools split, so the draws are unchanged.
    start = state(body=-60.0, exhaustion=90.0)

    after, woozy, resolved = fight._attempt_red(
        start, ARENA, sequence(0.05, 0.05, 0.55, 0.05), verb=Verb.OBSERVE, pool=RedPool.BODY
    )

    assert woozy is True
    assert resolved is False
    assert after.body == start.body
    assert after.mana == start.mana
    assert after.exhaustion == pytest.approx(90.0 + fight.EXHAUSTION_GAIN_PER_RED_FAILURE)
    assert after.player_hp == pytest.approx(start.player_hp - 60.0)
    assert after.observed is False


def test_golden_red_attempt_pins_the_roll_order_on_success() -> None:
    # Draws: 0.05 woozy (fires) -> 0.05 steeper-odds (fires, chance 0.68 -> 0.48) -> 0.05
    # success/failure roll (< 0.48, succeeds) -> 0.05 dark energy onset (fires, certain at
    # exhaustion 90 past its checkpoint 60) -> 0.99 backfire sub-roll (>= 0.25, bonus branch,
    # not backfire) -> 0.0 strike-hit roll (hits) -> 0.99 clash draw (no reaction,
    # RFC 0020 A2). Verb.STRIKE so the power bonus is observable via enemy_hp.
    start = state(body=-60.0, exhaustion=90.0)
    cost = ARENA.stats["verb.strike.cost"]

    after, woozy, resolved = fight._attempt_red(
        start, ARENA, sequence(0.05, 0.05, 0.05, 0.05, 0.99, 0.0, 0.99), verb=Verb.STRIKE, pool=RedPool.BODY
    )

    assert woozy is True
    assert resolved is True
    assert after.body == pytest.approx(start.body - cost)
    assert after.mana == start.mana
    assert after.enemy_hp == pytest.approx(
        start.enemy_hp - ARENA.stats["verb.strike.power"] * fight.DARK_ENERGY_POWER_MULTIPLIER
    )
    assert after.backlash_rounds == 0


def test_golden_red_attempt_pins_the_roll_order_against_a_woozy_steeper_odds_swap() -> None:
    # Distinct from the exhaustion=90.0 scenarios above: there, woozy and steeper-odds are both
    # already certain, so a positional swap between their draws produces no observable difference.
    # Here exhaustion sits half way up steeper-odds' own ramp (checkpoint 40.0, certainty at 60.0)
    # while woozy (checkpoint 20.0, certainty at 40.0) is already certain -- WOOZY_DRAW=0.9 and
    # STEEPER_ODDS_DRAW=0.05 are chosen so that swapping which draw feeds which check flips
    # steeper-odds from firing to not firing, which the discriminating success/failure roll
    # (0.55, strictly between the steepened 0.48 and raw 0.68 chance) turns into an observable
    # success/failure flip.
    woozy_draw = 0.9
    steeper_odds_draw = 0.05
    discriminating_draw = 0.55

    start = state(body=-60.0, exhaustion=50.0)

    # Proved here rather than only asserted in the comment above: a swap that left the
    # outcome unchanged either way would make this test pass for the wrong reason.
    assert steeper_odds_draw < 0.5 <= woozy_draw
    raw_chance = fight.red_chance(
        fight._deficit_pct(start.body, ARENA.stats["resource.body.max"]),
        attribute=fight.governing_attribute_value(Verb.OBSERVE, ARENA.attributes),
        luck=ARENA.attributes["lck"],
    )
    steepened_chance = max(fight.PROBABILITY_FLOOR, raw_chance - fight.STEEPER_ODDS_PENALTY)
    assert steepened_chance < discriminating_draw < raw_chance

    after, woozy, resolved = fight._attempt_red(
        start,
        ARENA,
        sequence(woozy_draw, steeper_odds_draw, discriminating_draw),
        verb=Verb.OBSERVE,
        pool=RedPool.BODY,
    )

    assert woozy is True
    assert resolved is False
    # Steeper-odds' effect on chance must apply before the success roll: if the woozy/steeper-odds
    # draws were swapped, 0.55 would beat the raw 0.68 chance and this attempt would succeed instead.
    assert after.body == start.body
    assert after.exhaustion == pytest.approx(50.0 + fight.EXHAUSTION_GAIN_PER_RED_FAILURE)
    assert after.observed is False
    # Bodily harm's checkpoint (80.0) is unreached at exhaustion 50.0, so no 4th draw is consumed
    # and no HP moves regardless of outcome.
    assert after.player_hp == start.player_hp


HEAT_STRIKE = make_simple(damage_type="heat")
"""A heat-typed ``verb.strike.power`` effect (mul 1.2): the whole strike carries heat (RFC 0012 A3)."""


def _landed_strike(arena: stats.Arena) -> fight.RoundState:
    start = fight.initial_state(arena)
    return fight.resolve_round(start, arena, always(LANDS_UNANSWERED), verb=Verb.STRIKE, telegraphed=False)


class TestStrikeResistance:
    """RFC 0012 A3: an enemy's resist table scales the HP a typed strike takes by ``1 - resist``."""

    def test_an_untyped_strike_takes_its_full_power(self) -> None:
        arena = stats.arena_for([make_simple()], tier=0)

        assert _landed_strike(arena).enemy_hp == stats.ENEMY_POOL - arena.stats[stats.STRIKE_POWER]

    @pytest.mark.parametrize(("table", "share"), [(RESIST_HEAT_HALF, 0.5), (WEAK_TO_HEAT_HALF, 1.5)])
    def test_a_typed_strike_is_scaled_by_a_matching_resist(
        self, table: Mapping[DamageType, float], share: float
    ) -> None:
        arena = stats.arena_for([HEAT_STRIKE], tier=0, enemy_resist=table)

        expected = stats.ENEMY_POOL - share * arena.stats[stats.STRIKE_POWER]
        assert _landed_strike(arena).enemy_hp == pytest.approx(expected)

    @pytest.mark.parametrize("table", [RESIST_CHILL_HALF, {}], ids=["unrelated", "empty"])
    def test_a_typed_strike_against_an_unrelated_table_is_the_untyped_strike(
        self, table: Mapping[DamageType, float]
    ) -> None:
        typed = _landed_strike(stats.arena_for([HEAT_STRIKE], tier=0, enemy_resist=table))
        untyped = _landed_strike(stats.arena_for([make_simple()], tier=0))

        assert typed == untyped

    def test_an_untyped_strike_ignores_a_resistant_enemy(self) -> None:
        resistant = _landed_strike(stats.arena_for([make_simple()], tier=0, enemy_resist=RESIST_HEAT_HALF))
        neutral = _landed_strike(stats.arena_for([make_simple()], tier=0))

        assert resistant == neutral

    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE])
    def test_social_will_damage_never_reads_resist(self, verb: Verb) -> None:
        """The social channel is outside the type vocabulary (D-TYPE)."""
        resistant = stats.arena_for([HEAT_STRIKE], tier=0, enemy_resist=RESIST_HEAT_HALF)
        neutral = stats.arena_for([HEAT_STRIKE], tier=0)

        def talk(arena: stats.Arena) -> fight.RoundState:
            return fight.resolve_round(fight.initial_state(arena), arena, always(0.0), verb=verb, telegraphed=False)

        assert talk(resistant) == talk(neutral)
        assert talk(resistant).enemy_will < stats.ENEMY_POOL


STRONG_VS_NEUTRAL = 1.761594155956
"""Twice the ``gap_curve`` row ``{100.0, 50.0}`` (0.880797077978): str 100 against con 50 (RFC 0013 A2)."""


def _strike_damage(arena: stats.Arena) -> float:
    return stats.ENEMY_POOL - _landed_strike(arena).enemy_hp


class TestStrikeOpposition:
    """RFC 0013 A2, proposal D-OPPOSE: a landed strike's HP damage is scaled by ``FACTOR * gap(str, con)``."""

    def test_the_factor_is_two(self) -> None:
        assert fight.STRIKE_OPPOSITION_FACTOR == 2.0

    def test_no_enemy_block_leaves_a_strong_body_s_strike_exactly_as_today(self) -> None:
        arena = opposed_arena(100.0, None)

        assert fight.strike_opposition_multiplier(arena) == 1.0
        assert _landed_strike(arena).enemy_hp == stats.ENEMY_POOL - arena.stats[stats.STRIKE_POWER]

    @pytest.mark.parametrize("attribute", [40.0, 50.0])
    def test_equal_attributes_are_bit_identical_to_no_block(self, attribute: float) -> None:
        assert fight.strike_opposition_multiplier(opposed_arena(attribute, attribute)) == 1.0
        assert _landed_strike(opposed_arena(attribute, attribute)) == _landed_strike(opposed_arena(attribute, None))

    def test_a_strong_body_against_a_neutral_enemy_hits_harder(self) -> None:
        arena = opposed_arena(100.0, 50.0)

        assert _strike_damage(arena) == pytest.approx(arena.stats[stats.STRIKE_POWER] * STRONG_VS_NEUTRAL, abs=1e-9)

    def test_a_weak_body_against_a_sturdy_enemy_hits_softer(self) -> None:
        assert _strike_damage(opposed_arena(0.0, 100.0)) < _strike_damage(opposed_arena(0.0, None))

    def test_a_typed_strike_multiplies_both(self) -> None:
        arena = opposed_arena(100.0, 50.0, [HEAT_STRIKE], enemy_resist=RESIST_HEAT_HALF)

        expected = arena.stats[stats.STRIKE_POWER] * STRONG_VS_NEUTRAL * 0.5
        assert _strike_damage(arena) == pytest.approx(expected, abs=1e-9)

    def test_a_power_scale_still_multiplies(self) -> None:
        """Dark energy's surge (``power_scale``) composes with the opposition rather than replacing it."""
        arena = opposed_arena(100.0, 50.0)
        start = fight.initial_state(arena)

        surged = fight._apply_verb(start, arena, always(LANDS_UNANSWERED), verb=Verb.STRIKE, power_scale=2.0)
        plain = fight._apply_verb(start, arena, always(LANDS_UNANSWERED), verb=Verb.STRIKE)

        assert start.enemy_hp - surged.enemy_hp == pytest.approx(2.0 * (start.enemy_hp - plain.enemy_hp))
        assert start.enemy_hp - plain.enemy_hp == pytest.approx(arena.stats[stats.STRIKE_POWER] * STRONG_VS_NEUTRAL)

    def test_an_enemy_block_without_the_opposing_attribute_is_no_block(self) -> None:
        body = {**stats.NEUTRAL_ATTRIBUTES, STR_ATTRIBUTE: 100.0}
        arena = stats.arena_for(None, tier=0, attributes=body, enemy_attributes={STR_ATTRIBUTE: 50.0})

        assert fight.strike_opposition_multiplier(arena) == 1.0

    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.INTIMIDATE])
    def test_social_will_damage_never_reads_the_opposition(self, verb: Verb) -> None:
        blocked = opposed_arena(0.0, 100.0)
        unblocked = opposed_arena(0.0, None)

        def talk(arena: stats.Arena) -> fight.RoundState:
            return fight.resolve_round(fight.initial_state(arena), arena, always(0.0), verb=verb, telegraphed=False)

        assert talk(blocked) == talk(unblocked)
        assert talk(blocked).enemy_will < stats.ENEMY_POOL

    @pytest.mark.usefixtures("fresh_opposition_table")
    def test_the_opposing_attribute_is_read_from_the_contract(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """With no row for ``str`` in a doctored table, a lopsided fight reads no opposition."""
        monkeypatch.setattr(validate, "load_schema", doctored_load_schema({}))

        assert fight.strike_opposition_multiplier(opposed_arena(100.0, 0.0)) == 1.0


class _Recorder:
    """A ``per_round`` hook that records every round-start context and changes nothing."""

    def __init__(self, arena: stats.Arena) -> None:
        self.arena = arena
        self.contexts: list[modeled.RoundContext] = []

    def __call__(self, context: modeled.RoundContext) -> stats.Arena:
        self.contexts.append(context)
        return self.arena


def _dodge_strike_intent(round_index: int) -> Verb:
    return Verb.DODGE if fight.is_telegraph_round(round_index) else Verb.STRIKE


class TestLastVerbs:
    """D-NET (ARCHITECTURE.md): the three preceding intents, most recent first."""

    def test_a_fresh_fight_has_played_nothing(self) -> None:
        assert fight.initial_state(ARENA).last_verbs == (None, None, None)

    def test_with_a_hook_each_round_sees_the_intents_before_it_most_recent_first(self) -> None:
        recorder = _Recorder(ARENA)

        _, rounds = fight.play(ARENA, policies.dodge_strike, always(0.99), per_round=recorder)

        assert len(recorder.contexts) == rounds > 3
        for round_index, context in enumerate(recorder.contexts):
            expected = tuple(
                _dodge_strike_intent(round_index - back) if round_index - back >= 0 else None for back in (1, 2, 3)
            )
            assert context.last_verbs == expected, round_index

    def test_a_backlash_round_still_records_the_policys_intent(self) -> None:
        recorder = _Recorder(ARENA)

        fight.play(ARENA, policies.dodge_strike, always(0.99), state(backlash_rounds=2), per_round=recorder)

        assert recorder.contexts[1].last_verbs == (Verb.STRIKE, None, None)
        assert recorder.contexts[2].last_verbs == (Verb.STRIKE, Verb.STRIKE, None)

    def test_resolving_a_round_never_advances_last_verbs(self) -> None:
        """Only ``play``'s hook path advances it; without a hook every round leaves it as it was."""
        start = state(last_verbs=(Verb.DODGE, None, None))

        after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=True)

        assert after.last_verbs == (Verb.DODGE, None, None)


class TestRoundContext:
    def test_it_reads_each_modeled_field_off_the_state_and_the_base_arena(self) -> None:
        start = state(
            player_hp=40.0, mana=25.0, exhaustion=12.0, enemy_will=30.0, last_verbs=(Verb.DODGE, Verb.STRIKE, None)
        )

        assert fight.round_context(start, ARENA) == make_round_context(
            hp_pct=40.0,
            mana_pct=25.0,
            exhaustion=12.0,
            target_will_pct=30.0,
            last_verbs=(Verb.DODGE, Verb.STRIKE, None),
        )

    def test_hp_is_floored_at_zero_and_mana_may_go_negative(self) -> None:
        context = fight.round_context(state(player_hp=-5.0, mana=-20.0), ARENA)

        assert context.hp_pct == 0.0
        assert context.mana_pct == pytest.approx(-20.0)

    def test_percentages_are_of_the_arenas_pools(self) -> None:
        bigger = stats.arena_for(
            [
                make_simple(target="resource.hp.max", op="set", value=200.0),
                make_simple(target="resource.mana.max", op="set", value=50.0),
            ],
            0,
        )
        start = fight.RoundState(
            player_hp=100.0,
            body=150.0,
            mana=10.0,
            enemy_hp=1.0,
            enemy_will=stats.ENEMY_POOL / 4,
            social_uses=0,
            observed=False,
        )

        context = fight.round_context(start, bigger)

        assert context.hp_pct == pytest.approx(50.0)
        assert context.mana_pct == pytest.approx(20.0)
        assert context.target_will_pct == pytest.approx(25.0)


class TestThePerRoundHook:
    @pytest.mark.parametrize(
        ("arena", "policy", "seed", "expected"),
        [
            (ARENA, policies.dodge_strike, 5, (fight.FightOutcome.WIN, 20)),
            # Re-measured for #1171 (D-EXHAUST): seed 6 was a loss in 24, talker seed 5 a loss in 15.
            # And for #1258 (D-BODYFILL): talker seed 5 was a yield in 16.
            (ARENA, policies.dodge_strike, 6, (fight.FightOutcome.WIN, 29)),
            (stats.arena_for(None, 2), policies.talker, 5, (fight.FightOutcome.YIELD, 13)),
            (stats.arena_for(None, 2), policies.talker, 6, (fight.FightOutcome.YIELD, 13)),
        ],
    )
    def test_without_a_hook_play_is_byte_identical_to_before(
        self,
        arena: stats.Arena,
        policy: policies.PolicyFn,
        seed: int,
        expected: tuple[fight.FightOutcome, int],
    ) -> None:
        """The same seeded rolls give the same outcome and round count.

        Pinned on the pre-A5 loop; re-measured for RFC 0015 A1, whose body pool
        of 150 replaced the 100-mana pool every verb drew from, for #1258, whose
        rounds refill the body, and for RFC 0020 A2, whose enemy may answer a strike
        (before it the dodge_strike rows were a win in 17 and a loss in 39).
        """
        assert fight.play(arena, policy, random.Random(seed).random) == expected

    @pytest.mark.parametrize("seed", [5, 6, 7])
    def test_a_hook_that_returns_the_arena_consumes_the_same_rolls(self, seed: int) -> None:
        plain = fight.play(ARENA, policies.dodge_strike, random.Random(seed).random)
        hooked = fight.play(ARENA, policies.dodge_strike, random.Random(seed).random, per_round=_Recorder(ARENA))

        assert hooked == plain

    def test_resolve_rounds_signature_is_unchanged(self) -> None:
        assert list(inspect.signature(fight.resolve_round).parameters) == [
            "state",
            "arena",
            "roll",
            "verb",
            "telegraphed",
        ]

    def test_a_gated_effect_fires_only_once_its_condition_holds(self) -> None:
        """Every strike lands and none draws a reaction, so the round count is the gate's whole story.

        Permanent, a 60-power strike closes a 100-pool enemy in two rounds. Gated
        on three straight strikes, the first three land at the base 12 (36), the
        fourth at 60 (96), and the fifth closes it.
        """
        sixty = make_simple(target="verb.strike.power", op="set", value=60.0)
        gated = make_simple(
            target="verb.strike.power",
            op="set",
            value=60.0,
            when={"field": "last_verbs", "op": "eq", "value": ["strike", "strike", "strike"]},
        )
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None

        roll = always(LANDS_UNANSWERED)
        permanent = fight.play(stats.arena_for([sixty], 0), policies.reckless, roll)
        conditional = fight.play(arenas.base, policies.reckless, roll, per_round=arenas.arena_for_round)

        assert permanent == (fight.FightOutcome.WIN, 2)
        assert conditional == (fight.FightOutcome.WIN, 5)


class TestRoundHistory:
    @pytest.mark.parametrize("policy", ["dodge_strike", "talker"])
    def test_it_counts_every_round_the_baseline_fights(self, policy: str) -> None:
        trials = 200
        history = fight.round_history(policy, tier=0, seed=check.CHECK_SEED, n=trials)
        baseline = fight.simulate(None, policy, tier=0, seed=check.CHECK_SEED, n=trials)

        assert sum(history.values()) == pytest.approx(baseline.mean_rounds * trials)
        assert all(isinstance(count, int) and count > 0 for count in history.values())

    def test_it_holds_round_start_contexts_including_the_fresh_one(self) -> None:
        history = fight.round_history("dodge_strike", tier=1, seed=check.CHECK_SEED, n=50)

        assert history[make_round_context()] == 50


def _poured(cost: float) -> stats.Arena:
    """``ARENA`` with a fired skill's pour of ``cost`` mana per resolved verb (RFC 0015 A1)."""
    return dataclasses.replace(ARENA, skill_mana_cost=cost)


class TestTwoPools:
    """RFC 0015 A1 (proposal D-POOLS, D-BODYCOST): verbs charge body, a fired skill's pour charges mana."""

    def test_initial_state_seeds_body_and_mana_from_the_stat_block(self) -> None:
        start = fight.initial_state(ARENA)

        assert start.body == ARENA.stats["resource.body.max"] == 150.0
        assert start.mana == ARENA.stats["resource.mana.max"] == 100.0

    def test_a_strike_charges_body_and_not_mana(self) -> None:
        start = fight.initial_state(ARENA)

        after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

        assert after.body == pytest.approx(start.body - 15.0 + REGEN)
        assert after.mana == start.mana

    def test_an_intimidate_charges_body_and_not_mana(self) -> None:
        start = fight.initial_state(ARENA)

        after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.INTIMIDATE, telegraphed=False)

        assert after.body == pytest.approx(start.body - 20.0 + REGEN)
        assert after.mana == start.mana
        assert after.enemy_will == pytest.approx(start.enemy_will - fight.social_will_damage(Verb.INTIMIDATE, 14.0))

    @pytest.mark.parametrize("verb", [Verb.PERSUADE, Verb.OBSERVE, Verb.DODGE, Verb.STRIKE])
    def test_every_verb_in_the_stat_block_charges_body_only(self, verb: Verb) -> None:
        start = fight.initial_state(ARENA)

        after = fight.resolve_round(start, ARENA, always(0.0), verb=verb, telegraphed=False)

        spent = start.body - ARENA.stats[stats.verb_cost_key(verb)]
        assert after.body == pytest.approx(min(start.body, spent + REGEN))
        assert after.mana == start.mana

    @pytest.mark.parametrize("draw", [0.0, 0.999], ids=["landed", "missed"])
    def test_a_fired_skills_costs_mana_charges_mana_on_top_of_the_verb(self, draw: float) -> None:
        """A missed strike still charges both: a skill that fired into a swing that then missed still fired."""
        arena = _poured(12.0)
        start = fight.initial_state(arena)

        after = fight.resolve_round(start, arena, always(draw), verb=Verb.STRIKE, telegraphed=False)

        assert after.body == pytest.approx(start.body - 15.0 + REGEN)
        assert after.mana == start.mana - 12.0

    def test_a_wait_round_charges_neither_pool_even_with_a_pour(self) -> None:
        arena = _poured(12.0)
        start = fight.initial_state(arena)

        after = fight.resolve_round(start, arena, always(0.0), verb=None, telegraphed=False)

        assert (after.body, after.mana) == (start.body, start.mana)

    def test_a_backlash_round_charges_neither_pool_even_with_a_pour(self) -> None:
        arena = _poured(12.0)
        start = state(backlash_rounds=1)

        after = fight.resolve_round(start, arena, always(0.0), verb=Verb.STRIKE, telegraphed=False)

        assert (after.body, after.mana) == (start.body, start.mana)

    def test_a_red_roll_on_body_reads_the_body_deficit(self) -> None:
        start = state(body=-75.0, mana=-75.0)
        body_chance = fight.red_chance(50.0)
        mana_chance = fight.red_chance(75.0)
        draw = 0.5
        # The two pools disagree, and the draw tells them apart: it beats the body's odds only.
        assert mana_chance < draw < body_chance

        after, woozy, resolved = fight._attempt_red(start, ARENA, always(draw), verb=Verb.OBSERVE, pool=RedPool.BODY)

        assert woozy is False
        assert resolved is True
        assert after.observed is True
        assert after.body == pytest.approx(start.body - ARENA.stats["verb.observe.cost"])
        assert after.mana == start.mana

    def test_a_red_roll_on_mana_reads_the_mana_deficit_and_fails(self) -> None:
        arena = _poured(30.0)
        start = state(mana=-10.0)
        draw = 0.95
        # Against a full body the odds would be a certainty; against 10% of mana's pool they are 0.92.
        assert fight.red_chance(10.0) < draw < fight.red_chance(0.0)
        assert fight._short_pool(start, ARENA.stats["verb.strike.cost"], 30.0) is RedPool.MANA

        after = fight.resolve_round(start, arena, always(draw), verb=Verb.STRIKE, telegraphed=False)

        assert after.body == start.body
        assert after.mana == start.mana
        assert after.exhaustion == fight.EXHAUSTION_GAIN_PER_RED_FAILURE
        assert after.enemy_hp == start.enemy_hp

    def test_a_red_roll_on_mana_that_succeeds_charges_both_and_resolves(self) -> None:
        arena = _poured(30.0)
        start = state(mana=-10.0)

        after = fight.resolve_round(start, arena, sequence(0.5, 0.0, 0.99), verb=Verb.STRIKE, telegraphed=False)

        assert after.body == pytest.approx(start.body - 15.0 + REGEN)
        assert after.mana == -40.0
        assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])

    def test_a_verb_body_cannot_pay_is_red_on_body_even_with_mana_in_hand(self) -> None:
        """No fallback to mana (D-FALLBACK is another ticket): the body goes into the red, mana is untouched."""
        start = state(body=5.0, mana=100.0)
        assert fight._short_pool(start, ARENA.stats["verb.strike.cost"], 0.0) is RedPool.BODY

        after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

        assert after.body == pytest.approx(-10.0 + REGEN)
        assert after.mana == 100.0

    def test_the_deficit_cap_is_one_full_pool_of_each_pool(self) -> None:
        body_after = fight.resolve_round(state(body=-149.0), ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)
        mana_after = fight.resolve_round(
            state(mana=-95.0), _poured(12.0), always(0.0), verb=Verb.STRIKE, telegraphed=False
        )

        assert body_after.body == pytest.approx(-150.0 + REGEN)
        assert mana_after.mana == -100.0

    def test_one_exhaustion_answers_both_pools(self) -> None:
        on_body = fight.resolve_round(state(body=-75.0), ARENA, always(0.999), verb=Verb.STRIKE, telegraphed=False)
        on_mana = fight.resolve_round(
            state(mana=-50.0), _poured(30.0), always(0.999), verb=Verb.STRIKE, telegraphed=False
        )

        assert on_body.exhaustion == on_mana.exhaustion == fight.EXHAUSTION_GAIN_PER_RED_FAILURE == 2.0

    def test_bodily_harm_deals_the_rolled_pools_deficit_to_hp(self) -> None:
        # Draws: woozy onset (fires), steeper-odds onset (fires), the success roll (fails), bodily harm (fires).
        draws = (0.0, 0.0, 0.999, 0.0)
        on_body = state(body=-40.0, exhaustion=90.0)
        on_mana = state(mana=-25.0, exhaustion=90.0)

        body_after = fight.resolve_round(on_body, ARENA, sequence(*draws), verb=Verb.OBSERVE, telegraphed=False)
        mana_after = fight.resolve_round(
            on_mana, _poured(30.0), sequence(*draws), verb=Verb.OBSERVE, telegraphed=False
        )

        assert body_after.player_hp == on_body.player_hp - 40.0
        assert mana_after.player_hp == on_mana.player_hp - 25.0

    def test_round_context_mana_pct_reads_the_mana_pool_only(self) -> None:
        after = fight.resolve_round(
            fight.initial_state(ARENA), ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False
        )

        assert fight.round_context(after, ARENA).mana_pct == 100.0
        assert not any("body" in field.name for field in dataclasses.fields(modeled.RoundContext))


HITS = 0.0
"""The hit roll of a strike that connects, in a ``sequence`` whose next draw, if any, is the clash's."""


def _strike(start: fight.RoundState, roll: fight.Roll, arena: stats.Arena = ARENA) -> fight.RoundState:
    return fight.resolve_round(start, arena, roll, verb=Verb.STRIKE, telegraphed=False)


def _wait(start: fight.RoundState, *, telegraphed: bool = False) -> fight.RoundState:
    return fight.resolve_round(start, ARENA, sequence(), verb=None, telegraphed=telegraphed)


class TestTheClash:
    """RFC 0020 A2 (proposals D-CLASH, D-ODDS and D-OPENING): the enemy may answer a strike that lands.

    ``sequence`` raises once its draws run out, so a test that hands it only a
    hit roll also proves the clash drew nothing.
    """

    @pytest.mark.parametrize(
        ("archetype", "sample", "expected"),
        [
            # No row: 0.05 each.
            ("", 0.0, MetBy.DODGE),
            ("", 0.049, MetBy.DODGE),
            ("", 0.051, MetBy.BLOCK),
            ("", 0.099, MetBy.BLOCK),
            ("", 0.101, MetBy.COUNTER),
            ("", 0.149, MetBy.COUNTER),
            ("", 0.151, MetBy.NONE),
            # husk: dodge 0.03, block 0.05, counter 0.07.
            ("husk", 0.029, MetBy.DODGE),
            ("husk", 0.031, MetBy.BLOCK),
            ("husk", 0.079, MetBy.BLOCK),
            ("husk", 0.081, MetBy.COUNTER),
            ("husk", 0.149, MetBy.COUNTER),
            ("husk", 0.151, MetBy.NONE),
        ],
    )
    def test_an_enemy_with_no_block_reacts_at_its_archetypes_base_rates(
        self, archetype: str, sample: float, expected: MetBy
    ) -> None:
        arena = dataclasses.replace(ARENA, enemy_archetype=archetype)

        after, reaction = fight._meet_strike(state(), arena, sequence(sample))

        assert reaction is expected
        assert after.enemy_reacted is (expected is not MetBy.NONE)

    def test_the_enemys_and_the_players_attributes_move_the_odds(self) -> None:
        """0.06 is past an even dodge (0.05) and inside a nimble enemy's; a nimble player takes 0.04 out of it."""
        nimble = {**stats.NEUTRAL_ATTRIBUTES, "dex": 100.0}
        quick_enemy = stats.arena_for(None, 0, enemy_attributes=nimble)
        quick_player = stats.arena_for(None, 0, attributes=nimble)

        assert fight._meet_strike(state(), ARENA, sequence(0.06))[1] is MetBy.BLOCK
        assert fight._meet_strike(state(), quick_enemy, sequence(0.06))[1] is MetBy.DODGE
        assert fight._meet_strike(state(), ARENA, sequence(0.04))[1] is MetBy.DODGE
        assert fight._meet_strike(state(), quick_player, sequence(0.04))[1] is MetBy.BLOCK

    @pytest.mark.parametrize("sample", [0.01, 0.12], ids=["dodge", "counter"])
    def test_a_drawn_dodge_or_counter_takes_no_enemy_hp(self, sample: float) -> None:
        start = state()

        after = _strike(start, sequence(HITS, sample))

        assert after == dataclasses.replace(
            start, body=start.body - ARENA.stats["verb.strike.cost"] + REGEN, enemy_reacted=True
        )

    def test_a_drawn_block_takes_the_block_columns_share(self) -> None:
        start = state()

        after = _strike(start, sequence(HITS, 0.07))

        assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"] * 0.7)
        assert after.enemy_reacted is True

    def test_a_block_composes_with_opposition_and_resistance(self) -> None:
        arena = opposed_arena(100.0, 50.0, [HEAT_STRIKE], enemy_resist=RESIST_HEAT_HALF)
        # The strong body thins the block's band to 0.05 .. 0.0619.
        after = _strike(state(), sequence(HITS, 0.055), arena)

        expected = arena.stats[stats.STRIKE_POWER] * STRONG_VS_NEUTRAL * 0.5 * clash.BLOCK_DAMAGE_MULTIPLIER
        assert stats.ENEMY_POOL - after.enemy_hp == pytest.approx(expected, abs=1e-9)

    def test_a_missed_strike_draws_nothing(self) -> None:
        start = state(opening_rounds=2)

        after = fight._apply_verb(start, ARENA, sequence(0.8), verb=Verb.STRIKE)

        assert after == start

    def test_the_enemy_reacts_once_between_its_own_attacks(self) -> None:
        dodged = _strike(state(), sequence(HITS, 0.01))
        landed = _strike(dodged, sequence(HITS))

        assert dodged.enemy_hp == stats.ENEMY_POOL
        assert landed.enemy_hp == pytest.approx(stats.ENEMY_POOL - ARENA.stats["verb.strike.power"])
        assert landed.enemy_reacted is True

    def test_a_strike_the_enemy_did_not_answer_leaves_it_its_reaction(self) -> None:
        unanswered = _strike(state(), sequence(HITS, 0.99))
        dodged = _strike(unanswered, sequence(HITS, 0.01))

        assert unanswered.enemy_reacted is False
        assert dodged.enemy_hp == unanswered.enemy_hp

    @pytest.mark.parametrize("backlash_rounds", [0, 1])
    def test_the_enemys_attack_gives_its_reaction_back(self, backlash_rounds: int) -> None:
        start = state(enemy_reacted=True, backlash_rounds=backlash_rounds)

        assert _wait(start).enemy_reacted is True
        assert _wait(start, telegraphed=True).enemy_reacted is False

    def test_a_dodged_attack_leaves_an_opening_the_next_strike_spends(self) -> None:
        dodged = fight.resolve_round(
            state(enemy_reacted=True), ARENA, sequence(0.0), verb=Verb.DODGE, telegraphed=True
        )

        struck = _strike(dodged, sequence(HITS))

        assert dodged.opening_rounds == 2
        assert dodged.enemy_reacted is False
        assert struck.enemy_hp == pytest.approx(stats.ENEMY_POOL - ARENA.stats["verb.strike.power"])
        assert struck.opening_rounds == 0
        assert struck.enemy_reacted is False

    def test_an_opening_is_spent_even_on_an_enemy_that_has_already_reacted(self) -> None:
        after = _strike(state(enemy_reacted=True, opening_rounds=2), sequence(HITS))

        assert after.opening_rounds == 0
        assert after.enemy_reacted is True

    def test_a_dodge_that_failed_its_red_roll_leaves_no_opening(self) -> None:
        """At a full deficit the red odds are 0.2. The blow is still avoided either way; only the opening differs."""
        start = state(body=-150.0)

        failed = fight.resolve_round(start, ARENA, sequence(0.9, 0.0), verb=Verb.DODGE, telegraphed=True)
        made = fight.resolve_round(start, ARENA, sequence(0.1, 0.0), verb=Verb.DODGE, telegraphed=True)

        assert failed.player_hp == made.player_hp == start.player_hp
        assert failed.exhaustion == fight.EXHAUSTION_GAIN_PER_RED_FAILURE
        assert failed.opening_rounds == 0
        assert made.opening_rounds == 2

    def test_a_red_dodge_that_backfires_still_opens(self) -> None:
        # Draws: woozy onset, steeper-odds onset, the success roll, dark energy's onset, its backfire, the avoid roll.
        start = state(body=-75.0, exhaustion=65.0)

        after = fight.resolve_round(start, ARENA, sequence(*[0.0] * 6), verb=Verb.DODGE, telegraphed=True)

        assert after.backlash_rounds == fight.BACKLASH_ROUNDS
        assert after.opening_rounds == 2

    @pytest.mark.parametrize("backlash_rounds", [0, 2])
    def test_an_opening_lapses_after_two_rounds(self, backlash_rounds: int) -> None:
        once = _wait(state(opening_rounds=clash.OPENING_ROUNDS, backlash_rounds=backlash_rounds))
        twice = _wait(once)

        assert (once.opening_rounds, twice.opening_rounds, _wait(twice).opening_rounds) == (1, 0, 0)
        # The second round's strike still spends it, with no clash draw; the third's is answered again.
        assert _strike(dataclasses.replace(once, backlash_rounds=0), sequence(HITS)).opening_rounds == 0
        assert _strike(twice, sequence(HITS, 0.01)).enemy_reacted is True

    @pytest.mark.parametrize("verb", [Verb.DODGE, None])
    def test_a_blow_taken_leaves_no_opening(self, verb: Verb | None) -> None:
        after = fight.resolve_round(state(), ARENA, always(0.999), verb=verb, telegraphed=True)

        assert after.player_hp < ARENA.stats["resource.hp.max"]
        assert after.opening_rounds == 0

    def test_a_dodge_with_no_attack_to_answer_leaves_no_opening(self) -> None:
        after = fight.resolve_round(state(), ARENA, sequence(), verb=Verb.DODGE, telegraphed=False)

        assert after.opening_rounds == 0

    def test_a_body_whose_odds_are_all_zero_draws_nothing(self, monkeypatch: pytest.MonkeyPatch) -> None:
        no_reactions(monkeypatch)

        after = _strike(state(), sequence(HITS))

        assert after.enemy_hp == pytest.approx(stats.ENEMY_POOL - ARENA.stats["verb.strike.power"])
        assert after.enemy_reacted is False
