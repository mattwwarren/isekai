extends GdUnitTestSuite


func test_starter_order() -> void:
	_check(false, ["B", "A"], [0, 700], [280, 980], [700, 1400], ["C", "D"])


func test_floor_five_order() -> void:
	_check(
		true,
		["B", "A", "D", "C"],
		[0, 350, 700, 1050],
		[140, 490, 840, 1190],
		[350, 700, 1050, 1400],
		[]
	)


func test_boundary_rejected_before_spending() -> void:
	var state := Practice.snapshot()
	var chart := Practice.chart(state, ["B", "A", "D"])
	var sim := PracticeResolver.new()
	var view := sim.preview(state, chart)
	assert_bool(view.valid).is_false()
	assert_bool(view.marks[2].outside).is_true()
	assert_int(view.marks[2].start).is_equal(1400)
	assert_bool(sim.resolve(state, chart).valid).is_false()
	assert_dict(state).is_equal(Practice.snapshot())


func _check(fast: bool, order: Array, starts: Array, hits: Array, ends: Array, left: Array) -> void:
	var state := Practice.snapshot(fast)
	var chart := Practice.chart(state, order)
	var sim := PracticeResolver.new()
	var view := sim.preview(state, chart)
	assert_bool(view.valid).is_true()
	var result := sim.resolve(state, chart)
	assert_bool(result.valid).is_true()
	assert_int(result.trace.size()).is_equal(order.size())
	var damage := 12.0 * Attack.gap_multiplier(51.0, 50.0) if fast else 12.0
	for i in order.size():
		var mark: Dictionary = view.marks[i]
		assert_str(mark.target).is_equal(order[i])
		assert_int(mark.start).is_equal(starts[i])
		assert_int(mark.impact).is_equal(hits[i])
		assert_int(mark.end).is_equal(ends[i])
		assert_bool(mark.outside).is_false()
		var event: Dictionary = result.trace[i]
		assert_str(event.target).is_equal(order[i])
		assert_int(event.impact).is_equal(hits[i])
		assert_str(event.outcome).is_equal("hit")
		assert_float(event.cost).is_equal(15.0)
		assert_float(event.damage).is_equal_approx(damage, 0.0001)
		assert_float(event.hp).is_equal(0.0)
	assert_int(result.state.tick).is_equal(1400)
	assert_int(result.state.window).is_equal(1)
	for id: String in state.hp:
		assert_float(result.state.hp[id]).is_equal(10.0 if left.has(id) else 0.0)
	assert_dict(state).is_equal(Practice.snapshot(fast))
