class_name FloorTrigger
extends Area2D

## The scaffolding `Checkpoint` and `Stairs` share: one tile of trigger, built in
## code, and a body-entered hop onto the next frame. Neither is authored as a
## `.tscn` — an `Area2D` with one collision shape and no exported knobs is
## ceremony as a scene file — and both are built under the floor's own root, so
## they are torn down with the floor rather than accumulating one stale set per
## descent.
##
## What a touch *means* is the subclass's, and only that: what it decides, what
## authority it needs, and what it writes.


func _ready() -> void:
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(Arena.TILE_PX, Arena.TILE_PX)
	shape.shape = box
	add_child(shape)
	# Stated rather than left at the `Area2D` default of `WALL` alone: once
	# bodies moved onto a bit of their own (#86), a trigger watching only the
	# default bit stops seeing the one kind of thing it exists to watch, and
	# does so silently -- `body_entered` simply never fires again. The one line
	# reaches `Checkpoint`, `Stairs` and `Body` alike, none of which overrides
	# `_ready()` without calling this one first.
	collision_mask = PhysicsLayers.ACTOR | PhysicsLayers.WALL
	body_entered.connect(_on_body_entered)


## Overridden by every subclass. Public and physics-free so a suite decides when
## the check runs, the same split `EnemySquare.tick()` and
## `Arena.evaluate_floor_clear()` already use. Returns whether the touch actually
## did anything, which is not the same as whether a body arrived.
func touch(_body: Node2D) -> bool:
	return false


## Deferred, not direct: `body_entered` arrives mid-physics-flush, and a touch
## that lands reaches sideways into the arena's own state — descent rebuilds the
## whole floor subtree, including the trigger being touched. Changing the tree
## inside the flush is what Godot refuses outright.
func _on_body_entered(body: Node2D) -> void:
	touch.call_deferred(body)
