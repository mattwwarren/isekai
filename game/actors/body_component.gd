class_name BodyComponent
extends Node

## The pool a verb spends in combat (RFC 0015 B1, proposal D-BODYCOST). Every
## actor carries one (D-POOLS). It mirrors `ManaComponent`'s shape: out of combat,
## completed actions restore it from the shared run clock at
## `out_of_combat_regen_per_second`. Unlike mana it also refills in a fight, at the
## slower `in_combat_regen_per_second` as the fight's turns pass (D-BODYFILL). This
## component has no wall-clock tick, so idle time alone never restores it.
##
## `current` goes negative: spending past empty is the red (D-RED), and how far
## below zero the pool sits is what prices the next roll. `percent()` therefore
## floors at -100.0 rather than 0.0, matching the contract's `body_pct` range.

## What `spend` and `refund` really moved, past the floor and the cap (RFC 0021 T1):
## read by the bot report. Neither refill nor `reset` announces anything.
signal spent(amount: float)
signal refunded(amount: float)

## The `red.pool` value a roll against this pool stamps (contract `RED_POOLS`).
const POOL := "body"

@export var body_params: BodyParams = preload("res://resources/defaults/body_params.tres")

var current := 0.0
var _arithmetic := PoolArithmetic.new()

## The vitals credit engine's own delta bookkeeping against `body_params.max_body`
## (D-VITALS, RFC 0004 B2). Applying only the change since the last vitals frame
## composes with any other writer of `max_body` by construction, as
## `ManaComponent` does for mana.
var _applied_vitals_body_bonus := 0.0


## Copies the shared default at construction, not in `_ready`: a replicated
## mirror has `body_params:max_body` written before its `_ready` runs, and a
## write made that early lands on the preloaded default and leaks into every
## later body (the networking suite's late joiner, RFC 0015 B1).
func _init() -> void:
	body_params = body_params.duplicate(true)


func _ready() -> void:
	reset()


func reset() -> void:
	current = body_params.max_body


## Applies the `body_max_bonus` the refresh frame carries (D-GROWPOOL, B1 scope).
## An absent field is a bonus of 0 (`link_message.json`), so a frame that omits it
## decays a previously granted bonus back to the base. A repeated frame is a no-op.
func apply_vitals(vitals: Dictionary) -> void:
	var bonus := float(vitals.get(ContractLinkChecks.BODY_MAX_BONUS_FIELD, 0.0))
	body_params.max_body += bonus - _applied_vitals_body_bonus
	_applied_vitals_body_bonus = bonus
	current = minf(current, body_params.max_body)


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
## `body=max(state.body - cost, -BODY_MAX)` (D-SPLIT) so the two runtimes price
## the same attempt identically.
func spend(amount: float) -> bool:
	_sync_arithmetic()
	var before := current
	var affordable := _arithmetic.spend(amount)
	current = _arithmetic.current
	if current < before:
		spent.emit(before - current)
	return affordable


func refund(amount: float) -> void:
	_sync_arithmetic()
	var before := current
	_arithmetic.refund(amount)
	current = _arithmetic.current
	if current > before:
		refunded.emit(current - before)


## True at one full pool below zero: the same cap D-RED prices a deficit against,
## and the floor a held stance force-releases at.
func is_at_floor() -> bool:
	return current <= -body_params.max_body


## Out-of-combat actions advance the shared clock in millisecond ticks. Recover
## at the configured rate for that elapsed action time, through the red as well.
func recharge_out_of_combat(elapsed_ticks: int) -> void:
	if elapsed_ticks <= 0:
		return
	_sync_arithmetic()
	_arithmetic.recharge(elapsed_ticks)
	current = _arithmetic.current


## The slow refill a fight's own turns give every body in it (D-BODYFILL), through
## the red as well. `TurnBasedCombat._refill_in_fight` measures the ticks.
func recharge_in_combat(elapsed_ticks: int) -> void:
	if elapsed_ticks <= 0:
		return
	_sync_arithmetic()
	_arithmetic.regen_per_second = body_params.in_combat_regen_per_second
	_arithmetic.recharge(elapsed_ticks)
	current = _arithmetic.current


## Negative in the red, which is why this floors at -100.0 — `body_pct` is a
## signed percentage in the contract (`event.json`), not a bar fill.
func percent() -> float:
	_sync_arithmetic()
	return _arithmetic.percent()


func _sync_arithmetic() -> void:
	_arithmetic.maximum = body_params.max_body
	_arithmetic.regen_per_second = body_params.out_of_combat_regen_per_second
	_arithmetic.current = current
