class_name PracticeAim
extends RefCounted

const TURN := PI / 6.0


static func position(state: Dictionary, id: String) -> Vector2:
	return state.player if id == state.actor else state.positions[id]


static func alive(state: Dictionary, id: String) -> bool:
	return state.player_hp > 0 if id == state.actor else state.hp.get(id, 0.0) > 0


static func sees(state: Dictionary, observer: String, id: String) -> bool:
	var origin := position(state, observer)
	var delta := position(state, id) - origin
	var multiplier: float = state.notice if id == state.actor else state.grunt_notice
	var radius: float = state.sight if observer == state.actor else state.aggro * multiplier
	return delta.length() <= radius and _wall(state, origin, delta.normalized()) > delta.length()


static func begin(swing: Dictionary) -> void:
	swing.aim = swing.from.direction_to(swing.last)
	swing.turned = 0.0


static func track(state: Dictionary, id: String, swing: Dictionary, tick: int) -> void:
	if tick > swing.release or not swing.has("target"):
		return
	var target: String = swing.target
	if not alive(state, target) or not sees(state, id, target):
		return
	swing.last = position(state, target)
	if not in_reach(state, swing.from, swing.last, swing.reach):
		return
	var elapsed := inverse_lerp(swing.start, swing.release, tick)
	var left := maxf(0, TURN * elapsed - swing.turned)
	var desired: Vector2 = swing.from.direction_to(swing.last)
	var change := clampf(swing.aim.angle_to(desired), -left, left)
	swing.aim = swing.aim.rotated(change)
	swing.turned += absf(change)


static func in_reach(state: Dictionary, origin: Vector2, at: Vector2, reach: float) -> bool:
	return origin.distance_to(at) <= reach + state.grunt_extent + state.player_extent


## First ray entry into a closed square. Reach is a separate edge-gap gate.
static func _entry(origin: Vector2, ray: Vector2, center: Vector2, extent: float) -> float:
	var delta := center - origin
	var near := 0.0
	var far := INF
	for axis in 2:
		if is_zero_approx(ray[axis]):
			if absf(delta[axis]) > extent:
				return INF
			continue
		var a := (delta[axis] - extent) / ray[axis]
		var b := (delta[axis] + extent) / ray[axis]
		near = maxf(near, minf(a, b))
		far = minf(far, maxf(a, b))
	return near if near <= far else INF


static func _wall(state: Dictionary, origin: Vector2, ray: Vector2) -> float:
	var nearest := INF
	for wall: Vector2 in state.obstacles.values():
		nearest = minf(nearest, _entry(origin, ray, wall, state.grunt_extent))
	return nearest


## Only the striker's own observations may stop a swing. A hidden body
## still participates in physical contact if the swing is released.
static func ally_in_line(state: Dictionary, swing: Dictionary) -> bool:
	if not alive(state, "B") or not sees(state, state.actor, "B"):
		return false
	var ally: Vector2 = state.positions.B
	if not in_reach(state, swing.from, ally, swing.reach):
		return false
	var near := _entry(swing.from, swing.aim, ally, state.grunt_extent)
	if near >= _wall(state, swing.from, swing.aim) or near > swing.from.distance_to(swing.last):
		return false
	for other: String in perceived(state):
		if other == "B":
			continue
		var center: Vector2 = state.positions[other]
		if _entry(swing.from, swing.aim, center, state.grunt_extent) <= near:
			return false
	return true


static func contact(state: Dictionary, id: String, swing: Dictionary) -> Dictionary:
	var result := {"target": "", "reason": "Off line"}
	if swing.cost == 0:
		result.reason = "Not enough Body"
		return result
	var wall := _wall(state, swing.from, swing.aim)
	var nearest := wall
	if wall <= swing.reach + state.player_extent:
		result.reason = "Obstructed"
	elif swing.has("target") and not alive(state, swing.target):
		result.reason = "Already down"
	var ids: Array = state.hp.keys() + [state.actor]
	ids.sort()
	for other: String in ids:
		if other == id or not alive(state, other):
			continue
		var center := position(state, other)
		var extent: float = state.player_extent if other == state.actor else state.grunt_extent
		var distance := _entry(swing.from, swing.aim, center, extent)
		if distance >= nearest:
			continue
		nearest = distance
		result.target = ""
		if not in_reach(state, swing.from, center, swing.reach):
			# A distant body outside perception cannot explain an empty ray.
			if sees(state, state.actor, other):
				result.reason = "Out of reach"
		elif state.status.get(other, "") in ["invulnerable", "airborne"]:
			result.reason = "Protected"
		else:
			result.target = other
			result.reason = ""
	if swing.has("deflect") and not result.target.is_empty():
		result.target = ""
		result.reason = Practice.DEFLECTED
	return result


static func perceived(state: Dictionary) -> Dictionary:
	var visible := {}
	for id: String in state.hp:
		if state.hp[id] > 0 and sees(state, state.actor, id):
			visible[id] = state.positions[id]
	return visible


static func recognize(state: Dictionary, id: String, action: Dictionary) -> void:
	for other: String in state.hp.keys() + [state.actor]:
		if (
			other != id
			and alive(state, other)
			and not action.recognized.has(other)
			and sees(state, other, id)
		):
			action.recognized[other] = state.tick


## Sight alone suffices for ordinary draw ordering. A prepared response
## needs a witnessed line that actually threatens the observer's square.
static func threat(state: Dictionary, observer: String, id: String, swing: Dictionary) -> Vector2i:
	if not sees(state, observer, id):
		return Vector2i.ZERO
	var center := position(state, observer)
	var extent: float = state.player_extent if observer == state.actor else state.grunt_extent
	if (
		not in_reach(state, swing.from, center, swing.reach)
		or _entry(swing.from, swing.aim, center, extent) == INF
	):
		return Vector2i.ZERO
	var offset: Vector2 = swing.from - center
	if absf(offset.x) >= absf(offset.y):
		return Vector2i(int(signf(offset.x)), 0)
	return Vector2i(0, int(signf(offset.y)))
