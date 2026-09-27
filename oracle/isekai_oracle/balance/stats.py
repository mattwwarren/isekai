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
from dataclasses import dataclass
from types import MappingProxyType

from isekai_oracle.contract.common import ATTRIBUTES, EffectOp
from isekai_oracle.contract.effect import Effect, SimpleEffect

ROUND_MS = 500
"""How much game time one simulated round stands for."""

PLAYER_STATS: Mapping[str, float] = MappingProxyType(
    {
        "verb.dodge.cost": 22.0,
        "verb.strike.cost": 15.0,
        "verb.strike.power": 12.0,
        "verb.strike.cooldown_turns": 420.0,
        "verb.observe.cost": 3.0,
        "verb.persuade.cost": 18.0,
        "verb.persuade.power": 10.0,
        "verb.intimidate.cost": 20.0,
        "verb.intimidate.power": 14.0,
        "resource.mana.max": 100.0,
        "resource.hp.max": 100.0,
        "resource.hp.regen": 0.0,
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


@dataclass(frozen=True, slots=True)
class Arena:
    """Everything about a fight that never changes once it starts."""

    stats: Mapping[str, float]
    enemy_power: float
    telegraph_ms: float
    attributes: Mapping[str, float]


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


def arena_for(effects: Sequence[Effect] | None, tier: int, attributes: Mapping[str, float] | None = None) -> Arena:
    resolved = apply_effects(effects)
    # Seeded after apply_effects, and not a target path, so no Effect can reach it.
    resolved["_dodge_window_ms"] = _DODGE_WINDOW_MS
    return Arena(
        stats=resolved,
        enemy_power=enemy_power(tier),
        telegraph_ms=float(telegraph_ms(tier)),
        attributes=attributes if attributes is not None else NEUTRAL_ATTRIBUTES,
    )


def _resolve(current: float, effect: SimpleEffect) -> float:
    if effect.op is EffectOp.ADD:
        return current + effect.value
    if effect.op is EffectOp.MUL:
        return current * effect.value
    return effect.value
