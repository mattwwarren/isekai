"""The abstract 1v1 round loop: hit chances, the stamina gate, and the end conditions."""

from __future__ import annotations

import pytest

from isekai_oracle.balance import fight, policies, stats
from isekai_oracle.contract.common import Verb


def always(value: float) -> fight.Roll:
    return lambda: value


ARENA = stats.arena_for(None, tier=0)


def state(**overrides: float) -> fight.RoundState:
    base = fight.initial_state(ARENA)
    return fight.RoundState(
        player_hp=overrides.get("player_hp", base.player_hp),
        stamina=overrides.get("stamina", base.stamina),
        enemy_hp=overrides.get("enemy_hp", base.enemy_hp),
        enemy_will=overrides.get("enemy_will", base.enemy_will),
        social_uses=int(overrides.get("social_uses", base.social_uses)),
        observed=bool(overrides.get("observed", base.observed)),
    )


def test_initial_state_reads_its_pools_off_the_stat_block() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.initial_state(arena)

    assert start.player_hp == arena.stats["resource.hp.max"]
    assert start.stamina == arena.stats["resource.stamina.max"]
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
    ("cooldown_ms", "expected"),
    [
        (420.0, 0.75),
        (840.0, 0.375),
        (210.0, fight.PROBABILITY_CEIL),
        (0.0, fight.PROBABILITY_CEIL),
        (100_000.0, fight.PROBABILITY_FLOOR),
    ],
)
def test_strike_hit_chance_rises_as_recovery_shortens(cooldown_ms: float, expected: float) -> None:
    assert fight.strike_hit_chance(cooldown_ms) == pytest.approx(expected)


def test_dodge_avoid_chance_rises_with_the_window_and_falls_with_the_tier() -> None:
    assert fight.dodge_avoid_chance(400.0, 900.0) > fight.dodge_avoid_chance(260.0, 900.0)
    assert fight.dodge_avoid_chance(260.0, 900.0) > fight.dodge_avoid_chance(260.0, 450.0)


@pytest.mark.parametrize(
    ("verb", "power", "expected"),
    [
        # ENEMY_DISPOSITION is -0.5: a hostile square is hard to talk round and easy to lean on.
        (Verb.PERSUADE, 10.0, 10.0 * 0.5 * fight.ENEMY_SOCIAL_RESIST),
        (Verb.INTIMIDATE, 14.0, 14.0 * 1.5 * fight.ENEMY_SOCIAL_RESIST),
        (Verb.OBSERVE, 10.0, 0.0),
    ],
)
def test_social_will_damage(verb: Verb, power: float, expected: float) -> None:
    assert fight.social_will_damage(verb, power) == pytest.approx(expected)


def test_social_will_damage_never_goes_negative() -> None:
    assert fight.social_will_damage(Verb.PERSUADE, -50.0) == 0.0


def test_a_wait_round_spends_nothing_and_only_regenerates() -> None:
    start = state(stamina=0.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=False)

    assert after.stamina == pytest.approx(stats.regen_per_round(ARENA.stats))
    assert after.player_hp == start.player_hp
    assert after.enemy_hp == start.enemy_hp
    assert after.enemy_will == start.enemy_will


def test_a_wait_round_still_takes_the_incoming_attack() -> None:
    start = state(stamina=0.0)

    after = fight.resolve_round(start, ARENA, always(0.0), verb=None, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)


def test_a_landed_strike_spends_stamina_and_takes_enemy_hp() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.STRIKE, telegraphed=False)

    spent = ARENA.stats["verb.strike.cost"] - stats.regen_per_round(ARENA.stats)
    assert after.stamina == pytest.approx(start.stamina - spent)
    assert after.enemy_hp == pytest.approx(start.enemy_hp - ARENA.stats["verb.strike.power"])


def test_a_missed_strike_costs_stamina_and_nothing_else() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.STRIKE, telegraphed=False)

    assert after.enemy_hp == start.enemy_hp


def test_a_successful_dodge_avoids_the_incoming_attack() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.DODGE, telegraphed=True)

    assert after.player_hp == start.player_hp


def test_a_failed_dodge_still_takes_the_hit() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.999), verb=Verb.DODGE, telegraphed=True)

    assert after.player_hp == pytest.approx(start.player_hp - ARENA.enemy_power)


def test_observe_latches_the_observed_flag() -> None:
    after = fight.resolve_round(state(), ARENA, always(0.0), verb=Verb.OBSERVE, telegraphed=False)

    assert after.observed is True


def test_a_social_verb_spends_will_and_counts_toward_the_alternation() -> None:
    start = state()

    after = fight.resolve_round(start, ARENA, always(0.0), verb=Verb.INTIMIDATE, telegraphed=False)

    expected = fight.social_will_damage(Verb.INTIMIDATE, ARENA.stats["verb.intimidate.power"])
    assert after.enemy_will == pytest.approx(start.enemy_will - expected)
    assert after.social_uses == start.social_uses + 1


def test_stamina_never_exceeds_its_maximum() -> None:
    after = fight.resolve_round(state(), ARENA, always(0.0), verb=None, telegraphed=False)

    assert after.stamina == ARENA.stats["resource.stamina.max"]


def test_a_stamina_starved_policy_pick_becomes_a_wait() -> None:
    assert fight.affordable(ARENA.stats, Verb.DODGE, stamina=0.0) is None
    assert fight.affordable(ARENA.stats, Verb.DODGE, stamina=100.0) is Verb.DODGE


def test_enemy_hp_at_zero_is_a_win() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.RoundState(
        player_hp=100.0, stamina=100.0, enemy_hp=1.0, enemy_will=100.0, social_uses=0, observed=False
    )

    outcome, rounds = fight.play(arena, policies.reckless, always(0.0), start=start)

    assert outcome is fight.FightOutcome.WIN
    assert rounds == 1


def test_enemy_will_at_zero_is_a_yield() -> None:
    arena = stats.arena_for(None, tier=0)
    start = fight.RoundState(
        player_hp=100.0, stamina=100.0, enemy_hp=100.0, enemy_will=1.0, social_uses=0, observed=True
    )

    outcome, rounds = fight.play(arena, policies.talker, always(0.0), start=start)

    assert outcome is fight.FightOutcome.YIELD
    assert rounds == 1


def test_player_hp_at_zero_is_a_loss() -> None:
    arena = stats.arena_for(None, tier=3)
    start = fight.RoundState(
        player_hp=1.0, stamina=0.0, enemy_hp=100.0, enemy_will=100.0, social_uses=0, observed=False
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
