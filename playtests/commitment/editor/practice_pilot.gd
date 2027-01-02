class_name PracticePilot
extends RefCounted


## Only an opening view and delivered history cross this boundary.
static func choose(known: Dictionary, history: Array, tactic: String) -> Array:
	var predicted: Dictionary = known.targets.duplicate()
	if tactic == "intercept":
		for id: String in known.motion:
			if predicted.has(id):
				predicted[id] += known.motion[id]
		# A visible closing step can also be read directly from the last playback.
		var origins := {}
		for row: Dictionary in history:
			if row.phase == "start" and row.kind == "step":
				origins[row.actor] = row.position
			if row.phase == "sight":
				origins.erase(row.actor)
			if row.phase == "arrival" and origins.has(row.actor) and predicted.has(row.actor):
				predicted[row.actor] = row.position + (row.position - origins[row.actor])
	var ids := predicted.keys()
	ids.sort_custom(
		func(a: String, b: String):
			var first: float = known.origin.distance_squared_to(predicted[a])
			var second: float = known.origin.distance_squared_to(predicted[b])
			return a < b if first == second else first < second
	)
	var orders := []
	var remaining: int = known.remaining
	var body: float = known.body
	for id: String in ids:
		var gap: Vector2 = predicted[id] - known.origin
		var reach: float = (
			(known.short_reach if known.drift > orders.size() else known.reach) + known.clearance
		)
		if gap.length() > reach or remaining <= 0 or body < known.price:
			break
		orders.append({"kind": "strike", "target": id} if known.actions else id)
		remaining -= known.duration
		body -= known.price
	if orders.is_empty():
		if not known.actions:
			return ids.slice(0, 1)
		if ids.is_empty() or body < known.price:
			return [{"kind": "wait"}]
		var gap: Vector2 = predicted[ids[0]] - known.origin
		var direction := Vector2i.ZERO
		var axis := gap.abs().max_axis_index()
		direction[axis] = int(signf(gap[axis]))
		return [{"kind": "step", "direction": direction}]
	return orders
