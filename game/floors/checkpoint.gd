class_name Checkpoint
extends FloorTrigger

## Where death sends you back to (D-DEATH), where the warp menu can send you
## forward to, and where a run is put back together: a touch on a checkpoint
## already recorded is a rest (#143), which heals the resting player and stands
## the floor's hostiles back up. Built in code by `Arena._place_triggers` at the
## room the document's own top-level `checkpoint` field names; the trigger
## scaffolding itself is `FloorTrigger`'s.

## The room this checkpoint stands in, so the arena can record *which* one was
## reached rather than only that one was.
@export var room_id := ""


## Recording a checkpoint is the authority's (D-AUTH), for the same reason
## descent is: a client that recorded its own would be able to warp somewhere it
## had never stood. The rest it can also be is the authority's for a stronger
## reason still — it writes hp, stamina and the floor's whole hostile roster.
##
## The first touch only records. Resting on arrival would hand back the fight
## the player just walked through before they had done anything with it; the
## checkpoint has to already be somewhere they have stood.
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
	if already_recorded:
		arena.checkpoint_rest.rest(body as PlayerActor)
	return true
