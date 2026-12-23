"""The abstract 1v1 round loop and the Monte Carlo wrapper over it (D-SIM).

One round is ``stats.ROUND_MS`` of game time: the bot names a verb, the pools
either pay for it or the attempt goes to the red (D-RED), the verb resolves, any
telegraphed attack lands or is dodged. There are two pools (RFC 0015 A1,
proposal D-POOLS, not yet in ARCHITECTURE.md): every verb's cost charges the
body, and mana is charged only by a fired skill's pour
(``stats.Arena.skill_mana_cost``, 0.0 in every production arena). A red is
rolled against the pool the verb was short in, body first, and reads that
pool's deficit; one exhaustion answers both. The body refills by
``stats.BODY_REGEN_PER_SECOND`` at the end of every round, a wait or a backlash
round included, through the red and up to its maximum (D-BODYFILL); mana does
not regenerate (D-MANA).
A strike that lands may be answered (RFC 0020 A2, proposal D-CLASH, not yet in
ARCHITECTURE.md): the enemy dodges, blocks or counters it, at most once between
its own attacks, on one draw against ``clash``'s odds (``_meet_strike``). A
dodge that avoids the enemy's attack leaves an opening, and the next strike
within two rounds cannot be answered. The enemy's body pool is not modeled: it
can always afford to react.
Nothing here models position -- reach, facing and spacing are Godot's problem
(D-SPLIT), and folding them in would make this a second, worse copy of the
game.

Randomness enters through one injected ``Roll`` so a whole simulation is
reproducible from its seed, and so a test can pin a formula without hunting for
a seed that happens to produce the branch it wants.

An effect's ``when`` (D-NET in ARCHITECTURE.md) is
evaluated over the modeled round state only (``modeled.RoundContext``), still
with no position model: ``play``'s optional ``per_round`` hook takes each
round's starting context and returns the arena that round resolves against.
``simulate`` uses it only for a skill with a gate (``stats.conditional_arenas``);
``round_history`` uses it to record a baseline's contexts. Without a hook the
loop is exactly the unconditional one, and ``last_verbs`` is not advanced.
"""

from __future__ import annotations

import enum
import random
from collections import Counter
from collections.abc import Callable, Mapping
from dataclasses import dataclass, replace

from isekai_oracle.balance import clash, gap, modeled, stats
from isekai_oracle.balance.policies import POLICIES, FightObservation, PolicyFn
from isekai_oracle.contract import opposition
from isekai_oracle.contract.common import MetBy, RedPool, Verb
from isekai_oracle.contract.skill import Skill
from isekai_oracle.domain.credit import GOVERNING_VERBS

Roll = Callable[[], float]
"""A draw in ``[0, 1)`` -- ``random.Random(seed).random`` in production, a constant in tests."""

PerRound = Callable[[modeled.RoundContext], stats.Arena]
"""Given one round's starting context, the arena that round resolves against."""

LastVerbs = tuple[Verb | None, Verb | None, Verb | None]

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

STRIKE_COOLDOWN_REFERENCE_TURNS = 1.0
"""The game's default strike recovery, at which the base hit chance holds exactly.

D-COOLDOWN converts a duration to turns at 700 ms/turn, rounding up: the game's
420 ms default strike recovery lands on 1 turn, which is this reference."""

STRIKE_BASE_HIT = 0.75
PROBABILITY_FLOOR = 0.05
PROBABILITY_CEIL = 0.95
"""Nothing is ever certain either way, so no skill can buy a guaranteed outcome."""

ENEMY_DISPOSITION = -0.5
"""Hostile by default, which is what makes intimidate land and persuade struggle."""

RED_CHANCE_FLOOR = 0.2
"""A red attempt is never a sure thing, but it is never hopeless either.

The floor a *neutral* body faces at a full deficit. ``RED_FLOOR_LIFT_PER_POINT``
moves it, and ``PROBABILITY_FLOOR`` is what keeps "never hopeless" true once it
has (D-ATTR).
"""

RED_FLOOR_LIFT_PER_POINT = 0.004
"""How much a verb's governing attribute lifts its red floor, per point off neutral.

Sized so the floor spans ``[0.0, 0.4]`` across the whole 0..100 attribute
scale, keeping ``RED_CHANCE_FLOOR`` at its exact midpoint -- a body that has
never trained the verb it is gambling on is as far below the flat curve as a
mastered one is above it. Mirrored by the game (#192) and tuned at hardening --
a D-SPLIT parity requirement.
"""

STRIKE_OPPOSITION_FACTOR: float = 2.0
"""What the gap curve is scaled by on a landed strike's HP damage (RFC 0013 A2, proposal D-OPPOSE).

Two, so an even fight (``gap`` exactly 0.5) multiplies by exactly 1.0 and the
multiplier spans ``(0, 2)``. Tuning, not contract: the game's plain strike (B1)
mirrors it -- a D-SPLIT parity requirement -- and a retune edits
``contract/fixtures/strike_opposition/`` in the same change.
"""

RED_LUCK_SHIFT_PER_POINT = 0.004
"""How far luck shifts the whole curve toward a certainty, per point off neutral.

Applied to the *gap* left to 1.0 rather than to the chance itself, so no amount
of luck can make a zero-deficit attempt more than certain, and so luck is worth
most exactly where the odds are worst. Mirrored by the game (#192) and tuned at
hardening -- a D-SPLIT parity requirement.
"""

EXHAUSTION_MAX = 100.0
EXHAUSTION_GAIN_PER_RED_FAILURE = 2.0
"""Gradual by design (D-EXHAUST: "continuous... no clean steps") -- 50 failures to fully exhaust.

Exhaustion rises on failed red rolls only (D-EXHAUST, #1171): damage taken adds none, in
the sim and in the game alike.
"""

ONSET_RAMP = 20.0
"""How far past a checkpoint exhaustion has to climb before that onset is a certainty."""

WOOZY_ONSET = 20.0
STEEPER_ODDS_ONSET = 40.0
DARK_ENERGY_ONSET = 60.0
BODILY_HARM_ONSET = 80.0
"""The ramp from here reaches certainty exactly at EXHAUSTION_MAX -- there is no checkpoint past it."""

STEEPER_ODDS_PENALTY = 0.2
WOOZY_COOLDOWN_MULTIPLIER = 1.5
"""Worsens the same round's strike cooldown and shrinks the effective dodge window by the same factor."""

DARK_ENERGY_BACKFIRE_CHANCE = 0.25
"""Tune-at-hardening value, mirrored by the game's ``ExhaustionParams`` (D-SPLIT)."""

DARK_ENERGY_POWER_MULTIPLIER = 1.5
"""Tune-at-hardening value, mirrored by the game's ``ExhaustionParams`` (D-SPLIT)."""

BACKLASH_ROUNDS = 2

SOCIAL_FACTORS: Mapping[Verb, float] = {
    # Ported from game/actors/social_resolution.gd::_social_will_damage. That function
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
    body: float
    """What every verb's cost is charged to (RFC 0015 A1); negative in the red."""
    mana: float
    """What a fired skill's pour is charged to (RFC 0015 A1); a skill-less fight never draws it."""
    enemy_hp: float
    enemy_will: float
    social_uses: int
    observed: bool
    exhaustion: float = 0.0
    backlash_rounds: int = 0
    last_verbs: LastVerbs = (None, None, None)
    """The policy's last three intents, most recent first; advanced only while ``play`` has a ``per_round`` hook."""
    enemy_reacted: bool = False
    """The enemy has reacted since its own last action, so it cannot again (RFC 0020 A2, proposal D-REACT)."""
    opening_rounds: int = 0
    """Player decisions left in which a strike on the enemy cannot be answered (RFC 0020 A2, proposal D-OPENING)."""


@dataclass(frozen=True, slots=True)
class _Attempt:
    """The player's side of a round as the enemy's attack finds it: the verb meant, and whether it took effect."""

    verb: Verb | None
    resolved: bool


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


def strike_hit_chance(cooldown_turns: float) -> float:
    """How reliably a swing connects: the player's own recovery, not the enemy's tell.

    Keeping the tier out of this is deliberate. When the telegraph drove both the
    dodge and the strike, the two compounded and the whole check collapsed into a
    tier reading -- every skill looked dominant at tier 3 and inert at tier 0.

    Part of the same joint calibration as ``stats.ENEMY_BASE_POWER`` and
    ``DODGE_WINDOW_REFERENCE_MS`` above -- see that constant's docstring for
    the measured win rates and seed this formula was tuned against.
    """
    if cooldown_turns <= 0.0:
        return PROBABILITY_CEIL
    return _clamped(STRIKE_BASE_HIT * (STRIKE_COOLDOWN_REFERENCE_TURNS / cooldown_turns))


def social_will_damage(verb: Verb, power: float) -> float:
    factor = SOCIAL_FACTORS.get(verb)
    if factor is None:
        return 0.0
    return max(0.0, power * factor)


def governing_attributes(verb: Verb) -> tuple[str, ...]:
    """Every attribute that averages ``verb``, in ``GOVERNING_VERBS`` order (D-ATTR).

    Imported from ``domain.credit`` rather than copied, unlike ``stats``'s
    deliberate mirror of the game's verb params: that mapping has a Godot-side
    counterpart D-SPLIT keeps independent, and this one has none -- it is the
    oracle's own definition of what an attribute means, and two copies could
    only disagree.

    Returns every match, not the first. ``deceive`` is governed by both ``wis``
    and ``cha``, and a first-match lookup would decide which silently, by dict
    order.
    """
    return tuple(attribute for attribute, verbs in GOVERNING_VERBS.items() if verb in verbs)


def strike_opposition_multiplier(arena: stats.Arena) -> float:
    """What a landed strike's HP damage is multiplied by for opposition (RFC 0013 A2, proposal D-OPPOSE).

    ``STRIKE_OPPOSITION_FACTOR * gap(attacker, target)``: the attacker's
    governing attribute for the strike, read from ``arena.attributes``, against
    the attribute the contract's opposition table opposes it with, read from
    ``arena.enemy_attributes``. The governing attribute is derived
    (``governing_attributes``) and the opposing one read
    (``opposition.opposing_attribute``), never restated here.

    Exactly ``1.0``, with no ``gap`` call, for an enemy with no attribute block
    (``enemy_attributes is None``), for a block that lacks the opposing
    attribute, and where the table has no row for the governing one -- so every
    arena built without a block fights exactly as before. Exactly ``1.0`` too
    for equal attributes, since ``gap(a, a) == 0.5``. A non-finite attribute
    raises ``ValueError`` (``gap.gap``).
    """
    if arena.enemy_attributes is None:
        return 1.0
    governing = governing_attributes(Verb.STRIKE)[0]
    opposing = opposition.opposing_attribute(governing)
    if opposing is None or opposing not in arena.enemy_attributes:
        return 1.0
    return STRIKE_OPPOSITION_FACTOR * gap.gap(arena.attributes[governing], arena.enemy_attributes[opposing])


def governing_attribute_value(verb: Verb, attributes: Mapping[str, float]) -> float:
    """The figure a verb's red odds read: the mean of every attribute governing it.

    Total over D-VERBS' thirteen -- every one of them appears in
    ``GOVERNING_VERBS`` -- which is why there is no empty-tuple branch here and
    a unit test holds that coverage rather than a runtime fallback hiding a gap
    in it.

    The mean, not the first match: ``deceive``'s two attributes are a deliberate
    statement that both matter for it, and dict order is no way to pick between
    them. This combination rule is mirrored by the game (#192) and tuned at
    hardening -- a D-SPLIT parity requirement, like the three constants above.
    """
    names = governing_attributes(verb)
    return sum(attributes[name] for name in names) / len(names)


def red_chance(
    deficit_pct: float,
    *,
    attribute: float = stats.NEUTRAL_ATTRIBUTE_VALUE,
    luck: float = stats.NEUTRAL_ATTRIBUTE_VALUE,
) -> float:
    """A certainty at zero deficit, falling toward a floor the governing attribute sets (D-ATTR).

    Two effects over D-RED's flat curve, both referenced to
    ``stats.NEUTRAL_ATTRIBUTE_VALUE`` so that a neutral body reproduces that
    curve exactly rather than approximately: the governing attribute lifts the
    floor the curve falls to, and luck shifts whatever is left toward a
    certainty. Zero deficit stays a certainty either way -- there is no gap for
    luck to close and the floor is never reached.
    """
    fraction = min(max(deficit_pct, 0.0), 100.0) / 100.0
    floor = RED_CHANCE_FLOOR + RED_FLOOR_LIFT_PER_POINT * (attribute - stats.NEUTRAL_ATTRIBUTE_VALUE)
    chance = 1.0 - (1.0 - floor) * fraction
    chance += RED_LUCK_SHIFT_PER_POINT * (luck - stats.NEUTRAL_ATTRIBUTE_VALUE) * (1.0 - chance)
    return min(1.0, max(PROBABILITY_FLOOR, chance))


def onset_chance(exhaustion: float, checkpoint: float) -> float:
    """Zero before ``checkpoint``, ramping to a certainty ``ONSET_RAMP`` past it."""
    if exhaustion < checkpoint:
        return 0.0
    return min(1.0, (exhaustion - checkpoint) / ONSET_RAMP)


def initial_state(arena: stats.Arena) -> RoundState:
    return RoundState(
        player_hp=arena.stats[stats.HP_MAX],
        body=arena.stats[stats.BODY_MAX],
        mana=arena.stats[stats.MANA_MAX],
        enemy_hp=stats.ENEMY_POOL,
        enemy_will=stats.ENEMY_POOL,
        social_uses=0,
        observed=False,
    )


def resolve_round(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    verb: Verb | None,
    telegraphed: bool,
) -> RoundState:
    if state.backlash_rounds > 0:
        after = replace(state, backlash_rounds=state.backlash_rounds - 1)
        after = _apply_attack(after, arena, roll, attempt=_Attempt(None, resolved=False), telegraphed=telegraphed)
        return _refill_body(after, arena)

    woozy = False
    resolved = True
    if verb is None:
        after = _apply_verb(state, arena, roll, verb=None)
    else:
        cost = arena.stats.get(stats.verb_cost_key(verb), 0.0)
        short = _short_pool(state, cost, arena.skill_mana_cost)
        if short is None:
            after = _spend(state, arena, verb)
            after = _apply_verb(after, arena, roll, verb=verb)
        else:
            after, woozy, resolved = _attempt_red(state, arena, roll, verb=verb, pool=short)
    attack_arena = _woozy_arena(arena) if woozy else arena
    after = _apply_attack(
        after, attack_arena, roll, attempt=_Attempt(verb, resolved=resolved), telegraphed=telegraphed
    )
    return _refill_body(after, arena)


def round_context(state: RoundState, arena: stats.Arena) -> modeled.RoundContext:
    """The modeled fields at a round's start, as percentages of the *base* arena's pools.

    The base arena carries only the effects applied always, so a condition
    that gates a pool's maximum cannot move the denominator it is read
    against. HP is floored at zero; mana may be negative in the red (D-RED).
    ``mana_pct`` reads the mana pool only, which a skill-less fight never
    draws (RFC 0015 A1); the body pool is deliberately not a modeled field
    (no ``body_pct`` in the ``when`` grammar, RFC 0015 S1).
    """
    return modeled.RoundContext(
        hp_pct=max(0.0, _pct_of_pool(state.player_hp, arena.stats[stats.HP_MAX])),
        mana_pct=_pct_of_pool(state.mana, arena.stats[stats.MANA_MAX]),
        exhaustion=state.exhaustion,
        target_will_pct=_pct_of_pool(state.enemy_will, stats.ENEMY_POOL),
        last_verbs=state.last_verbs,
    )


def play(
    arena: stats.Arena,
    policy: PolicyFn,
    roll: Roll,
    start: RoundState | None = None,
    *,
    per_round: PerRound | None = None,
) -> tuple[FightOutcome, int]:
    """One fight to its end. ``arena`` is the base; ``per_round``, when given, picks each round's arena.

    With a hook, the policy's intent joins ``last_verbs`` after every round,
    a backlash round included. The hook consumes no roll, so a hook that
    returns ``arena`` fights the same fight as no hook.
    """
    state = start if start is not None else initial_state(arena)
    for round_index in range(MAX_ROUNDS):
        telegraphed = is_telegraph_round(round_index)
        intent = policy(_observe(state, round_index, telegraphed=telegraphed))
        if per_round is None:
            state = resolve_round(state, arena, roll, verb=intent, telegraphed=telegraphed)
        else:
            prior = state.last_verbs
            round_arena = per_round(round_context(state, arena))
            state = resolve_round(state, round_arena, roll, verb=intent, telegraphed=telegraphed)
            state = replace(state, last_verbs=(intent, prior[0], prior[1]))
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
    """Play ``n`` fights of one policy against a tier-``tier`` enemy, with and without a skill.

    Always runs on ``stats.NEUTRAL_ATTRIBUTES``, and takes no parameter for
    them: a skill is judged on what it does, not on whose body it landed on, so
    the same skill has to score the same for every actor. A caller that wants a
    body-specific fight builds its own ``stats.arena_for(..., attributes)`` and
    drives ``play`` directly.

    Reads only ``skill.effects``. A modeled ``when`` is evaluated per round
    (``stats.conditional_arenas``); an unmodeled one is applied always. Every
    modeled ``when`` is gated here, including one no bot ever satisfies:
    applying an *unmeasured* condition always is ``check.check_balance``'s
    decision, made by handing this a copy of the skill with that ``when``
    cleared.

    The enemy here resists nothing (RFC 0012 A3), so a typed skill scores as
    its untyped twin; that is the enemy ``check.check_balance`` judges against.
    A fight against an enemy with a resist table -- a fight constant of the
    enemy, not a body attribute -- is ``simulate_arena`` over
    ``stats.arena_for(..., enemy_resist=...)``, or, for a skill with a gate,
    over ``stats.conditional_arenas(..., enemy_resist=...)``'s ``base`` with its
    ``arena_for_round`` as ``per_round``. No production caller builds one
    until B4 (#700).

    The enemy here has no attribute block either (RFC 0013 A2), so a strike
    reads no opposition (proposal D-RECORDGATE). It still reacts (RFC 0020 A2):
    it names no archetype, so at ``clash.DEFAULT_BASE_RATES``, and with neutral
    bodies on both sides those rates are the odds exactly. A fight against an enemy
    with attributes is ``simulate_arena`` over
    ``stats.arena_for(..., enemy_attributes=...)``, or over
    ``stats.conditional_arenas(..., enemy_attributes=...)``'s ``base`` with its
    ``arena_for_round``; no production caller builds one yet.
    """
    effects = skill.effects if skill is not None else None
    gated = stats.conditional_arenas(effects, tier)
    if gated is None:
        return simulate_arena(stats.arena_for(effects, tier), policy, seed=seed, n=n)
    return simulate_arena(gated.base, policy, seed=seed, n=n, per_round=gated.arena_for_round)


def simulate_arena(
    arena: stats.Arena,
    policy: str,
    *,
    seed: int,
    n: int = DEFAULT_TRIALS,
    per_round: PerRound | None = None,
) -> SimResult:
    """``simulate``'s Monte Carlo over an arena the caller built (RFC 0012 A3).

    ``arena`` is the base; ``per_round``, when given, picks each round's arena
    (``play``'s hook, as ``simulate`` passes it for a gated skill).

    Only a landed strike's HP damage reads ``arena.enemy_resist``, through
    ``stats.strike_damage_multiplier``; social will damage never does, and the
    enemy's damage to the player has no player resistance. A landed strike's
    HP damage alone also reads ``arena.attributes`` against
    ``arena.enemy_attributes``, through ``strike_opposition_multiplier``
    (RFC 0013 A2).

    The clash (RFC 0020 A2) reads ``arena.enemy_archetype`` and both bodies'
    attributes on every strike that lands (``_meet_strike``).
    """
    tally, rounds = _tally(arena, POLICIES[policy], seed=seed, n=n, per_round=per_round)

    return SimResult(
        wins=tally[FightOutcome.WIN],
        losses=tally[FightOutcome.LOSS],
        yields=tally[FightOutcome.YIELD],
        trials=n,
        mean_rounds=rounds / n,
    )


def round_history(policy: str, *, tier: int, seed: int, n: int = DEFAULT_TRIALS) -> Counter[modeled.RoundContext]:
    """Every round-start context of ``n`` skill-less fights, counted.

    D-NET (ARCHITECTURE.md): the baseline a hold
    fraction is measured over.

    The same rolls as ``simulate(None, policy, tier=tier, seed=seed, n=n)``:
    both go through ``_tally``, and recording a context consumes no roll. So
    the counts sum to that run's ``mean_rounds * n``.
    """
    arena = stats.arena_for(None, tier)
    history: Counter[modeled.RoundContext] = Counter()

    def record(context: modeled.RoundContext) -> stats.Arena:
        history[context] += 1
        return arena

    _tally(arena, POLICIES[policy], seed=seed, n=n, per_round=record)
    return history


def _tally(
    arena: stats.Arena, policy_fn: PolicyFn, *, seed: int, n: int, per_round: PerRound | None
) -> tuple[dict[FightOutcome, int], int]:
    """Play ``n`` seeded fights; the outcome counts and the total rounds fought."""
    roll = random.Random(seed).random
    tally = dict.fromkeys(FightOutcome, 0)
    rounds = 0
    for _ in range(n):
        outcome, fought = play(arena, policy_fn, roll, per_round=per_round)
        tally[outcome] += 1
        rounds += fought
    return tally, rounds


def _clamped(value: float) -> float:
    return min(PROBABILITY_CEIL, max(PROBABILITY_FLOOR, value))


def _observe(state: RoundState, round_index: int, *, telegraphed: bool) -> FightObservation:
    return FightObservation(
        round_index=round_index,
        telegraphed=telegraphed,
        body=state.body,
        mana=state.mana,
        player_hp=state.player_hp,
        enemy_hp=state.enemy_hp,
        enemy_will=state.enemy_will,
        observed=state.observed,
        social_uses=state.social_uses,
    )


def _spend(state: RoundState, arena: stats.Arena, verb: Verb) -> RoundState:
    """A paid verb: its cost off the body and a fired skill's pour off mana (RFC 0015 A1)."""
    return replace(
        state,
        body=state.body - arena.stats.get(stats.verb_cost_key(verb), 0.0),
        mana=state.mana - arena.skill_mana_cost,
    )


def _refill_body(state: RoundState, arena: stats.Arena) -> RoundState:
    """One round's slow refill of the body, capped at its maximum (D-BODYFILL)."""
    refill = stats.BODY_REGEN_PER_SECOND * stats.ROUND_MS / 1000
    return replace(state, body=min(arena.stats[stats.BODY_MAX], state.body + refill))


def _short_pool(state: RoundState, cost: float, pour: float) -> RedPool | None:
    """The pool a chosen verb cannot pay from, body checked first; ``None`` when both pay (RFC 0015 A1).

    There is no fallback between pools: a verb the body cannot pay rolls red on
    the body even with mana in hand (D-FALLBACK is another ticket).
    """
    if cost > state.body:
        return RedPool.BODY
    if pour > state.mana:
        return RedPool.MANA
    return None


def _pool_value(state: RoundState, pool: RedPool) -> float:
    return state.body if pool is RedPool.BODY else state.mana


def _pool_ceiling(arena: stats.Arena, pool: RedPool) -> float:
    return arena.stats[stats.BODY_MAX if pool is RedPool.BODY else stats.MANA_MAX]


def _pct_of_pool(value: float, ceiling: float) -> float:
    return value / ceiling * 100.0


def _deficit_pct(value: float, ceiling: float) -> float:
    """How far past empty a pool's ``value`` is, as a percentage of its ``ceiling``."""
    return _pct_of_pool(max(0.0, -value), ceiling)


def _woozy_arena(arena: stats.Arena) -> stats.Arena:
    """The same worsened cooldown/window this round's woozy onset applies to strike and dodge."""
    overridden = dict(arena.stats)
    overridden[stats.STRIKE_COOLDOWN_TURNS] *= WOOZY_COOLDOWN_MULTIPLIER
    overridden[stats.DODGE_WINDOW_MS] /= WOOZY_COOLDOWN_MULTIPLIER
    return replace(arena, stats=overridden)


def _rolls_onset(roll: Roll, exhaustion: float, checkpoint: float) -> bool:
    """Whether this attempt rolls into an onset checkpoint's effect (D-EXHAUST).

    Below the checkpoint the odds are zero and the ``and`` short-circuits -- no roll is
    consumed until exhaustion actually reaches it.
    """
    return exhaustion >= checkpoint and roll() < onset_chance(exhaustion, checkpoint)


def _attempt_red(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    verb: Verb,
    pool: RedPool = RedPool.BODY,
) -> tuple[RoundState, bool, bool]:
    """A verb attempted past an empty pool (D-RED): succeeds or fails on a seeded roll, at rising
    odds against the deficit ``pool`` already carries, over that pool's own maximum (RFC 0015 A1).
    Exhaustion checkpoints (D-EXHAUST) layer their own onset rolls on top -- woozy and steeper odds
    scoped to this same attempt regardless of outcome, dark energy's surge only on a success, and
    bodily harm only on a failure. One exhaustion answers both pools.

    Roll order: woozy onset, steeper-odds onset, the success/failure roll, then whichever of dark
    energy (success branch) or bodily harm (failure branch) the outcome calls for.

    Returns the state, whether woozy set in, and whether the verb resolved: whether the
    success/failure roll succeeded. A success that backfires still resolves.
    """
    chance = red_chance(
        _deficit_pct(_pool_value(state, pool), _pool_ceiling(arena, pool)),
        attribute=governing_attribute_value(verb, arena.attributes),
        luck=arena.attributes["lck"],
    )

    woozy = _rolls_onset(roll, state.exhaustion, WOOZY_ONSET)
    if _rolls_onset(roll, state.exhaustion, STEEPER_ODDS_ONSET):
        # A hard floor, not 0.0 -- stacked with a maxed deficit this would otherwise reach exactly
        # zero and turn every future attempt into a guaranteed failure with no way back out.
        chance = max(PROBABILITY_FLOOR, chance - STEEPER_ODDS_PENALTY)

    effective_arena = _woozy_arena(arena) if woozy else arena
    resolved = roll() < chance
    if resolved:
        after = _resolve_red_success(state, effective_arena, roll, verb=verb)
    else:
        after = _resolve_red_failure(state, roll, pool)

    return after, woozy, resolved


def _resolve_red_success(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    verb: Verb,
) -> RoundState:
    """A red attempt that beat its odds: the verb's cost joins the body's deficit, the skill's pour
    joins mana's, each floored at one full pool below empty (RFC 0015 A1), and the verb resolves, at
    a power bonus or a rare backfire if dark energy surges (D-EXHAUST). The two are exclusive -- one
    sub-roll decides between them, never both. ``arena`` already carries this round's woozy
    adjustment, if any -- its verb costs and pool maxima are unaffected by that, so the cost and the
    ceilings below still read correctly off it.
    """
    after = replace(
        state,
        body=max(state.body - arena.stats.get(stats.verb_cost_key(verb), 0.0), -arena.stats[stats.BODY_MAX]),
        mana=max(state.mana - arena.skill_mana_cost, -arena.stats[stats.MANA_MAX]),
    )
    power_scale = 1.0
    if _rolls_onset(roll, state.exhaustion, DARK_ENERGY_ONSET):
        if roll() < DARK_ENERGY_BACKFIRE_CHANCE:
            after = replace(after, backlash_rounds=BACKLASH_ROUNDS)
        else:
            power_scale = DARK_ENERGY_POWER_MULTIPLIER
    return _apply_verb(after, arena, roll, verb=verb, power_scale=power_scale)


def _resolve_red_failure(state: RoundState, roll: Roll, pool: RedPool) -> RoundState:
    """A red attempt that missed its odds: nothing is charged and nothing resolves, exhaustion
    rises, and the deficit the rolled ``pool`` already carries lands on HP if bodily harm's
    checkpoint is reached (D-EXHAUST, RFC 0015 A1).
    """
    after = replace(state, exhaustion=min(EXHAUSTION_MAX, state.exhaustion + EXHAUSTION_GAIN_PER_RED_FAILURE))
    if _rolls_onset(roll, state.exhaustion, BODILY_HARM_ONSET):
        after = replace(after, player_hp=after.player_hp - max(0.0, -_pool_value(state, pool)))
    return after


def _apply_verb(
    state: RoundState, arena: stats.Arena, roll: Roll, *, verb: Verb | None, power_scale: float = 1.0
) -> RoundState:
    if verb is Verb.STRIKE:
        return _apply_strike(state, arena, roll, power_scale=power_scale)
    if verb is Verb.OBSERVE:
        return replace(state, observed=True)
    if verb is Verb.PERSUADE or verb is Verb.INTIMIDATE:
        damage = social_will_damage(verb, arena.stats[stats.verb_power_key(verb)] * power_scale)
        return replace(state, enemy_will=state.enemy_will - damage, social_uses=state.social_uses + 1)
    return state


def _apply_strike(state: RoundState, arena: stats.Arena, roll: Roll, *, power_scale: float) -> RoundState:
    """A strike: the hit roll, then the enemy's answer to it, then the damage that answer lets through.

    A miss reaches nobody, so it draws no reaction and spends no opening. A
    dodge or a counter takes no HP; a block leaves
    ``clash.BLOCK_DAMAGE_MULTIPLIER`` of it (RFC 0020 A2, proposal D-REACT).

    A counter costs the striker nothing here. The game reads that cost off the
    pressure on the striker (proposal D-LADDER), and one non-boss body presses
    with a single ``gap``, below 1.0 and so under ``Clash.STUMBLE_PRESSURE``
    (1.2): the rung is always ``turned``, which costs nothing.
    """
    if roll() >= strike_hit_chance(arena.stats[stats.STRIKE_COOLDOWN_TURNS]):
        return state
    after, reaction = _meet_strike(state, arena, roll)
    if reaction in (MetBy.DODGE, MetBy.COUNTER):
        return after
    # The one damage step that reads opposition (RFC 0013 A2) and resistance (RFC 0012 A3), in that
    # order, as the game's strike (B1) does. Each is exactly 1.0 when absent -- no enemy attribute
    # block, an untyped strike -- so a fight without them is bit-identical.
    damage = (
        arena.stats[stats.STRIKE_POWER]
        * power_scale
        * (clash.BLOCK_DAMAGE_MULTIPLIER if reaction is MetBy.BLOCK else 1.0)
        * strike_opposition_multiplier(arena)
        * stats.strike_damage_multiplier(arena)
    )
    return replace(after, enemy_hp=after.enemy_hp - damage)


def _meet_strike(state: RoundState, arena: stats.Arena, roll: Roll) -> tuple[RoundState, MetBy]:
    """How the enemy answers a strike that landed, in the order of the game's ``Clash.react`` (RFC 0020 A2).

    An opening is asked first and spent by any strike that lands, so it is lost
    even on an enemy that had already reacted. Then whether the enemy still has
    its reaction. Neither draws, and nor does an enemy whose three odds are all
    zero; otherwise exactly one draw is walked over the odds.
    """
    if state.opening_rounds > 0:
        return replace(state, opening_rounds=0), MetBy.NONE
    if state.enemy_reacted:
        return state, MetBy.NONE
    odds = clash.chances(clash.base_rates(arena.enemy_archetype), arena.enemy_attributes, arena.attributes)
    if not any(odds[reaction] > 0.0 for reaction in clash.REACTIONS):
        return state, MetBy.NONE
    reaction = clash.pick(odds, roll())
    if reaction is MetBy.NONE:
        return state, reaction
    return replace(state, enemy_reacted=True), reaction


def _apply_attack(
    state: RoundState,
    arena: stats.Arena,
    roll: Roll,
    *,
    attempt: _Attempt,
    telegraphed: bool,
) -> RoundState:
    """The round's end: an opening ages, and on a telegraphed round the enemy attacks.

    The attack is the only action of its own the enemy takes here, so it is what
    gives the enemy its reaction back (RFC 0020 A2, proposal D-REACT). A dodge that
    avoids it leaves an opening for the next ``clash.OPENING_ROUNDS`` decisions
    (proposal D-OPENING), set after this round's ageing so both are whole.

    A dodge that failed its red roll still rolls to avoid the blow here, but
    opens nothing: in the game a failed red verb resolves nothing.
    """
    if state.opening_rounds > 0:
        state = replace(state, opening_rounds=state.opening_rounds - 1)
    if not telegraphed:
        return state
    state = replace(state, enemy_reacted=False)
    avoid_chance = dodge_avoid_chance(arena.stats[stats.DODGE_WINDOW_MS], arena.telegraph_ms)
    if attempt.verb is Verb.DODGE and roll() < avoid_chance:
        return replace(state, opening_rounds=clash.OPENING_ROUNDS) if attempt.resolved else state
    return replace(state, player_hp=state.player_hp - arena.enemy_power)


def _outcome(state: RoundState) -> FightOutcome | None:
    if state.enemy_will <= 0.0:
        return FightOutcome.YIELD
    if state.enemy_hp <= 0.0:
        return FightOutcome.WIN
    if state.player_hp <= 0.0:
        return FightOutcome.LOSS
    return None
