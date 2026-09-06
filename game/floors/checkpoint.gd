class_name Checkpoint
extends Area2D

## Where death sends you back to (D-DEATH) and where the warp menu can send you
## forward to. Built in code by `Arena._on_floor_loaded` at the room the
## document's own top-level `checkpoint` field names, on the same terms as
## `Stairs`: no scene file, one tile of trigger, torn down with its floor.

## The room this checkpoint stands in, so the arena can record *which* one was
## reached rather than only that one was.
@export var room_id := ""


func _ready() -> void:
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(Arena.TILE_PX, Arena.TILE_PX)
	shape.shape = box
	add_child(shape)
	body_entered.connect(_on_body_entered)


## Recording a checkpoint is the authority's (D-AUTH), for the same reason
## descent is: a client that recorded its own would be able to warp somewhere it
## had never stood. Public and physics-free so a suite can drive it directly.
func touch(body: Node2D) -> bool:
	if not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	arena.record_checkpoint(room_id)
	return true


## Deferred for the same reason `Stairs` defers: `body_entered` arrives
## mid-physics-flush, and nothing that runs there should be reaching sideways
## into the arena's own state.
func _on_body_entered(body: Node2D) -> void:
	touch.call_deferred(body)
