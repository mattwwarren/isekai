class_name Passage
extends RefCounted


## The only legal pass is horizontal. Clip its center against each square
## expanded by the runner's half extent. An edge shared exactly is legal.
static func decide(
	state: Dictionary,
	paths: Dictionary,
	positions: Dictionary,
	extents: Dictionary,
	blocked: Dictionary
) -> Dictionary:
	var runner: Dictionary = paths[state.actor]
	if runner.from != Vector2.ZERO:
		return {"at": runner.from, "reason": "Away from entrance"}
	var stop: Dictionary = runner.get("stop", {})
	var limit: float = stop.get("at", runner.to).x
	var ids := positions.keys()
	ids.sort()
	for id: String in ids:
		if id == state.actor:
			continue
		var center: Vector2 = positions[id]
		var width: float = extents[id] + extents[state.actor]
		if absf(center.y) >= width or center.x + width <= 0:
			continue
		var edge := maxf(0, center.x - width)
		if edge >= limit:
			continue
		limit = edge
		var reason := "Stopped"
		if id == "wall" and center == Practice.wall(state.fixture):
			reason = "Wall"
		elif state.hp.has(id) and PracticeAim.sees(state, state.actor, id):
			reason = "Occupied"
		stop = {"at": Vector2(edge, 0), "reason": reason}

	var guard: Dictionary = paths.get("A", {})
	if not guard.has("guard") or blocked.has("A") or not positions.has("A"):
		return stop
	var clearance: float = extents["A"] + extents[state.actor]
	var near: float = guard.from.x - clearance
	if limit <= near or StepBatch.occupied("A", guard, positions, extents):
		return stop
	for id: String in paths:
		if id != state.actor and id != "A":
			if StepBatch.crosses(guard, paths[id], extents["A"] + extents[id]):
				return stop
	# Compare the first tick at each edge, not the two arrival ticks.
	var reach := _at_distance(guard, guard.from.y - clearance)
	var clear := _at_distance(runner, guard.from.x + clearance)
	if reach <= guard.end and reach <= clear:
		if PracticeAim.sees(state, state.actor, "A"):
			return {"at": Vector2(near, 0), "reason": "Contested", "intercept": reach}
		return {"at": Vector2(near, 0), "reason": "Stopped"}
	return stop


static func _at_distance(path: Dictionary, distance: float) -> int:
	var fraction: float = distance / path.from.distance_to(path.to)
	return path.start + maxi(1, ceili(fraction * (path.end - path.start)))
