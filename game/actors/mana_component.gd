class_name ManaComponent
extends Node

## The pool a verb spends in combat (D-MANA). Out of combat, completed actions
## restore it from the shared run clock at `out_of_combat_regen_per_second`;
## this component has no wall-clock tick, so idle time alone never restores it.
##
## `current` goes negative: spending past empty is the red (D-RED), and how far
## below zero the pool sits is what prices the next roll. `percent()` therefore
## floors at -100.0 rather than 0.0, matching the contract's `mana_pct` range.

## The `red.pool` value a roll against this pool stamps (contract `RED_POOLS`).
const POOL := "mana"

@export var mana_params: ManaParams = preload("res://resources/defaults/mana_params.tres")

var current := 0.0
var _arithmetic := PoolArithmetic.new()

## The vitals credit engine's own delta bookkeeping against `mana_params.max_mana`
## (D-VITALS, RFC 0004 B2). Deliberately not a captured base: `RunState`'s
## survival upgrade and `DebugLoadout`'s dev flag both write this same field on
## their own, and a base-plus-bonus write would silently discard whichever of
## them had already run. Applying only the change since the last vitals frame
## composes with both by construction.
var _applied_vitals_mana_bonus := 0.0


func _ready() -> void:
	mana_params = mana_params.duplicate(true)
	reset()


func reset() -> void:
	current = mana_params.max_mana


## A repeated frame carrying the same bonus is a no-op, and a smaller bonus
## (D-DEATH decay) moves the pool down by exactly the difference — never
## touching what another writer independently added.
func apply_max_mana_bonus(bonus: float) -> void:
	mana_params.max_mana += bonus - _applied_vitals_mana_bonus
	_applied_vitals_mana_bonus = bonus


func can_spend(amount: float) -> bool:
	_sync_arithmetic()
	return _arithmetic.can_spend(amount)


## Returns whether the full amount was available. An exempt verb still calls
## through here and simply ignores the answer, so the drain is recorded either
## way rather than silently skipped.
##
## The floor is one full pool below zero, not zero: a spend into the red deepens
## the deficit the next roll is priced against (D-RED), and that deficit is
## capped at one pool. Mirrors the oracle simulator's own
## `mana=max(state.mana - cost, -ceiling)` (D-SPLIT) so the two runtimes price
## the same attempt identically. The arithmetic itself is `PoolArithmetic`'s,
## shared with `BodyComponent`.
func spend(amount: float) -> bool:
	_sync_arithmetic()
	var affordable := _arithmetic.spend(amount)
	current = _arithmetic.current
	return affordable


func refund(amount: float) -> void:
	_sync_arithmetic()
	_arithmetic.refund(amount)
	current = _arithmetic.current


## Out-of-combat actions advance the shared clock in millisecond ticks. Recover
## at the configured rate for that elapsed action time, through the red as well.
func recharge_out_of_combat(elapsed_ticks: int) -> void:
	if elapsed_ticks <= 0:
		return
	_sync_arithmetic()
	_arithmetic.recharge_out_of_combat(elapsed_ticks)
	current = _arithmetic.current


## Negative in the red, which is why this floors at -100.0 — `mana_pct` is a
## signed percentage in the contract (`event.json`), not a bar fill.
func percent() -> float:
	_sync_arithmetic()
	return _arithmetic.percent()


## `max_mana` is written by other systems at any time (`apply_max_mana_bonus`,
## `RunUpgrades`, `DebugLoadout`), so the arithmetic is re-pointed at it on every
## call rather than cached.
func _sync_arithmetic() -> void:
	_arithmetic.maximum = mana_params.max_mana
	_arithmetic.regen_per_second = mana_params.out_of_combat_regen_per_second
	_arithmetic.current = current
