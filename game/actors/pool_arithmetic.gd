class_name PoolArithmetic
extends RefCounted

## The arithmetic of a spendable pool, shared by `BodyComponent` and
## `ManaComponent` (RFC 0015 B1). Both pools spend, refund and recharge the same
## way, so the rule lives here once; each component delegates to one instance
## rather than keeping its own copy, and the two cannot drift apart.
##
## `current` goes negative in the red (D-RED). The floor is one full pool below
## zero, so a deficit is capped at `maximum`, mirroring the oracle simulator's
## `max(state - cost, -MAX)` (D-SPLIT).
##
## The owning component writes `maximum`, `regen_per_second` and `current` in
## before each call and reads `current` back after any call that moves it.

var maximum := 0.0
var regen_per_second := 0.0
var current := 0.0


func can_spend(amount: float) -> bool:
	return current >= amount


## Returns whether the full amount was available. An unaffordable spend still
## drains the pool, so the deficit is recorded rather than silently skipped.
func spend(amount: float) -> bool:
	var affordable := can_spend(amount)
	current = maxf(-maximum, current - amount)
	return affordable


func refund(amount: float) -> void:
	current = minf(maximum, current + amount)


## Recovers at `regen_per_second` for the elapsed action time, through the red as
## well. In or out of combat is the caller's choice of rate, and the caller guards
## against non-positive `elapsed_ticks`.
func recharge(elapsed_ticks: int) -> void:
	var amount := regen_per_second * float(elapsed_ticks) / 1000.0
	refund(amount)


## A signed percentage of `maximum`, floored at -100.0 so a deficit reads as
## negative (the contract's `*_pct` range), not as a bar fill.
func percent() -> float:
	if maximum <= 0.0:
		return 0.0
	return clampf(current / maximum * 100.0, -100.0, 100.0)
