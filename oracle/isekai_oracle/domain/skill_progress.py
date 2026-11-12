"""Skill progression math for RFC 0001 A6. Pure functions, no I/O.

The sibling of :mod:`isekai_oracle.domain.credit`, and deliberately a separate
module: ``credit`` scopes itself to *verb* proficiency, whose x-axis is weighted
verb uses. A skill's x-axis is its own cumulative fires, so it gets its own
curve, its own midpoint, and its own tunables. What it does *not* get is its own
notion of how hard a moment was -- ``fire_credit`` calls
``credit.difficulty_weight`` directly, so retuning the context model retunes
both sides at once rather than letting them drift.

The inverse curve is the piece with no counterpart in ``credit``. Decay is
expressed in proficiency points (that is the unit a player can be shown and
asked to distribute), but crediting runs off ``use_count``, so a decay that
touched only ``proficiency`` would be undone by the next fire.
``use_count_from_proficiency`` is what keeps the stored pair a pair.

Constants
---------
``SKILL_LOGISTIC_K`` / ``SKILL_LOGISTIC_M``
    Steepness and midpoint of a skill's proficiency curve. ``m = 60`` puts 50
    proficiency at 60 weighted fires -- steeper than a verb's 90, because a
    skill only fires when its motif matches, which is rarer than using a verb.
``FIRE_CREDIT``
    Base credit for one fire, before difficulty weighting.
``DORMANT_CREDIT_MULTIPLIER``
    How much faster a dormant skill relearns itself. Above 1.0 so a skill the
    player is deliberately dusting off comes back rather than staying buried
    under the skills they never stopped using.
``DORMANCY_FLOOR``
    The proficiency a skill falls dormant below and wakes at or above. One
    threshold rather than two: hysteresis would need a second constant to
    justify itself, and nothing yet needs it.
``EVOLUTION_THRESHOLD``
    The proficiency at which a skill has earned the right to evolve.
``EVOLVE_USAGE_GATE``
    The proficiency at which a held skill may be offered for a *picked*
    evolution on the level-up menu (RFC 0015 A4). A starting value that E1
    (#989) evaluates; the passive ``EVOLUTION_THRESHOLD`` is unchanged.
``FUSE_PAIR_COUNT``
    How many events must have paired two held skills before a level-up may offer
    them for a fusion (RFC 0015 A5, proposal D-FUSE). A starting value that E1
    (#989) evaluates, like ``EVOLVE_USAGE_GATE``.
``EFFECT_SCALE_MIN`` / ``EFFECT_SCALE_MAX``
    The band a skill's effects are scaled into by proficiency. The floor is
    well above zero: a granted skill the player barely knows is weak, never
    inert.
``DECAY_BASE`` / ``DECAY_PER_FLOOR`` / ``DECAY_CAP``
    Death's proficiency debt, linear in the floor it happened on and capped so
    a deep death cannot erase a whole build in one fall (D-DEATH).
``SLOT_MAX`` / ``SLOT_PRICE_BASE`` / ``SLOT_PRICE_GROWTH``
    The most slots a body holds, and the price of the next one in proficiency
    points (``slot_price``), paid at death out of the skills it does not keep
    (RFC 0011 A2). The prices are PLACEHOLDERS for E1 (#549).
"""

from __future__ import annotations

import math

from isekai_oracle.contract.event import Event
from isekai_oracle.domain import credit

SKILL_LOGISTIC_K: float = 0.045
SKILL_LOGISTIC_M: float = 60.0

FIRE_CREDIT: float = 1.0
DORMANT_CREDIT_MULTIPLIER: float = 2.0
DORMANCY_FLOOR: float = 15.0
EVOLVE_USAGE_GATE: float = 25.0
FUSE_PAIR_COUNT: int = 5
EVOLUTION_THRESHOLD: float = 75.0

EFFECT_SCALE_MIN: float = 0.6
EFFECT_SCALE_MAX: float = 1.0

DECAY_BASE: float = 10.0
DECAY_PER_FLOOR: float = 6.0
DECAY_CAP: float = 60.0

SLOT_MAX: int = 5
"""The most slots a body holds (RFC 0011 A2): never above the five ids one death frame can name."""

SLOT_PRICE_BASE: float = 20.0
"""What a body's second slot costs, in proficiency points. A PLACEHOLDER for E1 (#549) to evaluate."""

SLOT_PRICE_GROWTH: float = 2.0
"""Each further slot costs this many times the last (20 / 40 / 80 / 160). A PLACEHOLDER for E1 (#549) to evaluate."""

PCT_SCALE: float = 100.0

_EPS: float = 1e-6
"""How far inside ``(0, 100)`` an inverted proficiency is pulled before the log.

The logistic never actually reaches either end, so its inverse is infinite
there -- but decay can drive a stored proficiency to exactly 0, and that row
still has to carry a ``use_count`` Postgres will accept.
"""


def skill_proficiency_from_use_count(use_count: float) -> float:
    """Proficiency 0..100 on the logistic curve over cumulative weighted fires."""
    return PCT_SCALE / (1.0 + math.exp(-SKILL_LOGISTIC_K * (use_count - SKILL_LOGISTIC_M)))


def use_count_from_proficiency(proficiency: float) -> float:
    """The cumulative fires a proficiency implies -- the exact inverse of the curve above.

    Called after decay subtracts proficiency points, so that the row's two
    fields still describe the same point on one curve. Skipping this is the
    silent bug: the next fire would read the stale ``use_count`` and snap the
    proficiency straight back to where the decay started.
    """
    clamped = min(max(proficiency, _EPS), PCT_SCALE - _EPS)
    return SKILL_LOGISTIC_M + math.log(clamped / (PCT_SCALE - clamped)) / SKILL_LOGISTIC_K


def effect_scale_for_proficiency(proficiency: float) -> float:
    """How much of a skill's authored strength its owner can actually express.

    Linear across the band rather than logistic: the curve's diminishing
    returns are already spent on reaching the proficiency, and applying them
    twice would make the first half of every skill's life feel inert.
    """
    fraction = min(max(proficiency, 0.0), PCT_SCALE) / PCT_SCALE
    return EFFECT_SCALE_MIN + (EFFECT_SCALE_MAX - EFFECT_SCALE_MIN) * fraction


def decay_debt(floor: int) -> float:
    """The proficiency a death on ``floor`` costs, capped (D-DEATH)."""
    return min(DECAY_BASE + DECAY_PER_FLOOR * floor, DECAY_CAP)


def slot_price(slots: int) -> float:
    """What a body holding ``slots`` pays for one more, in proficiency points (RFC 0011 A2).

    Rounded to a whole number once, from the closed form, because the game
    shows the price with ``%.0f``: a fractional price would be shown as
    something it is not. Defined only where there is a slot to buy, from one
    up to one below ``SLOT_MAX``; anything else raises ``ValueError``. The base
    and growth are PLACEHOLDERS for E1 (#549) to evaluate.
    """
    if not 1 <= slots < SLOT_MAX:
        msg = f"no slot to buy from {slots} slots: a body holds 1 to {SLOT_MAX}"
        raise ValueError(msg)
    return float(round(SLOT_PRICE_BASE * SLOT_PRICE_GROWTH ** (slots - 1)))


def fire_credit(event: Event, *, dormant: bool) -> float:
    """Credit one skill fire, weighted by how hard the moment that triggered it was.

    Reuses ``credit.difficulty_weight`` rather than restating the context
    model, so a skill that fires while cornered at low health is worth more
    than the same skill firing in an empty room -- the same asymmetry D-CREDIT
    already applies to verbs. The event's *outcome* is deliberately not read:
    a fire is a motif matching, and the verb's own success or failure was
    already priced when that verb was credited.
    """
    dormancy = DORMANT_CREDIT_MULTIPLIER if dormant else 1.0
    return FIRE_CREDIT * credit.difficulty_weight(event) * dormancy
