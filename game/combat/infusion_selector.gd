class_name InfusionSelector
extends RefCounted

## The armed damage type for the next infusable press on one battle surface (RFC 0015
## B3, #1012). "" means plain. Client-side only: the type is a request hint, and the
## authority re-validates whatever is sent (`Infusion.chosen_type`).
##
## Cycle order is plain, then each held type in `Infusion.held_types` order, then plain,
## so every peer steps through the same sequence.

var _type := ""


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


## Resets to plain after an infusable press was dispatched with the armed type.
func consume() -> void:
	_type = ""


func clear() -> void:
	_type = ""
