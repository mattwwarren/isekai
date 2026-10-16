"""The stat block a simulated fight starts from, and what an Effect does to it (D-SIM).

The balance check is stat-level, not a spatial replay: a skill is judged by what
its effects do to the handful of verb parameters and resource pools the abstract
round loop reads. Only ``SimpleEffect`` resolves here -- ``ChainEffect``,
``ConvertEffect`` and ``AuraEffect`` need a state model this loop deliberately
does not have (windows, pools feeding pools, spatial radius), so they pass
through unapplied rather than being approximated into a number nobody can defend.

The player defaults mirror ``game/resources/verb_params.gd`` and the game's own
mana params; the telegraph table mirrors
``game/resources/telegraph_params.gd``. D-SPLIT keeps the two runtimes
independent on purpose, so these are a deliberate copy, not a shared file --
retuning either side means retuning both.

Mana never regenerates on its own (D-MANA) -- meditation is the only refill,
and that lives outside this stat-level sim entirely.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Final

from isekai_oracle.contract.common import ATTRIBUTES, DamageType, EffectOp, Verb
from isekai_oracle.contract.effect import Effect, SimpleEffect
from isekai_oracle.skills import clamps

ROUND_MS = 500
"""How much game time one simulated round stands for."""

HP_MAX: Final[str] = "resource.hp.max"
MANA_MAX: Final[str] = "resource.mana.max"
HP_REGEN: Final[str] = "resource.hp.regen"
STRIKE_COOLDOWN_TURNS: Final[str] = "verb.strike.cooldown_turns"
STRIKE_POWER: Final[str] = "verb.strike.power"
DODGE_WINDOW_MS: Final[str] = "_dodge_window_ms"
"""The one definition of each stat key the round loop reads (bar the parameterised verb keys below).

Every one but ``DODGE_WINDOW_MS`` is a key of ``PLAYER_STATS`` and so must stay in
``contract.common.TARGET_PATHS``. ``DODGE_WINDOW_MS`` is internal and no Effect can address it.
"""


def verb_cost_key(verb: Verb) -> str:
    return f"verb.{verb}.cost"


def verb_power_key(verb: Verb) -> str:
    return f"verb.{verb}.power"


PLAYER_STATS: Mapping[str, float] = MappingProxyType(
    {
        verb_cost_key(Verb.DODGE): 22.0,
        verb_cost_key(Verb.STRIKE): 15.0,
        STRIKE_POWER: 12.0,
        STRIKE_COOLDOWN_TURNS: 1.0,
        verb_cost_key(Verb.OBSERVE): 3.0,
        verb_cost_key(Verb.PERSUADE): 18.0,
        verb_power_key(Verb.PERSUADE): 10.0,
        verb_cost_key(Verb.INTIMIDATE): 20.0,
        verb_power_key(Verb.INTIMIDATE): 14.0,
        MANA_MAX: 100.0,
        HP_MAX: 100.0,
        HP_REGEN: 0.0,
    }
)

_DODGE_WINDOW_MS = 260.0
"""Dodge's response window, which no Effect can address since D-WINDOW; the round loop still reads it."""

TELEGRAPH_TIER_MS: tuple[int, ...] = (900, 650, 450)
"""How long the enemy shows its intent per difficulty tier -- higher tier, faster tell."""

ENEMY_BASE_POWER = 14.0
"""Deliberate joint calibration, not a port of any ``game/`` constant.

The ticket's starting formula for enemy power (together with the starting
dodge-avoid and strike-hit formulas) saturated the ``dodge_strike`` policy's
win rate to ~1.0 at tier 0 and ~0.02 at tier 3. This value was tuned jointly
with ``fight.DODGE_WINDOW_REFERENCE_MS`` and ``fight.strike_hit_chance``'s
cooldown formula against the pre-mana regen economy that shipped at the time
(measured: ``fight.simulate(None, "dodge_strike", tier=<0..3>, seed=20260906,
n=1000)``). D-MANA/D-RED/D-EXHAUST (#183) removed that regen and added the
red and exhaustion, which re-measures ``dodge_strike``'s win rate sharply
lower without retuning this constant -- see the current pin in
``tests/unit/balance/test_calibration.py``.
"""
ENEMY_POWER_PER_TIER = 4.0
ENEMY_POOL = 100.0
"""The enemy's hp and will both start here; neither is a stat a player skill can move."""

NEUTRAL_ATTRIBUTE_VALUE: float = 50.0
"""The attribute value at which D-ATTR's curves are exactly D-RED's flat one.

The midpoint of the 0..100 proficiency scale, and the reference every attribute
effect in ``fight`` is expressed as a distance from -- which is what lets the
balance check simulate an unnamed body without inventing one. Mirrored by the
game (#192) and tuned at hardening -- a D-SPLIT parity requirement.
"""

NEUTRAL_ATTRIBUTES: Mapping[str, float] = MappingProxyType(
    {attribute: NEUTRAL_ATTRIBUTE_VALUE for attribute in ATTRIBUTES}
)
"""The attributes a fight runs with when the caller names none.

Derived from ``contract.common.ATTRIBUTES`` rather than restated, so a seventh
attribute added there cannot be missed here.

That coverage includes ``con``, which nothing in ``fight`` reads today: it grows
HP through ``vitals.hp_max_bonus`` and reaches this sim as ``resource.hp.max``
rather than as an attribute, and no verb is governed by it. It is carried anyway
because ``Arena.attributes`` holds *a body's* attributes, and the only real one a
caller has to hand -- ``credit_service.get_attribute_profile`` -- is all six. A
five-key default would be a shape no caller ever produces, and a curve that
later starts reading ``con`` would find it missing on the neutral body alone.
"""

NO_RESIST: Mapping[DamageType, float] = MappingProxyType({})
"""The enemy a fight runs against when the caller names no resist table: it resists nothing (RFC 0012 A3)."""


@dataclass(frozen=True, slots=True)
class Arena:
    """Everything about a fight that never changes once it starts.

    ``strike_type`` and ``enemy_resist`` (RFC 0012 A3) default to an untyped
    strike against an enemy that resists nothing, so every existing
    construction and ``dataclasses.replace`` is unchanged.
    """

    stats: Mapping[str, float]
    enemy_power: float
    telegraph_ms: float
    attributes: Mapping[str, float]
    strike_type: DamageType | None = None
    enemy_resist: Mapping[DamageType, float] = field(default_factory=lambda: NO_RESIST)


def enemy_power(tier: int) -> float:
    return ENEMY_BASE_POWER + ENEMY_POWER_PER_TIER * tier


def telegraph_ms(tier: int) -> int:
    """Out-of-range tiers clamp rather than fail, matching ``TelegraphParams.ms_for_tier``."""
    return TELEGRAPH_TIER_MS[min(max(tier, 0), len(TELEGRAPH_TIER_MS) - 1)]


def apply_effects(effects: Sequence[Effect] | None) -> dict[str, float]:
    """The base block with every simple effect resolved into it, in submission order.

    An effect addressing a legal target path the round loop does not read is
    inert: the balance check has no opinion about a stat it never consults.
    """
    resolved = dict(PLAYER_STATS)
    for effect in effects or ():
        if not isinstance(effect, SimpleEffect) or effect.target not in resolved:
            continue
        resolved[effect.target] = _resolve(resolved[effect.target], effect)
    return resolved


def strike_damage_type(effects: Sequence[Effect] | None) -> DamageType | None:
    """The type the sim's strike carries: the last typed ``SimpleEffect`` on ``STRIKE_POWER``, in submission order.

    Any such effect counts (R12), whatever its op or sign -- a negative
    ``add`` included -- and whether or not it has a ``when``, which this sim
    never reads. A typed effect on any other target is inert here. This is
    the parity point B4 (#700) must match in the game.
    """
    typed = [
        effect.damage_type
        for effect in effects or ()
        if isinstance(effect, SimpleEffect) and effect.target == STRIKE_POWER and effect.damage_type is not None
    ]
    return typed[-1] if typed else None


def strike_damage_multiplier(arena: Arena) -> float:
    """What a landed strike's HP damage is multiplied by: ``1 - resist`` for its type (RFC 0012 S2, A3).

    Exactly ``1.0`` for an untyped strike, for a type the enemy's table does
    not name, and for a type in ``clamps.DISABLED_DAMAGE_TYPES`` (no engine
    effect until it is enabled). The contract's resist range ``[-1, 1]`` makes
    this ``[0, 2]``.
    """
    if arena.strike_type is None or arena.strike_type in clamps.DISABLED_DAMAGE_TYPES:
        return 1.0
    return 1.0 - arena.enemy_resist.get(arena.strike_type, 0.0)


def arena_for(
    effects: Sequence[Effect] | None,
    tier: int,
    attributes: Mapping[str, float] | None = None,
    enemy_resist: Mapping[DamageType, float] | None = None,
) -> Arena:
    resolved = apply_effects(effects)
    # Seeded after apply_effects, and not a target path, so no Effect can reach it.
    resolved[DODGE_WINDOW_MS] = _DODGE_WINDOW_MS
    return Arena(
        stats=resolved,
        enemy_power=enemy_power(tier),
        telegraph_ms=float(telegraph_ms(tier)),
        attributes=attributes if attributes is not None else NEUTRAL_ATTRIBUTES,
        strike_type=strike_damage_type(effects),
        enemy_resist=enemy_resist if enemy_resist is not None else NO_RESIST,
    )


def _resolve(current: float, effect: SimpleEffect) -> float:
    if effect.op is EffectOp.ADD:
        return current + effect.value
    if effect.op is EffectOp.MUL:
        return current * effect.value
    return effect.value
