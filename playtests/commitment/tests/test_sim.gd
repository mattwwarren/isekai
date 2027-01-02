extends GdUnitTestSuite


func test_repeat_pays_for_empty_swing_and_never_redirects() -> void:
	var state := Practice.snapshot()
	var result := PracticeResolver.new().resolve(state, Practice.chart(state, ["A", "A"]))
	var second: Dictionary = result.trace[1]
	assert_str(second.target).is_equal("A")
	assert_str(second.outcome).is_equal("empty")
	assert_float(second.damage).is_equal(0.0)
	assert_float(second.cost).is_equal(15.0)
	assert_float(second.body).is_equal_approx(124.2, 0.0001)
	assert_float(result.state.body).is_equal_approx(128.4, 0.0001)
	assert_dict(result.state.hp).is_equal({"A": 0.0, "B": 10.0, "C": 10.0, "D": 10.0})


func test_shortfall_spends_time_and_refill_enables_next_strike() -> void:
	var state := Practice.snapshot(true)
	state.body = 13.0
	var result := PracticeResolver.new().resolve(state, Practice.chart(state, ["A", "B"]))
	assert_str(result.trace[0].outcome).is_equal("shortfall")
	assert_float(result.trace[0].body).is_equal(13.0)
	assert_float(result.trace[0].cost).is_equal(0.0)
	assert_float(result.state.hp.A).is_equal(10.0)
	assert_int(result.trace[1].start).is_equal(350)
	assert_str(result.trace[1].outcome).is_equal("hit")
	assert_float(result.trace[1].body).is_equal_approx(0.1, 0.0001)
	assert_float(result.state.body).is_equal_approx(6.4, 0.0001)
	assert_int(result.state.tick).is_equal(1400)


func test_retry_returns_isolated_receipt_and_conflict_cannot_replace_it() -> void:
	var state := Practice.snapshot()
	var sim := PracticeResolver.new()
	var chart := Practice.chart(state, ["A"])
	var first := sim.resolve(state, chart)
	var expected := first.duplicate(true)
	first.trace.clear()
	first.state.hp.A = 10.0
	chart.targets[0] = "B"
	assert_bool(sim.resolve(state, chart).valid).is_false()
	var retry := sim.resolve(state, Practice.chart(state, ["A"]))
	assert_dict(retry).is_equal(expected)
	assert_int(retry.state.revision).is_equal(2)
	assert_int(retry.state.tick).is_equal(1400)
	assert_float(retry.state.body).is_equal_approx(143.4, 0.0001)
	assert_bool(sim.resolve(retry.state, chart).valid).is_false()
	assert_bool(sim.resolve(retry.state, Practice.chart(retry.state, ["A"])).valid).is_false()
	var next := sim.resolve(retry.state, Practice.chart(retry.state, ["B"]))
	assert_int(next.trace[0].start).is_equal(1400)
	assert_int(next.trace[0].ordinal).is_equal(2)
	assert_int(next.state.window).is_equal(2)
	assert_int(next.state.revision).is_equal(3)
	assert_int(next.state.tick).is_equal(2800)


func test_invalid_chart_cannot_advance_or_claim_window() -> void:
	var state := Practice.snapshot()
	var sim := PracticeResolver.new()
	var valid := Practice.chart(state, ["A"])
	for changes: Dictionary in [
		{"actor": "other"},
		{"revision": 0},
		{"window": 1},
		{"window": 0.0},
		{"targets": []},
		{"targets": "A"},
		{"targets": ["A", "unknown"]},
		{"targets": [1]},
		{"damage": 100.0}
	]:
		var bad := valid.merged(changes, true)
		assert_bool(sim.preview(state, bad).valid).is_false()
		var result := sim.resolve(state, bad)
		assert_bool(result.valid).is_false()
		assert_array(result.trace).is_empty()
		assert_dict(result.state).is_equal(Practice.snapshot())
	assert_bool(sim.resolve(state, valid).valid).is_true()


func test_reach_uses_edges_and_damage_uses_strength() -> void:
	var state := Practice.snapshot(true)
	var reach: float = Practice.PARAMS.strike.range + state.player_extent + state.grunt_extent
	state.positions.A = Vector2.RIGHT * reach
	state.positions.B = Vector2.RIGHT * (reach + 1.0)
	state.hp.A = 40.0
	var result := PracticeResolver.new().resolve(state, Practice.chart(state, ["A", "B"]))
	var damage := Practice.PARAMS.strike.power * Attack.gap_multiplier(51.0, 50.0)
	assert_float(damage).is_greater(12.0)
	assert_float(result.trace[0].damage).is_equal_approx(damage, 0.0001)
	assert_float(result.state.hp.A).is_equal_approx(40.0 - damage, 0.0001)
	assert_str(result.trace[1].outcome).is_equal("empty")
	assert_float(result.state.hp.B).is_equal(10.0)


func test_duration_decreases_between_examples_and_stays_positive() -> void:
	var state := Practice.snapshot()
	var sim := PracticeResolver.new()
	var previous := 700
	for dex in [51.0, 60.0, 69.0, 70.0, 100.0]:
		state.dex = dex
		var mark: Dictionary = sim.preview(state, Practice.chart(state, ["A"])).marks[0]
		assert_int(mark.end).is_less(previous)
		assert_int(mark.impact).is_greater(mark.start)
		assert_int(mark.end).is_greater(mark.impact)
		previous = mark.end
