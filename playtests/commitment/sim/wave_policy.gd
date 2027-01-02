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
	if state.fixture in Practice.CROSSINGS:
		if id == "B":
			if ready != 0:
				return []
			return [
				{
					"kind": "step",
					"direction": Vector2i.DOWN,
					"ticks": Practice.CROSS_TICKS[state.fixture]
				},
				{"kind": "step", "direction": Vector2i.DOWN}
			]
		# Give the companion time to cross before the enemy starts its attack.
		if id == "A" and ready == 0:
			actions.append({"kind": "wait", "ticks": 980})
			ready = 980
	if state.fixture in Practice.PASSAGES and id == "A" and state.window == 0:
		if not noticed or state.player != Vector2.ZERO or origin != Practice.GUARD:
			return []
		if ready < Practice.GUARD_READY:
			actions.append({"kind": "wait", "until": Practice.GUARD_READY})
		actions.append({"kind": "step", "direction": Vector2i.UP, "guard": true})
		origin += Vector2.UP * Practice.PITCH
		ready = maxi(ready, Practice.GUARD_READY) + duration
	if state.fixture == Practice.WAITING:
		return [{"kind": "wait", "ticks": close - ready}] if ready < close else []
	if (
		ready == 0
		and noticed
		and state.fixture in [Practice.CHARGE, Practice.SPACED, Practice.DUEL]
	):
		return _opening(state, id, origin)
	if (
		id == "D"
		and state.fixture in [Practice.APPROACH, Practice.LATE, Practice.BROKEN]
		and ready == 0
	):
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


static func _opening(state: Dictionary, id: String, origin: Vector2) -> Array:
	var strike := {
		"kind": "strike", "target": state.actor, "last": state.player, "window": state.window
	}
	if state.fixture == Practice.DUEL:
		var start := 140 + interval(state)
		var booking := {
			"kind": "reserve",
			"response": "parry",
			"start": start,
			"end": Practice.WINDOW,
			"span": Practice.WINDOW - start,
			"prefer": Vector2i.ZERO,
			"repeat": false
		}
		return [{"kind": "wait", "ticks": 140}, strike, booking]
	var travel := interval(state)
	if state.fixture == Practice.SPACED:
		travel = 140 if id == "A" else 1120
	var step := {
		"kind": "step",
		"direction": _approach(state.player - origin, state.grunt_extent + state.player_extent),
		"ticks": travel
	}
	return [step, strike]
