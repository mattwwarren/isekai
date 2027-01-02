extends RefCounted


static func strike(id: String) -> Dictionary:
	return {"kind": "strike", "target": id}


static func play(sim: PracticeResolver, actions: Array) -> Dictionary:
	var state := sim.snapshot()
	return sim.resolve(state, Practice.chart(state, actions))


static func rows(result: Dictionary, phase: String) -> Array:
	return result.trace.filter(func(row): return row.phase == phase)


static func column(rows: Array, key: String) -> Array:
	return rows.map(func(row): return row[key])


static func reverse_rank(state: Dictionary) -> Dictionary:
	state = state.duplicate(true)
	for key in ["positions", "hp"]:
		var ids: Array = state[key].keys()
		ids.reverse()
		var reversed := {}
		for id in ids:
			reversed[id] = state[key][id]
		state[key] = reversed
	return state


static func own(result: Dictionary, phase: String) -> Array:
	return rows(result, phase).filter(func(row): return row.actor == "you")


static func point(at: Vector2) -> Dictionary:
	return {"kind": "strike", "point": at}


static func route(condition: String) -> Array:
	return [
		strike("A"),
		{"kind": "step", "direction": Vector2i.LEFT},
		strike("B").merged({"section": condition}),
		{"kind": "wait", "section": "always"}
	]


static func seed_for(wanted: Dictionary, window := 0) -> int:
	var striker := Actor.new()
	striker.attributes = {"str": 51.0, "dex": 70.0}
	var grunt := Actor.new()
	var odds := Clash.chances("", grunt, striker)
	striker.free()
	grunt.free()
	for candidate in range(1, 50000):
		var matched := true
		for key: String in wanted:
			var rng := LocalFloorGenerator.keyed_rng(candidate, window, "reaction", key)
			if Clash.draw(odds, rng) != wanted[key]:
				matched = false
				break
		if matched:
			return candidate
	return -1
