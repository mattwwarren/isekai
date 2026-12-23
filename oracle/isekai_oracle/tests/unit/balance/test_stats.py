"""The stat block a fight starts from, and what an Effect does to it."""

from __future__ import annotations

import ast
import dataclasses
from pathlib import Path

import pytest

from isekai_oracle.balance import stats
from isekai_oracle.contract import common
from isekai_oracle.contract.common import TARGET_PATHS, DamageType, Verb
from isekai_oracle.contract.effect import Effect
from isekai_oracle.contract.floor import RESIST_MAX, RESIST_MIN
from isekai_oracle.tests.helpers.effects import (
    RESIST_CHILL_HALF,
    RESIST_HEAT_HALF,
    SHAPE_AT_CLAMP_MAX,
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
)
from isekai_oracle.tests.helpers.sim_history import make_round_context


def test_base_block_mirrors_the_game_defaults() -> None:
    assert stats._DODGE_WINDOW_MS == 260.0
    assert stats.PLAYER_STATS["verb.strike.power"] == 12.0
    assert stats.PLAYER_STATS["verb.strike.cooldown_turns"] == 1.0
    assert stats.PLAYER_STATS["verb.persuade.power"] == 10.0
    assert stats.PLAYER_STATS["verb.intimidate.power"] == 14.0
    assert stats.PLAYER_STATS["resource.mana.max"] == 100.0
    assert stats.PLAYER_STATS["resource.body.max"] == 150.0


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
        ("resource.body.max", "add", 40.0, 190.0),
        ("resource.body.max", "mul", 1.5, 225.0),
        ("resource.body.max", "set", 90.0, 90.0),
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


def test_a_shape_moves_nothing_in_the_sim() -> None:
    """RFC 0012 A7: a shape writes terrain on a floor, and there is no position model here (D-SIM)."""
    shape = make_shape(**SHAPE_AT_CLAMP_MAX)

    assert stats.apply_effects([shape]) == dict(stats.PLAYER_STATS)
    assert stats.arena_for([shape], tier=1) == stats.arena_for(None, tier=1)
    assert stats.arena_for([make_simple(), shape], tier=1) == stats.arena_for([make_simple()], tier=1)
    assert stats.strike_damage_type([make_simple(), make_shape(damage_type="chill")]) is None


def test_arena_for_bundles_the_stat_block_with_the_tier_enemy() -> None:
    arena = stats.arena_for([make_simple(target="verb.strike.power", op="set", value=20.0)], tier=1)

    assert arena.stats["verb.strike.power"] == 20.0
    assert arena.enemy_power == 18.0
    assert arena.telegraph_ms == 650.0


_CONTRACT_STAT_KEYS = {
    "HP_MAX": stats.HP_MAX,
    "MANA_MAX": stats.MANA_MAX,
    "BODY_MAX": stats.BODY_MAX,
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
    {"HP_MAX", "MANA_MAX", "BODY_MAX", "HP_REGEN", "STRIKE_COOLDOWN_TURNS", "STRIKE_POWER", "DODGE_WINDOW_MS"}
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


class TestStrikeDamageType:
    """RFC 0012 A3: which type the sim's strike carries. The B4 (#700) parity point (R12)."""

    def test_no_typed_effect_is_an_untyped_strike(self) -> None:
        assert stats.strike_damage_type([make_simple(), make_chain()]) is None
        assert stats.strike_damage_type(None) is None

    def test_a_typed_strike_power_effect_types_the_strike(self) -> None:
        assert stats.strike_damage_type([make_simple(damage_type="heat")]) is DamageType.HEAT

    @pytest.mark.parametrize("target", ["verb.dodge.cooldown_turns", "attr.dex"])
    def test_a_typed_effect_on_another_target_is_inert(self, target: str) -> None:
        effect = make_simple(target=target, op="add", value=1.0, damage_type="heat")

        assert stats.strike_damage_type([effect]) is None

    def test_the_last_typed_strike_power_effect_wins(self) -> None:
        effects = [make_simple(damage_type="heat"), make_simple(), make_simple(damage_type="shock")]

        assert stats.strike_damage_type(effects) is DamageType.SHOCK

    def test_a_negative_add_still_types_the_strike(self) -> None:
        """R12: the sign of the op does not matter; any typed effect on ``verb.strike.power`` counts."""
        effect = make_simple(op="add", value=-3.0, damage_type="heat")

        assert stats.strike_damage_type([effect]) is DamageType.HEAT

    def test_a_conditional_effect_still_types_the_strike(self) -> None:
        """R12: whatever its ``when``, a conditional typed effect types every strike (gated or not)."""
        effect = make_simple(when={"field": "hp_pct", "op": "lt", "value": 30}, damage_type="heat")

        assert stats.strike_damage_type([effect]) is DamageType.HEAT


class TestStrikeDamageMultiplier:
    def test_an_untyped_strike_is_exactly_one(self) -> None:
        arena = stats.arena_for([make_simple()], tier=0, enemy_resist=RESIST_HEAT_HALF)

        assert stats.strike_damage_multiplier(arena) == 1.0

    @pytest.mark.parametrize(("resist", "expected"), [(0.5, 0.5), (RESIST_MAX, 0.0), (RESIST_MIN, 2.0), (-0.5, 1.5)])
    def test_a_typed_strike_is_one_minus_the_resist(self, resist: float, expected: float) -> None:
        arena = stats.arena_for([make_simple(damage_type="heat")], tier=0, enemy_resist={DamageType.HEAT: resist})

        assert stats.strike_damage_multiplier(arena) == pytest.approx(expected)

    def test_a_type_the_table_does_not_name_is_one(self) -> None:
        arena = stats.arena_for([make_simple(damage_type="heat")], tier=0, enemy_resist=RESIST_CHILL_HALF)

        assert stats.strike_damage_multiplier(arena) == 1.0

    def test_a_disabled_type_is_one(self) -> None:
        arena = stats.arena_for([make_simple(damage_type="dark")], tier=0, enemy_resist={DamageType.DARK: 0.5})

        assert DamageType.DARK in common.DISABLED_DAMAGE_TYPES
        assert stats.strike_damage_multiplier(arena) == 1.0

    def test_enabling_a_reserved_type_is_read_at_call_time(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The sim reads ``common.DISABLED_DAMAGE_TYPES`` as the validator and the schema do, never a copy."""
        arena = stats.arena_for([make_simple(damage_type="dark")], tier=0, enemy_resist={DamageType.DARK: 0.5})
        monkeypatch.setattr(common, "DISABLED_DAMAGE_TYPES", frozenset())

        assert stats.strike_damage_multiplier(arena) == pytest.approx(0.5)


def test_arena_for_without_a_resist_is_todays_arena() -> None:
    effects = [make_simple(damage_type="heat")]

    arena = stats.arena_for(effects, tier=2)
    untyped = stats.arena_for([make_simple()], tier=2)

    assert arena.stats == untyped.stats
    assert arena.enemy_power == untyped.enemy_power
    assert arena.telegraph_ms == untyped.telegraph_ms
    assert arena.attributes == untyped.attributes
    assert untyped.strike_type is None
    assert arena.strike_type is DamageType.HEAT
    assert dict(arena.enemy_resist) == {}
    assert dict(untyped.enemy_resist) == {}


ENEMY_BODY = {**stats.NEUTRAL_ATTRIBUTES, "con": 80.0}
"""An enemy attribute block (RFC 0013 A2): neutral but for a sturdy ``con``."""


def test_arena_for_names_no_enemy_attribute_block_unless_told() -> None:
    """RFC 0013 A2: ``None`` is no block, so the strike reads no opposition and today's arena is unchanged."""
    assert stats.arena_for(None, tier=0).enemy_attributes is None
    assert stats.arena_for([make_simple()], tier=1, enemy_resist=RESIST_HEAT_HALF).enemy_attributes is None


def test_arena_for_passes_an_enemy_attribute_block_through() -> None:
    arena = stats.arena_for(None, tier=0, enemy_attributes=ENEMY_BODY)

    assert arena.enemy_attributes == ENEMY_BODY
    assert arena.attributes == stats.NEUTRAL_ATTRIBUTES
    assert arena.stats == stats.arena_for(None, tier=0).stats


def test_an_arena_stays_frozen() -> None:
    """``dataclasses.replace`` stays the one way to vary a field, which is how ``conditional_arenas`` threads it."""
    arena = stats.arena_for(None, tier=0)
    name = "enemy_attributes"  # through setattr, since the type already forbids the write; this asks the runtime

    with pytest.raises(dataclasses.FrozenInstanceError):
        setattr(arena, name, ENEMY_BODY)
    assert arena.enemy_attributes is None


HP_LOW = {"field": "hp_pct", "op": "lt", "value": 40}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}


def test_apply_effects_applies_a_when_effect_unconditionally() -> None:
    """``apply_effects`` is the static block; per-round gating is ``conditional_arenas``'s job."""
    conditional = make_simple(when=HP_LOW)

    assert stats.apply_effects([conditional]) == stats.apply_effects([make_simple()])


class TestConditionalArenas:
    """D-NET (ARCHITECTURE.md): a modeled ``when`` re-resolves the block per round."""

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

    def test_a_gated_typed_effect_types_the_strike_on_every_round(self) -> None:
        """R12 (RFC 0012 A3): the strike is typed by the skill, so a round whose gate does not hold is typed too."""
        gated = make_simple(target="verb.strike.power", op="mul", value=1.2, when=HP_LOW, damage_type="heat")
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert arenas.base.strike_type is DamageType.HEAT
        assert held.strike_type is DamageType.HEAT
        assert not_held.strike_type is DamageType.HEAT
        assert not_held.stats == stats.arena_for(None, 0).stats

    def test_the_enemy_resist_reaches_every_round_arena(self) -> None:
        gated = make_simple(target="verb.strike.power", op="mul", value=1.2, when=HP_LOW, damage_type="heat")
        arenas = stats.conditional_arenas([gated], 0, enemy_resist=RESIST_HEAT_HALF)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert dict(arenas.base.enemy_resist) == dict(RESIST_HEAT_HALF)
        assert dict(held.enemy_resist) == dict(RESIST_HEAT_HALF)
        assert dict(not_held.enemy_resist) == dict(RESIST_HEAT_HALF)
        assert stats.strike_damage_multiplier(not_held) == pytest.approx(0.5)

    def test_without_a_resist_every_round_arena_resists_nothing(self) -> None:
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None

        assert dict(arenas.base.enemy_resist) == {}
        assert dict(arenas.arena_for_round(make_round_context(hp_pct=30.0)).enemy_resist) == {}

    def test_the_enemy_attribute_block_reaches_every_round_arena(self) -> None:
        """RFC 0013 A2: ``arena_for_round`` rebuilds through ``arena_for``, so it must carry ``base``'s block."""
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0, enemy_attributes=ENEMY_BODY)
        assert arenas is not None

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert arenas.base.enemy_attributes == ENEMY_BODY
        assert held.enemy_attributes == ENEMY_BODY
        assert not_held.enemy_attributes == ENEMY_BODY
        assert held.stats[stats.STRIKE_POWER] == 60.0

    def test_without_an_enemy_attribute_block_no_round_arena_has_one(self) -> None:
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None

        assert arenas.base.enemy_attributes is None
        assert arenas.arena_for_round(make_round_context(hp_pct=30.0)).enemy_attributes is None
        assert arenas.arena_for_round(make_round_context(hp_pct=90.0)).enemy_attributes is None

    def test_every_round_arena_fights_the_bases_archetype(self) -> None:
        """RFC 0020 A2: the enemy's archetype rides on ``base`` and the per-round rebuild must not drop it."""
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None
        assert arenas.base.enemy_archetype == ""
        arenas.base = dataclasses.replace(arenas.base, enemy_archetype="husk")

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert held.enemy_archetype == not_held.enemy_archetype == "husk"
        assert held.stats[stats.STRIKE_POWER] == 60.0

    def test_conditional_arenas_carry_skill_mana_cost_to_every_round(self) -> None:
        """RFC 0015 A1: the pour rides on ``base`` and the per-round rebuild must not drop it."""
        gated = make_simple(target="verb.strike.power", op="set", value=60.0, when=HP_LOW)
        arenas = stats.conditional_arenas([gated], 0)
        assert arenas is not None
        assert arenas.base.skill_mana_cost == 0.0
        arenas.base = dataclasses.replace(arenas.base, skill_mana_cost=12.0)

        held = arenas.arena_for_round(make_round_context(hp_pct=30.0))
        not_held = arenas.arena_for_round(make_round_context(hp_pct=90.0))

        assert held.skill_mana_cost == not_held.skill_mana_cost == 12.0
        assert held.stats[stats.STRIKE_POWER] == 60.0


class TestTwoPoolStats:
    """RFC 0015 A1: the body pool is a live sim stat, and the pour defaults to nothing."""

    def test_arena_skill_mana_cost_defaults_to_zero(self) -> None:
        assert stats.arena_for(None, tier=0).skill_mana_cost == 0.0
        assert stats.arena_for([make_simple()], tier=2, enemy_attributes=ENEMY_BODY).skill_mana_cost == 0.0

    def test_body_max_is_the_body_pool_key(self) -> None:
        assert stats.BODY_MAX == "resource.body.max"
        assert stats.arena_for(None, tier=0).stats[stats.BODY_MAX] == 150.0

    @pytest.mark.parametrize(
        "effect",
        [
            make_simple(target="resource.will.regen", op="add", value=2.0),
            make_chain(),
            make_convert(),
            make_aura(),
        ],
        ids=["will_regen", "chain", "convert", "aura"],
    )
    def test_live_forms_pass_through_the_sim_unapplied(self, effect: Effect) -> None:
        """Proposal D-LIVEFORMS (RFC 0015, not yet in ARCHITECTURE.md): game-applied, unmodeled here."""
        assert stats.apply_effects([effect]) == dict(stats.PLAYER_STATS)

    def test_hp_regen_is_resolved_into_the_block_but_read_by_nothing_else(self) -> None:
        """``resource.hp.regen`` is a block key (``HP_REGEN``), so it resolves, but only that key moves.

        The round loop never reads it, so the fight is unchanged; the verdict-level
        pin is ``test_check_balance``'s D-LIVEFORMS case.
        """
        resolved = stats.apply_effects([make_simple(target="resource.hp.regen", op="add", value=2.0)])

        assert resolved == {**stats.PLAYER_STATS, stats.HP_REGEN: 2.0}
