extends GdUnitTestSuite

const WAIT := {"kind": "wait"}
const BACK := {"kind": "step", "direction": Vector2i.DOWN}
const IDS := ["A", "B", "C", "D", "E", "F", "G", "H", "I"]
const SURVIVORS := ["A", "B", "C", "G", "H", "I"]


func _strike(id: String) -> Dictionary:
	return {"kind": "strike", "target": id}


func _front() -> Array:
	return [_strike("D"), _strike("E"), _strike("F")]


func _play(sim: PracticeResolver, actions: Array) -> Dictionary:
	var state := sim.snapshot()
	return sim.resolve(state, Practice.chart(state, actions))


func _rows(result: Dictionary, phase: String) -> Array:
	return result.trace.filter(func(row): return row.phase == phase)


func _column(rows: Array, key: String) -> Array:
	return rows.map(func(row): return row[key])


func test_checked_rank_and_capacity_from_start_times() -> void:
	var slow := Practice.wave()
	var fast := Practice.wave(true)
	assert_array(fast.hp.keys()).is_equal(IDS)
	assert_dict(slow.merged({"dex": fast.dex, "str": fast.str}, true)).is_equal(fast)
	for i in IDS.size():
		var id: String = IDS[i]
		assert_vector(fast.positions[id]).is_equal(Vector2(34 * (i - 4), -52))
		assert_float(fast.hp[id]).is_equal(10.0)
		assert_bool(34 > 2 * fast.grunt_extent).is_true()
		var result := _play(PracticeResolver.new(fast), [_strike(id)])
		var hit: Dictionary = _rows(result, "impact")[0]
		assert_str(hit.outcome).is_equal("hit" if i in range(2, 7) else "empty")
		assert_float(_rows(result, "start")[0].cost).is_equal(15.0)
	for state: Dictionary in [slow, fast]:
		var sim := PracticeResolver.new(state)
		var actions := _front() + [_strike("C"), _strike("G")]
		var chart := Practice.chart(state, actions)
		var marks: Array = sim.preview(state, chart).marks
		var starts := range(0, 1400, 700 if state == slow else 350)
		assert_array(_column(marks, "start").slice(0, starts.size() + 1)).is_equal(starts + [1400])
		assert_bool(marks[starts.size()].outside).is_true()
		assert_bool(sim.resolve(state, chart).valid).is_false()
		assert_dict(sim.snapshot()).is_equal(state)
		if state == fast:
			var impacts := _rows(_play(sim, actions.slice(0, 4)), "impact")
			assert_array(_column(impacts, "tick")).is_equal([140, 490, 840, 1190])
			assert_array(_column(impacts, "outcome")).is_equal(["hit", "hit", "hit", "hit"])


func test_retreat_and_survivors_through_three_windows() -> void:
	var sim := PracticeResolver.new(Practice.wave(true))
	var reversed := PracticeResolver.new(_reverse_rank())
	var actions := _front() + [BACK]
	var result := _play(sim, actions)
	assert_dict(_play(reversed, actions)).is_equal(result)
	var starts := _rows(result, "start")
	assert_array(_column(starts, "tick")).is_equal([0, 350, 700, 1050])
	assert_array(_column(starts, "cost")).is_equal([15.0, 15.0, 15.0, 0.0])
	assert_vector(starts.back().position).is_equal(Vector2.ZERO)
	var hits := _rows(result, "impact")
	assert_array(_column(hits, "tick")).is_equal([140, 490, 840])
	assert_array(_column(hits, "target")).is_equal(["D", "E", "F"])
	assert_array(_column(hits, "hp")).is_equal([0.0, 0.0, 0.0])
	assert_vector(hits.back().position).is_equal(Vector2(34, -20))
	var moves := _rows(result, "arrival")
	var first := moves.filter(func(row): return row.tick == 700)
	assert_array(_column(first, "actor")).is_equal(["A", "B", "C", "F", "G", "H", "I"])
	for row: Dictionary in first:
		assert_vector(row.position).is_equal(Vector2(34 * (IDS.find(row.actor) - 4), -20))
	assert_int(moves[7].tick).is_equal(1330)
	assert_vector(moves[7].position).is_equal(Vector2(0, 32))
	assert_int(moves.size()).is_equal(14)
	_check_rank(result, 1400, [136, 102, 36], -20, ["A", "B", "H", "I"])
	for window in [1, 2]:
		result = _play(sim, [WAIT])
		assert_dict(_play(reversed, [WAIT])).is_equal(result)
		if window == 1:
			_check_rank(result, 2100, [136, 102, 36], 12, [])
			_check_rank(result, 2800, [136, 70, 36], 12, ["A", "I"])
		else:
			_check_rank(result, 3500, [104, 70, 36], 12, ["B", "H"])
			_check_rank(result, 4200, [104, 70, 36], 12, ["A", "I"])


func _check_rank(result: Dictionary, tick: int, xs: Array, y: int, blocked: Array) -> void:
	var rows: Array = result.trace.filter(func(row): return row.tick == tick and row.actor != "you")
	assert_array(_column(rows, "actor")).is_equal(SURVIVORS)
	for i in rows.size():
		var row: Dictionary = rows[i]
		var x: int = -xs[i] if i < 3 else xs[5 - i]
		assert_vector(row.position).is_equal(Vector2(x, y))
		assert_float(result.state.hp[row.actor]).is_equal(10.0)
		assert_str(row.reason).is_equal("Occupied" if row.actor in blocked else "")
		assert_int(row.end).is_equal(tick)


func test_wait_empty_swing_short_chart_and_shortfall() -> void:
	var sim := PracticeResolver.new(Practice.wave(true))
	var retreat := PracticeResolver.new(Practice.wave(true))
	var away := _play(retreat, _front() + [BACK])
	var held := _play(sim, _front() + [WAIT])
	assert_dict(held.state.positions).is_equal(away.state.positions)
	assert_vector(held.state.player).is_equal(Vector2.ZERO)
	assert_int(held.state.tick).is_equal(1400)
	assert_float(held.state.body).is_equal_approx(113.4, 0.0001)
	var later := _play(sim, [WAIT])
	assert_vector(later.state.positions.C).is_equal(Vector2(-36, -20))
	assert_vector(_play(retreat, [WAIT]).state.positions.C).is_equal(Vector2(-36, 12))
	var state := Practice.wave(true)
	var repeated := _play(PracticeResolver.new(state), [_strike("D"), _strike("D")])
	var miss: Dictionary = _rows(repeated, "impact")[1]
	assert_str(miss.target).is_equal("D")
	assert_str(miss.reason).is_equal("Already down.")
	assert_float(repeated.state.hp.E).is_equal(10.0)
	assert_float(repeated.state.body).is_equal_approx(128.4, 0.0001)
	state.body = 0.0
	var tired := _play(PracticeResolver.new(state), [_strike("E")])
	assert_str(_rows(tired, "impact")[0].target).is_equal("E")
	assert_str(_rows(tired, "impact")[0].outcome).is_equal("shortfall")
	assert_float(tired.state.body).is_equal_approx(8.4, 0.0001)
	assert_float(tired.state.hp.E).is_equal(10.0)
	assert_int(tired.state.tick).is_equal(1400)


func test_invalid_charts_are_atomic_and_occupancy_is_private() -> void:
	var state := Practice.wave()
	state.hp.B = 0.0
	var sim := PracticeResolver.new(state)
	var chart := Practice.chart(state, [BACK])
	for change: Dictionary in [
		{"actor": "A"},
		{"window": 1},
		{"window": 0.0},
		{"revision": 0},
		{"revision": 1.0},
		{"damage": 1},
		{"actions": []},
		{"actions": 1},
		{"actions": [{}]},
		{"actions": [1]},
		{"actions": [{"kind": "pass"}]},
		{"actions": [{"kind": 1}]},
		{"actions": [_strike("B")]},
		{"actions": [_strike("?")]},
		{"actions": [_strike("A").merged({"start": 1})]},
		{"actions": [{"kind": "strike", "target": 1}]},
		{"actions": [WAIT.merged({"end": 2})]},
		{"actions": [BACK.merged({"direction": Vector2.DOWN}, true)]},
		{"actions": [BACK.merged({"direction": Vector2i.ZERO}, true)]},
		{"actions": [BACK.merged({"direction": Vector2i.ONE}, true)]},
		{"actions": [BACK.merged({"direction": Vector2i(2, 0)}, true)]},
		{"actions": [WAIT, WAIT, WAIT, WAIT, WAIT, WAIT]}
	]:
		var bad := chart.merged(change, true)
		assert_bool(sim.preview(state, bad).valid).is_false()
		var rejection := sim.resolve(state, bad)
		assert_bool(rejection.valid).is_false()
		assert_dict(rejection.state).is_equal(state)
		assert_array(rejection.trace).is_empty()
		assert_dict(sim.snapshot()).is_equal(state)
	var hidden := PracticeResolver.new(state)
	hidden._obstacles["wall"] = Vector2(0, 32)
	assert_dict(hidden.preview(state, chart)).is_equal(sim.preview(state, chart))
	assert_vector(hidden.resolve(state, chart).state.player).is_equal(Vector2.ZERO)
	assert_vector(sim.resolve(state, chart).state.player).is_equal(Vector2(0, 32))


func test_nested_retries_are_isolated_across_windows() -> void:
	var state := Practice.wave()
	var sim := PracticeResolver.new(state)
	var actions := [_strike("D")]
	var chart := Practice.chart(state, actions)
	actions[0].target = "A"
	var result := sim.resolve(state, chart)
	var expected := result.duplicate(true)
	assert_float(expected.state.hp.D).is_zero()
	result.trace[0].cost = 99
	result.state.hp.D = 10.0
	chart.actions[0].target = "E"
	assert_bool(sim.resolve(state, chart).valid).is_false()
	chart.actions[0].target = "D"
	assert_bool(sim.resolve(state, chart.merged({"window": 0.0}, true)).valid).is_false()
	assert_dict(sim.resolve(state, chart)).is_equal(expected)
	var later := _play(sim, [WAIT])
	assert_dict(sim.resolve(state, chart)).is_equal(expected)
	assert_dict(sim.snapshot()).is_equal(later.state)
	assert_bool(sim.resolve(later.state, chart).valid).is_false()


func _reverse_rank() -> Dictionary:
	var state := Practice.wave(true)
	for key in ["positions", "hp"]:
		var ids: Array = state[key].keys()
		ids.reverse()
		var reversed := {}
		for id in ids:
			reversed[id] = state[key][id]
		state[key] = reversed
	return state


func test_frozen_choices_and_stable_witness_order() -> void:
	var state := Practice.wave(true)
	var sim := PracticeResolver.new(state)
	var other := PracticeResolver.new(_reverse_rank())
	var chart := Practice.chart(state, _front() + [BACK])
	for i in 31:
		sim.preview(state, Practice.chart(state, [WAIT] if i % 2 else _front()))
	assert_dict(sim._charts).is_equal(other._charts)
	var changed := state.duplicate(true)
	changed.hp.B = 0.0
	changed.body = 0.0
	changed.positions.A = Vector2.ZERO
	var private_sim := PracticeResolver.new(changed)
	assert_array(sim._charts.C).is_equal(private_sim._charts.C)
	var before := sim.preview(state, chart)
	sim._charts.C[0] = WAIT
	assert_dict(sim.preview(state, chart)).is_equal(before)
	var a := PracticeResolver.new(state).resolve(state, chart)
	var b := other.resolve(other.snapshot(), chart)
	assert_dict(a).is_equal(b)
	assert_array(_column(_rows(a, "arrival").slice(0, 7), "actor")).is_equal(
		["A", "B", "C", "F", "G", "H", "I"]
	)


func test_paid_carry_target_and_exposure_count_each_window_tick_once() -> void:
	var state := Practice.wave(true)
	var sim := PracticeResolver.new(state)
	var chart := Practice.chart(state, _front() + [WAIT, _strike("C")])
	var preview := sim.preview(state, chart)
	assert_int(preview.exposure).is_equal(1400)
	assert_int(preview.ready).is_equal(1680)
	var result := sim.resolve(state, chart)
	assert_int(_rows(result, "impact").size()).is_equal(3)
	assert_int(_rows(result, "start").back().tick).is_equal(1330)
	assert_float(result.state.hp.C).is_equal(10.0)
	assert_vector(result.state.positions.C).is_equal(Vector2(-36, -20))
	var view := sim.preview(result.state, Practice.chart(result.state, [WAIT]))
	assert_int(view.carry.impact).is_equal(1470)
	assert_int(view.marks[0].start).is_equal(1680)
	assert_int(view.exposure).is_equal(560)
	var next := _play(sim, [WAIT])
	var impacts := _rows(next, "impact")
	assert_array(_column(impacts, "target")).is_equal(["C"])
	assert_int(impacts[0].tick).is_equal(1470)
	assert_float(impacts[0].hp).is_zero()
	assert_float(next.state.body).is_equal_approx(106.8, 0.0001)
	var recovery := PracticeResolver.new(state)
	var last := _play(recovery, [WAIT, WAIT, WAIT, WAIT, _strike("D")])
	assert_int(last.state.ready).is_equal(1470)
	assert_int(_rows(_play(recovery, [WAIT]), "impact").size()).is_zero()
	# A final kill cannot strand an already committed recovery behind a disabled editor.
	for id in state.hp:
		if id != "D":
			state.hp[id] = 0.0
	var clear := _play(PracticeResolver.new(state), [WAIT, WAIT, WAIT, WAIT, _strike("D")])
	assert_float(clear.state.hp.D).is_zero()
	assert_dict(clear.state.carry).is_empty()
	assert_int(clear.state.tick).is_equal(2800)


func test_step_carry_closing_tick_and_fully_occupied_span() -> void:
	var sim := PracticeResolver.new(Practice.wave())
	var before := _play(sim, [WAIT, WAIT, WAIT, WAIT, BACK])
	assert_vector(before.state.player).is_equal(Vector2.ZERO)
	var after := _play(sim, [BACK])
	var starts := _rows(after, "start")
	assert_int(starts[0].tick).is_equal(1540)
	assert_vector(starts[0].position).is_equal(Vector2(0, 32))
	assert_vector(after.state.player).is_equal(Vector2(0, 64))
	var fast := PracticeResolver.new(Practice.wave(true))
	var boundary := _play(fast, [WAIT, WAIT, WAIT, WAIT, BACK])
	assert_vector(boundary.state.player).is_equal(Vector2(0, 32))
	assert_int(_rows(boundary, "arrival").back().tick).is_equal(1400)
	for row: Dictionary in _rows(_play(fast, [WAIT]), "arrival"):
		assert_bool(row.actor == "you").is_false()
	var occupied := Practice.wave()
	occupied.ready = 2800
	occupied.carry = {
		"kind": "wait",
		"start": -1,
		"end": 2800,
		"ordinal": 1,
		"from": Vector2.ZERO,
		"to": Vector2.ZERO
	}
	var locked := PracticeResolver.new(occupied)
	assert_int(locked.snapshot().tick).is_equal(2800)
	var own := locked.advance_trace.filter(func(row): return row.actor == "you")
	assert_array(_column(own, "tick")).is_equal([2800])
