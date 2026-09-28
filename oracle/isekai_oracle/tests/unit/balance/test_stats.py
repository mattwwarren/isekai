"""The stat block a fight starts from, and what an Effect does to it."""

from __future__ import annotations

import pytest

from isekai_oracle.balance import stats
from isekai_oracle.contract.common import TARGET_PATHS
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_simple


def test_base_block_mirrors_the_game_defaults() -> None:
    assert stats._DODGE_WINDOW_MS == 260.0
    assert stats.PLAYER_STATS["verb.strike.power"] == 12.0
    assert stats.PLAYER_STATS["verb.strike.cooldown_turns"] == 1.0
    assert stats.PLAYER_STATS["verb.persuade.power"] == 10.0
    assert stats.PLAYER_STATS["verb.intimidate.power"] == 14.0
    assert stats.PLAYER_STATS["resource.mana.max"] == 100.0


def test_every_base_path_is_a_legal_contract_target_path() -> None:
    assert set(stats.PLAYER_STATS) <= TARGET_PATHS


def test_the_dodge_window_reaches_the_arena_but_no_effect_can_address_it() -> None:
    arena = stats.arena_for(None, tier=0)

    assert arena.stats["_dodge_window_ms"] == stats._DODGE_WINDOW_MS
    assert "_dodge_window_ms" not in stats.PLAYER_STATS
    assert "_dodge_window_ms" not in TARGET_PATHS


@pytest.mark.parametrize(
    ("tier", "expected"),
    [(0, 14.0), (1, 18.0), (2, 22.0), (3, 26.0)],
)
def test_enemy_power_grows_with_tier(tier: int, expected: float) -> None:
    assert stats.enemy_power(tier) == expected


def test_telegraph_ms_matches_the_game_table_and_clamps_out_of_range_tiers() -> None:
    assert stats.telegraph_ms(0) == 900
    assert stats.telegraph_ms(1) == 650
    assert stats.telegraph_ms(2) == 450
    # A floor may hand out a tier the table has not grown to; the fastest tell is the reading.
    assert stats.telegraph_ms(3) == 450
    assert stats.telegraph_ms(-1) == 900


def test_telegraph_table_is_monotonically_faster() -> None:
    table = stats.TELEGRAPH_TIER_MS
    assert list(table) == sorted(table, reverse=True)


def test_apply_effects_without_effects_returns_the_base_block() -> None:
    assert stats.apply_effects(None) == dict(stats.PLAYER_STATS)


def test_apply_effects_does_not_mutate_the_base_block() -> None:
    before = dict(stats.PLAYER_STATS)
    stats.apply_effects([make_simple(target="verb.strike.power", op="set", value=999.0)])
    assert dict(stats.PLAYER_STATS) == before


@pytest.mark.parametrize(
    ("target", "op", "value", "expected"),
    [
        ("verb.dodge.cost", "add", 8.0, 30.0),
        ("verb.dodge.cost", "mul", 2.0, 44.0),
        ("verb.dodge.cost", "set", 5.0, 5.0),
        ("verb.strike.power", "add", -3.0, 9.0),
        ("verb.strike.power", "mul", 0.5, 6.0),
        ("verb.strike.power", "set", 30.0, 30.0),
        ("resource.mana.max", "add", 6.0, 106.0),
        ("resource.mana.max", "mul", 1.5, 150.0),
        ("resource.mana.max", "set", 40.0, 40.0),
    ],
)
def test_apply_effects_resolves_each_simple_op(target: str, op: str, value: float, expected: float) -> None:
    resolved = stats.apply_effects([make_simple(target=target, op=op, value=value)])

    assert resolved[target] == pytest.approx(expected)


def test_simple_effects_stack_in_order() -> None:
    resolved = stats.apply_effects(
        [
            make_simple(target="verb.strike.power", op="add", value=8.0),
            make_simple(target="verb.strike.power", op="mul", value=0.5),
        ]
    )

    assert resolved["verb.strike.power"] == pytest.approx(10.0)


def test_effects_on_paths_outside_the_block_are_inert() -> None:
    resolved = stats.apply_effects([make_simple(target="attr.dex", op="add", value=5.0)])

    assert resolved == dict(stats.PLAYER_STATS)


def test_compositional_effects_are_no_ops() -> None:
    resolved = stats.apply_effects([make_chain(), make_convert(), make_aura()])

    assert resolved == dict(stats.PLAYER_STATS)


def test_arena_for_bundles_the_stat_block_with_the_tier_enemy() -> None:
    arena = stats.arena_for([make_simple(target="verb.strike.power", op="set", value=20.0)], tier=1)

    assert arena.stats["verb.strike.power"] == 20.0
    assert arena.enemy_power == 18.0
    assert arena.telegraph_ms == 650.0
