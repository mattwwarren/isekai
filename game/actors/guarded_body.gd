class_name GuardedBody
extends CharacterBody2D

## The half of a body that answers "can this attack land right now": three
## wall-clock deadlines and the block flag beside them. Deadlines rather than
## counters, so a window is read at the moment an attack resolves instead of
## being decremented every frame.
##
## Split out from `Actor` because B2 gave that class a second, unrelated clock
## — the social one (observation windows, break states) — and one class holding
## both reads as a body that happens to own every timer in the game. Every
## caller still reaches these through `Actor`; the split changes no behaviour.

var block_press_time_ms := -1
var iframe_until_ms := 0
var stagger_until_ms := 0
var blocking := false


func open_iframes(window_ms: int) -> void:
	iframe_until_ms = Time.get_ticks_msec() + window_ms


func iframe_remaining_ms() -> int:
	return maxi(0, iframe_until_ms - Time.get_ticks_msec())


func is_iframe_active() -> bool:
	return iframe_remaining_ms() > 0


func stagger(duration_ms: int) -> void:
	stagger_until_ms = Time.get_ticks_msec() + duration_ms


func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_ms - Time.get_ticks_msec())


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0


func is_blocking() -> bool:
	return blocking
