class_name RedRoll
extends RefCounted

## The roll a verb buys when the pool cannot pay for it (D-RED), and the
## exhaustion checkpoints that layer onto the same attempt (D-EXHAUST).
##
## Stateless and built per resolution, like `Attack` and `EffectInterpreter` —
## every entry point is static and takes the `RandomNumberGenerator` it draws
## from, so `VerbController` owns the seeding and this owns only the curves.
##
## D-SPLIT: every formula here is the twin of one in
## `oracle/isekai_oracle/balance/fight.py` (`red_chance`, `onset_chance`,
## `_deficit_pct`, `_rolls_onset`, and `_attempt_red`'s roll order). Two
## independent implementations of one rule set only stay honest if both are
## written down literally, so these are spelled out rather than approximated.

## A certainty at zero deficit, falling to this at a full pool in the red.
const CHANCE_FLOOR := 0.2
const PCT_MAX := 100.0

## The four checkpoint names `roll_checkpoints_pre`/`roll_checkpoints_post`
## answer with, so a caller never spells one as a literal.
const WOOZY := "woozy"
const STEEPER_ODDS := "steeper_odds"
const DARK_ENERGY := "dark_energy"
const BODILY_HARM := "bodily_harm"


## Certain at zero deficit, `CHANCE_FLOOR` at one full pool in the red, linear
## between. Mirrors `fight.red_chance`.
static func chance(deficit: float) -> float:
	var fraction := clampf(deficit, 0.0, PCT_MAX) / PCT_MAX
	return 1.0 - (1.0 - CHANCE_FLOOR) * fraction


## How deep in the red this actor already is, as a percentage of one full pool.
## The *accumulated* deficit, never the attempted verb's own cost: a success
## deepens `current`, and this is what reads that back on the next attempt.
## `pool_max` is the maximum of whichever pool the roll is priced against (body,
## RFC 0015 B1); the formula is the same for every pool.
static func deficit_pct(current: float, pool_max: float) -> float:
	if pool_max <= 0.0:
		return 0.0
	return clampf(maxf(0.0, -current) / pool_max * PCT_MAX, 0.0, PCT_MAX)


## The `ctx.red` record an Event carries for one attempt past empty (contract
## `red`): the deficit it was priced against, the chance it was rolled at, the
## outcome, and which pool the roll read (`RED_POOLS`). Built here rather than
## inline in `VerbController` so the verb controller keeps its line budget (C1).
static func record(deficit: float, rolled: Dictionary, success: bool, pool: String) -> Dictionary:
	return {"deficit_pct": deficit, "chance": rolled["chance"], "success": success, "pool": pool}


## The exhaustion a landed strike credits to the body it hit, as a percentage of
## that body's `hp_max`. Mirrors `fight._pct_of_pool`/`_credit_damage_exhaustion`
## (RFC 0006 A2b).
static func damage_exhaustion_gain(
	damage: float, hp_max: float, gain_per_damage_pct: float
) -> float:
	if hp_max <= 0.0:
		return 0.0
	return gain_per_damage_pct * (damage / hp_max * PCT_MAX)


## Zero below `checkpoint`, ramping to a certainty `ramp` past it. Mirrors
## `fight.onset_chance`.
static func onset_chance(exhaustion: float, checkpoint: float, ramp: float) -> float:
	if exhaustion < checkpoint or ramp <= 0.0:
		return 0.0
	return minf(1.0, (exhaustion - checkpoint) / ramp)


## Whether this attempt rolls into a checkpoint's effect. Below the checkpoint
## the short-circuit runs first and **no draw is consumed** — that is load-bearing
## for D-SPLIT replay parity, not an optimisation: a silently burned draw
## desyncs every later roll in the same resolution. Mirrors `fight._rolls_onset`.
static func rolls_onset(
	rng: RandomNumberGenerator, exhaustion: float, checkpoint: float, ramp: float
) -> bool:
	return exhaustion >= checkpoint and rng.randf() < onset_chance(exhaustion, checkpoint, ramp)


## `{"chance": float, "success": bool}`. `chance_override >= 0.0` supplies an
## already-adjusted chance (steeper odds' subtracted curve) instead of the raw
## one, so the caller never has to re-derive it.
static func attempt(
	deficit: float, rng: RandomNumberGenerator, chance_override: float = -1.0
) -> Dictionary:
	var odds := chance(deficit) if chance_override < 0.0 else chance_override
	return {"chance": odds, "success": rng.randf() < odds}


## The two checkpoints that must be known *before* the success/failure roll:
## woozy scopes to this same attempt either way, and steeper odds has to be able
## to move the chance the roll is made against. `{"woozy": bool,
## "steeper_odds": bool}`.
static func roll_checkpoints_pre(
	exhaustion: float, params: ExhaustionParams, rng: RandomNumberGenerator
) -> Dictionary:
	var woozy := rolls_onset(rng, exhaustion, params.woozy_at, params.onset_ramp)
	var steeper := rolls_onset(rng, exhaustion, params.steeper_odds_at, params.onset_ramp)
	return {WOOZY: woozy, STEEPER_ODDS: steeper}


## The two checkpoints the outcome picks between: dark energy only on a success,
## bodily harm only on a failure — never both, and never the other one's draw.
##
## On the failure path `exhaustion` is the value captured *before* this same
## failure's own `credit_failure` call, so a failure that crosses the bodily-harm
## checkpoint cannot also trigger it (A5, mirroring `fight._resolve_red_failure`).
## `{"dark_energy": bool, "bodily_harm": bool}`.
static func roll_checkpoints_post(
	exhaustion: float, params: ExhaustionParams, rng: RandomNumberGenerator, success: bool
) -> Dictionary:
	var dark_energy := false
	var bodily_harm := false
	if success:
		dark_energy = rolls_onset(rng, exhaustion, params.dark_energy_at, params.onset_ramp)
	else:
		bodily_harm = rolls_onset(rng, exhaustion, params.bodily_harm_at, params.onset_ramp)
	return {DARK_ENERGY: dark_energy, BODILY_HARM: bodily_harm}


## Steeper odds' adjusted chance: the raw curve less `steeper_odds_delta`,
## floored. A hard floor rather than 0.0 — stacked with a maxed deficit this
## would otherwise reach exactly zero and turn every later attempt into a
## guaranteed failure with no way back out.
static func steepened(raw_chance: float, params: ExhaustionParams) -> float:
	return maxf(params.steeper_odds_floor, raw_chance + params.steeper_odds_delta)
