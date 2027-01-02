class_name WavePolicy
extends RefCounted


## One observation, frozen at opening. Only the relative directions survive
## projection, so an obstruction cannot trigger a mid-window replan.
static func chart(
	origin: Vector2, fighter: Vector2, clearance: float, ready: int, close: int
) -> Array:
	var actions := []
	assert(Practice.GRUNT_TICKS > 0)
	for tick in range(ready, close, Practice.GRUNT_TICKS):
		var direction := _approach(fighter - origin, clearance)
		if direction == Vector2i.ZERO:
			actions.append({"kind": "wait"})
		else:
			actions.append({"kind": "step", "direction": direction})
			origin += Vector2(direction) * Practice.PITCH
	return actions


static func _approach(gap: Vector2, clearance: float) -> Vector2i:
	for axis in [Vector2.AXIS_Y, Vector2.AXIS_X]:
		if absf(gap[axis]) <= Practice.PITCH:
			continue
		var direction := Vector2i.ZERO
		direction[axis] = int(signf(gap[axis]))
		var remaining := (gap - Vector2(direction) * Practice.PITCH).abs()
		if maxf(remaining.x, remaining.y) >= clearance:
			return direction
	return Vector2i.ZERO
