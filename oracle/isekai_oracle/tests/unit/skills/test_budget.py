"""Power normalization and the scale-toward-neutral budget resolution (D-BUDGET)."""

from __future__ import annotations

import importlib
import math
from collections.abc import Callable
from typing import cast

import pytest

from isekai_oracle.contract import common
from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.skills import budget, clamps, proficiency
from isekai_oracle.tests.helpers.effects import (
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    typed_and_untyped,
)

DEFAULT_BUDGET = 1.0


def test_normalize_mul() -> None:
    effect = make_simple(target="verb.strike.power", op="mul", value=2.0)

    assert budget.normalize_effect(effect) == pytest.approx(abs(math.log(2.0)))


def test_normalize_add() -> None:
    effect = make_simple(target="verb.strike.power", op="add", value=6.0)
    low, high = clamps.CLAMPS["verb.strike.power"].add

    assert budget.normalize_effect(effect) == pytest.approx(abs(6.0 / (high - low)) * 2.0)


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
        make_simple(target="verb.block.cost", op="add", value=-10.0),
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
    (make_shape(), False),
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
    add = make_simple(target="verb.block.cost", op="add", value=-10.0)

    resolution = budget.resolve_budget([mul, add], DEFAULT_BUDGET)
    factor = resolution.scaled_by

    scaled_mul, scaled_add = resolution.effects
    assert isinstance(scaled_mul, SimpleEffect)
    assert isinstance(scaled_add, SimpleEffect)
    assert (scaled_mul.value - 1.0) / (2.4 - 1.0) == pytest.approx(factor)
    assert (scaled_add.value - 0.0) / (-10.0 - 0.0) == pytest.approx(factor)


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


class TestGoodDirectionTable:
    """RFC 0012 proposal D-NET: which way along each target is the buff."""

    def test_covers_exactly_the_clamped_targets_and_the_target_enum(self) -> None:
        assert set(budget.GOOD_DIRECTION) == set(clamps.CLAMPS) == common.TARGET_PATHS
        assert len(budget.GOOD_DIRECTION) == 63

    def test_every_direction_is_one_way_or_the_other(self) -> None:
        assert set(budget.GOOD_DIRECTION.values()) == {-1, 1}

    @pytest.mark.parametrize("verb", list(common.Verb))
    def test_a_verb_is_cheaper_and_faster_when_lowered_and_stronger_and_longer_when_raised(
        self, verb: common.Verb
    ) -> None:
        assert budget.GOOD_DIRECTION[f"verb.{verb}.cost"] == -1
        assert budget.GOOD_DIRECTION[f"verb.{verb}.cooldown_turns"] == -1
        assert budget.GOOD_DIRECTION[f"verb.{verb}.power"] == 1
        assert budget.GOOD_DIRECTION[f"verb.{verb}.range"] == 1

    def test_every_resource_stat_is_a_buff_when_raised(self) -> None:
        paths = [
            f"resource.{resource}.{stat}"
            for resource, stats in common.RESOURCE_STATS_BY_RESOURCE.items()
            for stat in stats
        ]

        assert len(paths) == 5
        assert {budget.GOOD_DIRECTION[path] for path in paths} == {1}

    def test_every_attribute_is_a_buff_when_raised(self) -> None:
        assert {budget.GOOD_DIRECTION[f"attr.{attribute}"] for attribute in common.ATTRIBUTES} == {1}


DRAWBACK_CASES: list[tuple[Effect, bool]] = [
    (make_simple(target="verb.block.cost", op="add", value=1.0), True),
    (make_simple(target="verb.block.cost", op="add", value=-1.0), False),
    (make_simple(target="verb.block.cost", op="mul", value=1.2), True),
    (make_simple(target="verb.block.cost", op="mul", value=0.9), False),
    (make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0), True),
    (make_simple(target="verb.dodge.cooldown_turns", op="mul", value=0.8), False),
    (make_simple(target="verb.strike.power", op="mul", value=0.7), True),
    (make_simple(target="verb.strike.power", op="add", value=-2.0), True),
    (make_simple(target="verb.strike.power", op="mul", value=1.1), False),
    (make_simple(target="verb.strike.range", op="add", value=-5.0), True),
    (make_simple(target="attr.str", op="add", value=-2.0), True),
    (make_simple(target="attr.str", op="add", value=2.0), False),
    (make_simple(target="resource.hp.max", op="add", value=-10.0), True),
    (make_simple(target="resource.hp.regen", op="mul", value=0.5), True),
    (make_simple(target="verb.strike.power", op="mul", value=1.0), False),
    (make_simple(target="verb.block.cost", op="mul", value=1.0), False),
    (make_simple(target="verb.block.cost", op="add", value=0.0), False),
    (make_simple(target="verb.strike.power", op="set", value=0.0), False),
    (make_simple(target="verb.block.cost", op="set", value=12.0), False),
    (make_chain(window_ms=1500), False),
    (make_convert(ratio=0.7), False),
    (make_aura(radius=300.0, disposition_delta=-0.5), False),
    (make_aura(radius=300.0, disposition_delta=0.5), False),
]


class TestIsDrawback:
    @pytest.mark.parametrize(("effect", "expected"), DRAWBACK_CASES)
    def test_a_simple_effect_is_a_drawback_only_when_it_moves_a_target_the_bad_way(
        self, effect: Effect, expected: bool
    ) -> None:
        assert budget.is_drawback(effect) is expected

    def test_a_non_positive_multiplier_is_not_a_drawback_and_stays_unaffordable(self) -> None:
        """Netting it would carry the price to negative infinity; it must stay on the spend side."""
        for target in ("verb.block.cost", "verb.strike.power"):
            effect = make_simple(target=target, op="mul", value=0.0)

            assert budget.is_drawback(effect) is False
            assert budget.normalize_effect(effect) == math.inf

        assert budget.power_total([make_simple(target="verb.block.cost", op="mul", value=0.0)]) == math.inf

    def test_a_target_outside_the_table_is_an_error_not_a_silent_buff(self) -> None:
        effect = SimpleEffect.model_construct(target="verb.strike.reach", op=common.EffectOp.ADD, value=1.0)

        with pytest.raises(KeyError):
            budget.is_drawback(effect)


class TestNetting:
    """Acceptance: a drawback pays back the buff it rides with, never below zero."""

    def test_a_small_drawback_lowers_the_price_of_the_buff_it_rides_with(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)

        netted = budget.power_total([buff, drawback])

        assert 0.0 <= netted < budget.power_total([buff])
        assert netted == pytest.approx(budget.normalize_effect(buff) - budget.normalize_effect(drawback))

    def test_the_order_of_the_effects_does_not_change_the_price(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)

        assert budget.power_total([drawback, buff]) == budget.power_total([buff, drawback])

    def test_a_large_drawback_floors_the_total_at_exactly_zero(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=1.1)
        drawback = make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)
        assert budget.normalize_effect(drawback) > budget.normalize_effect(buff)

        assert budget.power_total([buff, drawback]) == 0.0

    def test_a_skill_of_only_drawbacks_prices_zero(self) -> None:
        drawbacks: list[Effect] = [
            make_simple(target="verb.block.cost", op="add", value=5.0),
            make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0),
            make_simple(target="attr.str", op="add", value=-2.0),
        ]

        assert budget.power_total(drawbacks) == 0.0

    def test_no_effects_price_zero(self) -> None:
        assert budget.power_total([]) == 0

    @pytest.mark.parametrize(
        "variant",
        [
            {"duration": "while"},
            {"duration": 2500},
            {"when": {"field": "hp_pct", "op": "lt", "value": 30}},
            {"duration": "while", "when": {"field": "hp_pct", "op": "lt", "value": 30}},
        ],
        ids=["while", "timed", "conditional", "while-conditional"],
    )
    def test_a_timed_or_conditional_drawback_credits_exactly_what_it_would_have_cost(
        self, variant: dict[str, object]
    ) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=9.0, **variant)
        credit = budget.normalize_effect(drawback)
        assert 0.0 < credit < budget.normalize_effect(make_simple(target="verb.block.cost", op="add", value=9.0))

        assert budget.power_total([buff, drawback]) == pytest.approx(budget.normalize_effect(buff) - credit)

    def test_a_drawbacks_own_price_stays_a_positive_magnitude(self) -> None:
        drawback = make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)

        assert budget.normalize_effect(drawback) == pytest.approx(1.0)


class TestResolveWithDrawback:
    """Acceptance: an overrun scales the buff side only and never weakens a drawback."""

    def test_an_overrun_scales_the_buffs_and_leaves_the_drawback_authored(self) -> None:
        power = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=6.0)
        reach = make_simple(target="verb.parry.power", op="add", value=8.0)
        effects: list[Effect] = [power, drawback, reach]
        assert budget.power_total(effects) > DEFAULT_BUDGET

        resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

        scaled_power, kept, scaled_reach = resolution.effects
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert budget.power_total(resolution.effects) == pytest.approx(resolution.power_total)
        assert kept == drawback
        assert kept is drawback
        assert isinstance(scaled_power, SimpleEffect)
        assert isinstance(scaled_reach, SimpleEffect)
        assert 1.0 < scaled_power.value < 2.4
        assert 0.0 < scaled_reach.value < 8.0

    def test_a_drawback_lets_the_buffs_keep_more_than_they_would_alone(self) -> None:
        power = make_simple(target="verb.strike.power", op="mul", value=2.4)
        reach = make_simple(target="verb.parry.power", op="add", value=8.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=6.0)

        alone = budget.resolve_budget([power, reach], DEFAULT_BUDGET)
        offset = budget.resolve_budget([power, reach, drawback], DEFAULT_BUDGET)

        assert 0.0 < alone.scaled_by < offset.scaled_by < 1.0

    def test_the_drawback_is_unchanged_when_the_budget_scales_the_buffs_nearly_to_neutral(self) -> None:
        power = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=1.0)

        resolution = budget.resolve_budget([power, drawback], 0.0)

        scaled_power, kept = resolution.effects
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 0.1
        assert resolution.power_total <= 0.0
        assert kept is drawback
        assert isinstance(scaled_power, SimpleEffect)
        assert 1.0 < scaled_power.value < 1.1

    def test_a_skill_of_only_drawbacks_is_within_budget_and_untouched(self) -> None:
        effects: list[Effect] = [
            make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0),
            make_simple(target="verb.block.cost", op="add", value=3.0),
        ]

        resolution = budget.resolve_budget(effects, 0.1)

        assert resolution.scaled_by == 1.0
        assert resolution.power_total == 0.0
        assert resolution.unreachable is False
        assert resolution.effects == effects

    def test_a_credit_makes_reachable_a_skill_whose_buffs_alone_are_unreachable(self) -> None:
        chains: list[Effect] = [
            make_chain(**{"from": "dodge", "to": "strike"}, window_ms=1500),
            make_chain(**{"from": "strike", "to": "block"}, window_ms=1500),
            make_chain(**{"from": "block", "to": "parry"}, window_ms=1500),
        ]
        drawback = make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)
        assert budget.resolve_budget(chains, DEFAULT_BUDGET).unreachable is True

        resolution = budget.resolve_budget([*chains, drawback], DEFAULT_BUDGET)

        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert resolution.effects[-1] is drawback
        for chain in resolution.effects[:-1]:
            assert isinstance(chain, ChainEffect)
            assert clamps.CHAIN_WINDOW_MS_CLAMP[0] < chain.window_ms < 1500

    def test_a_drawback_beside_a_pinned_crossing_effect(self) -> None:
        below_floor = make_chain(window_ms=50)
        buff = make_simple(target="verb.strike.power", op="mul", value=3.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)
        effects: list[Effect] = [below_floor, buff, drawback]
        assert budget.power_total(effects) > DEFAULT_BUDGET

        resolution = budget.resolve_budget(effects, DEFAULT_BUDGET)

        pinned, scaled_buff, kept = resolution.effects
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert isinstance(pinned, ChainEffect)
        assert pinned.window_ms == clamps.CHAIN_WINDOW_MS_CLAMP[0]
        assert isinstance(scaled_buff, SimpleEffect)
        assert 1.0 < scaled_buff.value < 3.0
        assert kept is drawback

    def test_a_skill_still_unreachable_with_its_credit_keeps_the_drawback_in_the_floor(self) -> None:
        chains: list[Effect] = [
            make_chain(**{"from": "dodge", "to": "strike"}, window_ms=1500),
            make_chain(**{"from": "strike", "to": "block"}, window_ms=1500),
            make_chain(**{"from": "block", "to": "parry"}, window_ms=1500),
        ]
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)
        floor_total = budget.power_total([budget._at_neutral(chain) for chain in chains]) - budget.normalize_effect(
            drawback
        )
        assert floor_total > DEFAULT_BUDGET

        resolution = budget.resolve_budget([*chains, drawback], DEFAULT_BUDGET)

        assert resolution.unreachable is True
        assert resolution.scaled_by == 0.0
        assert resolution.power_total == pytest.approx(floor_total)
        assert resolution.effects[-1] is drawback
        assert [chain.window_ms for chain in resolution.effects[:-1] if isinstance(chain, ChainEffect)] == [
            clamps.CHAIN_WINDOW_MS_CLAMP[0]
        ] * 3


class TestTheShapePlaceholderPrice:
    """A shape is priced ``inf``, fail-closed, until A7 (#695) replaces price, clamps and goldens together.

    It has no neutral and no direction, so it is never scaled, never a
    drawback, and a skill carrying one is unreachable at every budget: it can
    never be granted. That knowingly breaks ``skills/proficiency.py``'s
    "neutral is the least powerful legal value for every form" until A7.
    """

    def test_a_shape_is_priced_unaffordable(self) -> None:
        assert budget.normalize_effect(make_shape()) == math.inf

    @pytest.mark.parametrize("factor", [0.0, 0.25, 0.5, 1.0])
    def test_a_shape_is_never_scaled(self, factor: float) -> None:
        """``model_copy(update=...)`` does not validate; an aura tail would silently attach ``disposition_delta``."""
        shape = make_shape()

        scaled = budget.scale_toward_neutral(shape, factor)

        assert scaled == shape
        assert scaled.model_dump() == shape.model_dump()

    def test_a_shape_is_not_a_drawback(self) -> None:
        assert budget.is_drawback(make_shape()) is False

    @pytest.mark.parametrize("allowance", [0.1, 1.0, 3.5, 1000.0])
    def test_a_skill_carrying_a_shape_is_unreachable_at_every_budget(self, allowance: float) -> None:
        effects: list[Effect] = [make_simple(target="verb.strike.power", op="mul", value=1.05), make_shape()]

        resolution = budget.resolve_budget(effects, allowance)

        assert resolution.unreachable is True
        assert resolution.power_total == math.inf
        assert resolution.effects[1] == make_shape()

    @pytest.mark.parametrize("level", [0.0, 50.0, 100.0])
    def test_proficiency_leaves_a_shape_at_its_authored_strength(self, level: float) -> None:
        """The recorded invariant break: a shape has no neutral to scale toward."""
        assert proficiency.scale_by_proficiency([make_shape()], level) == [make_shape()]


@pytest.mark.parametrize(
    "function",
    [budget.normalize_effect, lambda effect: budget.scale_toward_neutral(effect, 0.5), budget._crosses_neutral],
    ids=["normalize_effect", "scale_toward_neutral", "_crosses_neutral"],
)
def test_an_effect_outside_the_union_raises(function: Callable[[Effect], object]) -> None:
    """Each form is matched explicitly; nothing falls through to the aura arithmetic."""
    with pytest.raises(TypeError, match="unhandled effect form object"):
        function(cast("Effect", object()))


class TestATypedEffectIsPricedAsItsUntypedTwin:
    """RFC 0012 A3 (Q2): the budget reads value, op, target, duration and when; never the type."""

    @pytest.mark.parametrize(
        "overrides",
        [
            {"target": "verb.strike.power", "op": "mul", "value": 1.4},
            {"target": "verb.strike.power", "op": "add", "value": -3.0},
            {
                "target": "verb.dodge.cost",
                "op": "add",
                "value": -2.0,
                "when": {"field": "hp_pct", "op": "lt", "value": 30},
            },
        ],
        ids=["buff", "drawback", "conditional"],
    )
    def test_price_and_drawback_are_equal(self, overrides: dict[str, object]) -> None:
        typed, untyped = typed_and_untyped("heat", **overrides)

        assert budget.normalize_effect(typed) == budget.normalize_effect(untyped)
        assert budget.is_drawback(typed) is budget.is_drawback(untyped)
        assert budget.power_total([typed]) == budget.power_total([untyped])

    def test_scaling_toward_neutral_keeps_the_type(self) -> None:
        typed, untyped = typed_and_untyped("chill", target="verb.strike.power", op="mul", value=2.0)

        scaled = budget.scale_toward_neutral(typed, 0.5)
        scaled_twin = budget.scale_toward_neutral(untyped, 0.5)

        assert isinstance(scaled, SimpleEffect)
        assert isinstance(scaled_twin, SimpleEffect)
        assert scaled.damage_type == "chill"
        assert scaled.value == scaled_twin.value
