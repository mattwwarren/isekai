class_name Checkpoint
extends FloorTrigger

## Where death sends you back to (D-DEATH) and where the warp menu can send you
## forward to. Built in code by `Arena._place_triggers` at the room the
## document's own top-level `checkpoint` field names; the trigger scaffolding
## itself is `FloorTrigger`'s.

## The room this checkpoint stands in, so the arena can record *which* one was
## reached rather than only that one was.
@export var room_id := ""


## Recording a checkpoint is the authority's (D-AUTH), for the same reason
## descent is: a client that recorded its own would be able to warp somewhere it
## had never stood.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	arena.floor_state.record_checkpoint(arena.floor_index, room_id)
	return true
