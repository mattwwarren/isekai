"""Power normalization and the scale-toward-neutral budget resolution (D-BUDGET)."""

from __future__ import annotations

import importlib
import inspect
import math
from collections.abc import Callable
from typing import Any, cast

import pytest

from isekai_oracle.balance import check
from isekai_oracle.contract import common
from isekai_oracle.contract.common import Condition, Verb
from isekai_oracle.contract.effect import (
    AuraEffect,
    ChainEffect,
    ConvertEffect,
    Effect,
    ShapeEffect,
    SimpleEffect,
)
from isekai_oracle.contract.skill import Skill
from isekai_oracle.domain.skill_progress import effect_scale_for_proficiency
from isekai_oracle.skills import budget, clamps, proficiency
from isekai_oracle.tests.helpers.effects import (
    SHAPE_AT_CLAMP_MAX,
    SHAPE_AT_CLAMP_MIN,
    bare_shape_price,
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    make_skill_doc,
    typed_and_untyped,
)
from isekai_oracle.tests.helpers.sim_history import condition, make_round_context, patch_history

DEFAULT_BUDGET = 1.0

FRESH = make_round_context()
LOW_HP = make_round_context(hp_pct=30.0)
DSS = make_round_context(last_verbs=(Verb.DODGE, Verb.STRIKE, Verb.STRIKE))

HP_LOW = {"field": "hp_pct", "op": "lt", "value": 40}
TERRAIN_HEAT = {"field": "terrain", "op": "eq", "value": "heat"}
TELEGRAPH_FAST = {"field": "telegraph_tier", "op": "ge", "value": 2}
TARGET_NEUTRAL = {"field": "target_kind", "op": "eq", "value": "neutral"}
NEVER_HELD = {"field": "last_verbs", "op": "in", "value": [["observe", "persuade", "strike"]]}


def _rare_low_hp(monkeypatch: pytest.MonkeyPatch) -> None:
    """``hp_pct lt 40`` holds in one round of ten: measured, priced at the floor."""
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 1, FRESH: 9}, "talker": {FRESH: 10}})


def _common_low_hp(monkeypatch: pytest.MonkeyPatch) -> None:
    """``hp_pct lt 40`` holds in half the rounds: measured, priced at its fraction."""
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 5, FRESH: 5}, "talker": {FRESH: 10}})


def test_normalize_mul() -> None:
    effect = make_simple(target="verb.strike.power", op="mul", value=2.0)

    assert budget.normalize_effect(effect) == pytest.approx(abs(math.log(2.0)))


def test_normalize_add() -> None:
    effect = make_simple(target="verb.strike.power", op="add", value=6.0)
    low, high = clamps.CLAMPS["verb.strike.power"].add

    assert budget.normalize_effect(effect) == pytest.approx(abs(6.0 / (high - low)) * 2.0)


def test_a_measured_condition_is_priced_by_its_hold_fraction(monkeypatch: pytest.MonkeyPatch) -> None:
    """D-NET (ARCHITECTURE.md): the spend factor is ``max(f, HOLD_FRACTION_FLOOR)``."""
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 2, FRESH: 3}})
    conditional = make_simple(target="verb.strike.power", op="mul", value=2.0, when=HP_LOW)
    unconditional = make_simple(target="verb.strike.power", op="mul", value=2.0)
    fraction = check.hold_fraction(condition(HP_LOW), 1)
    assert fraction == pytest.approx(0.4)
    assert fraction > budget.HOLD_FRACTION_FLOOR

    assert budget.normalize_effect(conditional, tier=1) == pytest.approx(
        budget.normalize_effect(unconditional, tier=1) * fraction
    )


def test_an_omitted_tier_prices_a_conditional_as_its_unconditional_twin() -> None:
    """Spend up, credit down: a caller that names no tier cannot price a ``when`` cheap."""
    conditional = make_simple(target="verb.strike.power", op="mul", value=2.0, when=HP_LOW)
    unconditional = make_simple(target="verb.strike.power", op="mul", value=2.0)

    assert budget.normalize_effect(conditional) == budget.normalize_effect(unconditional)
    assert budget.power_total([conditional], tier=None) == budget.normalize_effect(unconditional)


@pytest.mark.parametrize("duration", ["while", {"turns": 4}], ids=["while", "timed"])
def test_duration_discount(duration: str | dict[str, int]) -> None:
    timed = make_simple(target="verb.strike.power", op="mul", value=2.0, duration=duration)
    instant = make_simple(target="verb.strike.power", op="mul", value=2.0, duration="instant")

    assert budget.normalize_effect(timed) == pytest.approx(budget.normalize_effect(instant) * 0.8)


def test_the_turn_count_of_a_duration_is_unpriced() -> None:
    """RFC 0012 A6: one turn and ten price alike, as 100 ms and 2500 ms did."""
    one = make_simple(target="verb.strike.power", op="mul", value=2.0, duration={"turns": 1})
    ten = make_simple(target="verb.strike.power", op="mul", value=2.0, duration={"turns": 10})

    assert budget.normalize_effect(one) == budget.normalize_effect(ten)


def test_an_unhandled_duration_raises_rather_than_pricing_as_timed() -> None:
    """Only an unvalidated copy can carry a bare integer; the discount names it instead of guessing."""
    stale = make_simple().model_copy(update={"duration": 2500})

    with pytest.raises(TypeError, match="unhandled duration 2500"):
        budget.normalize_effect(stale)


@pytest.mark.parametrize(
    ("window_turns", "price"),
    [(1, 0.6666667), (2, 0.9333333), (3, 1.2)],
)
def test_chain_scalar_depends_on_window_turns(window_turns: int, price: float) -> None:
    """RFC 0012 A6: ``0.4 + 0.8 * (turns / 3)`` over the 1..3 clamp."""
    effect = make_chain(window_turns=window_turns)

    assert budget.normalize_effect(effect) == pytest.approx(0.4 + 0.8 * (window_turns / 3))
    assert budget.normalize_effect(effect) == pytest.approx(price, abs=1e-6)


def test_chain_scalar_at_the_window_bounds() -> None:
    assert budget.normalize_effect(make_chain(window_turns=1)) == pytest.approx(0.6666667, abs=1e-6)
    assert budget.normalize_effect(make_chain(window_turns=3)) == pytest.approx(1.2)


@pytest.mark.parametrize("ratio", [0.1, 0.35, 0.75])
def test_convert_scalar(ratio: float) -> None:
    assert budget.normalize_effect(make_convert(ratio=ratio)) == pytest.approx(ratio * 2.0)


def test_aura_scalar() -> None:
    effect = make_aura(radius=200.0, disposition_delta=-0.4)

    assert budget.normalize_effect(effect) == pytest.approx(200.0 / 100 + 0.4 / 10)


def test_an_aura_on_an_unmodeled_field_is_priced_at_full(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 1, FRESH: 1}})
    conditional = make_aura(radius=200.0, disposition_delta=-0.4, when=TELEGRAPH_FAST)
    unconditional = make_aura(radius=200.0, disposition_delta=-0.4)

    assert budget.normalize_effect(conditional, tier=2) == budget.normalize_effect(unconditional, tier=2)


def test_an_aura_on_a_measured_field_is_priced_by_its_hold_fraction(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_history(monkeypatch, {"dodge_strike": {LOW_HP: 1, FRESH: 1}})
    conditional = make_aura(radius=200.0, disposition_delta=-0.4, when=HP_LOW)
    unconditional = make_aura(radius=200.0, disposition_delta=-0.4)

    assert budget.normalize_effect(conditional, tier=2) == pytest.approx(
        budget.normalize_effect(unconditional, tier=2) * 0.5
    )


@pytest.mark.parametrize("tier", [0, 1, 2, 3])
@pytest.mark.parametrize("depth", [0, 1, 2, 5])
def test_compute_budget_formula(tier: int, depth: int) -> None:
    assert budget.compute_budget(tier, depth) == pytest.approx(1.0 + 0.5 * tier + 0.25 * depth)


def test_resolve_budget_under_budget_is_unscaled() -> None:
    effects = [make_simple(target="verb.strike.power", op="mul", value=1.2)]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    assert resolution.scaled_by == 1.0
    assert resolution.unreachable is False
    assert resolution.effects == effects
    assert resolution.power_total == pytest.approx(abs(math.log(1.2)))


def test_resolve_budget_bisects_when_over_but_reachable() -> None:
    effects = [
        make_simple(target="verb.strike.power", op="mul", value=2.4),
        make_simple(target="verb.block.cost", op="add", value=-10.0),
    ]
    assert budget.power_total(effects, tier=None) > DEFAULT_BUDGET

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    assert resolution.unreachable is False
    assert 0.0 < resolution.scaled_by < 1.0
    assert resolution.power_total <= DEFAULT_BUDGET
    assert budget.power_total(resolution.effects, tier=None) == pytest.approx(resolution.power_total)


def test_resolve_budget_unreachable_when_floor_exceeds_budget() -> None:
    effects = [
        make_chain(**{"from": "dodge", "to": "strike"}, window_turns=3),
        make_chain(**{"from": "strike", "to": "block"}, window_turns=3),
        make_chain(**{"from": "block", "to": "parry"}, window_turns=3),
    ]
    floor_total = budget.power_total([budget._at_neutral(effect) for effect in effects], tier=None)
    assert floor_total > DEFAULT_BUDGET

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    assert resolution.unreachable is True
    assert resolution.scaled_by == 0.0
    assert resolution.power_total == pytest.approx(floor_total)


def test_resolve_budget_pins_effect_that_crosses_neutral() -> None:
    """An aura below its radius floor cannot give power back; it is pinned at neutral."""
    scalable = make_simple(target="verb.strike.power", op="mul", value=3.0)
    below_floor = make_aura(radius=20.0, disposition_delta=0.0)
    effects: list[Effect] = [scalable, below_floor]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    pinned = resolution.effects[1]
    assert isinstance(pinned, AuraEffect)
    assert pinned.radius == clamps.AURA_RADIUS_CLAMP[0]

    resolved = resolution.effects[0]
    assert isinstance(resolved, SimpleEffect)
    assert 1.0 < resolved.value < 3.0
    assert resolution.power_total <= DEFAULT_BUDGET
    assert resolution.unreachable is False


def _chain_below_floor() -> ChainEffect:
    """A chain under its 1-turn neutral: the contract refuses 0, so only an unvalidated copy carries it (A6)."""
    return make_chain().model_copy(update={"window_turns": 0})


CROSSING_CASES: list[tuple[Effect, bool]] = [
    (_chain_below_floor(), True),
    (make_chain(window_turns=1), False),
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
        (_chain_below_floor(), "window_turns", 1),
        (make_convert(ratio=0.05), "ratio", 0.1),
    ],
    ids=["chain", "convert"],
)
def test_compositional_effects_below_their_floor_are_pinned(weak: Effect, neutral_field: str, expected: float) -> None:
    effects: list[Effect] = [make_simple(target="verb.strike.power", op="mul", value=3.0), weak]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    assert resolution.unreachable is False
    assert getattr(resolution.effects[1], neutral_field) == pytest.approx(expected)
    assert resolution.power_total <= DEFAULT_BUDGET


def test_two_pinned_compositional_effects_alongside_a_scalable_one() -> None:
    chain = _chain_below_floor()
    convert = make_convert(ratio=0.05)
    scalable = make_simple(target="verb.strike.power", op="mul", value=3.0)
    effects: list[Effect] = [chain, convert, scalable]

    resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

    pinned_chain, pinned_convert, resolved_scalable = resolution.effects
    assert isinstance(pinned_chain, ChainEffect)
    assert isinstance(pinned_convert, ConvertEffect)
    assert isinstance(resolved_scalable, SimpleEffect)
    assert pinned_chain.window_turns == clamps.CHAIN_WINDOW_TURNS_CLAMP[0]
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

    resolution = budget.resolve_budget([mul, add], DEFAULT_BUDGET, tier=None)
    factor = resolution.scaled_by

    scaled_mul, scaled_add = resolution.effects
    assert isinstance(scaled_mul, SimpleEffect)
    assert isinstance(scaled_add, SimpleEffect)
    assert (scaled_mul.value - 1.0) / (2.4 - 1.0) == pytest.approx(factor)
    assert (scaled_add.value - 0.0) / (-10.0 - 0.0) == pytest.approx(factor)


def test_at_neutral_reproduces_the_least_powerful_legal_form() -> None:
    chain = budget._at_neutral(make_chain(window_turns=3))
    convert = budget._at_neutral(make_convert(ratio=0.7))
    aura = budget._at_neutral(make_aura(radius=300.0, disposition_delta=0.5))
    mul = budget._at_neutral(make_simple(target="verb.strike.power", op="mul", value=2.4))
    add = budget._at_neutral(make_simple(target="verb.block.cost", op="add", value=10.0))

    assert isinstance(chain, ChainEffect)
    assert isinstance(convert, ConvertEffect)
    assert isinstance(aura, AuraEffect)
    assert isinstance(mul, SimpleEffect)
    assert isinstance(add, SimpleEffect)
    assert chain.window_turns == clamps.CHAIN_WINDOW_TURNS_CLAMP[0]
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
        # 52 verb params + 4 mana/hp/will resource stats... see the arithmetic in common.json: 52 + 4 + 2 + 6 = 64
        assert len(budget.GOOD_DIRECTION) == 64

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

        assert len(paths) == 6
        assert {budget.GOOD_DIRECTION[path] for path in paths} == {1}
        assert budget.GOOD_DIRECTION["resource.body.max"] == 1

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
    (make_chain(window_turns=3), False),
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

        assert budget.power_total([make_simple(target="verb.block.cost", op="mul", value=0.0)], tier=None) == math.inf

    def test_a_target_outside_the_table_is_an_error_not_a_silent_buff(self) -> None:
        effect = SimpleEffect.model_construct(target="verb.strike.reach", op=common.EffectOp.ADD, value=1.0)

        with pytest.raises(KeyError):
            budget.is_drawback(effect)


class TestNetting:
    """Acceptance: a drawback pays back the buff it rides with, never below zero."""

    def test_a_small_drawback_lowers_the_price_of_the_buff_it_rides_with(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)

        netted = budget.power_total([buff, drawback], tier=None)

        assert 0.0 <= netted < budget.power_total([buff], tier=None)
        assert netted == pytest.approx(budget.normalize_effect(buff) - budget.normalize_effect(drawback))

    def test_the_order_of_the_effects_does_not_change_the_price(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)

        assert budget.power_total([drawback, buff], tier=None) == budget.power_total([buff, drawback], tier=None)

    def test_a_large_drawback_floors_the_total_at_exactly_zero(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=1.1)
        drawback = make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)
        assert budget.normalize_effect(drawback) > budget.normalize_effect(buff)

        assert budget.power_total([buff, drawback], tier=None) == 0.0

    def test_a_skill_of_only_drawbacks_prices_zero(self) -> None:
        drawbacks: list[Effect] = [
            make_simple(target="verb.block.cost", op="add", value=5.0),
            make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0),
            make_simple(target="attr.str", op="add", value=-2.0),
        ]

        assert budget.power_total(drawbacks, tier=None) == 0.0

    def test_no_effects_price_zero(self) -> None:
        assert budget.power_total([], tier=None) == 0

    @pytest.mark.parametrize("duration", ["while", {"turns": 4}], ids=["while", "timed"])
    def test_a_timed_drawback_credits_exactly_what_it_would_have_cost(self, duration: str | dict[str, int]) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=9.0, duration=duration)
        credit = budget.normalize_effect(drawback)
        assert 0.0 < credit < budget.normalize_effect(make_simple(target="verb.block.cost", op="add", value=9.0))

        assert budget.power_total([buff, drawback], tier=None) == pytest.approx(budget.normalize_effect(buff) - credit)

    @pytest.mark.parametrize("duration", ["instant", "while"])
    @pytest.mark.parametrize("patcher", [_rare_low_hp, _common_low_hp], ids=["floored", "over-the-floor"])
    def test_a_measured_conditional_drawback_credits_its_unfloored_fraction(
        self, monkeypatch: pytest.MonkeyPatch, patcher: Callable[[pytest.MonkeyPatch], None], duration: str
    ) -> None:
        """D-NET (ARCHITECTURE.md): credit is ``f * price``, never the floor."""
        patcher(monkeypatch)
        buff = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=9.0, duration=duration, when=HP_LOW)
        twin = make_simple(target="verb.block.cost", op="add", value=9.0, duration=duration)
        fraction = check.hold_fraction(condition(HP_LOW), 1)
        credit = budget.normalize_effect(twin, tier=1) * fraction
        assert 0.0 < credit < budget.normalize_effect(twin, tier=1)

        assert budget.power_total([buff, drawback], tier=1) == pytest.approx(
            budget.normalize_effect(buff, tier=1) - credit
        )

    @pytest.mark.parametrize(
        "when",
        [TERRAIN_HEAT, TELEGRAPH_FAST, NEVER_HELD, {"any": []}],
        ids=["world", "event", "never-held", "empty-any"],
    )
    def test_an_unmeasured_conditional_drawback_banks_no_credit(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any]
    ) -> None:
        """B7's hardening question, decided: a drawback gated by what the game cannot evaluate is no credit."""
        _common_low_hp(monkeypatch)
        buff = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=9.0, when=when)

        assert budget.power_total([buff, drawback], tier=1) == budget.normalize_effect(buff, tier=1)

    def test_an_omitted_tier_banks_no_credit_for_a_conditional_drawback(self) -> None:
        buff = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=9.0, when=HP_LOW)

        assert budget.power_total([buff, drawback], tier=None) == budget.normalize_effect(buff)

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
        assert budget.power_total(effects, tier=None) > DEFAULT_BUDGET

        resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

        scaled_power, kept, scaled_reach = resolution.effects
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert budget.power_total(resolution.effects, tier=None) == pytest.approx(resolution.power_total)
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

        alone = budget.resolve_budget([power, reach], DEFAULT_BUDGET, tier=None)
        offset = budget.resolve_budget([power, reach, drawback], DEFAULT_BUDGET, tier=None)

        assert 0.0 < alone.scaled_by < offset.scaled_by < 1.0

    def test_the_drawback_is_unchanged_when_the_budget_scales_the_buffs_nearly_to_neutral(self) -> None:
        power = make_simple(target="verb.strike.power", op="mul", value=2.4)
        drawback = make_simple(target="verb.block.cost", op="add", value=1.0)

        resolution = budget.resolve_budget([power, drawback], 0.0, tier=None)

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

        resolution = budget.resolve_budget(effects, 0.1, tier=None)

        assert resolution.scaled_by == 1.0
        assert resolution.power_total == 0.0
        assert resolution.unreachable is False
        assert resolution.effects == effects

    def test_a_credit_makes_reachable_a_skill_whose_buffs_alone_are_unreachable(self) -> None:
        chains: list[Effect] = [
            make_chain(**{"from": "dodge", "to": "strike"}, window_turns=3),
            make_chain(**{"from": "strike", "to": "block"}, window_turns=3),
            make_chain(**{"from": "block", "to": "parry"}, window_turns=3),
        ]
        drawback = make_simple(target="verb.dodge.cooldown_turns", op="add", value=1.0)
        assert budget.resolve_budget(chains, DEFAULT_BUDGET, tier=None).unreachable is True

        resolution = budget.resolve_budget([*chains, drawback], DEFAULT_BUDGET, tier=None)

        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert resolution.effects[-1] is drawback
        for chain in resolution.effects[:-1]:
            assert isinstance(chain, ChainEffect)
            # A whole turn (RFC 0012 A6): scaled below its authored 3, never below the 1-turn neutral.
            assert clamps.CHAIN_WINDOW_TURNS_CLAMP[0] <= chain.window_turns < 3

    def test_a_drawback_beside_a_pinned_crossing_effect(self) -> None:
        below_floor = _chain_below_floor()
        buff = make_simple(target="verb.strike.power", op="mul", value=3.0)
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)
        effects: list[Effect] = [below_floor, buff, drawback]
        assert budget.power_total(effects, tier=None) > DEFAULT_BUDGET

        resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=None)

        pinned, scaled_buff, kept = resolution.effects
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        assert isinstance(pinned, ChainEffect)
        assert pinned.window_turns == clamps.CHAIN_WINDOW_TURNS_CLAMP[0]
        assert isinstance(scaled_buff, SimpleEffect)
        assert 1.0 < scaled_buff.value < 3.0
        assert kept is drawback

    def test_a_skill_still_unreachable_with_its_credit_keeps_the_drawback_in_the_floor(self) -> None:
        chains: list[Effect] = [
            make_chain(**{"from": "dodge", "to": "strike"}, window_turns=3),
            make_chain(**{"from": "strike", "to": "block"}, window_turns=3),
            make_chain(**{"from": "block", "to": "parry"}, window_turns=3),
        ]
        drawback = make_simple(target="verb.block.cost", op="add", value=3.0)
        floor_total = budget.power_total(
            [budget._at_neutral(chain) for chain in chains], tier=None
        ) - budget.normalize_effect(drawback)
        assert floor_total > DEFAULT_BUDGET

        resolution = budget.resolve_budget([*chains, drawback], DEFAULT_BUDGET, tier=None)

        assert resolution.unreachable is True
        assert resolution.scaled_by == 0.0
        assert resolution.power_total == pytest.approx(floor_total)
        assert resolution.effects[-1] is drawback
        assert [chain.window_turns for chain in resolution.effects[:-1] if isinstance(chain, ChainEffect)] == [
            clamps.CHAIN_WINDOW_TURNS_CLAMP[0]
        ] * 3


def _shape_fields(shape: Effect) -> tuple[int, int, int]:
    assert isinstance(shape, ShapeEffect)
    return shape.radius, shape.intensity, shape.duration_ticks


SHAPE_NEUTRAL = (clamps.SHAPE_RADIUS_CLAMP[0], clamps.SHAPE_INTENSITY_CLAMP[0], clamps.SHAPE_DURATION_TICKS_CLAMP[0])
SHAPE_HIGHS = (clamps.SHAPE_RADIUS_CLAMP[1], clamps.SHAPE_INTENSITY_CLAMP[1], clamps.SHAPE_DURATION_TICKS_CLAMP[1])


class TestTheShapePrice:
    """RFC 0012 A7: a shape's price, its neutral and its scaling (D-NET in ARCHITECTURE.md).

    Intensity is linear, radius squared (the area it marks) and duration
    linear, with ``TIMED_DISCOUNT`` applied directly: a shape always lasts, has
    no ``when`` and no hold fraction, so its price is the same at every tier.
    """

    @pytest.mark.parametrize("tier", [None, 0, 3])
    @pytest.mark.parametrize(
        "overrides", [{}, SHAPE_AT_CLAMP_MIN, SHAPE_AT_CLAMP_MAX], ids=["defaults", "clamp-min", "clamp-max"]
    )
    def test_a_shape_is_priced_by_the_bare_formula_at_every_tier(
        self, overrides: dict[str, int], tier: int | None
    ) -> None:
        shape = make_shape(**overrides)

        assert budget.normalize_effect(shape, tier=tier) == bare_shape_price(shape)
        # Every parametrized shape is the default heat, so its total carries the rider surcharge (RFC 0014 A1).
        assert budget.power_total([shape], tier=tier) == pytest.approx(
            bare_shape_price(shape) + budget.RIDER_SURCHARGE
        )

    def test_the_neutral_shape_prices_within_the_base_budget(self) -> None:
        """Invariant 2: the least powerful legal shape fits any budget."""
        neutral = make_shape(**SHAPE_AT_CLAMP_MIN)

        assert budget.normalize_effect(neutral) <= budget.BASE_BUDGET
        assert _shape_fields(budget._at_neutral(make_shape(**SHAPE_AT_CLAMP_MAX))) == SHAPE_NEUTRAL

    def test_the_clamp_maximum_overspends_tier_zero(self) -> None:
        """Invariant 3: the budget, not the clamp alone, bounds a shape at tier 0."""
        assert budget.normalize_effect(make_shape(**SHAPE_AT_CLAMP_MAX)) > budget.compute_budget(0, 0)
        assert budget.normalize_effect(make_shape(**SHAPE_AT_CLAMP_MAX)) == pytest.approx(1.2)

    def test_the_shape_defaults_sit_inside_the_clamps(self) -> None:
        """Invariant 4: ``SHAPE_DEFAULTS`` is a legal, granted-as-written shape."""
        assert clamps.violation(make_shape()) is None
        for value, low, high in zip(_shape_fields(make_shape()), SHAPE_NEUTRAL, SHAPE_HIGHS, strict=True):
            assert low <= value <= high

    def test_the_prompt_example_shape_is_accepted_unscaled_at_tier_zero(self) -> None:
        example = make_shape(radius=2, intensity=12, duration_ticks=1400)

        price = budget.normalize_effect(example)

        assert price == 20.0 * 0.12 * (2 / 12) ** 2 * (1400 / 14000) * 0.8
        assert price == pytest.approx(0.0053, abs=1e-4)
        resolution = budget.resolve_budget([example], budget.compute_budget(0, 0), tier=0)
        assert resolution.scaled_by == 1.0
        assert resolution.effects == [example]

    @pytest.mark.parametrize("factor", [0.0, 1.0])
    def test_scaling_reaches_neutral_and_the_original(self, factor: float) -> None:
        shape = make_shape(**SHAPE_AT_CLAMP_MAX)

        scaled = budget.scale_toward_neutral(shape, factor)

        assert _shape_fields(scaled) == (SHAPE_NEUTRAL if factor == 0.0 else SHAPE_HIGHS)

    @pytest.mark.parametrize("factor", [0.0, 0.1, 0.25, 0.333, 0.5, 0.75, 0.9, 1.0])
    def test_a_scaled_shape_is_int_valid_and_inside_its_clamps(self, factor: float) -> None:
        """``model_copy(update=...)`` does not validate, so the scaled shape must already be contract-legal."""
        shape = make_shape(**SHAPE_AT_CLAMP_MAX)

        scaled = budget.scale_toward_neutral(shape, factor)

        assert isinstance(scaled, ShapeEffect)
        assert all(type(value) is int for value in _shape_fields(scaled))
        assert clamps.violation(scaled) is None
        assert ShapeEffect.model_validate(scaled.model_dump(by_alias=True, mode="json")) == scaled
        Skill.model_validate(make_skill_doc([scaled]))
        assert not hasattr(scaled, "disposition_delta")

    def test_the_price_is_monotone_in_the_factor(self) -> None:
        shape = make_shape(**SHAPE_AT_CLAMP_MAX)
        factors = [step / 20 for step in range(21)]

        prices = [budget.normalize_effect(budget.scale_toward_neutral(shape, factor)) for factor in factors]

        assert prices == sorted(prices)

    @pytest.mark.parametrize("tier", [None, 0, 3])
    def test_an_over_budget_shape_is_scaled_into_the_budget(self, tier: int | None) -> None:
        allowance = budget.compute_budget(0, 0)

        resolution = budget.resolve_budget([make_shape(**SHAPE_AT_CLAMP_MAX)], allowance, tier=tier)

        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= allowance
        assert all(type(value) is int for value in _shape_fields(resolution.effects[0]))

    @pytest.mark.parametrize("tier", [None, 0, 3])
    def test_a_shape_beside_conditions_a_drawback_and_an_aura_never_reads_a_when(self, tier: int | None) -> None:
        """``_condition_factors`` is never handed a form lacking ``.when``."""
        effects: list[Effect] = [
            make_shape(),
            make_simple(when=TERRAIN_HEAT),
            make_simple(target="verb.block.cost", op="add", value=3.0),
            make_aura(when=TERRAIN_HEAT),
        ]

        total = budget.power_total(effects, tier=tier)
        resolution = budget.resolve_budget(effects, 3.5, tier=tier)

        assert math.isfinite(total)
        assert resolution.unreachable is False

    def test_a_shape_is_not_a_drawback_and_never_crosses_neutral(self) -> None:
        for overrides in ({}, SHAPE_AT_CLAMP_MIN, SHAPE_AT_CLAMP_MAX):
            assert budget.is_drawback(make_shape(**overrides)) is False
            assert budget._crosses_neutral(make_shape(**overrides)) is False

    @pytest.mark.parametrize("level", [0.0, 50.0, 100.0])
    def test_proficiency_scales_a_shape_like_any_form(self, level: float) -> None:
        shape = make_shape(**SHAPE_AT_CLAMP_MAX)

        assert proficiency.scale_by_proficiency([shape], level) == [
            budget.scale_toward_neutral(shape, effect_scale_for_proficiency(level))
        ]


PRICE = make_simple(target="verb.strike.power", op="mul", value=2.0)


def _priced(when: dict[str, Any] | None, *, duration: str | dict[str, int] = "instant") -> SimpleEffect:
    return make_simple(target="verb.strike.power", op="mul", value=2.0, when=when, duration=duration)


class TestConditionalPricing:
    """D-NET (ARCHITECTURE.md): R6's table as amended by R-A, one row each.

    "Full" is the unconditional twin's ``normalize_effect``. Unmeasured (any
    unmodeled leaf, or a modeled condition no shipped bot holds at the tier)
    spends 1.0 and credits 0; measured spends ``max(f, HOLD_FRACTION_FLOOR)``
    and credits ``f``.
    """

    def test_the_floor_is_a_quarter(self) -> None:
        assert budget.HOLD_FRACTION_FLOOR == 0.25

    def test_no_when_is_byte_identical_at_every_tier(self) -> None:
        for tier in (None, 0, 3):
            assert budget.normalize_effect(PRICE, tier=tier) == math.log(2.0)
            assert budget._credit(PRICE, tier) == math.log(2.0)

    @pytest.mark.parametrize(
        "when",
        [TERRAIN_HEAT, TARGET_NEUTRAL, TELEGRAPH_FAST, {"any": [HP_LOW, TERRAIN_HEAT]}],
        ids=["world", "target_kind", "telegraph_tier", "mixed"],
    )
    def test_an_unmodeled_field_is_priced_at_full_and_credits_nothing(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any]
    ) -> None:
        """Acceptance: a world field is priced at full and the verdict is flagged (``test_check_balance``)."""
        _common_low_hp(monkeypatch)
        effect = _priced(when)

        assert budget.normalize_effect(effect, tier=1) == budget.normalize_effect(PRICE, tier=1)
        assert budget._condition_factors(condition(when), 1) == (1.0, 0.0)

    def test_a_common_measured_condition_spends_and_credits_its_fraction(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _common_low_hp(monkeypatch)

        assert budget._condition_factors(condition(HP_LOW), 1) == (0.5, 0.5)
        assert budget.normalize_effect(_priced(HP_LOW), tier=1) == pytest.approx(math.log(2.0) * 0.5)

    def test_a_rare_measured_condition_spends_the_floor_and_credits_unfloored(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Floored for price, not flagged (``test_check_balance.TestTheUnmodeledFlag``)."""
        _rare_low_hp(monkeypatch)

        spend, credit = budget._condition_factors(condition(HP_LOW), 1)

        assert spend == 0.25
        assert credit == pytest.approx(0.1)
        assert budget.normalize_effect(_priced(HP_LOW), tier=1) == pytest.approx(math.log(2.0) * 0.25)

    @pytest.mark.parametrize("when", [NEVER_HELD, {"any": []}], ids=["never-held", "empty-any"])
    def test_a_modeled_condition_never_held_is_priced_at_full_like_a_world_field(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any]
    ) -> None:
        """Decisions R-A: ``f == 0`` is unmeasured, not floored (supersedes the old 0.25 row for ``any: []``)."""
        patch_history(monkeypatch, {"dodge_strike": {DSS: 3, FRESH: 1}, "talker": {FRESH: 1}})

        assert budget._condition_factors(condition(when), 1) == (1.0, 0.0)
        assert budget.normalize_effect(_priced(when), tier=1) == budget.normalize_effect(_priced(TERRAIN_HEAT), tier=1)

    def test_timed_times_conditional_multiplies(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)

        assert budget.normalize_effect(_priced(HP_LOW, duration="while"), tier=1) == pytest.approx(
            math.log(2.0) * budget.TIMED_DISCOUNT * 0.5
        )

    @pytest.mark.parametrize(
        "when",
        [None, HP_LOW, TERRAIN_HEAT, NEVER_HELD, {"any": []}, {"all": []}],
        ids=["none", "measured", "world", "never-held", "empty-any", "empty-all"],
    )
    @pytest.mark.parametrize("tier", [0, 2])
    def test_pricing_asks_the_same_predicate_the_verdict_asks(
        self, monkeypatch: pytest.MonkeyPatch, when: dict[str, Any] | None, tier: int
    ) -> None:
        _common_low_hp(monkeypatch)
        asked: list[tuple[str, int, bool]] = []
        real = check.is_measured

        def spy(asked_condition: Condition, asked_tier: int) -> bool:
            measured = real(asked_condition, asked_tier)
            asked.append((asked_condition.model_dump_json(by_alias=True), asked_tier, measured))
            return measured

        monkeypatch.setattr(check, "is_measured", spy)

        price = budget.normalize_effect(_priced(when), tier=tier)

        if when is None:
            assert asked == []
            return
        [(key, asked_tier, measured)] = asked
        assert key == condition(when).model_dump_json(by_alias=True)
        assert asked_tier == tier
        full = budget.normalize_effect(PRICE, tier=tier)
        if measured:
            fraction = check.hold_fraction(condition(when), tier)
            assert price == pytest.approx(full * max(fraction, budget.HOLD_FRACTION_FLOOR))
        else:
            assert price == full


class TestInfinityStaysInfinite:
    """``inf * 0.0`` is ``nan``; ``_apply_factor`` keeps an unaffordable price unaffordable."""

    def test_a_non_positive_multiplier_under_an_empty_any_stays_inf(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)
        effect = make_simple(target="verb.strike.power", op="mul", value=0.0, when={"any": []})

        assert budget.normalize_effect(effect, tier=1) == math.inf
        assert budget.power_total([effect], tier=1) == math.inf

    def test_a_non_positive_multiplier_under_a_measured_condition_stays_inf(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _rare_low_hp(monkeypatch)
        effect = make_simple(target="verb.strike.power", op="mul", value=0.0, when=HP_LOW)

        assert budget.normalize_effect(effect, tier=1) == math.inf

    @pytest.mark.parametrize("factor", [0.0, 0.25, 1.0])
    def test_apply_factor_never_turns_inf_into_nan(self, factor: float) -> None:
        assert budget._apply_factor(math.inf, factor) == math.inf
        assert budget._apply_factor(2.0, factor) == 2.0 * factor

    @pytest.mark.parametrize("tier", [None, 0, 3])
    def test_a_shape_is_finite_through_every_tier(self, tier: int | None) -> None:
        """RFC 0012 A7 replaced the placeholder ``inf``: a shape beside a conditional is priced and granted."""
        effects: list[Effect] = [make_simple(when=TERRAIN_HEAT), make_shape()]

        total = budget.power_total(effects, tier=tier)
        resolution = budget.resolve_budget(effects, 3.5, tier=tier)

        # The default shape is heat, so the total carries one rider surcharge (RFC 0014 A1).
        assert total == pytest.approx(
            budget.normalize_effect(effects[0], tier=tier)
            + budget.normalize_effect(effects[1])
            + budget.RIDER_SURCHARGE
        )
        assert resolution.unreachable is False
        assert resolution.effects[1] == make_shape()


class TestTheTierKeyword:
    @pytest.mark.parametrize("function", [budget.power_total, budget.resolve_budget], ids=lambda f: f.__name__)
    def test_power_total_and_resolve_budget_require_the_tier(self, function: Callable[..., object]) -> None:
        """Decisions R-E(1): a future caller cannot price unmodeled by forgetting the tier.

        Read off the signature: a required keyword-only parameter is exactly
        what makes an omitted ``tier`` a ``TypeError`` at the call.
        """
        tier = inspect.signature(function).parameters["tier"]

        assert tier.kind is inspect.Parameter.KEYWORD_ONLY
        assert tier.default is inspect.Parameter.empty

    def test_normalize_effect_keeps_its_default(self) -> None:
        assert inspect.signature(budget.normalize_effect).parameters["tier"].default is None

    def test_a_conditional_resolution_bisects_monotonically(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """The fraction is baseline-only, so it does not move as the bisection scales the effect."""
        _common_low_hp(monkeypatch)
        effects: list[Effect] = [
            make_simple(target="verb.strike.power", op="mul", value=2.4, when=HP_LOW),
            make_simple(target="verb.parry.power", op="add", value=8.0),
        ]
        assert budget.power_total(effects, tier=1) > DEFAULT_BUDGET

        resolution = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=1)
        again = budget.resolve_budget(effects, DEFAULT_BUDGET, tier=1)

        assert resolution == again
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= DEFAULT_BUDGET
        totals = [
            budget.power_total([budget.scale_toward_neutral(effect, factor) for effect in effects], tier=1)
            for factor in (0.0, 0.25, 0.5, 0.75, 1.0)
        ]
        assert totals == sorted(totals)

    def test_the_hold_fraction_does_not_move_the_scale_factor_with_the_fight(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _common_low_hp(monkeypatch)
        conditional = [make_simple(target="verb.strike.power", op="mul", value=2.4, when=HP_LOW)]
        scaled = budget.resolve_budget(conditional, 0.3, tier=1)

        assert scaled.effects[0].model_dump()["when"] == condition(HP_LOW).model_dump()
        assert budget.power_total(scaled.effects, tier=1) == pytest.approx(scaled.power_total)


class TestNewlyUnreachableAuras:
    """R9 as corrected (C2): the worked example is an unmodeled field, priced at full.

    The pair is priced against one lineage step's budget, 1.25, not tier 0's
    1.0: RFC 0012 A6 raised the one-turn chain's price from 0.453 (100 ms) to
    0.667, and at 1.0 the pair no longer fits even at the old 0.6 discount.
    """

    PAIR_BUDGET = budget.compute_budget(0, 1)

    def _pair(self, when: dict[str, Any]) -> list[Effect]:
        return [make_chain(window_turns=1), make_aura(radius=64.0, disposition_delta=0.0, when=when)]

    def _prices(self) -> tuple[float, float]:
        chain = budget.normalize_effect(make_chain(window_turns=1))
        aura = budget.normalize_effect(make_aura(radius=64.0, disposition_delta=0.0))
        return chain, aura

    def test_an_aura_on_an_unmodeled_field_makes_the_pair_unreachable(self) -> None:
        chain, aura = self._prices()
        assert chain + aura * 0.6 <= self.PAIR_BUDGET < chain + aura * 1.0

        assert budget.resolve_budget(self._pair(TELEGRAPH_FAST), self.PAIR_BUDGET, tier=0).unreachable is True

    def test_an_aura_on_a_measured_modeled_field_stays_reachable(self, monkeypatch: pytest.MonkeyPatch) -> None:
        _common_low_hp(monkeypatch)
        chain, aura = self._prices()
        assert check.hold_fraction(condition(HP_LOW), 0) < (self.PAIR_BUDGET - chain) / aura

        assert budget.resolve_budget(self._pair(HP_LOW), self.PAIR_BUDGET, tier=0).unreachable is False

    def test_the_same_aura_never_held_is_priced_at_full_and_unreachable(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """R-A makes the modeled-but-never-held case the dearest."""
        patch_history(monkeypatch, {"dodge_strike": {FRESH: 1}, "talker": {FRESH: 1}})

        assert budget.resolve_budget(self._pair(HP_LOW), self.PAIR_BUDGET, tier=0).unreachable is True


@pytest.mark.parametrize(
    "function",
    [budget.normalize_effect, lambda effect: budget.scale_toward_neutral(effect, 0.5), budget._crosses_neutral],
    ids=["normalize_effect", "scale_toward_neutral", "_crosses_neutral"],
)
def test_an_effect_outside_the_union_raises(function: Callable[[Effect], object]) -> None:
    """Each form is matched explicitly; nothing falls through to the aura arithmetic."""
    with pytest.raises(TypeError, match="unhandled effect form object"):
        function(cast("Effect", object()))


class TestATypedEffectIsPricedAsItsUntypedTwinPlusTheSurcharge:
    """RFC 0014 A1: a typed effect is its untyped twin plus a flat ``RIDER_SURCHARGE``.

    ``normalize_effect``, ``is_drawback``, ``_credit`` and the scaling still
    read value, op, target, duration and ``when`` only (RFC 0012 A3, Q2): the
    type reaches the price through one separate term in ``power_total``,
    charged once per effect whose ``damage_type`` has a rider-table row (RFC
    0014 D-RIDERPRICE, not yet in ARCHITECTURE.md).
    """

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
    @pytest.mark.parametrize("tier", [None, 1], ids=["unmeasured", "hold-fraction"])
    def test_price_and_drawback_are_equal_and_the_total_adds_the_surcharge(
        self, overrides: dict[str, object], tier: int | None
    ) -> None:
        """At both pricing paths of a ``when`` (D-NET in ARCHITECTURE.md); a flat surcharge, whatever the path.

        A lone typed drawback's total floors at zero after netting, so its
        surcharge is pinned in ``test_a_drawback_nets_the_surcharge`` instead.
        """
        typed, untyped = typed_and_untyped("heat", **overrides)

        assert budget.normalize_effect(typed, tier=tier) == budget.normalize_effect(untyped, tier=tier)
        assert budget.is_drawback(typed) is budget.is_drawback(untyped)
        if not budget.is_drawback(typed):
            assert budget.power_total([typed], tier=tier) == pytest.approx(
                budget.power_total([untyped], tier=tier) + budget.RIDER_SURCHARGE
            )

    def test_the_surcharge_is_the_tuning_proposal(self) -> None:
        """R1: about the price of a timed -3 attribute add (0.32), under tier 0's budget."""
        assert budget.RIDER_SURCHARGE == 0.3
        assert budget.RIDER_SURCHARGE < budget.BASE_BUDGET

    @pytest.mark.parametrize("tier", [None, 1], ids=["unmeasured", "hold-fraction"])
    def test_a_typed_strike_buff_costs_its_twin_plus_the_surcharge(self, tier: int | None) -> None:
        """The pinned case (R7): no drawback, both totals under tier 0's budget."""
        typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1)

        typed_total = budget.power_total([typed], tier=tier)

        assert typed_total == pytest.approx(budget.power_total([untyped], tier=tier) + budget.RIDER_SURCHARGE)
        assert typed_total == pytest.approx(abs(math.log(1.1)) + budget.RIDER_SURCHARGE)
        assert typed_total < budget.BASE_BUDGET

    @pytest.mark.parametrize("tier", [None, 1], ids=["unmeasured", "hold-fraction"])
    def test_an_untyped_total_is_unchanged(self, tier: int | None) -> None:
        typed, untyped = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1)

        assert budget.power_total([untyped], tier=tier) == budget.normalize_effect(untyped, tier=tier)
        assert budget.normalize_effect(typed, tier=tier) == budget.normalize_effect(untyped, tier=tier)

    @pytest.mark.parametrize("damage_type", ["heat", "chill", "shock"])
    def test_every_type_with_a_row_is_charged(self, damage_type: str) -> None:
        typed, untyped = typed_and_untyped(damage_type, target="verb.strike.power", op="mul", value=1.1)

        assert budget.power_total([typed], tier=None) == pytest.approx(
            budget.power_total([untyped], tier=None) + budget.RIDER_SURCHARGE
        )

    @pytest.mark.parametrize("damage_type", ["dark", "light"])
    def test_a_type_with_no_row_is_not_charged(self, damage_type: str) -> None:
        """R3: reserved types follow the table, with no special case; the validator refuses them anyway."""
        typed, untyped = typed_and_untyped(damage_type, target="verb.strike.power", op="mul", value=1.1)

        assert budget.power_total([typed], tier=None) == budget.power_total([untyped], tier=None)

    def test_the_surcharge_is_charged_once_per_typed_effect(self) -> None:
        """R1: per effect, not per distinct type; the refresh rule (RFC 0014 D-RIDERSTACK) is game-side."""
        heat, plain = typed_and_untyped("heat", target="verb.strike.power", op="mul", value=1.1)
        chill = make_simple(damage_type="chill", target="verb.dodge.cost", op="add", value=-2.0)
        untyped_chill = make_simple(target="verb.dodge.cost", op="add", value=-2.0)
        bare = budget.normalize_effect(plain) + budget.normalize_effect(untyped_chill)

        assert budget.power_total([heat, chill], tier=None) == pytest.approx(bare + 2 * budget.RIDER_SURCHARGE)
        assert budget.power_total([heat, heat], tier=None) == pytest.approx(
            2 * budget.normalize_effect(plain) + 2 * budget.RIDER_SURCHARGE
        )
        assert budget.power_total([heat, untyped_chill], tier=None) == pytest.approx(bare + budget.RIDER_SURCHARGE)

    def test_a_typed_effect_on_a_non_strike_target_is_charged(self) -> None:
        typed, untyped = typed_and_untyped("shock", target="attr.con", op="add", value=2.0)

        assert budget.power_total([typed], tier=None) == pytest.approx(
            budget.power_total([untyped], tier=None) + budget.RIDER_SURCHARGE
        )

    @pytest.mark.parametrize("tier", [None, 1], ids=["unmeasured", "hold-fraction"])
    def test_a_drawback_nets_the_surcharge(self, tier: int | None) -> None:
        """D-NET: a typed drawback credits as its twin and is charged the surcharge; the netting floors at zero.

        ``-2.0`` rather than ``-3.0``: on ``verb.strike.power`` a ``-3.0``
        credit is the size of the surcharge and would mask a netting bug.
        """
        typed_drawback, untyped_drawback = typed_and_untyped("heat", target="verb.strike.power", op="add", value=-2.0)
        buff = make_simple(target="verb.strike.power", op="mul", value=1.4)
        credit = budget._credit(untyped_drawback, tier)

        assert budget._credit(typed_drawback, tier) == credit
        assert budget.is_drawback(typed_drawback) is budget.is_drawback(untyped_drawback) is True
        assert budget.power_total([buff, typed_drawback], tier=tier) == pytest.approx(
            max(budget.normalize_effect(buff, tier=tier) + budget.RIDER_SURCHARGE - credit, 0.0)
        )
        assert budget.power_total([buff, typed_drawback], tier=tier) == pytest.approx(
            budget.power_total([buff, untyped_drawback], tier=tier) + budget.RIDER_SURCHARGE
        )

    @pytest.mark.parametrize("effect", [make_chain(), make_convert(), make_aura()], ids=["chain", "convert", "aura"])
    def test_a_form_with_no_type_adds_nothing(self, effect: Effect) -> None:
        assert budget.power_total([effect], tier=None) == budget.normalize_effect(effect)

    def test_four_typed_effects_overspend_tier_zero_even_at_neutral(self) -> None:
        """Accepted: the surcharge survives at neutral, so four typed effects cannot fit tier 0's budget."""
        effects = [make_simple(damage_type="heat", value=1.05) for _ in range(4)]

        resolution = budget.resolve_budget(effects, budget.compute_budget(0, 0), tier=None)

        assert resolution.unreachable is True
        assert resolution.scaled_by == 0.0
        assert resolution.power_total >= 4 * budget.RIDER_SURCHARGE
        assert resolution.power_total == pytest.approx(4 * budget.RIDER_SURCHARGE)

    def test_an_over_budget_typed_effect_scales_and_keeps_its_type(self) -> None:
        typed = make_simple(damage_type="heat", value=2.4)
        allowance = budget.compute_budget(0, 0)

        resolution = budget.resolve_budget([typed], allowance, tier=None)

        assert budget.power_total([typed], tier=None) > allowance
        assert resolution.unreachable is False
        assert 0.0 < resolution.scaled_by < 1.0
        assert resolution.power_total <= allowance
        assert resolution.power_total >= budget.RIDER_SURCHARGE
        scaled = resolution.effects[0]
        assert isinstance(scaled, SimpleEffect)
        assert scaled.damage_type == "heat"

    def test_the_price_stays_monotone_in_the_scale_factor(self) -> None:
        """A constant additive term keeps the bisection's premise."""
        typed = make_simple(damage_type="heat", value=2.4)
        factors = [index / 8 for index in range(9)]

        totals = [budget.power_total([budget.scale_toward_neutral(typed, factor)], tier=None) for factor in factors]

        assert totals == sorted(totals)
        assert totals[0] == pytest.approx(budget.RIDER_SURCHARGE)

    def test_scaling_toward_neutral_keeps_the_type(self) -> None:
        typed, untyped = typed_and_untyped("chill", target="verb.strike.power", op="mul", value=2.0)

        scaled = budget.scale_toward_neutral(typed, 0.5)
        scaled_twin = budget.scale_toward_neutral(untyped, 0.5)

        assert isinstance(scaled, SimpleEffect)
        assert isinstance(scaled_twin, SimpleEffect)
        assert scaled.damage_type == "chill"
        assert scaled.value == scaled_twin.value
