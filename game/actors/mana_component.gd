class_name ManaComponent
extends Node

## The pool a verb spends in combat, and the one thing in the game that never
## comes back on its own (D-MANA). Nothing regenerates it — meditation at a
## checkpoint and a death reset are the only refills — so this component has no
## `tick()` and no regen tunables at all.
##
## `current` goes negative: spending past empty is the red (D-RED), and how far
## below zero the pool sits is what prices the next roll. `percent()` therefore
## floors at -100.0 rather than 0.0, matching the contract's `mana_pct` range.

@export var mana_params: ManaParams = preload("res://resources/defaults/mana_params.tres")

var current := 0.0


func _ready() -> void:
	mana_params = mana_params.duplicate(true)
	reset()


func reset() -> void:
	current = mana_params.max_mana


func can_spend(amount: float) -> bool:
	return current >= amount


## Returns whether the full amount was available. An exempt verb still calls
## through here and simply ignores the answer, so the drain is recorded either
## way rather than silently skipped.
##
## The floor is one full pool below zero, not zero: a spend into the red deepens
## the deficit the next roll is priced against (D-RED), and that deficit is
## capped at one pool. Mirrors the oracle simulator's own
## `mana=max(state.mana - cost, -ceiling)` (D-SPLIT) so the two runtimes price
## the same attempt identically.
func spend(amount: float) -> bool:
	var affordable := can_spend(amount)
	current = maxf(-mana_params.max_mana, current - amount)
	return affordable


func refund(amount: float) -> void:
	current = minf(mana_params.max_mana, current + amount)


## Negative in the red, which is why this floors at -100.0 — `mana_pct` is a
## signed percentage in the contract (`event.json`), not a bar fill.
func percent() -> float:
	if mana_params.max_mana <= 0.0:
		return 0.0
	return clampf(current / mana_params.max_mana * 100.0, -100.0, 100.0)
