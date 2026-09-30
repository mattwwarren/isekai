class_name MovementComponent
extends Node

## D-MOVE: velocity plus friction on a CharacterBody2D, never `position +=
## speed`. A slide verb added later is a change to `ground_friction`, not a
## rewrite of this file.

enum Mode { WALK, SPRINT, SNEAK }

@export
var movement_params: MovementParams = preload("res://resources/defaults/movement_params.tres")

var mode := Mode.WALK
var input_direction := Vector2.ZERO
## Scales whichever mode's ceiling applies, so a body can move at a fraction of
## a walk without inventing a fourth Mode for it. 1.0 leaves every existing
## caller untouched.
var speed_scale := 1.0

@onready var _body := get_parent() as CharacterBody2D


func _ready() -> void:
	movement_params = movement_params.duplicate(true)


func _physics_process(delta: float) -> void:
	if _body == null or not _body.is_multiplayer_authority():
		return
	# A listen server spawns actors before FloorLoader finishes. The placeholder
	# has no collision bodies, so moving during this window sends the actor out of
	# the arena. Keep the actual mover gated here because child physics callbacks
	# can run before the owning actor's callback.
	var arena := Arena.containing(_body)
	if arena != null and not arena.is_floor_loaded():
		input_direction = Vector2.ZERO
		hard_stop()
		return
	if _body.has_method("pre_move_step"):
		_body.pre_move_step()
	_body.velocity = step_velocity(_body.velocity, input_direction, delta)
	_body.move_and_slide()
	if _body.has_method("post_move_step"):
		_body.post_move_step()


## Zeroing `input_direction` only stops the body accelerating — friction still
## sheds the velocity it already had over the following second, which for a
## corpse is a slide for the length of the death beat (#83). This drops it now.
func hard_stop() -> void:
	if _body != null:
		_body.velocity = Vector2.ZERO


## A single collision-aware board step: every player move is one of these.
## Keeping it here means walls still answer movement instead of a UI action
## teleporting the body through them. The continuous `_physics_process` path
## above is for NPC movement (`Actor._flee_from`/`_approach`), not a player's.
func turn_step(direction: Vector2, distance_px: float) -> bool:
	if _body == null or not _body.is_multiplayer_authority() or direction.is_zero_approx():
		return false
	hard_stop()
	var before := _body.global_position
	_body.move_and_collide(direction.normalized() * distance_px)
	if _body.has_method("post_move_step"):
		_body.post_move_step()
	return _body.global_position.distance_to(before) > 0.001


func max_speed() -> float:
	var ceiling := movement_params.walk_max_speed
	match mode:
		Mode.SPRINT:
			ceiling = movement_params.sprint_max_speed
		Mode.SNEAK:
			ceiling = movement_params.sneak_max_speed
	return ceiling * speed_scale


## Pure in its arguments so the coast after a sprint can be asserted without a
## physics server: with no input, friction sheds `ground_friction * delta` px/s
## per frame and the body keeps travelling until it runs out.
func step_velocity(velocity: Vector2, direction: Vector2, delta: float) -> Vector2:
	if direction.is_zero_approx():
		return velocity.move_toward(Vector2.ZERO, movement_params.ground_friction * delta)
	var accelerated := velocity + direction.normalized() * movement_params.walk_accel * delta
	return accelerated.limit_length(max_speed())


func perception_multiplier() -> float:
	if mode == Mode.SNEAK:
		return movement_params.sneak_perception_multiplier
	return 1.0
