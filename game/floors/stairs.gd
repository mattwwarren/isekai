class_name Stairs
extends FloorTrigger

## The way down, and the only one. Built in code by `Arena._place_triggers` at
## the boss room's centre; the trigger scaffolding itself is `FloorTrigger`'s.


## Descent is the authority's call like every other floor-state decision
## (D-AUTH) — a client that decided it had descended would be announcing a floor
## the server has not built.
##
## Returns whether the touch actually descended: while anything hostile still
## stands the stairs are inert, because the floor's ending is the fight, not the
## walk to the door.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null or not arena.is_floor_cleared():
		return false
	arena.floor_loader.load_floor(arena.floor_index + 1)
	return true
