class_name MovementComponent
extends Node

## D-MOVE: velocity plus friction on a CharacterBody2D, never `position +=
## speed`. A slide verb added later is a change to `ground_friction`, not a
## rewrite of this file.

enum Mode { WALK, SPRINT, SNEAK }

## Shape queries include contact. Inset this one slightly so a merely adjacent
## body stays solid when the player steps toward it.
const _OVERLAP_QUERY_MARGIN := -0.001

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
	# A resting body only leaves a real overlap: `move_and_collide` cancels recovery
	# within the safe margin, so a walker pressing on it cannot creep it (#1333).
	if _body.velocity.is_zero_approx():
		_body.move_and_collide(Vector2.ZERO)
	else:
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
	_move_turn_step(direction.normalized() * distance_px)
	if _body.has_method("post_move_step"):
		_body.post_move_step()
	return _body.global_position.distance_to(before) > 0.001


func _move_turn_step(motion: Vector2) -> void:
	var guarded := _body as GuardedBody
	if guarded == null or (_body.collision_mask & PhysicsLayers.ACTOR) == 0:
		_body.move_and_collide(motion)
		return
	var shape := guarded._collision_shape()
	if shape == null or shape.disabled:
		_body.move_and_collide(motion)
		return
	var exceptions := _except_starting_overlaps(shape)
	if exceptions.is_empty() or _can_leave_overlaps(shape, motion, exceptions):
		_body.move_and_collide(motion)
	for actor in exceptions:
		_body.remove_collision_exception_with(actor)


func _except_starting_overlaps(shape: CollisionShape2D) -> Array[PhysicsBody2D]:
	var existing := _body.get_collision_exceptions()
	var added: Array[PhysicsBody2D] = []
	for hit in DodgePushOut.actor_overlaps(_body, shape, Vector2.ZERO, _OVERLAP_QUERY_MARGIN):
		var actor := hit.get("collider") as GuardedBody
		if actor == null or existing.has(actor) or added.has(actor):
			continue
		# The physics query can still see an actor's old position immediately
		# after a warp. Only grant an exception at its current transform.
		var other_shape := actor._collision_shape()
		if (
			other_shape == null
			or other_shape.disabled
			or other_shape.shape == null
			or not shape.shape.collide(
				shape.global_transform, other_shape.shape, other_shape.global_transform
			)
		):
			continue
		_body.add_collision_exception_with(actor)
		added.append(actor)
	return added


## Sweep with walls and other bodies still solid. If they clip the step, only
## move when the clipped destination still clears the bodies we just excepted.
func _can_leave_overlaps(
	shape: CollisionShape2D, motion: Vector2, exceptions: Array[PhysicsBody2D]
) -> bool:
	var collision := _body.move_and_collide(motion, true)
	var travel := motion if collision == null else collision.get_travel()
	for hit in DodgePushOut.actor_overlaps(_body, shape, travel, _OVERLAP_QUERY_MARGIN):
		if exceptions.has(hit.get("collider")):
			return false
	return true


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
