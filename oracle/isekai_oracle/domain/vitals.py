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
"""

from __future__ import annotations

from isekai_oracle.contract.common import Outcome
from isekai_oracle.domain.credit import DIFFICULTY_MAX, DIFFICULTY_MIN, PCT_SCALE, outcome_weight

VITAL_POOL_COEF: float = DIFFICULTY_MAX - DIFFICULTY_MIN

HP_MAX_BONUS_CAP: float = 50.0
WILL_MAX_BONUS_CAP: float = 50.0
MANA_MAX_BONUS_CAP: float = 50.0

VITALS_DECAY_RATE: float = 0.5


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


def vital_credit_delta(
    prior_pct: float, current_pct: float, outcome: Outcome, *, require_survival: bool
) -> float:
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


def mana_max_bonus(dex: float) -> float:
    """Extra maximum mana, read off the derived ``dex`` attribute rather than a stored pool.

    Mana has no credit of its own: D-ATTR grows it through the same dexterity
    the dodging and sneaking verbs already average into, so this takes
    ``credit.attribute_means``'s figure and asks nothing new of the ingest path.
    """
    return _bonus(dex, MANA_MAX_BONUS_CAP)


def vitals_decay_amount(skill_decay_amount: float) -> float:
    """What a death costs each vital pool, given what it costs the skill tree (D-DEATH)."""
    return skill_decay_amount * VITALS_DECAY_RATE
