extends GdUnitTestSuite


func test_rates_cross_the_same_absolute_impacts_and_wait_for_window_end() -> void:
	var sim := PracticeResolver.new()
	var state := Practice.snapshot(true)
	var first := sim.resolve(state, Practice.chart(state, ["C"]))
	var second := sim.resolve(first.state, Practice.chart(first.state, ["A", "A", "D"]))
	var original: Array = second.trace.duplicate(true)
	for rate: float in [0.5, 1.0, 2.0]:
		var arena := PracticeArena.new()
		var observed := []
		arena.landed.connect(func(row: Dictionary) -> void: observed.append(row))
		arena.finished.connect(func() -> void: observed.append("finished"))
		arena.reset(first.state)
		arena.play(second.trace, first.state.tick, second.state.tick, rate)
		arena._process(0.139 / rate)
		assert_array(observed).is_empty()
		arena._process(0.001 / rate)
		assert_array(observed).is_equal([original[0]])
		arena._process(1.259 / rate)
		assert_array(observed).is_equal(original)
		arena._process(0.02 / rate)
		arena._process(1.0)
		assert_array(observed).is_equal(original + ["finished"])
		assert_float(arena.elapsed_tick()).is_equal(2800.0)
		arena.free()
	assert_array(second.trace).is_equal(original)


func test_only_living_targets_are_pickable_between_windows() -> void:
	var arena := PracticeArena.new()
	arena.size = Vector2(500, 330)
	var picks := []
	arena.picked.connect(func(id: String, quick: bool) -> void: picks.append([id, quick]))
	var state := Practice.snapshot()
	var result := PracticeResolver.new().resolve(state, Practice.chart(state, ["B"]))
	arena.reset(state)
	_click(arena, "B", MOUSE_BUTTON_LEFT)
	arena.play(result.trace, state.tick, result.state.tick)
	arena._process(1.0)
	_click(arena, "C", MOUSE_BUTTON_LEFT)
	arena._process(0.5)
	_click(arena, "B", MOUSE_BUTTON_RIGHT)
	_click(arena, "D", MOUSE_BUTTON_RIGHT)
	assert_array(picks).is_equal([["B", false], ["D", true]])
	assert_float(state.hp.B).is_equal(10.0)
	arena.free()


func _click(arena: PracticeArena, target: String, button: MouseButton) -> void:
	var event := InputEventMouseButton.new()
	event.position = arena.target_center(target)
	event.button_index = button
	event.pressed = true
	arena._gui_input(event)
