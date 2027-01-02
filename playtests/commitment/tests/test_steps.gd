extends GdUnitTestSuite


func _step(origin: Vector2, dest: Vector2, start := 0, end := 700) -> Dictionary:
	return {"from": origin, "to": dest, "start": start, "end": end, "kind": "step", "ordinal": 1}


func _conflict(a: Dictionary, b: Dictionary, reason: String) -> void:
	var positions := {"A": a.from, "B": b.from}
	var sizes := {"A": 12.0, "B": 12.0}
	for paths in [{"A": a, "B": b}, {"B": b, "A": a}]:
		var blocks := StepBatch.blocks(mini(a.end, b.end), paths, positions, sizes)
		var expected := {} if reason.is_empty() else {"A": reason, "B": reason}
		assert_dict(blocks).is_equal(expected)
		assert_bool(a.end > a.start and b.end > b.start).is_true()


func test_competing_arrivals() -> void:
	_conflict(_step(Vector2(-32, 0), Vector2.ZERO), _step(Vector2(32, 0), Vector2.ZERO), "Crossing")


func test_swaps_block_both() -> void:
	_conflict(
		_step(Vector2(-16, 0), Vector2(16, 0)), _step(Vector2(16, 0), Vector2(-16, 0)), "Crossing"
	)


func test_between_tick_crossing_and_parallel_tangency() -> void:
	var a := _step(Vector2(-100, 0), Vector2(100, 0), 0, 1)
	_conflict(a, _step(Vector2(0, -100), Vector2(0, 100), 0, 1), "Crossing")
	_conflict(a, _step(Vector2(-100, 24), Vector2(100, 24), 0, 1), "")
	_conflict(a, _step(Vector2(0, -100), Vector2(0, 300), 0, 2), "Crossing")
	_conflict(
		_step(Vector2(-100, 0), Vector2(100, 0), 0, 10),
		_step(Vector2(0, -100), Vector2(0, 100), 4, 14),
		""
	)
	var state := Practice.wave()
	state.positions.A = Vector2(-136, -104)
	var paths := {
		"A": _step(state.positions.A, Vector2(-136, 0), -1, 100),
		"B": _step(state.positions.B, Vector2(-238, -52), -1, 200)
	}
	var trial := PracticeResolver.new(state, paths)
	var result := trial.resolve(state, Practice.chart(state, [{"kind": "wait"}]))
	for i in 2:
		var row: Dictionary = result.trace[i + 1]
		assert_str(row.reason).is_equal("Crossing")
		assert_int(row.tick).is_equal(100 * (i + 1))
		assert_vector(row.position).is_equal(state.positions[row.actor])


func test_vacancy_after_finished_step() -> void:
	var sizes := {"A": 12.0, "B": 12.0}
	var a := _step(Vector2.ZERO, Vector2(32, 0), 0, 100)
	var b := _step(Vector2(-32, 0), Vector2.ZERO, 100, 200)
	var positions := {"A": a.from, "B": b.from}
	assert_dict(StepBatch.blocks(100, {"A": a}, positions, sizes)).is_empty()
	positions.A = a.to
	assert_dict(StepBatch.blocks(200, {"B": b}, positions, sizes)).is_empty()


func test_pre_damage_occupancy_and_post_arrival_contact() -> void:
	for due in [140, 141]:
		var state := Practice.wave(true)
		var path := _step(state.positions.C, state.positions.D, -560, due)
		var hold := {
			"kind": "wait",
			"ordinal": 1,
			"start": -1,
			"end": 700,
			"from": state.positions.D,
			"to": state.positions.D
		}
		var sim := PracticeResolver.new(state, {"C": path, "D": hold})
		var result := sim.resolve(state, Practice.chart(state, [{"kind": "strike", "target": "D"}]))
		var move: Dictionary = result.trace.filter(func(row): return row.actor == "C")[0]
		assert_str(move.reason).is_equal("Occupied" if due == 140 else "")
		assert_vector(move.position).is_equal(
			state.positions.C if due == 140 else state.positions.D
		)
		assert_float(result.state.hp.D).is_zero()
		state.positions.B = Vector2(-100, -52)
		state.hp.C = 0.0
		path = _step(state.positions.B, Vector2(-68, -52), -560, due)
		sim = PracticeResolver.new(state, {"B": path})
		result = sim.resolve(state, Practice.chart(state, [{"kind": "strike", "target": "B"}]))
		assert_float(result.state.hp.B).is_equal(0.0 if due == 140 else 10.0)


func test_sweep_obstruction_and_rebase_from_held_origin() -> void:
	var path := _step(Vector2.ZERO, Vector2(96, 0))
	var positions := {"A": Vector2.ZERO, "B": Vector2(48, 0)}
	assert_dict(StepBatch.blocks(700, {"A": path}, positions, {"A": 12.0, "B": 12.0})).is_equal(
		{"A": "Occupied"}
	)
	var state := Practice.wave()
	var sim := PracticeResolver.new(state)
	var actions := [
		{"kind": "step", "direction": Vector2i.UP}, {"kind": "step", "direction": Vector2i.DOWN}
	]
	var result := sim.resolve(state, Practice.chart(state, actions))
	var rows: Array = result.trace.filter(func(row): return row.actor == "you")
	assert_str(rows[1].outcome).is_equal("blocked")
	assert_int(rows[1].tick).is_equal(420)
	assert_int(rows[2].tick).is_equal(420)
	assert_vector(rows[2].position).is_equal(Vector2.ZERO)
	assert_vector(result.state.player).is_equal(Vector2(0, 32))
	assert_int(rows[3].end).is_equal(840)
