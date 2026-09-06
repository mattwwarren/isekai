class_name Stairs
extends Area2D

## The way down, and the only one. Built in code by `Arena._on_floor_loaded` at
## the boss room's centre rather than authored as a scene: an `Area2D` with one
## collision shape and no exported knobs is ceremony as a `.tscn`, and building
## it under the floor's own root means it is torn down with the floor rather
## than accumulating one stale set of stairs per descent.

## Descent is the authority's call like every other floor-state decision
## (D-AUTH) — a client that decided it had descended would be announcing a floor
## the server has not built.


func _ready() -> void:
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(Arena.TILE_PX, Arena.TILE_PX)
	shape.shape = box
	add_child(shape)
	body_entered.connect(_on_body_entered)


## Public and physics-free so a suite decides when the check runs, the same
## split `EnemySquare.tick()` and `Arena.evaluate_floor_clear()` already use.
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


## Deferred, not direct: `body_entered` arrives mid-physics-flush, and a touch
## that lands rebuilds the whole floor subtree — including these stairs.
## Changing the tree inside the flush is what Godot refuses outright.
func _on_body_entered(body: Node2D) -> void:
	touch.call_deferred(body)
