"""Every legal target path carries a clamp, and ``set`` carries none (D-BUDGET, D-GEN)."""

from __future__ import annotations

from typing import cast

import pytest

from isekai_oracle.contract import common
from isekai_oracle.contract.common import EffectOp
from isekai_oracle.contract.effect import Effect
from isekai_oracle.skills import clamps
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_shape, make_simple

VERB_PARAM_CASES: list[tuple[str, tuple[float, float], tuple[float, float]]] = [
    ("cost", (0.4, 1.5), (-15.0, 15.0)),
    ("range", (0.6, 2.0), (-40.0, 120.0)),
    ("cooldown_turns", (0.3, 1.5), (-1.0, 1.0)),
    ("power", (0.5, 2.5), (-8.0, 12.0)),
]

RESOURCE_STAT_CLAMP_BY_STAT: dict[str, tuple[tuple[float, float], tuple[float, float]]] = {
    "max": ((0.8, 1.6), (-20.0, 40.0)),
    "regen": ((0.5, 2.0), (-5.0, 10.0)),
}

RESOURCE_STAT_CASES: list[tuple[str, str]] = [
    (resource, stat) for resource, stats in common.RESOURCE_STATS_BY_RESOURCE.items() for stat in stats
]


def test_every_target_path_has_a_clamp() -> None:
    assert set(clamps.CLAMPS) == common.TARGET_PATHS


@pytest.mark.parametrize("verb", list(common.Verb), ids=lambda verb: verb.value)
@pytest.mark.parametrize("case", VERB_PARAM_CASES, ids=lambda case: case[0])
def test_verb_param_clamps(case: tuple[str, tuple[float, float], tuple[float, float]], verb: common.Verb) -> None:
    param, expected_mul, expected_add = case
    clamp = clamps.CLAMPS[f"verb.{verb}.{param}"]

    assert clamp.mul == expected_mul
    assert clamp.add == expected_add


@pytest.mark.parametrize("case", RESOURCE_STAT_CASES, ids=lambda case: f"{case[0]}.{case[1]}")
def test_resource_stat_clamps(case: tuple[str, str]) -> None:
    resource, stat = case
    expected_mul, expected_add = RESOURCE_STAT_CLAMP_BY_STAT[stat]
    clamp = clamps.CLAMPS[f"resource.{resource}.{stat}"]

    assert clamp.mul == expected_mul
    assert clamp.add == expected_add


def test_mana_has_no_regen_leg() -> None:
    """D-MANA: mana is restored by meditating, not by waiting, so no skill may move its regen."""
    assert "resource.mana.regen" not in common.TARGET_PATHS
    assert "resource.mana.regen" not in clamps.CLAMPS


@pytest.mark.parametrize("attribute", common.ATTRIBUTES)
def test_attribute_clamps_forbid_mul(attribute: str) -> None:
    clamp = clamps.CLAMPS[f"attr.{attribute}"]

    assert clamp.mul is None
    assert clamp.add == (-5.0, 10.0)


@pytest.mark.parametrize("path", sorted(common.TARGET_PATHS))
def test_set_op_is_rejected_for_every_path(path: str) -> None:
    effect = make_simple(target=path, op="set", value=1.0)

    assert effect.op is EffectOp.SET
    assert clamps.allowed_range(path, effect.op) is None
    assert clamps.violation(effect) is not None


def test_unknown_target_path_has_no_allowed_range() -> None:
    assert clamps.allowed_range("verb.dodge.iframes", EffectOp.ADD) is None


def test_compositional_clamps_are_defined() -> None:
    assert clamps.CHAIN_WINDOW_MS_CLAMP == (100, 1500)
    assert clamps.CONVERT_RATIO_CLAMP == (0.1, 0.75)
    assert clamps.AURA_RADIUS_CLAMP == (64.0, 320.0)
    assert clamps.AURA_DISPOSITION_DELTA_CLAMP == (-0.5, 0.5)


@pytest.mark.parametrize(
    "value",
    [0.4, 1.5],
    ids=["at-min", "at-max"],
)
def test_clamp_bounds_are_inclusive(value: float) -> None:
    assert clamps.violation(make_simple(target="verb.dodge.cost", op="mul", value=value)) is None


def test_value_outside_the_clamp_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.dodge.cost", op="mul", value=1.6)) is not None


@pytest.mark.parametrize(
    "value",
    [-1.0, 1.0],
    ids=["at-min", "at-max"],
)
def test_cooldown_turns_add_clamp_bounds_are_inclusive(value: float) -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=value)) is None


def test_cooldown_turns_add_delta_below_the_lower_bound_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=-1.1)) is not None


def test_cooldown_turns_add_delta_above_the_upper_bound_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="verb.strike.cooldown_turns", op="add", value=1.1)) is not None


def test_mul_on_an_attribute_is_a_violation() -> None:
    assert clamps.violation(make_simple(target="attr.dex", op="mul", value=1.02)) is not None


@pytest.mark.parametrize(
    ("effect", "legal"),
    [
        (make_chain(window_ms=600), True),
        (make_chain(window_ms=50), False),
        (make_chain(window_ms=2000), False),
        (make_chain(**{"from": "strike", "to": "strike"}), False),
        (make_chain(**{"from": "strike", "to": "dodge"}), False),
        (make_convert(ratio=0.35), True),
        (make_convert(ratio=0.05), False),
        (make_convert(ratio=0.9), False),
        (make_convert(**{"from": "hp", "to": "hp"}), False),
        (make_aura(radius=120.0, disposition_delta=0.2), True),
        (make_aura(radius=20.0), False),
        (make_aura(radius=400.0), False),
        (make_aura(disposition_delta=-12.0), False),
    ],
    ids=[
        "chain-legal",
        "chain-window-too-short",
        "chain-window-too-long",
        "chain-same-verb",
        "chain-into-dodge",
        "convert-legal",
        "convert-ratio-too-small",
        "convert-ratio-too-large",
        "convert-same-pool",
        "aura-legal",
        "aura-radius-too-small",
        "aura-radius-too-large",
        "aura-disposition-too-large",
    ],
)
def test_compositional_effect_violations(effect: Effect, legal: bool) -> None:
    assert (clamps.violation(effect) is None) is legal


@pytest.mark.parametrize(
    "overrides",
    [
        {},
        {"radius": 1, "intensity": 1, "duration_ticks": 700},
        {"radius": 12, "intensity": 100, "duration_ticks": 14000},
    ],
    ids=["inside", "lower-bounds", "upper-bounds"],
)
def test_a_shape_has_no_clamp_violation_until_a7(overrides: dict[str, int]) -> None:
    """The contract bounds already hold on the model; A7 (#695) adds the subset clamps with the price."""
    assert clamps.violation(make_shape(**overrides)) is None


def test_an_effect_outside_the_union_raises() -> None:
    """Each form is matched explicitly; nothing falls through to the aura check."""
    with pytest.raises(TypeError, match="unhandled effect form object"):
        clamps.violation(cast("Effect", object()))


class TestDisabledDamageTypes:
    """RFC 0012 A3: the contract's five types, minus the two reserved for healing and necromancy."""

    def test_dark_and_light_are_disabled(self) -> None:
        assert frozenset({common.DamageType.DARK, common.DamageType.LIGHT}) == clamps.DISABLED_DAMAGE_TYPES

    def test_the_enabled_complement_is_heat_chill_shock_in_contract_order(self) -> None:
        enabled = tuple(member for member in common.DamageType if member not in clamps.DISABLED_DAMAGE_TYPES)

        assert enabled == (common.DamageType.HEAT, common.DamageType.CHILL, common.DamageType.SHOCK)
        assert not set(enabled) & clamps.DISABLED_DAMAGE_TYPES
        assert set(enabled) | clamps.DISABLED_DAMAGE_TYPES == set(common.DamageType)
