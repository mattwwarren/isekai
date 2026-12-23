"""The stat block a simulated fight starts from, and what an Effect does to it (D-SIM).

The balance check is stat-level, not a spatial replay: a skill is judged by what
its effects do to the handful of verb parameters and resource pools the abstract
round loop reads. Only ``SimpleEffect`` resolves here -- ``ChainEffect``,
``ConvertEffect`` and ``AuraEffect`` need a state model this loop deliberately
does not have (windows, pools feeding pools, spatial radius), so they pass
through unapplied rather than being approximated into a number nobody can defend.
A ``ShapeEffect`` passes through too (RFC 0012 A7): a shape effect writes
terrain on a floor, and there is no position model here (D-SIM). A shape-only
skill therefore always passes the balance check, flagged ``unmodeled``, and the
budget's price is the only gate on a shape's power.

The player defaults mirror ``game/resources/verb_params.gd`` and the game's own
mana params; the telegraph table mirrors
``game/resources/telegraph_params.gd``. D-SPLIT keeps the two runtimes
independent on purpose, so these are a deliberate copy, not a shared file --
retuning either side means retuning both.

The body refills slowly in a fight, ``BODY_REGEN_PER_SECOND`` over each round's
``ROUND_MS`` (D-BODYFILL in ARCHITECTURE.md). Mana does not regenerate in combat
(D-MANA) -- its refills live outside this stat-level sim entirely. The body pool
(RFC 0015 A1) pays for every verb; mana pays only for a fired skill's pour
(``Arena.skill_mana_cost``). ``BODY_MAX``'s 150 mirrors the game's future body
params file (D-SPLIT parity; B1 mirrors 150).

An effect's ``when`` (D-NET in ARCHITECTURE.md):
``apply_effects`` builds the static block and applies every simple effect
regardless of its ``when``. ``conditional_arenas`` is the per-round view: a
simple effect on a stat the round loop reads whose ``when`` is *modeled*
(``modeled.is_modeled``) is a gate, re-resolved each round from that round's
context; an unmodeled ``when`` is applied always, because the sim holds its
field constant and cannot say when it holds. Deciding that a modeled ``when``
is *unmeasured* (no shipped bot ever holds it) and must also be applied always
is ``check``'s job, upstream: it hands the sim a copy of the skill with that
``when`` cleared.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field, replace
from types import MappingProxyType
from typing import Final

from isekai_oracle.balance import modeled
from isekai_oracle.contract import common
from isekai_oracle.contract.common import ATTRIBUTES, Condition, DamageType, EffectOp, Verb
from isekai_oracle.contract.effect import Effect, SimpleEffect
from isekai_oracle.contract.floor import ATTRIBUTE_NEUTRAL

ROUND_MS = 700
"""How much game time one simulated round stands for: one turn at speed 1.0 (D-COOLDOWN's 700 ms).

Mirrors ``BASE_INTERVAL_TICKS`` in ``game/combat/timeline_clock.gd`` (D-SPLIT).
"""

BODY_REGEN_PER_SECOND = 6.0
"""How fast a body refills in a fight (D-BODYFILL): tuning, not contract.

Mirrors ``in_combat_regen_per_second`` in ``game/resources/body_params.gd``
(D-SPLIT). Not a ``PLAYER_STATS`` key, because no Effect can target it.
"""

HP_MAX: Final[str] = "resource.hp.max"
MANA_MAX: Final[str] = "resource.mana.max"
BODY_MAX: Final[str] = "resource.body.max"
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
        BODY_MAX: 150.0,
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
lower without retuning this constant. RFC 0015 A1's body pool of 150 re-measures
it much higher again, still without retuning this constant (RFC 0015's E1 owns
that), and RFC 0020 A2's clash re-measures it lower -- see the current pin in
``tests/unit/balance/test_calibration.py``.
"""
ENEMY_POWER_PER_TIER = 4.0
ENEMY_POOL = 100.0
"""The enemy's hp and will both start here; neither is a stat a player skill can move."""

NEUTRAL_ATTRIBUTE_VALUE: float = float(ATTRIBUTE_NEUTRAL)
"""The attribute value at which D-ATTR's curves are exactly D-RED's flat one.

The midpoint of the 0..100 attribute scale, and the reference every attribute
effect in ``fight`` is expressed as a distance from -- which is what lets the
balance check simulate an unnamed body without inventing one. It is also what
an untrained body reports: ``vitals.attribute_on_neutral_scale`` pins the
untrained proficiency baseline (~1.7, not the proficiency scale's midpoint)
here, so the body this check simulates is the body a fresh player is.
Mirrored by the game (#192) and tuned at hardening -- a D-SPLIT parity
requirement.
"""

NEUTRAL_ATTRIBUTES: Mapping[str, float] = MappingProxyType(
    {attribute: NEUTRAL_ATTRIBUTE_VALUE for attribute in ATTRIBUTES}
)
"""The attributes a fight runs with when the caller names none.

Derived from ``contract.common.ATTRIBUTES`` rather than restated, so a seventh
attribute added there cannot be missed here.

That coverage includes ``con``, which nothing in ``fight`` reads of the player's
body: it grows HP through ``vitals.hp_max_bonus`` and reaches this sim as
``resource.hp.max`` rather than as an attribute, and no verb is governed by it.
An *enemy's* ``con`` is read since RFC 0013 A2 -- it opposes the strike, through
``Arena.enemy_attributes`` -- but that is the enemy's block, not this one. It is
carried anyway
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

    ``attributes`` is the player's body. ``enemy_attributes`` (RFC 0013 A2) is
    the enemy's attribute block, and defaults to ``None``: no block, against
    which ``fight.strike_opposition_multiplier`` is exactly 1.0, so a fight
    against an enemy nobody gave attributes is the fight it was before. It is
    deliberately not a neutral block, against which a strong body would hit
    harder than it does today.

    ``skill_mana_cost`` (RFC 0015 A1) is the mana a fired skill's
    ``costs.mana`` charges per resolved verb (proposal D-POOLS, RFC 0015, not
    yet in ARCHITECTURE.md); 0.0 is every arena any production caller builds.

    ``enemy_archetype`` (RFC 0020 A2, proposal D-ODDS, not yet in
    ARCHITECTURE.md) names the ``clash.BASE_RATES`` row the enemy reacts at.
    ``""`` names none, so the enemy reacts at ``clash.DEFAULT_BASE_RATES``; it
    is every arena any production caller builds.
    """

    stats: Mapping[str, float]
    enemy_power: float
    telegraph_ms: float
    attributes: Mapping[str, float]
    strike_type: DamageType | None = None
    enemy_resist: Mapping[DamageType, float] = field(default_factory=lambda: NO_RESIST)
    enemy_attributes: Mapping[str, float] | None = None
    skill_mana_cost: float = 0.0
    enemy_archetype: str = ""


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
    ``add`` included -- and whether or not it has a ``when``: the type is the
    skill's, fixed for the whole fight, so a gated typed effect
    (``conditional_arenas``) types the strike on a round its gate does not
    hold too. A typed effect on any other target is inert here. This is the
    parity point B4 (#700) must match in the game.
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
    not name, and for a type in ``common.DISABLED_DAMAGE_TYPES`` (no engine
    effect until it is enabled). The contract's resist range ``[-1, 1]`` makes
    this ``[0, 2]``.
    """
    if arena.strike_type is None or arena.strike_type in common.DISABLED_DAMAGE_TYPES:
        return 1.0
    return 1.0 - arena.enemy_resist.get(arena.strike_type, 0.0)


def arena_for(
    effects: Sequence[Effect] | None,
    tier: int,
    attributes: Mapping[str, float] | None = None,
    enemy_resist: Mapping[DamageType, float] | None = None,
    enemy_attributes: Mapping[str, float] | None = None,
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
        enemy_attributes=enemy_attributes,
    )


@dataclass(slots=True)
class ConditionalArenas:
    """The stat block per round for a skill with at least one gate, memoized by the gates' truth values.

    ``effects`` is the skill's whole list in submission order and ``gates``
    the ``(index, condition)`` of each gated effect, so every memoized arena
    is ``arena_for`` over the effects that apply that round, in their original
    order: the same rules, the same order, nothing re-derived.

    Every round's arena, ``base`` included, fights ``base``'s
    ``enemy_resist`` with ``base``'s ``strike_type``, which is
    ``strike_damage_type`` over the whole list (RFC 0012 A3, R12): a strike is
    typed by its skill, so a gated typed effect types it on a round its gate
    does not hold too. Every round's arena fights ``base``'s
    ``enemy_attributes`` too (RFC 0013 A2), carried by ``replace`` like the
    other two: the per-round rebuild through ``arena_for`` would otherwise
    drop the block. ``skill_mana_cost`` (RFC 0015 A1) and ``enemy_archetype``
    (RFC 0020 A2) are carried the same way.
    """

    base: Arena
    effects: tuple[Effect, ...]
    gates: tuple[tuple[int, Condition], ...]
    tier: int
    attributes: Mapping[str, float] | None
    _memo: dict[tuple[bool, ...], Arena] = field(default_factory=dict)

    def arena_for_round(self, context: modeled.RoundContext) -> Arena:
        truths = tuple(modeled.evaluate_round(condition, context) for _, condition in self.gates)
        arena = self._memo.get(truths)
        if arena is None:
            off = {index for (index, _), holds in zip(self.gates, truths, strict=True) if not holds}
            applied = [effect for index, effect in enumerate(self.effects) if index not in off]
            arena = replace(
                arena_for(applied, self.tier, self.attributes),
                strike_type=self.base.strike_type,
                enemy_resist=self.base.enemy_resist,
                enemy_attributes=self.base.enemy_attributes,
                skill_mana_cost=self.base.skill_mana_cost,
                enemy_archetype=self.base.enemy_archetype,
            )
            self._memo[truths] = arena
        return arena


def conditional_arenas(
    effects: Sequence[Effect] | None,
    tier: int,
    attributes: Mapping[str, float] | None = None,
    enemy_resist: Mapping[DamageType, float] | None = None,
    enemy_attributes: Mapping[str, float] | None = None,
) -> ConditionalArenas | None:
    """The per-round resolver for ``effects``, or ``None`` when nothing is gated (the static path).

    A gate is a ``SimpleEffect`` whose ``when`` is modeled and whose target is
    a ``PLAYER_STATS`` key. A modeled ``when`` on a stat the round loop never
    reads is inert either way, so it takes the static path and costs nothing
    per round. ``enemy_resist`` is ``arena_for``'s (RFC 0012 A3), and so is
    ``enemy_attributes`` (RFC 0013 A2), set on ``base`` through ``replace``
    rather than passed to ``arena_for``, so the call into ``arena_for`` keeps
    the four arguments it always had.
    """
    listed = tuple(effects or ())
    gates = tuple(
        (index, effect.when)
        for index, effect in enumerate(listed)
        if isinstance(effect, SimpleEffect)
        and effect.when is not None
        and effect.target in PLAYER_STATS
        and modeled.is_modeled(effect.when)
    )
    if not gates:
        return None
    gated = {index for index, _ in gates}
    always = [effect for index, effect in enumerate(listed) if index not in gated]
    return ConditionalArenas(
        base=replace(
            arena_for(always, tier, attributes, enemy_resist),
            strike_type=strike_damage_type(listed),
            enemy_attributes=enemy_attributes,
        ),
        effects=listed,
        gates=gates,
        tier=tier,
        attributes=attributes,
    )


def _resolve(current: float, effect: SimpleEffect) -> float:
    if effect.op is EffectOp.ADD:
        return current + effect.value
    if effect.op is EffectOp.MUL:
        return current * effect.value
    return effect.value
