class_name DodgePushOut
extends RefCounted

## Walks a body still overlapping another actor when its dodge window closes
## back out to solid ground, in growing body-width steps. Split out of
## `GuardedBody` (#86 cycle 3): the shape-query machinery this needs -- wall
## and actor overlap checks built on `PhysicsShapeQueryParameters2D` -- is a
## capability that exists nowhere else in `game/`, and left on `GuardedBody`
## it repeated the exact dumping-ground drift `GuardedBody` was split out of
## `Actor` to avoid. Placed in `game/combat/` beside `PhysicsLayers` for the
## same reason: a capability every actor needs, owned by neither.
##
## Every query below re-reads the body's *current* position and overlap set on
## each attempt, and only commits `global_position` once a candidate step has
## already cleared both the wall check and the actor-overlap check -- a
## failed attempt, wall-blocked or still-overlapping, leaves the body exactly
## where it found it, so the next attempt is a genuine retry rather than a
## repeat of the same doomed check (#86 cycle 3).

## How many steps `resolve()` will try before giving up. A body still wedged
## after this many is a floor-layout problem, not something a dodge should
## answer by teleporting across the room.
const MAX_STEPS := 4

## A tie-break rotation angle for when the away-from-actor direction happens
## to land on the same line as the direction already tried -- see
## `_secondary_direction()`.
const _TIE_BREAK_ROTATION := PI * 0.5


## Resolves `shape_node`'s current overlap with the ACTOR layer, if any, by
## stepping `body` along `roll_direction` and then away from the overlapping
## body, in units of `half_extent_px * 2.0`. Both directions are recomputed
## from scratch on every attempt, so a step that fails still leaves the next
## attempt reading the real state rather than a stale snapshot from the
## moment the window closed -- and the distance grows with the attempt
## number (one unit on the first, two on the second, ...), so a direction
## that is valid but landed exactly on the overlap boundary (the two shapes'
## combined half-extents, which a shape query can still read as touching) has
## somewhere new to go rather than retrying the same doomed distance forever.
## Warns and leaves the body overlapping if `MAX_STEPS` attempts all fail.
static func resolve(
	body: CharacterBody2D,
	shape_node: CollisionShape2D,
	roll_direction: Vector2,
	half_extent_px: float
) -> void:
	var unit_step := maxf(half_extent_px * 2.0, 1.0)
	for attempt in MAX_STEPS:
		var hits := actor_overlaps(body, shape_node)
		if hits.is_empty():
			return
		var step_length := unit_step * (attempt + 1)
		var primary := _primary_direction(roll_direction, hits, body)
		if _try_step(body, shape_node, primary * step_length):
			return
		var secondary := _secondary_direction(primary, hits, body)
		if _try_step(body, shape_node, secondary * step_length):
			return
	push_warning(
		(
			"guarded_body: %s could not push out of an actor overlap within %d steps"
			% [body.name, MAX_STEPS]
		)
	)


## Whether `shape_node`, at its current transform, overlaps the ACTOR layer.
## Asks the space rather than a sibling list: what counts as an overlap is the
## solver's opinion, and `Actor.peers()` would answer a different question
## (bodies under the same parent) about a different set (targetable ones).
static func actor_overlaps(
	body: CharacterBody2D, shape_node: CollisionShape2D
) -> Array[Dictionary]:
	return _query_shape(body, shape_node, PhysicsLayers.ACTOR, shape_node.global_transform)


## One push-out attempt along `step`: does nothing and reports failure if the
## destination is inside a wall, or if -- after actually moving there -- an
## actor overlap remains. Either failure leaves `global_position` exactly
## where it started, so a caller retrying with a different direction is
## retrying from the same known-good position rather than compounding drift
## from a step that never actually cleared anything (#86 cycle 3).
static func _try_step(body: CharacterBody2D, shape_node: CollisionShape2D, step: Vector2) -> bool:
	if step.is_zero_approx():
		return false
	var previous_position := body.global_position
	var next_position := previous_position + step
	if _overlaps_wall_at(body, shape_node, next_position):
		return false
	body.global_position = next_position
	if not actor_overlaps(body, shape_node).is_empty():
		body.global_position = previous_position
		return false
	return true


## The roll's own direction, or -- for a dodge pressed standing still, which
## leaves no direction to keep -- straight away from the body underneath.
static func _primary_direction(
	roll_direction: Vector2, hits: Array[Dictionary], body: CharacterBody2D
) -> Vector2:
	if not roll_direction.is_zero_approx():
		return roll_direction.normalized()
	return _away_from_actor_direction(hits, body)


## The fallback try after `primary` fails: away from the overlapping body, or
## -- when that direction happens to fall on the same line `primary` already
## did (the degenerate coincident-overlap case `_away_from_actor_direction()`
## defaults `Vector2.RIGHT` for) -- a direction rotated off `primary` instead,
## so the second attempt is never a repeat of the first (#86 cycle 3).
static func _secondary_direction(
	primary: Vector2, hits: Array[Dictionary], body: CharacterBody2D
) -> Vector2:
	var away := _away_from_actor_direction(hits, body)
	if away.dot(primary) < 0.999:
		return away
	return primary.rotated(_TIE_BREAK_ROTATION)


## Straight away from the overlapping body's center. Defaults to
## `Vector2.RIGHT` for two bodies at exactly the same point, where "away"
## names no direction at all -- `_secondary_direction()` is what keeps that
## default from silently landing on top of whatever the primary direction
## already was.
static func _away_from_actor_direction(hits: Array[Dictionary], body: CharacterBody2D) -> Vector2:
	var other := hits[0].get("collider") as Node2D
	if other != null:
		var away := body.global_position - other.global_position
		if not away.is_zero_approx():
			return away.normalized()
	return Vector2.RIGHT


## Whether `shape_node`, moved to `position`, would land inside a wall.
## Checked before every step rather than after: the actor-overlap query only
## ever wanted the ACTOR layer, so the wall gets its own query instead of
## widening that one's mask, and a step that would land inside a wall never
## commits at all.
static func _overlaps_wall_at(
	body: CharacterBody2D, shape_node: CollisionShape2D, position: Vector2
) -> bool:
	var candidate_transform := shape_node.global_transform
	candidate_transform.origin += position - body.global_position
	return not _query_shape(body, shape_node, PhysicsLayers.WALL, candidate_transform).is_empty()


## Shared guard clauses and `PhysicsShapeQueryParameters2D` construction behind
## `actor_overlaps()` and `_overlaps_wall_at()`, which used to build this same
## query twice over, differing only in mask and transform.
static func _query_shape(
	body: CharacterBody2D, shape_node: CollisionShape2D, mask: int, transform: Transform2D
) -> Array[Dictionary]:
	if not body.is_inside_tree() or shape_node == null or shape_node.shape == null:
		return []
	var space := body.get_world_2d().direct_space_state
	if space == null:
		return []
	var params := PhysicsShapeQueryParameters2D.new()
	params.shape = shape_node.shape
	params.transform = transform
	params.collision_mask = mask
	params.exclude = [body.get_rid()]
	return space.intersect_shape(params)
