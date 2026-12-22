"""Usage-credit math for RFC 0001 D-CREDIT. Pure functions, no I/O.

D-CREDIT: usage credit is logistic in cumulative use, difficulty-weighted by the
event's context snapshot, and nonzero on failure. Proficiency feeds verb
parameters through base curves before any generated skill exists.

Every tunable in the credit model lives here and only here; ``credit_service``
and the models import these names rather than restating a number. The module is
deliberately I/O-free so the curve can be pinned by unit tests that never touch
Postgres.

Constants
---------
``FAIL_CREDIT_FLOOR``
    Credit multiplier for a failed verb use. The configurable "fail fraction"
    of D-CREDIT: retune it freely, but it must stay above zero -- a failure that
    teaches nothing is the thing D-CREDIT exists to rule out.
``PARTIAL_CREDIT_WEIGHT``
    Credit multiplier for a partial outcome, between the fail floor and 1.0.
``IDLE_DIFFICULTY_WEIGHT``
    Difficulty weight for a use with no target and nothing hostile in range.
    Rolling in an empty room barely counts, so this short-circuits the general
    formula rather than feeding into it.
``DIFFICULTY_TELEGRAPH_COEF``
    Weight per telegraph tier: how much a faster tell raises the difficulty of
    reacting to it.
``DIFFICULTY_HP_COEF``
    Weight applied to missing HP. Acting at low health is harder, so credit
    scales with ``1 - hp`` rather than with ``hp``.
``DIFFICULTY_ENEMY_COEF`` / ``DIFFICULTY_ENEMY_CAP``
    Weight per hostile in range, and the count past which extra bodies stop
    adding difficulty (a seventh enemy does not make a dodge meaningfully
    harder than a fifth).
``SOCIAL_WILL_TELEGRAPH_SCALE``
    Social verbs have no telegraph to read, so the target's remaining will
    substitutes for one: ``floor(will_fraction * SCALE)`` yields a tier on the
    same scale, so breaking a strong will credits like dodging a fast tell.
``DIFFICULTY_MIN`` / ``DIFFICULTY_MAX``
    Clamp bounds on the difficulty weight. The floor keeps an easy-but-real use
    worth a full unit; the ceiling stops a pathological context from buying a
    whole proficiency curve in one event.
``LOGISTIC_K`` / ``LOGISTIC_M``
    Steepness and midpoint of the proficiency curve. ``m = 90`` puts 50
    proficiency at 90 weighted uses; ``k = 0.045`` puts ~2 at zero use and ~90
    at 140, then asymptotes -- the diminishing-returns shape D-CREDIT asks for.
``BASE_CURVES``
    Per-verb slopes, in units of proficiency fraction, applied to verb
    parameters before any skill effect. Kept as data so A3 can clamp the
    resulting modifier set exactly the way it clamps skill effects.
``VERB_PARAM_BASE``
    Each verb's base parameter values (D-SPLIT: a deliberate copy of
    ``game/resources/defaults/verb_params.tres``, mirroring ``balance/stats.py``'s
    own copy for a different consumer), covering exactly the ``(verb, param)``
    pairs ``BASE_CURVES`` names. Values use each contract field's units
    (including turns for cooldowns). ``base_curve_modifiers`` returns a
    multiplier, but ``VerbModifier`` carries an additive delta -- this is what
    ``verb_modifier_delta`` converts through.
``GOVERNING_VERBS``
    Which verbs each derived attribute averages. Attributes are computed, never
    stored, so this mapping is the whole definition. It covers four of the six
    attributes in ``contract.common.ATTRIBUTES``: ``con`` is grown by vitality
    credit and ``lck`` by reds survived (D-ATTR), so neither has governing verbs
    to average and neither belongs here.
"""

from __future__ import annotations

import math
from collections.abc import Mapping

from isekai_oracle.contract.common import Outcome, Verb
from isekai_oracle.contract.event import Event

FAIL_CREDIT_FLOOR: float = 0.3
PARTIAL_CREDIT_WEIGHT: float = 0.6
SUCCESS_CREDIT_WEIGHT: float = 1.0

IDLE_DIFFICULTY_WEIGHT: float = 0.1
DIFFICULTY_TELEGRAPH_COEF: float = 0.5
DIFFICULTY_HP_COEF: float = 0.8
DIFFICULTY_ENEMY_COEF: float = 0.15
DIFFICULTY_ENEMY_CAP: int = 5
SOCIAL_WILL_TELEGRAPH_SCALE: int = 3
DIFFICULTY_MIN: float = 1.0
DIFFICULTY_MAX: float = 4.0

LOGISTIC_K: float = 0.045
LOGISTIC_M: float = 90.0

PCT_SCALE: float = 100.0

_EPS: float = 1e-6
"""How far inside ``(0, 100)`` an inverted proficiency is pulled before the log.

The logistic never actually reaches either end, so its inverse is infinite
there -- but a row wiped before the decay floor can hold a stored proficiency
of exactly 0, and it still has to carry a ``use_count`` Postgres will accept. The same guard
``skill_progress`` keeps over its own curve.
"""

OUTCOME_WEIGHTS: dict[Outcome, float] = {
    Outcome.SUCCESS: SUCCESS_CREDIT_WEIGHT,
    Outcome.PARTIAL: PARTIAL_CREDIT_WEIGHT,
    Outcome.FAIL: FAIL_CREDIT_FLOOR,
}

SOCIAL_VERBS: frozenset[Verb] = frozenset(
    {Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE},
)

_SOCIAL_CURVE: dict[str, float] = {"power": 0.6, "cost": -0.3}
_COST_ONLY_CURVE: dict[str, float] = {"cost": -0.3}

BASE_CURVES: dict[Verb, dict[str, float]] = {
    Verb.DODGE: {"cost": -0.35, "range": 0.25},
    Verb.STRIKE: {"power": 0.5, "cooldown_turns": -0.25},
    Verb.PARRY: {},
    Verb.OBSERVE: {"cooldown_turns": -0.5, "range": 0.4},
    Verb.PERSUADE: dict(_SOCIAL_CURVE),
    Verb.INTIMIDATE: dict(_SOCIAL_CURVE),
    Verb.DECEIVE: dict(_SOCIAL_CURVE),
    Verb.SOOTHE: dict(_SOCIAL_CURVE),
    Verb.JUMP: dict(_COST_ONLY_CURVE),
    Verb.CROUCH: dict(_COST_ONLY_CURVE),
    Verb.SNEAK: dict(_COST_ONLY_CURVE),
    Verb.SPRINT: dict(_COST_ONLY_CURVE),
    Verb.BLOCK: dict(_COST_ONLY_CURVE),
}

# A deliberate copy of the game's base values in each contract field's units,
# scoped to exactly the (verb, param) pairs BASE_CURVES names. Cooldowns are
# contract turns here; the game converts the resulting additive delta to its
# legacy millisecond resource column at the boundary.
VERB_PARAM_BASE: dict[Verb, dict[str, float]] = {
    Verb.DODGE: {"cost": 22.0, "range": 140.0},
    Verb.STRIKE: {"power": 12.0, "cooldown_turns": 1.0},
    Verb.PARRY: {},
    Verb.OBSERVE: {"cooldown_turns": 2.0, "range": 260.0},
    Verb.PERSUADE: {"power": 10.0, "cost": 18.0},
    Verb.INTIMIDATE: {"power": 14.0, "cost": 20.0},
    Verb.DECEIVE: {"power": 12.0, "cost": 16.0},
    Verb.SOOTHE: {"power": 8.0, "cost": 14.0},
    Verb.JUMP: {"cost": 12.0},
    Verb.CROUCH: {"cost": 0.0},
    Verb.SNEAK: {"cost": 0.0},
    Verb.SPRINT: {"cost": 4.0},
    Verb.BLOCK: {"cost": 6.0},
}

# WIS's third slot is ``deceive``: the pre-flight resolution wrote
# "deceive-defense", which is not a D-VERBS id, and ``deceive`` is the only
# existing verb the phrase can name.
GOVERNING_VERBS: dict[str, tuple[Verb, ...]] = {
    "dex": (Verb.DODGE, Verb.JUMP, Verb.SNEAK, Verb.PARRY),
    "str": (Verb.STRIKE, Verb.BLOCK, Verb.SPRINT),
    "wis": (Verb.OBSERVE, Verb.CROUCH, Verb.DECEIVE),
    "cha": (Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE),
}

DEX_GOVERNING_GROUP = "dex"
"""The governing-group key for the verbs that grow the BODY pool."""


def outcome_weight(outcome: Outcome) -> float:
    """Credit multiplier for an outcome. Failure credits the floor, never zero."""
    return OUTCOME_WEIGHTS[outcome]


def _telegraph_tier(event: Event) -> int:
    """The difficulty tier this event's opposition presents.

    Social verbs read the target's remaining will instead of a telegraph: a
    target with no will reading presents tier 0, the same as an untelegraphed
    physical attack.
    """
    if event.verb in SOCIAL_VERBS:
        if event.ctx.target_will_pct is None:
            return 0
        return math.floor(event.ctx.target_will_pct / PCT_SCALE * SOCIAL_WILL_TELEGRAPH_SCALE)
    return event.ctx.telegraph_tier


def is_idle(event: Event) -> bool:
    """An idle use: no target and nothing hostile in range (the one definition)."""
    return event.target is None and event.ctx.enemies_in_range == 0


def difficulty_weight(event: Event) -> float:
    """How hard this verb use was, on ``[DIFFICULTY_MIN, DIFFICULTY_MAX]``.

    An idle use -- no target and nothing hostile in range -- short-circuits to
    ``IDLE_DIFFICULTY_WEIGHT`` and skips the clamp, so it lands below the floor
    the general formula is held to.
    """
    if is_idle(event):
        return IDLE_DIFFICULTY_WEIGHT

    raw = (
        1.0
        + DIFFICULTY_TELEGRAPH_COEF * _telegraph_tier(event)
        + DIFFICULTY_HP_COEF * (1.0 - event.ctx.hp_pct / PCT_SCALE)
        + DIFFICULTY_ENEMY_COEF * min(event.ctx.enemies_in_range, DIFFICULTY_ENEMY_CAP)
    )
    return min(max(raw, DIFFICULTY_MIN), DIFFICULTY_MAX)


def use_count_delta(event: Event) -> float:
    """Weighted use this event contributes: ``w_outcome * w_difficulty``."""
    return outcome_weight(event.outcome) * difficulty_weight(event)


def proficiency_from_use_count(use_count: float) -> float:
    """Proficiency 0..100 on the logistic curve over cumulative weighted use."""
    return PCT_SCALE / (1.0 + math.exp(-LOGISTIC_K * (use_count - LOGISTIC_M)))


def use_count_from_proficiency(proficiency: float) -> float:
    """The cumulative weighted use a proficiency implies -- the exact inverse of the curve above.

    Needed by vitals decay for the reason ``skill_progress`` needs its own
    inverse: decay is expressed in proficiency points, crediting runs off
    ``use_count``, and moving one without the other would let the next credited
    event snap the proficiency straight back to where the decay started.
    """
    clamped = min(max(proficiency, _EPS), PCT_SCALE - _EPS)
    return LOGISTIC_M + math.log(clamped / (PCT_SCALE - clamped)) / LOGISTIC_K


def base_curve_modifiers(verb: Verb, proficiency: float) -> dict[str, float]:
    """Verb-parameter multipliers implied by a proficiency, before any skill effect.

    Keys are contract target paths (``verb.<verb>.<param>``), so a caller can
    clamp this set exactly the way it clamps a skill's effects. Linear in
    ``proficiency / 100``, so proficiency 0 is the identity modifier.
    """
    fraction = proficiency / PCT_SCALE
    return {f"verb.{verb.value}.{param}": 1.0 + slope * fraction for param, slope in BASE_CURVES[verb].items()}


def verb_modifier_delta(verb: Verb, param: str, multiplier: float) -> float:
    """Convert a ``base_curve_modifiers`` multiplier into the additive delta ``VerbModifier`` carries.

    ``multiplier`` is a ratio around the identity 1.0; ``VerbModifier``'s fields
    are unit-scale offsets (ms, mana, pixels), so the conversion needs the
    verb's own base value: ``base * (multiplier - 1.0)``. A verb whose base is
    0.0 (crouch, sneak's ``cost``) always yields exactly 0.0, regardless of
    proficiency.
    """
    return VERB_PARAM_BASE[verb][param] * (multiplier - 1.0)


def attribute_means(proficiencies: Mapping[Verb, float]) -> dict[str, float]:
    """Derived attributes: the mean proficiency of each attribute's governing verbs.

    A verb absent from ``proficiencies`` counts as untrained, which is the
    curve's own zero-use value rather than 0 -- an actor who has never dodged
    still sits where the curve starts, not below it.
    """
    baseline = proficiency_from_use_count(0.0)
    means: dict[str, float] = {}
    for attribute, verbs in GOVERNING_VERBS.items():
        means[attribute] = sum(proficiencies.get(verb, baseline) for verb in verbs) / len(verbs)
    return means
