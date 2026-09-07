class_name GuardedBody
extends CharacterBody2D

## The half of a body that answers "can this attack land right now": three
## wall-clock deadlines and the block flag beside them. Deadlines rather than
## counters, so a window is read at the moment an attack resolves instead of
## being decremented every frame.
##
## Split out from `Actor` because B2 gave that class a second, unrelated clock
## — the social one (observation windows, break states) — and one class holding
## both reads as a body that happens to own every timer in the game. Every
## caller still reaches these through `Actor`; the split changes no behaviour.
##
## The i-frame window also owns the *movement* half of a dodge, which is why the
## collision-mask work below lives here rather than beside either dodge call
## site: the authority and the owning client each open the window on their own
## copy of the body (D-AUTH), and both have to roll the same way.

## How many body-widths the push-out will try before it stops. A body still
## wedged after this many is a floor-layout problem, not something a dodge
## should answer by teleporting across the room.
const MAX_PUSH_OUT_STEPS := 4
## The child every actor scene names its shape, and what both the extent read
## and the overlap query resolve through.
const COLLISION_SHAPE_NODE := "CollisionShape2D"

var block_press_time_ms := -1
var iframe_until_ms := 0
var stagger_until_ms := 0
var blocking := false

## What the mask was before the roll dropped the actor bit out of it, and
## whether it is currently dropped. Saved rather than recomputed, so a body
## whose mask is later given more bits than `Actor._ready()` set still gets
## exactly its own mask back.
var _dodge_collision_mask_saved := 0
var _dodge_mask_dropped := false
## Which way the roll was actually going when the window opened. Captured then
## rather than read back at the restore, because by then the body has usually
## stopped and the direction it travelled is the only one the push-out can use.
var _dodge_roll_direction := Vector2.ZERO


## Opens the window *and* takes the body out of collision with other bodies for
## its length: a roll that stops dead against the square it rolled into reads as
## a stumble, not an evasion (#86).
func open_iframes(window_ms: int) -> void:
	iframe_until_ms = Time.get_ticks_msec() + window_ms
	_drop_dodge_collision()


func iframe_remaining_ms() -> int:
	return maxi(0, iframe_until_ms - Time.get_ticks_msec())


func is_iframe_active() -> bool:
	return iframe_remaining_ms() > 0


## Driven from `MovementComponent._physics_process`, which is the one per-frame
## hook already gated on this body being the process simulating it. Nothing
## announces a closed window — it is a deadline, like every other clock on this
## class — so the restore has to be a poll rather than a callback.
func maybe_restore_dodge_collision() -> void:
	if not _dodge_mask_dropped or is_iframe_active():
		return
	collision_mask = _dodge_collision_mask_saved
	_dodge_mask_dropped = false
	_resolve_dodge_overlap()


## Whether this body is currently inside another body's shape. Public because a
## suite has to be able to ask the physics space the same question the push-out
## asks it — an overlap assertion written from the two bodies' extents would be
## a second, drifting opinion about what the solver counts as a collision.
func is_overlapping_actors() -> bool:
	return not _overlapping_actor_shapes().is_empty()


## Half the body's width, read off the collision shape rather than a literal, so
## a change to the square's size carries every range gate with it. Lives on this
## class rather than on `Actor` because the push-out below needs it too, and a
## second copy of the shape lookup one class down would be exactly the drift the
## single read exists to prevent.
func half_extent() -> float:
	var rect := _collision_shape_rect()
	return 0.0 if rect == null else rect.size.x * 0.5


func stagger(duration_ms: int) -> void:
	stagger_until_ms = Time.get_ticks_msec() + duration_ms


func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_ms - Time.get_ticks_msec())


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0


func is_blocking() -> bool:
	return blocking


## Guarded against a second call inside one window: a dodge is predicted on the
## owning client and resolved again on the authority, and the second of those
## must not save the already-dropped mask as the one to restore.
func _drop_dodge_collision() -> void:
	if _dodge_mask_dropped:
		return
	_dodge_collision_mask_saved = collision_mask
	_dodge_roll_direction = velocity.normalized()
	collision_mask &= ~PhysicsLayers.ACTOR
	_dodge_mask_dropped = true


## A window that closes while two squares are still inside one another leaves
## the solver to shove them apart on its own, along whichever axis happens to be
## shallowest — which can undo the roll by pushing the body back the way it came.
## Stepping along the roll's own direction instead keeps the dodge meaning what
## it looked like. A wall in that direction isn't the end of the attempt: the
## away-from-the-other-actor direction gets its own try within the same budget
## before the body is left overlapping with only a warning to show for it (#86).
func _resolve_dodge_overlap() -> void:
	var hits := _overlapping_actor_shapes()
	if hits.is_empty():
		return
	var step_length := maxf(half_extent() * 2.0, 1.0)
	var primary_step := _push_out_direction(hits) * step_length
	var fallback_step := _away_from_actor_direction(hits) * step_length
	for _attempt in MAX_PUSH_OUT_STEPS:
		if _try_push_out_step(primary_step) or _try_push_out_step(fallback_step):
			return
	push_warning(
		(
			"guarded_body: %s could not push out of an actor overlap within %d steps"
			% [name, MAX_PUSH_OUT_STEPS]
		)
	)


## One push-out attempt along `step`: does nothing and reports failure if the
## destination is inside a wall, otherwise moves there and reports whether that
## also cleared every actor overlap.
func _try_push_out_step(step: Vector2) -> bool:
	var next_position := global_position + step
	if _overlaps_wall_at(next_position):
		return false
	global_position = next_position
	return _overlapping_actor_shapes().is_empty()


## The roll's own direction, or — for a dodge pressed standing still, which
## leaves no direction to keep — straight away from the body underneath.
func _push_out_direction(hits: Array[Dictionary]) -> Vector2:
	if not _dodge_roll_direction.is_zero_approx():
		return _dodge_roll_direction
	return _away_from_actor_direction(hits)


## Straight away from the overlapping body's center — the push-out's fallback
## when the primary direction is wall-blocked, and also `_push_out_direction`'s
## own answer for a dodge pressed standing still. Defaults to `Vector2.RIGHT`
## for two bodies at exactly the same point, where "away" names no direction
## at all.
func _away_from_actor_direction(hits: Array[Dictionary]) -> Vector2:
	var other := hits[0].get("collider") as Node2D
	if other != null:
		var away := global_position - other.global_position
		if not away.is_zero_approx():
			return away.normalized()
	return Vector2.RIGHT


## Asks the space rather than the sibling list: what counts as an overlap is the
## solver's opinion, and `Actor.peers()` would answer a different question
## (bodies under the same parent) about a different set (targetable ones).
func _overlapping_actor_shapes() -> Array[Dictionary]:
	var shape_node := _collision_shape()
	if shape_node == null:
		return []
	return _query_shape(PhysicsLayers.ACTOR, shape_node.global_transform)


## Whether the body's own shape, moved to `position`, would land inside a wall.
## Checked before each push-out step rather than after: the push-out only ever
## wanted the ACTOR layer for the overlap it is resolving, so the wall gets its
## own query instead of widening that one's mask, and a step that would land
## inside a wall never runs at all.
func _overlaps_wall_at(position: Vector2) -> bool:
	var shape_node := _collision_shape()
	if shape_node == null:
		return false
	var candidate_transform := shape_node.global_transform
	candidate_transform.origin += position - global_position
	return not _query_shape(PhysicsLayers.WALL, candidate_transform).is_empty()


## Shared guard clauses and `PhysicsShapeQueryParameters2D` construction behind
## `_overlapping_actor_shapes()` and `_overlaps_wall_at()`, which used to build
## this same query twice over, differing only in mask and transform.
func _query_shape(mask: int, transform: Transform2D) -> Array[Dictionary]:
	if not is_inside_tree():
		return []
	var shape_node := _collision_shape()
	if shape_node == null or shape_node.shape == null:
		return []
	var space := get_world_2d().direct_space_state
	if space == null:
		return []
	var params := PhysicsShapeQueryParameters2D.new()
	params.shape = shape_node.shape
	params.transform = transform
	params.collision_mask = mask
	params.exclude = [get_rid()]
	return space.intersect_shape(params)


func _collision_shape() -> CollisionShape2D:
	return get_node_or_null(COLLISION_SHAPE_NODE) as CollisionShape2D


func _collision_shape_rect() -> RectangleShape2D:
	var shape_node := _collision_shape()
	return null if shape_node == null else shape_node.shape as RectangleShape2D
