class_name ExhaustionComponent
extends Node

## What the red leaves behind (D-EXHAUST). Climbs only on a failed red roll and
## clears only on meditation or death — never on a spend, a refund, or a clock.
##
## Kept apart from `ManaComponent` rather than folded into it because the two
## pools have unrelated lifecycles: mana is spent and never regenerates, while
## exhaustion is credited by failure and wiped wholesale. Same
## one-component-per-concern shape `MovementComponent`/`HitFeedbackComponent`
## already follow.
##
## `current` is replicated (see the `ExhaustionComponent:current` entry in each
## actor scene's MultiplayerSynchronizer) for the same reason mana is: the
## authority is the only process that writes it, and everything that reads it
## draws on every peer.

const MAX_EXHAUSTION := 100.0

@export
var exhaustion_params: ExhaustionParams = preload("res://resources/defaults/exhaustion_params.tres")

var current := 0.0


func _ready() -> void:
	exhaustion_params = exhaustion_params.duplicate(true)
	reset()


func reset() -> void:
	current = 0.0


## Clears exhaustion by `depth` points, leaving whatever remains as residue
## (D-CALM, D-MEDITATE). Floored at zero rather than allowed negative: a
## depth deeper than the body's current exhaustion is a full clear, not a
## debt carried the other way. Unlike `reset()`, which death still uses for
## its own full clear, this is the shallower half of D-EXHAUST's two clears.
func clear_to_depth(depth: float) -> void:
	current = clampf(current - depth, 0.0, MAX_EXHAUSTION)


## Called with `ExhaustionParams.gain_per_failure` and nothing else — the
## amount is a tunable, so a bare literal at a call site would be a second copy
## of it. Clamped at the ceiling rather than left to overflow: exhaustion is a
## percentage in the contract's `event_ctx`, and a value past 100 would fail
## validation at submit time.
func credit_failure(amount: float) -> void:
	current = clampf(current + amount, 0.0, MAX_EXHAUSTION)


## RFC 0006 A2b: a landed strike credits its *victim's* exhaustion, at the same
## flat-per-percentage-of-`hp_max` rate as the oracle's `_credit_damage_exhaustion`.
## Never called for bodily harm's self-inflicted damage — that stays on
## `credit_failure` alone.
func credit_damage(amount: float, hp_max: float) -> void:
	var gain := RedRoll.damage_exhaustion_gain(
		amount, hp_max, exhaustion_params.gain_per_damage_pct
	)
	current = clampf(current + gain, 0.0, MAX_EXHAUSTION)


func percent() -> float:
	return current
