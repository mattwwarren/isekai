class_name ExhaustionComponent
extends Node

## What the red leaves behind (D-EXHAUST). Climbs only on a failed red roll and
## clears only on meditation or death — never on a spend, a refund, or a clock.
##
## Kept apart from `ManaComponent` rather than folded into it because the two
## pools have unrelated lifecycles: mana recovers on out-of-combat clock actions,
## while exhaustion is credited by failure and cleared only at a respite. Same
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
@export var tell_params: ExhaustionTellParams = preload(
	"res://resources/defaults/exhaustion_tell_params.tres"
)

var current := 0.0


func _ready() -> void:
	exhaustion_params = exhaustion_params.duplicate(true)
	tell_params = tell_params.duplicate(true)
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


## How this body's exhaustion reads before a checkpoint fires on it (RFC 0006
## B5): `base` pulled toward each checkpoint's tint by that checkpoint's own
## onset chance, in checkpoint order, so a later stage lands on top of the
## earlier ones. A pure reading of the replicated `current` with no latch, so
## meditation's clear walks it back down with nothing else to wire. Lives here
## rather than on `Actor` because it reads nothing but this component's state.
func tell_color(base: Color) -> Color:
	var tints := [
		tell_params.woozy_tint,
		tell_params.steeper_odds_tint,
		tell_params.dark_energy_tint,
		tell_params.bodily_harm_tint,
	]
	var checkpoints := _tell_checkpoints()
	var tint := base
	for i in checkpoints.size():
		tint = tint.lerp(tints[i], _onset(checkpoints[i]))
	tint.a = base.a
	return tint


## How far into the four checkpoints this body is, 0..1 — each checkpoint's
## onset chance weighted equally. Drives the tremor's amplitude only.
func tell_severity() -> float:
	var checkpoints := _tell_checkpoints()
	var total := 0.0
	for checkpoint in checkpoints:
		total += _onset(checkpoint)
	return total / checkpoints.size()


## A side-to-side sinusoid at `t_ms`, scaled by severity: still below woozy,
## never past `tremor_max_px`. Takes the clock as an argument so a test can
## sample the envelope without waiting on one.
func tremor_offset(t_ms: int) -> Vector2:
	if tell_params.tremor_period_ms <= 0.0:
		return Vector2.ZERO
	var phase := float(t_ms) / tell_params.tremor_period_ms * TAU
	return Vector2(sin(phase), 0.0) * tell_params.tremor_max_px * tell_severity()


## Catastrophe is left out on purpose: it still rolls as bodily harm
## (D-EXHAUST), so it gets no stage of its own.
func _tell_checkpoints() -> Array[float]:
	var params := exhaustion_params
	return [params.woozy_at, params.steeper_odds_at, params.dark_energy_at, params.bodily_harm_at]


func _onset(checkpoint: float) -> float:
	return RedRoll.onset_chance(current, checkpoint, exhaustion_params.onset_ramp)
