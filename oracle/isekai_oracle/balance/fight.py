"""The abstract 1v1 round loop and the Monte Carlo wrapper over it (D-SIM).

One round is ``stats.ROUND_MS`` of game time: the bot names a verb, stamina
either pays for it or the round becomes a wait, the verb resolves, any
telegraphed attack lands or is dodged, and stamina regenerates. Nothing here
models position -- reach, facing and spacing are Godot's problem (D-SPLIT), and
folding them in would make this a second, worse copy of the game.

Randomness enters through one injected ``Roll`` so a whole simulation is
reproducible from its seed, and so a test can pin a formula without hunting for
a seed that happens to produce the branch it wants.
"""

from __future__ import annotations

import enum
import random
from collections.abc import Callable, Mapping
from dataclasses import dataclass, replace

from isekai_oracle.balance import stats
from isekai_oracle.balance.policies import POLICIES, FightObservation, PolicyFn
from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.skill import Skill

Roll = Callable[[], float]
"""A draw in ``[0, 1)`` -- ``random.Random(seed).random`` in production, a constant in tests."""

MAX_ROUNDS = 120
"""A fight nobody can close is a loss: the descent does not reward a stalemate."""

DEFAULT_TRIALS = 1000
ENEMY_ATTACK_PERIOD_ROUNDS = 3

DODGE_WINDOW_REFERENCE_MS = 550.0
"""The i-frame window that would make a tier-0 dodge a certainty, if the ceiling allowed it.

Deliberate joint calibration with ``stats.ENEMY_BASE_POWER`` and
``strike_hit_chance``'s cooldown formula below -- not ported from ``game/``.
See ``stats.ENEMY_BASE_POWER`` for the full rationale and the measured
``dodge_strike`` win rates this tuning produces.
"""

TELEGRAPH_REFERENCE_MS = 900.0
"""Tier 0's tell. A dodge's chance is expressed relative to the most readable enemy."""

STRIKE_COOLDOWN_REFERENCE_MS = 420.0
"""The game's default strike recovery, at which the base hit chance holds exactly."""

STRIKE_BASE_HIT = 0.75
PROBABILITY_FLOOR = 0.05
PROBABILITY_CEIL = 0.95
"""Nothing is ever certain either way, so no skill can buy a guaranteed outcome."""

ENEMY_DISPOSITION = -0.5
"""Hostile by default, which is what makes intimidate land and persuade struggle."""

SOCIAL_FACTORS: Mapping[Verb, float] = {
    # Ported from game/actors/verb_controller.gd::_social_will_damage. That function
    # only applies a WIS-defence multiplier when the target `is PlayerActor`; the
    # player always attacks the enemy here, never the reverse, so no defence
    # multiplier applies -- the disposition factor is the whole formula.
    Verb.PERSUADE: 1.0 + ENEMY_DISPOSITION,
    Verb.INTIMIDATE: 1.0 - ENEMY_DISPOSITION,
}


class FightOutcome(enum.StrEnum):
    WIN = "win"
    LOSS = "loss"
    YIELD = "yield"


@dataclass(frozen=True, slots=True)
class RoundState:
    """Everything a fight carries from one round to the next."""

    player_hp: float
    stamina: float
    enemy_hp: float
    enemy_will: float
    social_uses: int
    observed: bool


@dataclass(frozen=True, slots=True)
class SimResult:
    """How a policy fared over ``trials`` fights. A yield counts as a win (D-SOCIAL)."""

    wins: int
    losses: int
    yields: int
    trials: int
    mean_rounds: float

    @property
    def win_rate(self) -> float:
        return (self.wins + self.yields) / self.trials


def is_telegraph_round(round_index: int) -> bool:
    return round_index % ENEMY_ATTACK_PERIOD_ROUNDS == ENEMY_ATTACK_PERIOD_ROUNDS - 1


def dodge_avoid_chance(window_ms: float, telegraph_ms: float) -> float:
    """A wider i-frame window helps; a faster tell hurts. Both relative to the reference fight."""
    raw = (window_ms / DODGE_WINDOW_REFERENCE_MS) * (telegraph_ms / TELEGRAPH_REFERENCE_MS)
    return _clamped(raw)


def strike_hit_chance(cooldown_ms: float) -> float:
    """How reliably a swing connects: the player's own recovery, not the enemy's tell.

    Keeping the tier out of this is deliberate. When the telegraph drove both the
    dodge and the strike, the two compounded and the whole check collapsed into a
    tier reading -- every skill looked dominant at tier 3 and inert at tier 0.

    Part of the same joint calibration as ``stats.ENEMY_BASE_POWER`` and
    ``DODGE_WINDOW_REFERENCE_MS`` above -- see that constant's docstring for
    the measured win rates and seed this formula was tuned against.
    """
    if cooldown_ms <= 0.0:
        return PROBABILITY_CEIL
    return _clamped(STRIKE_BASE_HIT * (STRIKE_COOLDOWN_REFERENCE_MS / cooldown_ms))


def social_will_damage(verb: Verb, power: float) -> float:
    factor = SOCIAL_FACTORS.get(verb)
    if factor is None:
        return 0.0
    return max(0.0, power * factor)


def initial_state(arena: stats.Arena) -> RoundState:
    return RoundState(
        player_hp=arena.stats["resource.hp.max"],
        stamina=arena.stats["resource.stamina.max"],
        enemy_hp=stats.ENEMY_POOL,
        enemy_will=stats.ENEMY_POOL,
        social_uses=0,
        observed=False,
    )


def affordable(stat_block: Mapping[str, float], verb: Verb, *, stamina: float) -> Verb | None:
    """The verb, or ``None`` when stamina cannot pay for it -- that round is a wait."""
    return verb if stat_block.get(f"verb.{verb}.cost", 0.0) <= stamina else None


def resolve_round(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    verb: Verb | None,
    telegraphed: bool,
) -> RoundState:
    after = _spend(state, arena, verb)
    after = _apply_verb(after, arena, roll, verb=verb)
    after = _apply_attack(after, arena, roll, verb=verb, telegraphed=telegraphed)
    ceiling = arena.stats["resource.stamina.max"]
    return replace(after, stamina=min(ceiling, after.stamina + stats.regen_per_round(arena.stats)))


def play(
    arena: stats.Arena,
    policy: PolicyFn,
    roll: Roll,
    start: RoundState | None = None,
) -> tuple[FightOutcome, int]:
    state = start if start is not None else initial_state(arena)
    for round_index in range(MAX_ROUNDS):
        telegraphed = is_telegraph_round(round_index)
        intent = policy(_observe(state, round_index, telegraphed=telegraphed))
        chosen = affordable(arena.stats, intent, stamina=state.stamina)
        state = resolve_round(state, arena, roll, verb=chosen, telegraphed=telegraphed)
        outcome = _outcome(state)
        if outcome is not None:
            return outcome, round_index + 1
    return FightOutcome.LOSS, MAX_ROUNDS


def simulate(
    skill: Skill | None,
    policy: str,
    *,
    tier: int,
    seed: int,
    n: int = DEFAULT_TRIALS,
) -> SimResult:
    """Play ``n`` fights of one policy against a tier-``tier`` enemy, with and without a skill."""
    policy_fn = POLICIES[policy]
    arena = stats.arena_for(skill.effects if skill is not None else None, tier)
    roll = random.Random(seed).random

    tally = {outcome: 0 for outcome in FightOutcome}
    rounds = 0
    for _ in range(n):
        outcome, fought = play(arena, policy_fn, roll)
        tally[outcome] += 1
        rounds += fought

    return SimResult(
        wins=tally[FightOutcome.WIN],
        losses=tally[FightOutcome.LOSS],
        yields=tally[FightOutcome.YIELD],
        trials=n,
        mean_rounds=rounds / n,
    )


def _clamped(value: float) -> float:
    return min(PROBABILITY_CEIL, max(PROBABILITY_FLOOR, value))


def _observe(state: RoundState, round_index: int, *, telegraphed: bool) -> FightObservation:
    return FightObservation(
        round_index=round_index,
        telegraphed=telegraphed,
        stamina=state.stamina,
        player_hp=state.player_hp,
        enemy_hp=state.enemy_hp,
        enemy_will=state.enemy_will,
        observed=state.observed,
        social_uses=state.social_uses,
    )


def _spend(state: RoundState, arena: stats.Arena, verb: Verb | None) -> RoundState:
    if verb is None:
        return state
    return replace(state, stamina=state.stamina - arena.stats.get(f"verb.{verb}.cost", 0.0))


def _apply_verb(state: RoundState, arena: stats.Arena, roll: Roll, *, verb: Verb | None) -> RoundState:
    if verb is Verb.STRIKE:
        if roll() >= strike_hit_chance(arena.stats["verb.strike.cooldown_ms"]):
            return state
        return replace(state, enemy_hp=state.enemy_hp - arena.stats["verb.strike.power"])
    if verb is Verb.OBSERVE:
        return replace(state, observed=True)
    if verb is Verb.PERSUADE or verb is Verb.INTIMIDATE:
        damage = social_will_damage(verb, arena.stats[f"verb.{verb}.power"])
        return replace(state, enemy_will=state.enemy_will - damage, social_uses=state.social_uses + 1)
    return state


def _apply_attack(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    verb: Verb | None,
    telegraphed: bool,
) -> RoundState:
    if not telegraphed:
        return state
    if verb is Verb.DODGE and roll() < dodge_avoid_chance(arena.stats["verb.dodge.window_ms"], arena.telegraph_ms):
        return state
    return replace(state, player_hp=state.player_hp - arena.enemy_power)


def _outcome(state: RoundState) -> FightOutcome | None:
    if state.enemy_will <= 0.0:
        return FightOutcome.YIELD
    if state.enemy_hp <= 0.0:
        return FightOutcome.WIN
    if state.player_hp <= 0.0:
        return FightOutcome.LOSS
    return None
