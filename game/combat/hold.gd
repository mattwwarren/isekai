class_name Hold
extends RefCounted

## RFC 0016 B3 (proposal D-HOLD): a held press is an ordinary verb press that
## asks the authority to fire no armed skill for it. Hold is not a decision of its
## own: it is not a verb, it is not in `TurnBasedCombat.TURN_ACTIONS`, and it adds
## no turn and no clock time (D-TURN, D-CLOCK). The client names it in `aim` under
## `AIM_KEY`; the authority reads it only as a literal `true`.
##
## Static and stateless, like `Infusion`. Malformed values (an int, the string
## "true", an array, null, absent) read as "not held", the `Infusion.chosen_type`
## convention, so a bad client value is an ordinary unheld press and never an error.
##
## Hold rides the panel and touch surfaces only. `PlayerActor._poll_verbs`, the
## hardware-key InputMap path, sends plain presses and never reads a selector, and
## a touch-enabled body's hardware key goes plain too. Pinned by a test.

## The `aim` key hold rides under, beside `Infusion.AIM_KEY`.
const AIM_KEY := "hold"


## Whether `aim` asks for a held press: exactly the boolean `true` under `AIM_KEY`.
static func requested(aim: Dictionary) -> bool:
	var raw: Variant = aim.get(AIM_KEY, false)
	return typeof(raw) == TYPE_BOOL and raw


## The `aim` fragment a client sends for a held press. Empty when not held, so
## merging it is always safe.
static func aim_for(held: bool) -> Dictionary:
	if not held:
		return {}
	return {AIM_KEY: true}
