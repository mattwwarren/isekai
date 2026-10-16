"""The stat block a fight starts from, and what an Effect does to it."""

from __future__ import annotations

import ast
from pathlib import Path

import pytest

from isekai_oracle.balance import stats
from isekai_oracle.contract.common import TARGET_PATHS, Verb
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_simple
from isekai_oracle.tests.helpers.sim_history import make_round_context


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


_CONTRACT_STAT_KEYS = {
    "HP_MAX": stats.HP_MAX,
    "MANA_MAX": stats.MANA_MAX,
    "HP_REGEN": stats.HP_REGEN,
    "STRIKE_COOLDOWN_TURNS": stats.STRIKE_COOLDOWN_TURNS,
    "STRIKE_POWER": stats.STRIKE_POWER,
}


@pytest.mark.parametrize("name", sorted(_CONTRACT_STAT_KEYS))
def test_each_named_stat_key_is_a_player_stat_and_a_legal_target_path(name: str) -> None:
    key = _CONTRACT_STAT_KEYS[name]

    assert key in stats.PLAYER_STATS
    assert key in TARGET_PATHS


def test_the_dodge_window_key_is_internal_not_a_player_stat() -> None:
    assert stats.DODGE_WINDOW_MS == "_dodge_window_ms"
    assert stats.DODGE_WINDOW_MS not in stats.PLAYER_STATS
    assert stats.DODGE_WINDOW_MS not in TARGET_PATHS


def test_the_verb_key_helpers_spell_the_parameterised_paths() -> None:
    assert stats.verb_cost_key(Verb.STRIKE) == "verb.strike.cost"
    assert stats.verb_power_key(Verb.PERSUADE) == "verb.persuade.power"


_BALANCE_DIR = Path(stats.__file__).parent
_CONSTANT_NAMES = frozenset(
    {"HP_MAX", "MANA_MAX", "HP_REGEN", "STRIKE_COOLDOWN_TURNS", "STRIKE_POWER", "DODGE_WINDOW_MS"}
)
_HELPER_NAMES = frozenset({"verb_cost_key", "verb_power_key"})


def _exempt_nodes(tree: ast.Module, is_stats: bool) -> set[int]:
    """Ids of every node under a docstring, and (in stats.py) under the one place each key is spelled."""
    exempt: set[int] = set()

    def mark(node: ast.AST) -> None:
        exempt.update(id(child) for child in ast.walk(node))

    for node in ast.walk(tree):
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
            mark(node)
        if not is_stats:
            continue
        if isinstance(node, ast.FunctionDef) and node.name in _HELPER_NAMES:
            mark(node)
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name) and node.target.id in _CONSTANT_NAMES:
            mark(node)
        if isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id in _CONSTANT_NAMES for target in node.targets
        ):
            mark(node)
    return exempt


def _is_verb_key_fstring(node: ast.JoinedStr) -> bool:
    parts = node.values
    return (
        len(parts) == 3
        and isinstance(parts[0], ast.Constant)
        and parts[0].value == "verb."
        and isinstance(parts[1], ast.FormattedValue)
        and isinstance(parts[2], ast.Constant)
        and parts[2].value in {".cost", ".power"}
    )


def _raw_key_spellings(path: Path) -> list[str]:
    tree = ast.parse(path.read_text())
    exempt = _exempt_nodes(tree, is_stats=path.name == "stats.py")
    forbidden = {*stats.PLAYER_STATS, "_dodge_window_ms"}
    found: list[str] = []
    for node in ast.walk(tree):
        if id(node) in exempt:
            continue
        if (isinstance(node, ast.Constant) and node.value in forbidden) or (
            isinstance(node, ast.JoinedStr) and _is_verb_key_fstring(node)
        ):
            found.append(f"{path.name}:{node.lineno}")
    return found


def test_no_module_in_balance_spells_a_stat_key_outside_its_single_definition() -> None:
    offenders = [spot for path in sorted(_BALANCE_DIR.glob("*.py")) for spot in _raw_key_spellings(path)]

    assert offenders == []


HP_LOW = {"field": "hp_pct", "op": "lt", "value": 40}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}


def test_apply_effects_applies_a_when_effect_unconditionally() -> None:
    """``apply_effects`` is the static block; per-round gating is ``conditional_arenas``'s job."""
    conditional = make_simple(when=HP_LOW)

    assert stats.apply_effects([conditional]) == stats.apply_effects([make_simple()])


class TestConditionalArenas:
    """RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md: a modeled ``when`` re-resolves the block per round."""

    def test_no_effect_list_is_never_gated(self) -> None:
        assert stats.conditional_arenas(None, 0) is None
        assert stats.conditional_arenas([], 0) is None

    def test_an_unconditional_skill_takes_the_static_path(self) -> None:
        assert stats.conditional_arenas([make_simple(), make_chain()], 0) is None

    def test_an_unmodeled_when_is_not_gated(self) -> None:
        """A field the sim holds constant is applied always."""
        assert stats.conditional_arenas([make_simple(when=TERRAIN_HEAT)], 0) is None
        assert stats.conditional_arenas([make_simple(when={"any": [HP_LOW, TERRAIN_HEAT]})], 0) is None

    def test_a_modeled_when_on_a_stat_the_sim_never_reads_is_not_gated(self) -> None:
        assert "verb.deceive.power" not in stats.PLAYER_STATS
        assert stats.conditional_arenas([make_simple(target="verb.deceive.power", when=HP_LOW)], 0) is None

    def test_an_auras_when_is_not_gated(self) -> None:
        assert stats.conditional_arenas([make_aura(when=HP_LOW)], 0) is None

    def test_the_base_is_the_static_block_without_the_gated_effects(self) -> None:
        always = make_simple(target="verb.strike.cooldown_turns", op="mul", value=0.5)
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)

        arenas = stats.conditional_arenas([always, gated], 1)

        assert arenas is not None
        assert arenas.base == stats.arena_for([always], 1)

    def test_a_gated_effect_applies_only_while_its_condition_holds(self) -> None:
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert held.stats[stats.STRIKE_POWER] == 60.0
        assert not_held.stats[stats.STRIKE_POWER] == stats.PLAYER_STATS[stats.STRIKE_POWER]
        assert not_held == stats.arena_for(None, 0)

    def test_submission_order_is_preserved_among_applied_effects(self) -> None:
        first = make_simple(target="verb.strike.power", op="add", value=6.0, when=HP_LOW)
        second = make_simple(target="verb.strike.power", op="mul", value=2.0)
        arenas = stats.conditional_arenas([first, second], 0)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=10.0))

        assert held.stats[stats.STRIKE_POWER] == (stats.PLAYER_STATS[stats.STRIKE_POWER] + 6.0) * 2.0
        assert held == stats.arena_for([first, second], 0)

    def test_an_equal_truth_tuple_returns_the_same_arena_object(self) -> None:
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 2)
        assert arenas is not None

        first = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        second = arenas.arena_for_round(make_round_context(hp_pct=12.5, mana_pct=-10.0))

        assert first is second
        assert arenas.arena_for_round(make_round_context(hp_pct=95.0)) is not first

    def test_the_tier_and_attributes_reach_every_round_arena(self) -> None:
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        body = dict(stats.NEUTRAL_ATTRIBUTES) | {"dex": 80.0}
        arenas = stats.conditional_arenas([gated], 3, body)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))

        assert held.enemy_power == stats.enemy_power(3)
        assert held.attributes == body
