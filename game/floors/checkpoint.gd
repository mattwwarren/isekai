class_name Checkpoint
extends FloorTrigger

## Where death sends you back to (D-DEATH), where the warp menu can send you
## forward to, and where a run is put back together: every touch also attempts a
## meditation (D-MEDITATE), which refills the player if they are standing on
## neutral ground and out of combat. Built in code by `Arena._place_triggers` at
## the room the document's own top-level `checkpoint` field names; the trigger
## scaffolding itself is `FloorTrigger`'s.

## The room this checkpoint stands in, so the arena can record *which* one was
## reached rather than only that one was.
@export var room_id := ""


## Recording a checkpoint is the authority's (D-AUTH), for the same reason
## descent is: a client that recorded its own would be able to warp somewhere it
## had never stood. The meditation it also attempts is the authority's for a
## stronger reason still — it writes hp, mana and exhaustion.
##
## Every touch attempts one, the first included. #143 held the first touch back
## because a rest also rebuilt the roster, so resting on arrival would have
## handed back the fight the player had just walked through. Meditation rebuilds
## nothing, and the gate it does need — neutral ground, out of combat
## (`Meditation.try_meditate`) — already refuses exactly the case that rule was
## standing in for.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	var already_recorded := arena.floor_state.is_checkpoint_visited(arena.floor_index, room_id)
	arena.floor_state.record_checkpoint(arena.floor_index, room_id)
	var meditated := arena.meditation.try_meditate(body as PlayerActor)
	return not already_recorded or meditated
