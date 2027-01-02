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


static func reserve(span := 1400, prefer := Vector2i.ZERO, repeat := false) -> Dictionary:
	return {
		"kind": "reserve", "response": "parry", "span": span, "repeat": repeat, "prefer": prefer
	}


static func dodge(span := 1400) -> Dictionary:
	return reserve(span).merged({"response": "dodge", "evade": Vector2i.DOWN}, true)


static func hold(at: Vector2, end: int) -> Dictionary:
	return {"kind": "wait", "ordinal": 1, "start": -1, "end": end, "from": at, "to": at}


static func push(action: Dictionary) -> Dictionary:
	return action.merged({"push": true})


static func burst(order := "DEFCG") -> Array:
	var actions := []
	for id in order:
		actions.append(push(strike(id)))
	return actions


static func navigate(suite: GdUnitTestSuite, button: Button) -> void:
	var visited := []
	while not button.has_focus():
		TestSupport.press(suite, KEY_TAB)
		TestSupport.release(suite, KEY_TAB)
		var focused := suite.get_viewport().gui_get_focus_owner()
		if not focused or focused in visited:
			break
		visited.append(focused)
	(
		suite
		. assert_bool(button.has_focus())
		. override_failure_message("Tab cannot reach " + button.name)
		. is_true()
	)


static func activate(suite: GdUnitTestSuite, button: Button, device: String) -> void:
	suite.assert_bool(button.is_visible_in_tree()).override_failure_message(button.name).is_true()
	var at := button.get_global_rect().get_center()
	if device == "keyboard":
		navigate(suite, button)
		TestSupport.press(suite, KEY_SPACE)
		TestSupport.release(suite, KEY_SPACE)
	else:
		if device == "mouse":
			var motion := InputEventMouseMotion.new()
			motion.position = at
			suite.get_viewport().push_input(motion)
		for down in [true, false]:
			if device == "touch":
				StatusSupport.send_touch(suite, 3, at, down)
			else:
				var event := InputEventMouseButton.new()
				event.position = at
				event.pressed = down
				event.button_index = MOUSE_BUTTON_LEFT
				suite.get_viewport().push_input(event)
	await suite.get_tree().process_frame
	await suite.get_tree().process_frame


static func check_frozen_layout(suite: GdUnitTestSuite, room: Control, panel: Control) -> void:
	var before: Dictionary = room._sim.snapshot()
	var charts: Dictionary = room._sim._charts.duplicate(true)
	room._process(31.0)
	room.arena._process(31.0)
	suite.assert_dict(room._sim.snapshot()).is_equal(before)
	suite.assert_dict(room._sim._charts).is_equal(charts)
	await suite.get_tree().process_frame
	await suite.get_tree().process_frame
	var area: Rect2 = panel.get_global_rect()
	var bounds := []
	for button: Button in panel.find_children("*", "Button", true, false):
		if button.is_visible_in_tree():
			var rect := button.get_global_rect()
			suite.assert_bool(area.encloses(rect)).override_failure_message(button.name).is_true()
			suite.assert_bool(rect.size.x >= button.get_minimum_size().x).is_true()
			for other: Rect2 in bounds:
				(
					suite
					. assert_bool(rect.intersects(other))
					. override_failure_message(button.name)
					. is_false()
				)
			bounds.append(rect)
	suite.assert_array(bounds).is_not_empty()
	suite.assert_bool(OracleLink.is_active()).is_false()
	suite.assert_array(EventSink.events()).is_empty()
