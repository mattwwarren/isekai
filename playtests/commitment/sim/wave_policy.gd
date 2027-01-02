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


static func interval(state: Dictionary) -> int:
	return maxi(2, roundi(Practice.GRUNT_TICKS / state.speed))


static func active(state: Dictionary, id: String, ready: int, origin: Vector2) -> Array:
	var actions := []
	var close: int = state.tick + Practice.WINDOW
	var duration := interval(state)
	var clearance: float = state.grunt_extent + state.player_extent
	var noticed := PracticeAim.sees(state, id, state.actor)
	if id == "D" and state.fixture != Practice.ACTIVE_WAVE and ready == 0:
		var wait := 141 if state.fixture == Practice.LATE else 140
		actions.append({"kind": "wait", "ticks": wait})
		actions.append({"kind": "step", "direction": Vector2i.LEFT})
		actions.append({"kind": "wait", "ticks": 70})
		ready += wait + duration + 70
		origin += Vector2.LEFT * Practice.PITCH
	while ready < close:
		var action := {"kind": "wait"}
		if noticed:
			var gap: Vector2 = state.player - origin
			if gap.length() <= clearance + Practice.PARAMS.strike.range:
				action = {
					"kind": "strike",
					"target": state.actor,
					"last": state.player,
					"window": state.window
				}
			else:
				var direction := _approach(gap, clearance)
				if direction != Vector2i.ZERO:
					action = {"kind": "step", "direction": direction}
					origin += Vector2(direction) * Practice.PITCH
		actions.append(action)
		ready += duration
	return actions
