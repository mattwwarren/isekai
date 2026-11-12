"""Price an effect's power and resolve a skill against its budget (D-BUDGET).

Power is unitless: the further an effect moves a stat from its neutral point,
the more of the skill's budget it spends. A skill over budget is scaled toward
neutral rather than rejected. The one exception is a skill whose fully-neutral
form still overspends -- nothing can rescue that, so it reports ``unreachable``.

Neutral is the *least powerful legal* value, not zero, which is why it always
sits inside the clamp range: scaling toward it can never walk a value out of
bounds.

Effects are signed (D-NET in ARCHITECTURE.md).
``GOOD_DIRECTION`` says which way along each target is the buff; an effect that
moves its target the other way is a *drawback* (``is_drawback``). A buff is
priced by its magnitude and a drawback pays that same magnitude back, so a
skill's total is the buffs' spend less the drawbacks' credit, floored at zero.
An overrun scales the buff side only: a drawback is held at its authored value,
never scaled toward neutral, and can only make a skill cheaper to reach.

A ``when`` is priced by how often it holds (D-NET in ARCHITECTURE.md).
A condition the balance sim measures
(``balance.check.is_measured`` at the tier) spends ``max(f,
HOLD_FRACTION_FLOOR)`` of its unconditional twin's price, ``f`` being its hold
fraction, and credits an unfloored ``f`` of it as a drawback. Anything
unmeasured -- an unmodeled field, any world field, a modeled condition no
shipped bot ever holds at the tier, an empty ``any`` -- spends the full price
and credits nothing: spend up, credit down. Full pricing is scaled like any
overrun and can still leave a skill ``unreachable``. ``power_total`` and
``resolve_budget`` take the tier as a required keyword; ``None`` prices every
condition as unmeasured. This is the ``skills`` -> ``balance`` import edge.

A ``shape`` effect (RFC 0012 A7; D-NET in ARCHITECTURE.md)
is priced ``SHAPE_PRICE_SCALE * (intensity / 100) * (radius / 12) ** 2 *
(duration_ticks / 14000) * TIMED_DISCOUNT``: linear in intensity on the world
scale, by area in radius, linear in how long it lasts, each over its contract
maximum. A shape always lasts, so ``TIMED_DISCOUNT`` applies directly, and it
carries no ``when``, so its price is the same at every tier. Its neutral is the
clamps' lower bounds ``(1, 1, 700)``, which are also the contract's, so a
neutral shape is legal and prices near zero; scaling rounds each field to an
integer, since the contract fields are strict integers. It has no direction and
so is never a drawback. The balance sim never sees a shape (D-SIM), so this
price is the only gate on its power.

A chain's window and a simple effect's timed duration are whole turns of the
acting body's own (RFC 0012 A6; D-TICKS in ARCHITECTURE.md).
A chain is priced ``CHAIN_BASE_POWER + CHAIN_WINDOW_POWER *
(window_turns / CHAIN_WINDOW_REFERENCE_TURNS)`` over the 1..3 clamp, so scaling
it toward neutral steps among three integers. A duration's length is unpriced,
as milliseconds were: ``"instant"`` pays in full, and ``"while"`` or any
``{"turns": n}`` pays ``TIMED_DISCOUNT`` of it.

A typed effect carries a rider (RFC 0014 A1; D-RIDERPRICE, an RFC 0014
proposal not yet in ARCHITECTURE.md): a simple or shape effect whose
``damage_type`` has a row in the contract's rider table
(``contract.rider.carries_rider``) attaches a timed debuff or a delay to what
it lands on, which the balance sim never models. So ``power_total`` charges
each such effect ``RIDER_SURCHARGE`` in full, beside its own price, and the
balance check flags the verdict ``unmodeled`` with the name ``"rider"``. The
per-effect price, the credit and the scaling never read the type.
"""

from __future__ import annotations

import math
from collections.abc import Sequence
from dataclasses import dataclass

from isekai_oracle.balance import check, stats
from isekai_oracle.contract.common import (
    ATTRIBUTES,
    RESOURCE_STATS_BY_RESOURCE,
    VERB_PARAMS,
    WORLD_SCALE_MAX,
    Condition,
    Duration,
    DurationTurns,
    EffectOp,
    Verb,
)
from isekai_oracle.contract.effect import (
    SHAPE_DURATION_TICKS_MAX,
    SHAPE_RADIUS_MAX,
    AuraEffect,
    ChainEffect,
    ConvertEffect,
    Effect,
    ShapeEffect,
    SimpleEffect,
)
from isekai_oracle.contract.rider import carries_rider
from isekai_oracle.skills import clamps

PATH_WEIGHT_OVERRIDES: dict[str, float] = {
    # RFC 0015 A1 made the body pool the one every verb draws, so the sim reads it, and
    # at weight 1.0 its add clamp maximum (+40) resolved unscaled and was balance_dominant
    # at both gate tiers (delta 0.206 at tier 1, 0.202 at tier 2). At 3.0 it resolves to
    # +15 and +20 and is accepted (0.071, 0.102). A tuning proposal (D-NET), not a
    # standing value; E1 retunes it.
    stats.BODY_MAX: 3.0,
}
DEFAULT_PATH_WEIGHT = 1.0

HOLD_FRACTION_FLOOR = 0.25
"""The least share of its price a measured condition spends (D-NET in ARCHITECTURE.md).

A tuning proposal, not a standing value. It applies only to ``0 < f < 0.25``:
``f == 0`` is unmeasured and spends the whole price, so the price jumps fourfold
between a condition held in one baseline round and one held in none.
"""
TIMED_DISCOUNT = 0.8
ADD_SPAN_SCALE = 2.0
RIDER_SURCHARGE = 0.3
"""What an effect that carries a rider adds to a skill's total (RFC 0014 A1; RFC 0014 D-RIDERPRICE).

A tuning proposal, not a standing value; E1 retunes it. It sits about at the
price of a timed -3 attribute add, the shape of a rider (3/15 of the attribute
span x ``ADD_SPAN_SCALE`` 2.0 x ``TIMED_DISCOUNT`` 0.8 = 0.32), and under tier
0's ``BASE_BUDGET`` 1.0. Flat, because a rider's strength is the blow's final
damage multiplier (RFC 0014 D-RIDERSCALE), not the skill's value, so nothing
in the effect scales it. Charged once per effect that carries a rider, not
once per distinct type: the refresh rule (RFC 0014 D-RIDERSTACK) is the
game's.
"""

CHAIN_BASE_POWER = 0.4
CHAIN_WINDOW_POWER = 0.8
CHAIN_WINDOW_REFERENCE_TURNS = 3.0
"""The window a chain prices ``CHAIN_BASE_POWER + CHAIN_WINDOW_POWER`` at: the clamp's top, 3 turns (RFC 0012 A6)."""
CONVERT_RATIO_POWER = 2.0
AURA_RADIUS_REFERENCE = 100.0
AURA_DISPOSITION_REFERENCE = 10.0
SHAPE_PRICE_SCALE = 20.0
"""What a shape at every contract maximum would spend before ``TIMED_DISCOUNT`` (RFC 0012 A7).

A tuning proposal, not a standing value: at the A7 clamp maximum a shape
prices about 1.2, over tier 0's budget and within tier 1's, and at neutral
near zero.
"""

BASE_BUDGET = 1.0
TIER_BUDGET_STEP = 0.5
LINEAGE_BUDGET_STEP = 0.25

BISECTION_STEPS = 8

NEUTRAL_MULTIPLIER = 1.0
NEUTRAL_ADDEND = 0.0
NEUTRAL_CHAIN_WINDOW_TURNS = clamps.CHAIN_WINDOW_TURNS_CLAMP[0]
NEUTRAL_CONVERT_RATIO = clamps.CONVERT_RATIO_CLAMP[0]
NEUTRAL_AURA_RADIUS = clamps.AURA_RADIUS_CLAMP[0]
# Disposition's power is V-shaped (abs(delta) / 10, minimized at 0), so neutral
# is the clamp-bounded value nearest zero -- not the clamp midpoint.
NEUTRAL_AURA_DISPOSITION_DELTA = max(
    clamps.AURA_DISPOSITION_DELTA_CLAMP[0], min(clamps.AURA_DISPOSITION_DELTA_CLAMP[1], 0.0)
)
NEUTRAL_SHAPE_RADIUS = clamps.SHAPE_RADIUS_CLAMP[0]
NEUTRAL_SHAPE_INTENSITY = clamps.SHAPE_INTENSITY_CLAMP[0]
NEUTRAL_SHAPE_DURATION_TICKS = clamps.SHAPE_DURATION_TICKS_CLAMP[0]

# Which way along a target is the buff: +1 when raising it helps the player, -1
# when lowering it does. Built the way ``clamps.CLAMPS`` is, and a test pins the
# two key sets equal. Direction is a judgment per target, not a legality range,
# so it is not a field on ``clamps.Clamp``: that is a dict key the prompt groups
# targets by, and a new field would regroup them and move the prompt hash.
_VERB_PARAM_DIRECTION: dict[str, int] = {"cost": -1, "range": 1, "cooldown_turns": -1, "power": 1}
_RESOURCE_STAT_DIRECTION: dict[str, int] = {"max": 1, "regen": 1}
_ATTRIBUTE_DIRECTION = 1

GOOD_DIRECTION: dict[str, int] = {
    **{f"verb.{verb}.{param}": _VERB_PARAM_DIRECTION[param] for verb in Verb for param in VERB_PARAMS},
    **{
        f"resource.{resource}.{stat}": _RESOURCE_STAT_DIRECTION[stat]
        for resource, stats in RESOURCE_STATS_BY_RESOURCE.items()
        for stat in stats
    },
    **{f"attr.{attribute}": _ATTRIBUTE_DIRECTION for attribute in ATTRIBUTES},
}


@dataclass(frozen=True)
class BudgetResolution:
    """What the budget did to a skill's effects, and what they cost afterwards."""

    effects: list[Effect]
    # The factor applied to the buff side only; a drawback is never scaled.
    scaled_by: float
    # The netted, floored total of ``effects``.
    power_total: float
    unreachable: bool


def normalize_effect(effect: Effect, *, tier: int | None = None) -> float:
    """The magnitude of an effect's power, never negative; ``is_drawback`` carries its sign.

    ``tier`` is the difficulty tier a ``when`` is measured at. Omitted, every
    conditional is priced as unmeasured, at its unconditional twin's price:
    the safe direction (spend up, credit down).
    """
    if isinstance(effect, SimpleEffect):
        base = _mul_power(effect.value) if effect.op is EffectOp.MUL else _add_power(effect)
        weighted = base * _weight_for(effect.target) * _duration_discount(effect.duration)
        return _conditional_discount(weighted, when=effect.when, tier=tier)
    if isinstance(effect, ChainEffect):
        return CHAIN_BASE_POWER + CHAIN_WINDOW_POWER * (effect.window_turns / CHAIN_WINDOW_REFERENCE_TURNS)
    if isinstance(effect, ConvertEffect):
        return effect.ratio * CONVERT_RATIO_POWER
    if isinstance(effect, ShapeEffect):
        return _shape_power(effect)
    if isinstance(effect, AuraEffect):
        spread = effect.radius / AURA_RADIUS_REFERENCE + abs(effect.disposition_delta) / AURA_DISPOSITION_REFERENCE
        return _conditional_discount(spread, when=effect.when, tier=tier)
    msg = f"unhandled effect form {type(effect).__name__}"
    raise TypeError(msg)


def is_drawback(effect: Effect) -> bool:
    """True when the effect moves its target the bad way (RFC 0012 proposal D-NET).

    Neutral (a multiplier of 1.0, an addend of 0.0) is neither side. ``set`` is
    refused upstream and chain, convert, aura and shape have no direction, so
    none of them is a drawback: a shape's price always stays on the spend side,
    where no credit nets it down. A non-positive multiplier is clamp-illegal and priced
    ``inf``; it stays on the spend side so it can never net to a negative price.
    A target outside ``GOOD_DIRECTION`` raises ``KeyError``, as ``clamps.CLAMPS``
    does in ``_add_power``.
    """
    if not isinstance(effect, SimpleEffect) or effect.op is EffectOp.SET:
        return False
    if effect.op is EffectOp.MUL:
        if effect.value <= 0:
            return False
        neutral = NEUTRAL_MULTIPLIER
    else:
        neutral = NEUTRAL_ADDEND
    return (effect.value - neutral) * GOOD_DIRECTION[effect.target] < 0


def power_total(effects: Sequence[Effect], *, tier: int | None) -> float:
    """Buffs' spend less drawbacks' credit, floored at zero (RFC 0012 proposal D-NET).

    ``tier`` is required so no caller prices a condition unmeasured by
    forgetting it; ``None`` asks for exactly that.

    Every effect that ``carries_rider`` adds ``RIDER_SURCHARGE`` to the spend,
    a drawback included, in a term of its own (RFC 0014 A1): no per-effect
    price moves, and with no typed effect the total is exactly what it was. A
    drawback in the same skill can net the surcharge down (D-NET), so a test
    that pins it uses a skill with none. The surcharge survives at neutral,
    so a skill of several typed effects can be ``unreachable`` at tier 0
    (four already floor at 1.2); that is accepted.
    """
    riders = sum(1 for effect in effects if carries_rider(effect))
    spend = (
        sum(normalize_effect(effect, tier=tier) for effect in effects if not is_drawback(effect))
        + RIDER_SURCHARGE * riders
    )
    credit = sum(_credit(effect, tier) for effect in effects if is_drawback(effect))
    return max(spend - credit, 0.0)


def resolve_budget(effects: Sequence[Effect], budget: float, *, tier: int | None) -> BudgetResolution:
    """Scale the buffs toward neutral until the netted total fits; hold every drawback as authored.

    A condition's hold fraction is a baseline property of its ``when``, which
    scaling never touches, so the price stays monotone in the scale factor.
    """
    total = power_total(effects, tier=tier)
    if total <= budget:
        return BudgetResolution(effects=list(effects), scaled_by=1.0, power_total=total, unreachable=False)

    # A drawback is held at its authored value; a buff is priced at neutral.
    floor = [effect if is_drawback(effect) else _at_neutral(effect) for effect in effects]
    floor_total = power_total(floor, tier=tier)
    if floor_total > budget:
        return BudgetResolution(effects=floor, scaled_by=0.0, power_total=floor_total, unreachable=True)

    pinned = [is_drawback(effect) or _crosses_neutral(effect) for effect in effects]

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
            if power_total(scaled(middle), tier=tier) <= budget:
                low = middle
            else:
                high = middle

    resolved = scaled(low)
    return BudgetResolution(
        effects=resolved,
        scaled_by=low,
        power_total=power_total(resolved, tier=tier),
        unreachable=False,
    )


def compute_budget(difficulty_tier: int, lineage_depth: int) -> float:
    return BASE_BUDGET + TIER_BUDGET_STEP * difficulty_tier + LINEAGE_BUDGET_STEP * lineage_depth


def fusion_basis(parents: Sequence[tuple[int, int]]) -> tuple[int, int]:
    """The ``(tier, depth)`` a fusion's skill is budgeted at (RFC 0015 A5, proposal D-FUSE).

    The pair of the parent with the larger ``compute_budget``, the first on a tie
    (callers list the elder first). Not ``(max tier, max depth)``: when one parent
    has the higher tier and the other the deeper lineage, that pair would spend
    more than either parent was allowed. It equals the max/max pair whenever one
    parent dominates, and it never lets the child out-spend the larger parent.
    ``compute_budget`` itself is unchanged: the fused skill's own lineage is two
    longer than the elder's, so the plain formula on it would exceed both parents.
    """
    return max(parents, key=lambda basis: compute_budget(*basis))


def _credit(effect: Effect, tier: int | None) -> float:
    """What a drawback pays back: an unconditional one, exactly what a buff of the same size would spend.

    One seam on purpose (D-NET in ARCHITECTURE.md).
    A conditional one credits its unconditional twin's price times the
    unfloored hold fraction, and nothing at all when its condition is
    unmeasured: a drawback gated by what the sim cannot evaluate, or what no
    shipped bot ever satisfies, may never land, so it banks no credit.
    """
    if not isinstance(effect, SimpleEffect | AuraEffect) or effect.when is None:
        return normalize_effect(effect, tier=tier)
    _, credit = _condition_factors(effect.when, tier)
    return _apply_factor(_unconditional_power(effect, tier), credit)


def _unconditional_power(effect: SimpleEffect | AuraEffect, tier: int | None) -> float:
    """R6's "full": the price of the same effect with its ``when`` cleared."""
    return normalize_effect(effect.model_copy(update={"when": None}), tier=tier)


def _condition_factors(when: Condition, tier: int | None) -> tuple[float, float]:
    """``(spend, credit)`` factors for a ``when``: unmeasured is ``(1.0, 0.0)``, measured ``(max(f, floor), f)``."""
    if tier is None or not check.is_measured(when, tier):
        return 1.0, 0.0
    fraction = check.hold_fraction(when, tier)
    return max(fraction, HOLD_FRACTION_FLOOR), fraction


def _apply_factor(power: float, factor: float) -> float:
    """``power * factor``, except an unaffordable ``inf`` stays ``inf``: ``inf * 0.0`` is ``nan``."""
    if math.isinf(power):
        return math.inf
    return power * factor


def _weight_for(path: str) -> float:
    return PATH_WEIGHT_OVERRIDES.get(path, DEFAULT_PATH_WEIGHT)


def _duration_discount(duration: Duration) -> float:
    """``"instant"`` pays in full; ``"while"`` and every ``{"turns": n}`` pay ``TIMED_DISCOUNT`` (RFC 0012 A6).

    The turn count is unpriced, as a millisecond length was. Explicit per form,
    so an object duration never reaches a ``str`` comparison by accident.
    """
    if duration == "instant":
        return 1.0
    if duration == "while" or isinstance(duration, DurationTurns):
        return TIMED_DISCOUNT
    msg = f"unhandled duration {duration!r}"
    raise TypeError(msg)


def _conditional_discount(power: float, *, when: Condition | None, tier: int | None) -> float:
    if when is None:
        return power
    spend, _ = _condition_factors(when, tier)
    return _apply_factor(power, spend)


def _mul_power(value: float) -> float:
    """A non-positive multiplier is nonsense the clamp check will refuse; price it as unaffordable."""
    return abs(math.log(value)) if value > 0 else math.inf


def _add_power(effect: SimpleEffect) -> float:
    low, high = clamps.CLAMPS[effect.target].add
    return abs(effect.value / (high - low)) * ADD_SPAN_SCALE


def _shape_power(effect: ShapeEffect) -> float:
    """RFC 0012 A7's price: intensity, area and duration over their contract maxima, always timed.

    No ``_duration_discount`` (a shape has no ``duration`` key and always
    lasts) and no ``_conditional_discount`` (it has no ``when``), so the price
    is tier-free.
    """
    return (
        SHAPE_PRICE_SCALE
        * (effect.intensity / WORLD_SCALE_MAX)
        * (effect.radius / SHAPE_RADIUS_MAX) ** 2
        * (effect.duration_ticks / SHAPE_DURATION_TICKS_MAX)
        * TIMED_DISCOUNT
    )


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
        # A whole number of turns, as the contract's strict field is; it steps among the clamp's 1, 2 and 3.
        window_turns = _toward(effect.window_turns, NEUTRAL_CHAIN_WINDOW_TURNS, factor)
        return effect.model_copy(update={"window_turns": round(window_turns)})
    if isinstance(effect, ConvertEffect):
        return effect.model_copy(update={"ratio": _toward(effect.ratio, NEUTRAL_CONVERT_RATIO, factor)})
    if isinstance(effect, ShapeEffect):
        return _shape_toward_neutral(effect, factor)
    if isinstance(effect, AuraEffect):
        return effect.model_copy(
            update={
                "radius": _toward(effect.radius, NEUTRAL_AURA_RADIUS, factor),
                "disposition_delta": _toward(effect.disposition_delta, NEUTRAL_AURA_DISPOSITION_DELTA, factor),
            }
        )
    msg = f"unhandled effect form {type(effect).__name__}"
    raise TypeError(msg)


def _shape_toward_neutral(effect: ShapeEffect, factor: float) -> ShapeEffect:
    """Each magnitude ``factor`` of the way from the clamp's lower bound, rounded to an integer (RFC 0012 A7).

    ``model_copy(update=...)`` does not validate what it attaches, so every
    field written here is an ``int`` inside its clamp: rounding a value
    between two integers in the clamp cannot leave it. Only the three
    magnitudes move; ``verb`` and ``damage_type`` stay as authored.
    """
    return effect.model_copy(
        update={
            "radius": round(_toward(effect.radius, NEUTRAL_SHAPE_RADIUS, factor)),
            "intensity": round(_toward(effect.intensity, NEUTRAL_SHAPE_INTENSITY, factor)),
            "duration_ticks": round(_toward(effect.duration_ticks, NEUTRAL_SHAPE_DURATION_TICKS, factor)),
        }
    )


def _toward(current: float, neutral: float, factor: float) -> float:
    return neutral + factor * (current - neutral)


def _crosses_neutral(effect: Effect) -> bool:
    """True when the effect already sits past its neutral point on the weak side.

    Scaling such an effect raises its power instead of lowering it, and every
    value between here and neutral is out of clamp anyway, so it cannot take
    part in the shared factor -- its cheapest legal form is neutral itself.
    A simple effect and a shape never cross: neither has a weak side here. A
    shape's neutral is its clamps' lower bounds, which equal the contract's,
    so a validated shape cannot sit below neutral (RFC 0012 A7).
    """
    if isinstance(effect, SimpleEffect | ShapeEffect):
        return False
    if isinstance(effect, ChainEffect):
        # Unreachable for a validated chain: the contract's minimum, 1 turn, is the neutral (RFC 0012 A6).
        return effect.window_turns < NEUTRAL_CHAIN_WINDOW_TURNS
    if isinstance(effect, ConvertEffect):
        return effect.ratio < NEUTRAL_CONVERT_RATIO
    if isinstance(effect, AuraEffect):
        return effect.radius < NEUTRAL_AURA_RADIUS
    msg = f"unhandled effect form {type(effect).__name__}"
    raise TypeError(msg)
