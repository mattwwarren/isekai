class_name ExhaustionParams
extends Resource

## What spending into the red costs past the roll itself (D-EXHAUST). Every
## number here is a starting value, not a balance answer — the RFC defers the
## curves to hardening, so each one is `@export`ed and doc-commented rather than
## buried as a literal.
##
## D-SPLIT: these values mirror `oracle/isekai_oracle/balance/fight.py`'s own
## constants exactly (`ONSET_RAMP`, `EXHAUSTION_GAIN_PER_RED_FAILURE`,
## `WOOZY_COOLDOWN_MULTIPLIER`, `STEEPER_ODDS_PENALTY`, `PROBABILITY_FLOOR`,
## `DARK_ENERGY_BACKFIRE_CHANCE`, `DARK_ENERGY_POWER_MULTIPLIER`). The two
## runtimes are independent implementations of one set of rules, so retuning
## either side means retuning both — a drifted curve here is a simulator that no
## longer predicts the game. `tiring_at` is the one value outside that list: it
## is game-only, a cue on the screen, and has no oracle twin.
##
## Exhaustion rises on failed red rolls only (D-EXHAUST, #1171). Damage taken
## adds none, so there is no hits-taken tunable here.

## The four checkpoints, as exhaustion values. Catastrophe rolls as bodily harm
## until its own ticket lands, so it is declared but not yet consulted
## separately.
@export var woozy_at: float = 20.0
@export var steeper_odds_at: float = 40.0
@export var dark_energy_at: float = 60.0
@export var bodily_harm_at: float = 80.0
@export var catastrophe_at: float = 100.0

## The early cue, shown below woozy: the status strip's "Tiring" entry appears at
## this exhaustion and gives way to woozy (#1171). Game-only, no oracle twin; not
## a checkpoint and never rolls.
@export var tiring_at: float = 10.0

## How far past a checkpoint exhaustion has to climb before that checkpoint's
## effect is certain. Onset chance is `(exhaustion - checkpoint) / onset_ramp`,
## clamped — zero at the checkpoint itself, one at `onset_ramp` past it. Tune at
## hardening.
@export var onset_ramp: float = 20.0

## What one failed red roll adds to exhaustion. 50 failures to fully exhaust;
## the first pick of 20.0 produced an inescapable loss spiral in simulation.
## Tune at hardening.
@export var gain_per_failure: float = 2.0

## Woozy: the acting verb's own `cooldown_turns` is multiplied by this for the
## attempt woozy fires on, rounded up (D-COOLDOWN). Multiplicative, not
## additive. Tune at hardening.
@export var woozy_cooldown_multiplier: float = 1.5

## Steeper odds: what fires subtracts from this attempt's red chance, floored so
## a roll is never quite hopeless. Tune at hardening.
@export var steeper_odds_delta: float = -0.2
@export var steeper_odds_floor: float = 0.05

## Dark energy: a surge either multiplies this resolution's power or backfires
## into a canned backlash — never both. Tune at hardening.
@export var dark_energy_power_multiplier: float = 1.5
@export var dark_energy_backfire_chance: float = 0.25
