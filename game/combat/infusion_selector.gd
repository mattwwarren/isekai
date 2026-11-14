class_name InfusionSelector
extends RefCounted

## The request riders for the next press on one battle surface: the armed damage type
## (RFC 0015 B3, #1012; "" means plain) and the hold flag (RFC 0016 B3, one-shot per R2).
## Client-side only: both are request hints, and the authority re-validates whatever is
## sent (`Infusion.chosen_type`, `Hold.requested`).
##
## Cycle order is plain, then each held type in `Infusion.held_types` order, then plain,
## so every peer steps through the same sequence.

var _type := ""
var _hold := false


## Advances to the next state. Returns false, and stays plain, when no type is held.
func cycle(held: Array) -> bool:
	if held.is_empty():
		_type = ""
		return false
	var order: Array = [""] + held
	var index := order.find(_type)
	_type = str(order[(index + 1) % order.size()])
	return true


## The armed type, or "" for plain. A type the body no longer holds is dropped first, so
## a stale selection never re-arms when the skill comes back.
func armed(held: Array) -> String:
	if not _type.is_empty() and not _type in held:
		_type = ""
	return _type


## Resets the armed type after an infusable press was dispatched with it. The hold flag
## is untouched: a plain press with hold on must not drop the flag before it is sent.
func consume() -> void:
	_type = ""


## Flips the hold flag for the next press (the Hold button and its H key).
func toggle_hold() -> void:
	_hold = not _hold


func is_holding() -> bool:
	return _hold


## Resets the hold flag after a press was dispatched with it (R2: one-shot).
func consume_hold() -> void:
	_hold = false


func clear() -> void:
	_type = ""
	_hold = false
