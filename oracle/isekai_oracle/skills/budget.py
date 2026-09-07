"""Price an effect's power and resolve a skill against its budget (D-BUDGET).

Power is unitless: the further an effect moves a stat from its neutral point,
the more of the skill's budget it spends. A skill over budget is scaled toward
neutral rather than rejected. The one exception is a skill whose fully-neutral
form still overspends -- nothing can rescue that, so it reports ``unreachable``.

Neutral is the *least powerful legal* value, not zero, which is why it always
sits inside the clamp range: scaling toward it can never walk a value out of
bounds.
"""

from __future__ import annotations

import math
from collections.abc import Sequence
from dataclasses import dataclass

from isekai_oracle.contract.common import Duration, EffectOp
from isekai_oracle.contract.effect import AuraEffect, ChainEffect, ConvertEffect, Effect, SimpleEffect
from isekai_oracle.skills import clamps

PATH_WEIGHT_OVERRIDES: dict[str, float] = {
    "verb.dodge.window_ms": 1.5,
    "verb.parry.window_ms": 1.5,
}
DEFAULT_PATH_WEIGHT = 1.0

CONDITIONAL_DISCOUNT = 0.6
TIMED_DISCOUNT = 0.8
ADD_SPAN_SCALE = 2.0

CHAIN_BASE_POWER = 0.4
CHAIN_WINDOW_POWER = 0.8
CHAIN_WINDOW_REFERENCE_MS = 1500.0
CONVERT_RATIO_POWER = 2.0
AURA_RADIUS_REFERENCE = 100.0
AURA_DISPOSITION_REFERENCE = 10.0

BASE_BUDGET = 1.0
TIER_BUDGET_STEP = 0.5
LINEAGE_BUDGET_STEP = 0.25

BISECTION_STEPS = 8

NEUTRAL_MULTIPLIER = 1.0
NEUTRAL_ADDEND = 0.0
NEUTRAL_CHAIN_WINDOW_MS = clamps.CHAIN_WINDOW_MS_CLAMP[0]
NEUTRAL_CONVERT_RATIO = clamps.CONVERT_RATIO_CLAMP[0]
NEUTRAL_AURA_RADIUS = clamps.AURA_RADIUS_CLAMP[0]
# Disposition's power is V-shaped (abs(delta) / 10, minimized at 0), so neutral
# is the clamp-bounded value nearest zero -- not the clamp midpoint.
NEUTRAL_AURA_DISPOSITION_DELTA = max(
    clamps.AURA_DISPOSITION_DELTA_CLAMP[0], min(clamps.AURA_DISPOSITION_DELTA_CLAMP[1], 0.0)
)


@dataclass(frozen=True)
class BudgetResolution:
    """What the budget did to a skill's effects, and what they cost afterwards."""

    effects: list[Effect]
    scaled_by: float
    power_total: float
    unreachable: bool


def normalize_effect(effect: Effect) -> float:
    if isinstance(effect, SimpleEffect):
        base = _mul_power(effect.value) if effect.op is EffectOp.MUL else _add_power(effect)
        weighted = base * _weight_for(effect.target) * _duration_discount(effect.duration)
        return _conditional_discount(weighted, conditional=effect.when is not None)
    if isinstance(effect, ChainEffect):
        return CHAIN_BASE_POWER + CHAIN_WINDOW_POWER * (effect.window_ms / CHAIN_WINDOW_REFERENCE_MS)
    if isinstance(effect, ConvertEffect):
        return effect.ratio * CONVERT_RATIO_POWER
    spread = effect.radius / AURA_RADIUS_REFERENCE + abs(effect.disposition_delta) / AURA_DISPOSITION_REFERENCE
    return _conditional_discount(spread, conditional=effect.when is not None)


def power_total(effects: Sequence[Effect]) -> float:
    return sum(normalize_effect(effect) for effect in effects)


def resolve_budget(effects: Sequence[Effect], budget: float) -> BudgetResolution:
    total = power_total(effects)
    if total <= budget:
        return BudgetResolution(effects=list(effects), scaled_by=1.0, power_total=total, unreachable=False)

    floor = [_at_neutral(effect) for effect in effects]
    floor_total = power_total(floor)
    if floor_total > budget:
        return BudgetResolution(effects=floor, scaled_by=0.0, power_total=floor_total, unreachable=True)

    pinned = [_crosses_neutral(effect) for effect in effects]

    def scaled(factor: float) -> list[Effect]:
        return [
            neutral if is_pinned else scale_toward_neutral(effect, factor)
            for effect, neutral, is_pinned in zip(effects, floor, pinned, strict=True)
        ]

    # f == 0 is known to fit (that is what floor_total proved), so low is always a good answer.
    low, high = 0.0, 1.0
    if not all(pinned):
        for _ in range(BISECTION_STEPS):
            middle = (low + high) / 2
            if power_total(scaled(middle)) <= budget:
                low = middle
            else:
                high = middle

    resolved = scaled(low)
    return BudgetResolution(
        effects=resolved,
        scaled_by=low,
        power_total=power_total(resolved),
        unreachable=False,
    )


def compute_budget(difficulty_tier: int, lineage_depth: int) -> float:
    return BASE_BUDGET + TIER_BUDGET_STEP * difficulty_tier + LINEAGE_BUDGET_STEP * lineage_depth


def _weight_for(path: str) -> float:
    return PATH_WEIGHT_OVERRIDES.get(path, DEFAULT_PATH_WEIGHT)


def _duration_discount(duration: Duration) -> float:
    return 1.0 if duration == "instant" else TIMED_DISCOUNT


def _conditional_discount(power: float, *, conditional: bool) -> float:
    return power * CONDITIONAL_DISCOUNT if conditional else power


def _mul_power(value: float) -> float:
    """A non-positive multiplier is nonsense the clamp check will refuse; price it as unaffordable."""
    return abs(math.log(value)) if value > 0 else math.inf


def _add_power(effect: SimpleEffect) -> float:
    low, high = clamps.CLAMPS[effect.target].add
    return abs(effect.value / (high - low)) * ADD_SPAN_SCALE


def _at_neutral(effect: Effect) -> Effect:
    return scale_toward_neutral(effect, 0.0)


def scale_toward_neutral(effect: Effect, factor: float) -> Effect:
    """Move one effect ``factor`` of the way from neutral back to its authored value.

    Public because A6's proficiency scaling needs exactly this arithmetic at a
    fixed factor. Neutral is the least powerful *legal* value, so any factor in
    ``[0, 1]`` lands inside the clamp -- which is what lets a caller scale a
    validated skill without re-running the clamp check.
    """
    if isinstance(effect, SimpleEffect):
        neutral = NEUTRAL_MULTIPLIER if effect.op is EffectOp.MUL else NEUTRAL_ADDEND
        return effect.model_copy(update={"value": _toward(effect.value, neutral, factor)})
    if isinstance(effect, ChainEffect):
        window_ms = _toward(effect.window_ms, NEUTRAL_CHAIN_WINDOW_MS, factor)
        return effect.model_copy(update={"window_ms": round(window_ms)})
    if isinstance(effect, ConvertEffect):
        return effect.model_copy(update={"ratio": _toward(effect.ratio, NEUTRAL_CONVERT_RATIO, factor)})
    return effect.model_copy(
        update={
            "radius": _toward(effect.radius, NEUTRAL_AURA_RADIUS, factor),
            "disposition_delta": _toward(effect.disposition_delta, NEUTRAL_AURA_DISPOSITION_DELTA, factor),
        }
    )


def _toward(current: float, neutral: float, factor: float) -> float:
    return neutral + factor * (current - neutral)


def _crosses_neutral(effect: Effect) -> bool:
    """True when the effect already sits past its neutral point on the weak side.

    Scaling such an effect raises its power instead of lowering it, and every
    value between here and neutral is out of clamp anyway, so it cannot take
    part in the shared factor -- its cheapest legal form is neutral itself.
    """
    if isinstance(effect, ChainEffect):
        return effect.window_ms < NEUTRAL_CHAIN_WINDOW_MS
    if isinstance(effect, ConvertEffect):
        return effect.ratio < NEUTRAL_CONVERT_RATIO
    if isinstance(effect, AuraEffect):
        return effect.radius < NEUTRAL_AURA_RADIUS
    return False
