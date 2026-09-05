"""Power normalization and the scale-toward-neutral budget resolution (D-BUDGET)."""

from __future__ import annotations

import importlib
import math

import pytest

from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.skills import budget, clamps
from isekai_oracle.tests.helpers.effects import make_aura, make_chain, make_convert, make_simple

DEFAULT_BUDGET = 1.0


def test_normalize_mul() -> None:
    effect = make_simple(target="verb.strike.power", op="mul", value=2.0)

    assert budget.normalize_effect(effect) == pytest.approx(abs(math.log(2.0)))


def test_normalize_add() -> None:
    effect = make_simple(target="verb.strike.power", op="add", value=6.0)
    low, high = clamps.CLAMPS["verb.strike.power"].add

    assert budget.normalize_effect(effect) == pytest.approx(abs(6.0 / (high - low)) * 2.0)


@pytest.mark.parametrize("path", ["verb.dodge.window_ms", "verb.parry.window_ms"])
def test_weight_override_dodge_and_parry_window_ms(path: str) -> None:
    weighted = budget.normalize_effect(make_simple(target=path, op="add", value=100.0))
    plain = budget.normalize_effect(make_simple(target="verb.strike.window_ms", op="add", value=100.0))

    assert weighted == pytest.approx(plain * 1.5)


def test_when_present_discount() -> None:
    condition = {"field": "hp_pct", "op": "lt", "value": 30}
    conditional = make_simple(target="verb.strike.power", op="mul", value=2.0, when=condition)
    unconditional = make_simple(target="verb.strike.power", op="mul", value=2.0)

    assert budget.normalize_effect(conditional) == pytest.approx(budget.normalize_effect(unconditional) * 0.6)


@pytest.mark.parametrize("duration", ["while", 2500], ids=["while", "timed"])
def test_duration_discount(duration: str | int) -> None:
    timed = make_simple(target="verb.strike.power", op="mul", value=2.0, duration=duration)
    instant = make_simple(target="verb.strike.power", op="mul", value=2.0, duration="instant")

    assert budget.normalize_effect(timed) == pytest.approx(budget.normalize_effect(instant) * 0.8)


@pytest.mark.parametrize("window_ms", [100, 600, 1500])
def test_chain_scalar_depends_on_window_ms(window_ms: int) -> None:
    effect = make_chain(window_ms=window_ms)

    assert budget.normalize_effect(effect) == pytest.approx(0.4 + 0.8 * (window_ms / 1500))


def test_chain_scalar_at_the_window_bounds() -> None:
    assert budget.normalize_effect(make_chain(window_ms=100)) == pytest.approx(0.4533333, abs=1e-6)
    assert budget.normalize_effect(make_chain(window_ms=1500)) == pytest.approx(1.2)


@pytest.mark.parametrize("ratio", [0.1, 0.35, 0.75])
def test_convert_scalar(ratio: float) -> None:
    assert budget.normalize_effect(make_convert(ratio=ratio)) == pytest.approx(ratio * 2.0)


def test_aura_scalar() -> None:
    effect = make_aura(radius=200.0, disposition_delta=-0.4)

    assert budget.normalize_effect(effect) == pytest.approx(200.0 / 100 + 0.4 / 10)


def test_aura_scalar_is_discounted_when_conditional() -> None:
    condition = {"field": "telegraph_tier", "op": "ge", "value": 2}
    conditional = make_aura(radius=200.0, disposition_delta=-0.4, when=condition)
    unconditional = make_aura(radius=200.0, disposition_delta=-0.4)

    assert budget.normalize_effect(conditional) == pytest.approx(budget.normalize_effect(unconditional) * 0.6)


@pytest.mark.parametrize("tier", [0, 1, 2, 3])
@pytest.mark.parametrize("depth", [0, 1, 2, 5])
def test_compute_budget_formula(tier: int, depth: int) -> None:
    assert budget.compute_budget(tier, depth) == pytest.approx(1.0 + 0.5 * tier + 0.25 * depth)


def test_resolve_budget_under_budget_is_unscaled() -> None:
    effects = [make_simple(target="verb.strike.power", op="mul", value=1.2)]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    assert resolution.scaled_by == 1.0
    assert resolution.unreachable is False
    assert resolution.effects == effects
    assert resolution.power_total == pytest.approx(abs(math.log(1.2)))


def test_resolve_budget_bisects_when_over_but_reachable() -> None:
    effects = [
        make_simple(target="verb.strike.power", op="mul", value=2.4),
        make_simple(target="verb.block.cost", op="add", value=10.0),
    ]
    assert budget.power_total(effects) > DEFAULT_BUDGET

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    assert resolution.unreachable is False
    assert 0.0 < resolution.scaled_by < 1.0
    assert resolution.power_total <= DEFAULT_BUDGET
    assert budget.power_total(resolution.effects) == pytest.approx(resolution.power_total)


def test_resolve_budget_unreachable_when_floor_exceeds_budget() -> None:
    effects = [
        make_chain(**{"from": "dodge", "to": "strike"}, window_ms=1500),
        make_chain(**{"from": "strike", "to": "block"}, window_ms=1500),
        make_chain(**{"from": "block", "to": "parry"}, window_ms=1500),
    ]
    floor_total = budget.power_total([budget._at_neutral(effect) for effect in effects])
    assert floor_total > DEFAULT_BUDGET

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    assert resolution.unreachable is True
    assert resolution.scaled_by == 0.0
    assert resolution.power_total == pytest.approx(floor_total)


def test_resolve_budget_pins_effect_that_crosses_neutral() -> None:
    """An aura below its radius floor cannot give power back; it is pinned at neutral."""
    scalable = make_simple(target="verb.strike.power", op="mul", value=3.0)
    below_floor = make_aura(radius=20.0, disposition_delta=0.0)
    effects: list[Effect] = [scalable, below_floor]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    pinned = resolution.effects[1]
    assert isinstance(pinned, AuraEffect)
    assert pinned.radius == clamps.AURA_RADIUS_CLAMP[0]

    resolved = resolution.effects[0]
    assert isinstance(resolved, SimpleEffect)
    assert 1.0 < resolved.value < 3.0
    assert resolution.power_total <= DEFAULT_BUDGET
    assert resolution.unreachable is False


CROSSING_CASES: list[tuple[Effect, bool]] = [
    (make_chain(window_ms=50), True),
    (make_chain(window_ms=600), False),
    (make_convert(ratio=0.05), True),
    (make_convert(ratio=0.35), False),
    (make_aura(radius=20.0), True),
    (make_aura(radius=120.0), False),
    (make_simple(target="verb.strike.power", op="mul", value=0.5), False),
    (make_simple(target="verb.block.cost", op="add", value=-9.0), False),
]


@pytest.mark.parametrize(("effect", "crosses"), CROSSING_CASES)
def test_crosses_neutral_detects_the_weak_side_of_neutral(effect: Effect, crosses: bool) -> None:
    assert budget._crosses_neutral(effect) is crosses


@pytest.mark.parametrize(
    ("weak", "neutral_field", "expected"),
    [
        (make_chain(window_ms=50), "window_ms", 100),
        (make_convert(ratio=0.05), "ratio", 0.1),
    ],
    ids=["chain", "convert"],
)
def test_compositional_effects_below_their_floor_are_pinned(weak: Effect, neutral_field: str, expected: float) -> None:
    effects: list[Effect] = [make_simple(target="verb.strike.power", op="mul", value=3.0), weak]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    assert resolution.unreachable is False
    assert getattr(resolution.effects[1], neutral_field) == pytest.approx(expected)
    assert resolution.power_total <= DEFAULT_BUDGET


def test_two_pinned_compositional_effects_alongside_a_scalable_one() -> None:
    chain = make_chain(window_ms=50)
    convert = make_convert(ratio=0.05)
    scalable = make_simple(target="verb.strike.power", op="mul", value=3.0)
    effects: list[Effect] = [chain, convert, scalable]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

    pinned_chain, pinned_convert, resolved_scalable = resolution.effects
    assert isinstance(pinned_chain, ChainEffect)
    assert isinstance(pinned_convert, ConvertEffect)
    assert isinstance(resolved_scalable, SimpleEffect)
    assert pinned_chain.window_ms == clamps.CHAIN_WINDOW_MS_CLAMP[0]
    assert pinned_convert.ratio == pytest.approx(clamps.CONVERT_RATIO_CLAMP[0])
    assert 1.0 < resolved_scalable.value < 3.0
    assert resolution.power_total <= DEFAULT_BUDGET
    assert resolution.unreachable is False


def test_aura_only_at_neutral_fits_default_budget() -> None:
    neutral = budget._at_neutral(make_aura(radius=250.0, disposition_delta=0.4))

    assert budget.normalize_effect(neutral) == pytest.approx(64 / 100)
    assert budget.normalize_effect(neutral) <= budget.compute_budget(0, 0)


def test_scaling_preserves_ratios() -> None:
    mul = make_simple(target="verb.strike.power", op="mul", value=2.4)
    add = make_simple(target="verb.block.cost", op="add", value=10.0)

    resolution = budget.resolve_budget([mul, add], DEFAULT_BUDGET)
    factor = resolution.scaled_by

    scaled_mul, scaled_add = resolution.effects
    assert isinstance(scaled_mul, SimpleEffect)
    assert isinstance(scaled_add, SimpleEffect)
    assert (scaled_mul.value - 1.0) / (2.4 - 1.0) == pytest.approx(factor)
    assert (scaled_add.value - 0.0) / (10.0 - 0.0) == pytest.approx(factor)


def test_at_neutral_reproduces_the_least_powerful_legal_form() -> None:
    chain = budget._at_neutral(make_chain(window_ms=1200))
    convert = budget._at_neutral(make_convert(ratio=0.7))
    aura = budget._at_neutral(make_aura(radius=300.0, disposition_delta=0.5))
    mul = budget._at_neutral(make_simple(target="verb.strike.power", op="mul", value=2.4))
    add = budget._at_neutral(make_simple(target="verb.block.cost", op="add", value=10.0))

    assert isinstance(chain, ChainEffect)
    assert isinstance(convert, ConvertEffect)
    assert isinstance(aura, AuraEffect)
    assert isinstance(mul, SimpleEffect)
    assert isinstance(add, SimpleEffect)
    assert chain.window_ms == clamps.CHAIN_WINDOW_MS_CLAMP[0]
    assert convert.ratio == pytest.approx(clamps.CONVERT_RATIO_CLAMP[0])
    assert aura.radius == pytest.approx(clamps.AURA_RADIUS_CLAMP[0])
    # 0.0 is the clamp-bounded value nearest zero, not the clamp midpoint --
    # they coincide here only because AURA_DISPOSITION_DELTA_CLAMP is symmetric.
    assert aura.disposition_delta == pytest.approx(0.0)
    assert mul.value == pytest.approx(1.0)
    assert add.value == pytest.approx(0.0)


def test_neutral_aura_disposition_delta_is_nearest_zero_not_midpoint() -> None:
    # AURA_DISPOSITION_DELTA_CLAMP is symmetric, so nearest-zero and midpoint
    # derivations coincide at 0.0 and no test against the real clamp can tell
    # them apart. Patch the clamp to an asymmetric range and reload budget.py
    # so its NEUTRAL_AURA_DISPOSITION_DELTA is recomputed by the real
    # production expression against that range: nearest-zero clamps 0.0 into
    # range at -0.1, while midpoint would average the bounds to -0.3.
    original_clamp = clamps.AURA_DISPOSITION_DELTA_CLAMP
    clamps.AURA_DISPOSITION_DELTA_CLAMP = (-0.5, -0.1)
    try:
        importlib.reload(budget)
        assert pytest.approx(-0.1) == budget.NEUTRAL_AURA_DISPOSITION_DELTA
    finally:
        clamps.AURA_DISPOSITION_DELTA_CLAMP = original_clamp
        importlib.reload(budget)


def test_non_positive_multiplier_is_priced_as_unaffordable() -> None:
    assert budget.normalize_effect(make_simple(target="verb.strike.power", op="mul", value=0.0)) == math.inf
