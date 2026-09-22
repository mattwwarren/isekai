class_name ExhaustionParams
extends Resource

## What spending into the red costs past the roll itself (D-EXHAUST). Every
## number here is a starting value, not a balance answer — the RFC defers the
## curves to hardening, so each one is `@export`ed and doc-commented rather than
## buried as a literal.
##
## D-SPLIT: these values mirror `oracle/isekai_oracle/balance/fight.py`'s own
## constants exactly (`ONSET_RAMP`, `EXHAUSTION_GAIN_PER_RED_FAILURE`,
## `EXHAUSTION_GAIN_PER_DAMAGE_PCT`, `WOOZY_COOLDOWN_MULTIPLIER`,
## `STEEPER_ODDS_PENALTY`, `PROBABILITY_FLOOR`, `DARK_ENERGY_BACKFIRE_CHANCE`,
## `DARK_ENERGY_POWER_MULTIPLIER`). The two runtimes are independent
## implementations of one set of rules, so retuning either side means retuning
## both — a drifted curve here is a simulator that no longer predicts the game.

## The four checkpoints, as exhaustion values. Catastrophe rolls as bodily harm
## until its own ticket lands, so it is declared but not yet consulted
## separately.
@export var woozy_at: float = 20.0
@export var steeper_odds_at: float = 40.0
@export var dark_energy_at: float = 60.0
@export var bodily_harm_at: float = 80.0
@export var catastrophe_at: float = 100.0

## How far past a checkpoint exhaustion has to climb before that checkpoint's
## effect is certain. Onset chance is `(exhaustion - checkpoint) / onset_ramp`,
## clamped — zero at the checkpoint itself, one at `onset_ramp` past it. Tune at
## hardening.
@export var onset_ramp: float = 20.0

## What one failed red roll adds to exhaustion. 50 failures to fully exhaust;
## the first pick of 20.0 produced an inescapable loss spiral in simulation.
## Tune at hardening.
@export var gain_per_failure: float = 2.0

## What a landed strike adds to its *victim's* exhaustion, per percentage point
## of the victim's `hp_max` the strike took (RFC 0006 A2b, mirroring the
## oracle's `_credit_damage_exhaustion`). Never applied to the bodily-harm
## checkpoint's self-inflicted damage — that stays on the failed-red channel
## alone. Tune at hardening.
@export var gain_per_damage_pct: float = 0.2

## Woozy: the acting verb's own `cooldown_ms` is multiplied by this for the
## attempt woozy fires on, and — for `dodge` alone — that same attempt's
## `window_ms` is *divided* by it, shrinking the i-frame window. Multiplicative,
## not additive. Tune at hardening.
@export var woozy_cooldown_multiplier: float = 1.5

## Steeper odds: what fires subtracts from this attempt's red chance, floored so
## a roll is never quite hopeless. Tune at hardening.
@export var steeper_odds_delta: float = -0.2
@export var steeper_odds_floor: float = 0.05

## Dark energy: a surge either multiplies this resolution's power or backfires
## into a canned backlash — never both. Tune at hardening.
@export var dark_energy_power_multiplier: float = 1.5
@export var dark_energy_backfire_chance: float = 0.25

## A backlash's `duration_turns` is turns in turn-based play and "the equivalent
## seconds" in real time (D-BACKLASH); `contract/schema/backlash.json` leaves
## that mapping to the game, so this is the conversion. Tune at hardening.
@export var real_time_seconds_per_turn: float = 3.0
