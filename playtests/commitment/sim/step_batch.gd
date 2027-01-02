class_name StepBatch
extends RefCounted


## Keep rolled geometry out of the queued action. The pass judge needs
## the full sweep. For ordinary strides clip the extension at first contact,
## leaving any conflict on the intended step to the ordinary denial rules.
static func stride(
	id: String, path: Dictionary, positions: Dictionary, extents: Dictionary
) -> Dictionary:
	var direction := Vector2(path.direction)
	var end: Vector2 = path.to + direction * Practice.PITCH
	if path.has("pass"):
		return path.merged({"to": end}, true)
	var distance := float(Practice.PITCH)
	for other: String in positions:
		if other == id:
			continue
		var delta: Vector2 = positions[other] - path.to
		var width: float = extents[other] + extents[id]
		if absf(delta.cross(direction)) < width and delta.dot(direction) >= width:
			distance = minf(distance, delta.dot(direction) - width)
	return path.merged({"to": path.to + distance * direction}, true)


## Origins remain occupied through the arrival phase. Return decisions only,
## including conflicts owed by a path whose own arrival is later.
static func blocks(
	tick: int, paths: Dictionary, positions: Dictionary, extents: Dictionary
) -> Dictionary:
	var denied := {}
	for id: String in paths:
		var path: Dictionary = paths[id]
		if path.end != tick:
			continue
		if occupied(id, path, positions, extents):
			denied[id] = "Occupied"
	# Path conflicts take precedence over origin occupancy, including swaps.
	for id: String in paths:
		if paths[id].end != tick:
			continue
		for other: String in paths:
			if other == id or (paths[other].end == tick and other < id):
				continue
			# Passage already settled this pair against the reachable lane.
			# In particular a blocked guard cannot contest with its discarded path.
			if (
				(paths[id].has("pass") and paths[other].has("guard"))
				or (paths[id].has("guard") and paths[other].has("pass"))
			):
				continue
			if crosses(paths[id], paths[other], extents[id] + extents[other]):
				denied[id] = "Crossing"
				denied[other] = "Crossing"
	return denied


static func occupied(
	id: String, path: Dictionary, positions: Dictionary, extents: Dictionary
) -> bool:
	var sweep := FloorBuilder.swept_box(path.from, path.to, 2 * extents[id])
	for other: String in positions:
		if other == id:
			continue
		var square := Rect2(positions[other], Vector2.ZERO).grow(extents[other])
		if sweep.intersects(square):
			return true
	return false


static func _at(path: Dictionary, tick: int) -> Vector2:
	assert(path.end > path.start)
	return path.from.lerp(path.to, inverse_lerp(path.start, path.end, tick))


## Clip relative motion to the open square of collision. A single shared
## instant on the edge is tangency, while crossing between ticks counts.
static func crosses(a: Dictionary, b: Dictionary, width: float) -> bool:
	var first := maxi(a.start, b.start)
	var last := mini(a.end, b.end)
	if first >= last:
		return false
	var origin := _at(a, first) - _at(b, first)
	var delta := _at(a, last) - _at(b, last) - origin
	var enter := 0.0
	var leave := 1.0
	for axis in 2:
		if delta[axis] == 0:
			if absf(origin[axis]) >= width:
				return false
			continue
		var low := (-width - origin[axis]) / delta[axis]
		var high := (width - origin[axis]) / delta[axis]
		enter = maxf(enter, minf(low, high))
		leave = minf(leave, maxf(low, high))
	return enter < leave
