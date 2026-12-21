"""Vitality and resolve credit math for RFC 0004 A2 (#185). Pure functions, no I/O.

The third sibling of :mod:`isekai_oracle.domain.credit` and
:mod:`isekai_oracle.domain.skill_progress`, and a separate module for the
reason those two are separate from each other: its x-axis is neither weighted
verb uses nor skill fires but *how much of a pool a blow moved*. A verb use is
credited for the context it happened in; a vitality credit is credited for the
damage the body actually absorbed and walked away from.

What it deliberately does not restate is how an outcome is priced or where the
difficulty band sits. ``outcome_weight``, ``DIFFICULTY_MIN`` and
``DIFFICULTY_MAX`` are imported from ``credit`` so a retune of the credit model
retunes this one, rather than letting the two drift into disagreeing about what
a failure is worth.

The bonus curves are the one place this module is shaped unlike ``credit``:
``BASE_CURVES`` produces *multipliers* on verb parameters (identity at zero
proficiency), while these produce *additive* bonuses over a starting pool the
game owns (zero at zero proficiency, which is what the contract's
``minimum: 0`` on ``vitals`` asks for).

Constants
---------
``VITAL_POOL_COEF``
    Weight per whole pool moved. Sized so a blow that takes the entire pool
    lands exactly on ``DIFFICULTY_MAX`` and a blow that takes none sits on
    ``DIFFICULTY_MIN``: the band is the same one a verb use is held to, so a
    desperate survival is worth what a desperate dodge is worth.
``HP_MAX_BONUS_CAP`` / ``WILL_MAX_BONUS_CAP`` / ``MANA_MAX_BONUS_CAP``
    How much pool a fully-grown actor has earned, in the game's own units.
    Additive over the starting numbers, never a multiplier -- the oracle does
    not hold the base.
``VITALS_DECAY_RATE``
    What share of a death's skill debt the body also pays (D-DEATH). Half: a
    death costs the tree more than it costs the flesh.
``CALM_BONUS_CAP``
    How deep a fully-grown body meditates, over the base depth the game owns
    (D-CALM). In points of exhaustion on D-EXHAUST's 0..100 scale.
``LUCK_CREDIT_PER_SURVIVED_ROLL`` / ``CALM_CREDIT_PER_MEDITATION``
    Carry their own docstrings below rather than entries here, unlike their
    siblings: the first is one of the five figures B6 (#192) mirrors, and that
    list is only useful if each of the five is readable where it is defined;
    the second is the same kind of flat credit and is read the same way.

The last two functions are where D-ATTR's ``con`` and ``lck`` are read.
Deliberately here rather than in ``credit.attribute_means``: those four
attributes are the mean of governing verbs and these two are not, so folding
them into that comprehension would mean inventing verbs for them.
"""

from __future__ import annotations

from collections.abc import Mapping

from isekai_oracle.contract.common import Outcome, Verb
from isekai_oracle.contract.event import Event, RedRoll
from isekai_oracle.contract.floor import ATTRIBUTE_NEUTRAL, ATTRIBUTE_SCALE_MAX, ATTRIBUTE_SCALE_MIN
from isekai_oracle.domain.credit import (
    DEX_GOVERNING_GROUP,
    DIFFICULTY_MAX,
    DIFFICULTY_MIN,
    GOVERNING_VERBS,
    PCT_SCALE,
    attribute_means,
    is_idle,
    outcome_weight,
    proficiency_from_use_count,
    use_count_delta,
)
from isekai_oracle.domain.rounding import round_half_away_from_zero

VITAL_POOL_COEF: float = DIFFICULTY_MAX - DIFFICULTY_MIN

HP_MAX_BONUS_CAP: float = 50.0
WILL_MAX_BONUS_CAP: float = 50.0
MANA_MAX_BONUS_CAP: float = 50.0
BODY_MAX_BONUS_CAP: float = 50.0

UNTRAINED_PROFICIENCY: float = proficiency_from_use_count(0.0)
"""The proficiency a fresh ``vital_credit`` row starts at, and the floor decay returns a body to.

A death floors every vital kind here: a row wiped by one lands on it, with
``use_count`` 0. BODY and MANA are earned above this, not above zero, so a
floored pool and a fresh one report the same zero figure.
"""

BODY_CREDIT_SHARE: float = 1.0 / len(GOVERNING_VERBS[DEX_GOVERNING_GROUP])
"""Share of one dex-governing verb use the BODY accumulator takes.

One accumulator fed by four verbs, so it moves at roughly the pace the old
four-verb mean did. A placeholder: RFC 0015 defers every starting value to E1.
"""

CALM_BONUS_CAP: float = 100.0
"""How much exhaustion a maximally calm body clears beyond the base depth (D-CALM).

Unlike its three siblings the unit is not a pool ceiling but points of
exhaustion on D-EXHAUST's 0..100 scale, the same scale the game's
``ExhaustionComponent`` is built on. The base depth stays the game's to pick,
so this is additive over it and never a total; 100 is chosen so that whatever
base the game settles on, a fully-grown body's base plus bonus cannot fall
short of a full clear. The game clamps.
"""

VITALS_DECAY_RATE: float = 0.5

LUCK_CREDIT_PER_SURVIVED_ROLL: float = 1.0
"""Weighted credit one survived red roll is worth (D-ATTR).

Flat rather than deficit-weighted: the other two credit models price *how hard*
the thing was, but a red roll already priced itself -- a deeper deficit bought
worse odds, so surviving it is rarer rather than worth more. Mirrored by the
game (#192) and tuned at hardening -- a D-SPLIT parity requirement.
"""

CALM_CREDIT_PER_MEDITATION: float = 5.0
"""Weighted credit one credited meditation is worth (D-CALM).

Flat for a stricter reason than luck's: a meditation has no difficulty band, no
outcome and no duration to price, because D-CALM fixes that a body meditates
deeper and never longer. So the x-axis here is a plain count of credited
meditations, and the curve does the rest.

Sized against ``credit.LOGISTIC_M``: at 1.0 a body would need about ninety
credited meditations to reach the curve's midpoint, which no run reaches; at
5.0 it needs about eighteen. A documented placeholder tuned at hardening, the
same status ``LUCK_CREDIT_PER_SURVIVED_ROLL`` has.
"""


def pool_fraction_moved(prior_pct: float, current_pct: float) -> float:
    """How much of the pool the blow took, as a fraction of the whole.

    Clamped at zero on the way back up: a pool that refilled between two
    readings is healing, and crediting healing would pay the player for
    drinking rather than for enduring.
    """
    return max(prior_pct - current_pct, 0.0) / PCT_SCALE


def vital_difficulty_weight(fraction: float) -> float:
    """How hard the blow was, on ``credit``'s own ``[DIFFICULTY_MIN, DIFFICULTY_MAX]`` band.

    Linear in the fraction and clamped to the same band a verb use is held to,
    so the two credit models stay comparable: the floor keeps a glancing hit
    worth a full unit, and the ceiling stops one pathological blow buying a
    whole proficiency curve.
    """
    return min(max(DIFFICULTY_MIN + VITAL_POOL_COEF * fraction, DIFFICULTY_MIN), DIFFICULTY_MAX)


def vital_credit_delta(prior_pct: float, current_pct: float, outcome: Outcome, *, require_survival: bool) -> float:
    """Weighted credit one pool movement is worth: ``w_outcome * w_difficulty``.

    ``require_survival`` is what separates the two kinds. Vitality is damage
    taken *and survived*, so a blow that emptied the pool credits nothing --
    the body on the floor learned nothing from the one that put it there.
    Resolve has no such gate: a will driven to zero is the exchange completing,
    not a death.
    """
    if require_survival and current_pct <= 0.0:
        return 0.0
    fraction = pool_fraction_moved(prior_pct, current_pct)
    if fraction <= 0.0:
        return 0.0
    return outcome_weight(outcome) * vital_difficulty_weight(fraction)


def _bonus(proficiency: float, cap: float) -> float:
    fraction = min(max(proficiency, 0.0), PCT_SCALE) / PCT_SCALE
    return cap * fraction


def hp_max_bonus(vitality_proficiency: float) -> float:
    """Extra maximum HP earned by surviving damage."""
    return _bonus(vitality_proficiency, HP_MAX_BONUS_CAP)


def will_max_bonus(resolve_proficiency: float) -> float:
    """Extra maximum will earned by dealing or taking will damage."""
    return _bonus(resolve_proficiency, WILL_MAX_BONUS_CAP)


def _earned_bonus(proficiency: float, cap: float) -> float:
    """A bonus earned above the untrained baseline, so a floored or fresh body reports exactly zero."""
    clamped = min(proficiency, PCT_SCALE)
    return _bonus(clamped - UNTRAINED_PROFICIENCY, cap)


def body_max_bonus(body_proficiency: float) -> float:
    """Extra maximum body, earned by dodging, jumping, sneaking and parrying (D-ATTR, RFC 0015 A2)."""
    return _earned_bonus(body_proficiency, BODY_MAX_BONUS_CAP)


def mana_max_bonus(mana_proficiency: float) -> float:
    """Extra maximum mana, earned by mana spent in combat and survived (RFC 0015 A2)."""
    return _earned_bonus(mana_proficiency, MANA_MAX_BONUS_CAP)


def body_credit_delta(event: Event) -> float:
    """Weighted BODY credit one event is worth: its use, shared across the dex verbs.

    Zero for any verb outside ``GOVERNING_VERBS[DEX_GOVERNING_GROUP]``, so a strike or a
    social verb adds nothing to the body.
    """
    if event.verb not in GOVERNING_VERBS[DEX_GOVERNING_GROUP]:
        return 0.0
    return use_count_delta(event) * BODY_CREDIT_SHARE


def mana_spend_credit_delta(prior_pct: float, event: Event) -> float:
    """Weighted MANA credit for the mana this event's reading shows was spent, if the body survived it.

    ``build_ctx`` snapshots ``mana_pct`` before a cost is paid, so the drop
    between consecutive events N and N+1 is event N's spend. The credit is
    priced with the reading event N+1's outcome, id and survival gate; that is
    the accepted approximation of the vitality credit's shape (R6), pinned by
    tests. Idle events, survival at zero, and refills credit nothing.
    """
    if is_idle(event) or event.ctx.hp_pct <= 0.0:
        return 0.0
    if prior_pct - event.ctx.mana_pct <= 0.0:
        return 0.0
    return vital_credit_delta(prior_pct, event.ctx.mana_pct, event.outcome, require_survival=False)


def bonus_step_moved(before: float, after: float) -> bool:
    """Whether a reported figure crossed a whole point, the displayed-step rule (#784).

    A figure that moves inside one rounded point owes no growth frame: the
    game shows whole points, so the frame would change nothing the player sees.
    """
    return round_half_away_from_zero(before) != round_half_away_from_zero(after)


def calm_bonus(calm_proficiency: float) -> float:
    """Extra exhaustion a meditation clears, earned by having meditated before (D-CALM).

    The same curve shape as the three pool bonuses, over a different base: the
    game owns how deep an untrained body meditates, and this is what growth adds
    to it. Zero at zero proficiency, so a body with no meditation history is
    told nothing it could not have assumed.
    """
    return _bonus(calm_proficiency, CALM_BONUS_CAP)


def vitals_decay_amount(skill_decay_amount: float) -> float:
    """What a death costs each vital pool, given what it costs the skill tree (D-DEATH)."""
    return skill_decay_amount * VITALS_DECAY_RATE


def con_from_vitality(vitality_proficiency: float) -> float:
    """The ``con`` attribute, read off vitality's own stored proficiency (D-ATTR).

    Identity, and a named function rather than a bare read for
    ``mana_max_bonus``'s reason: the attribute has no pool of its own, so this
    is the whole definition of where it comes from. A second credit model for
    "toughness" would be measuring damage survived twice.
    """
    return vitality_proficiency


def luck_credit_delta(red: RedRoll | None) -> float:
    """Weighted credit one event's red roll is worth to ``lck`` (D-ATTR).

    ``None`` is the common case -- mana covered the cost, so no gamble was
    taken. A failed roll credits nothing rather than ``credit``'s fail floor:
    the other models credit a failed *attempt at a verb*, which taught the body
    something, while a lost red roll resolved nothing at all.
    """
    if red is None or not red.success:
        return 0.0
    return LUCK_CREDIT_PER_SURVIVED_ROLL


def attribute_on_neutral_scale(proficiency: float) -> float:
    """A proficiency restated as an attribute, on the scale a hostile's block and the gap curve share.

    Proficiency is a logistic over weighted use, so an untrained verb sits near
    1.7 and the 50 midpoint is about ninety uses away. A generated hostile's
    block centres on ``ATTRIBUTE_NEUTRAL`` and RFC 0012 calibrates the
    floor-zero roster so a neutral player sits near equality with it. Reported
    raw, a fresh player's ~2 against a hostile's ~50 made every strike
    ``2 * gap(2, 66)`` ~ 0.14 and every blow taken ~1.7x. So the untrained
    baseline is pinned to the neutral attribute and the two halves run linearly
    to the scale's ends: 0 stays 0 and a full 100 stays 100. A death floors a
    vital at the baseline, so only a row wiped before that floor still reads
    below neutral.

    Applied where an attribute is *reported* (``full_attribute_profile``). The
    pool bonuses (``body_max_bonus``, ``mana_max_bonus``) read their own
    ``vital_credit`` rows and keep raw proficiency: their curves are
    proficiency-shaped, with the untrained baseline as "nothing earned".
    """
    baseline = proficiency_from_use_count(0.0)
    clamped = min(max(proficiency, 0.0), PCT_SCALE)
    if clamped < baseline:
        below = ATTRIBUTE_NEUTRAL - ATTRIBUTE_SCALE_MIN
        return ATTRIBUTE_SCALE_MIN + below * clamped / baseline
    above = ATTRIBUTE_SCALE_MAX - ATTRIBUTE_NEUTRAL
    return ATTRIBUTE_NEUTRAL + above * (clamped - baseline) / (PCT_SCALE - baseline)


def full_attribute_profile(
    proficiencies: Mapping[Verb, float],
    vitality_proficiency: float | None,
    luck_proficiency: float | None,
) -> dict[str, float]:
    """All six of D-ATTR's attributes: ``attribute_means``'s four, plus ``con`` and ``lck``.

    Each is a proficiency restated by ``attribute_on_neutral_scale``, so an
    untrained body reports the neutral attribute on all six.

    A ``None`` proficiency is a kind the actor holds no ``vital_credit`` row
    for, and reports the curve's own untrained baseline for the reason
    ``attribute_means`` gives an unused verb one: a body that has never been
    hit is untested, not feeble.
    """
    baseline = proficiency_from_use_count(0.0)
    raw = attribute_means(proficiencies)
    raw["con"] = con_from_vitality(vitality_proficiency if vitality_proficiency is not None else baseline)
    raw["lck"] = luck_proficiency if luck_proficiency is not None else baseline
    return {attribute: attribute_on_neutral_scale(value) for attribute, value in raw.items()}
