class_name DodgePushOut
extends RefCounted

## Pushes a dodging body back to solid ground if its i-frame window closes while
## it is overlapping another actor. The bounded retries keep a bad room layout
## from turning a dodge into an unbounded teleport.

const MAX_STEPS := 4
const _TIE_BREAK_ROTATION := PI * 0.5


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


static func actor_overlaps(
	body: CharacterBody2D, shape_node: CollisionShape2D, offset := Vector2.ZERO, margin := 0.0
) -> Array[Dictionary]:
	var transform := shape_node.global_transform
	transform.origin += offset
	return _query_shape(body, shape_node, PhysicsLayers.ACTOR, transform, margin)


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


static func _primary_direction(
	roll_direction: Vector2, hits: Array[Dictionary], body: CharacterBody2D
) -> Vector2:
	if not roll_direction.is_zero_approx():
		return roll_direction.normalized()
	return _away_from_actor_direction(hits, body)


static func _secondary_direction(
	primary: Vector2, hits: Array[Dictionary], body: CharacterBody2D
) -> Vector2:
	var away := _away_from_actor_direction(hits, body)
	if away.dot(primary) < 0.999:
		return away
	return primary.rotated(_TIE_BREAK_ROTATION)


static func _away_from_actor_direction(hits: Array[Dictionary], body: CharacterBody2D) -> Vector2:
	var other := hits[0].get("collider") as Node2D
	if other != null:
		var away := body.global_position - other.global_position
		if not away.is_zero_approx():
			return away.normalized()
	return Vector2.RIGHT


static func _overlaps_wall_at(
	body: CharacterBody2D, shape_node: CollisionShape2D, position: Vector2
) -> bool:
	var candidate_transform := shape_node.global_transform
	candidate_transform.origin += position - body.global_position
	return not _query_shape(body, shape_node, PhysicsLayers.WALL, candidate_transform).is_empty()


static func _query_shape(
	body: CharacterBody2D,
	shape_node: CollisionShape2D,
	mask: int,
	transform: Transform2D,
	margin := 0.0,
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
	params.margin = margin
	return space.intersect_shape(params)
