extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const ROOM := preload("res://commitment/room.tscn")
const BACK := {"kind": "step", "direction": Vector2i.DOWN}

var _prior_size: Vector2i
var _room: Control


func before_test() -> void:
	_prior_size = get_window().size


func _fresh(layout := Practice.SOLO) -> void:
	if is_instance_valid(_room):
		_room.free()
	_room = ROOM.instantiate()
	_room.set_anchors_preset(Control.PRESET_TOP_LEFT)
	add_child(_room)
	_room.size = Vector2(844, 390)
	_room.arena.set_process(false)
	_room._arrange(layout)
	await get_tree().process_frame
	await get_tree().process_frame


func after_test() -> void:
	get_window().size = _prior_size
	if is_instance_valid(_room):
		_room.free()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func _button(key: String) -> Button:
	return _room.editor.find_child(key, true, false) as Button


func _tap(key: String, device: String) -> void:
	await S.activate(self, _button(key), device)


func _draft(tactic: String, expected: Array) -> void:
	await _tap("Quick", "mouse")
	await _tap(tactic, "mouse")
	assert_bool(_room.playing).is_false()
	assert_array(_room.editor._targets).is_equal(expected)
	assert_bool(_button("Commit").disabled).is_false()


func _formation(positions: Dictionary) -> void:
	var trial := Practice.active(_room.state.fixture, false, _room.state.revision)
	trial.positions = positions
	trial.hp = {}
	for id: String in positions:
		trial.hp[id] = 10.0
	_room._sim = PracticeResolver.new(trial)
	_room.state = _room._sim.snapshot()
	_room.arena.reset(_room.state)
	_room._preview([])


func test_quick_charts_match_pilot_receipts() -> void:
	for key in ["QuickBack", "QuickA", "QuickWait"]:
		var expected: Array = {
			"QuickBack": [BACK], "QuickA": [S.strike("A")], "QuickWait": [{"kind": "wait"}]
		}[key]
		var receipts := []
		for device in ["keyboard", "touch", "mouse", "Nearest", "Intercept"]:
			if key == "QuickA":
				await _fresh()
			else:
				# Isolate the rear approach. D is beyond reach at 96 and unseen at 128.
				await _fresh(Practice.SPLIT)
				_formation({"D": Vector2(0, 96 if key == "QuickBack" else 128)})
			var before: Dictionary = _room.state.duplicate(true)
			if device == "keyboard":
				var code: Key = {"QuickBack": KEY_DOWN, "QuickA": KEY_A, "QuickWait": KEY_W}[key]
				TestSupport.press(self, code)
				TestSupport.release(self, code)
			elif device in ["Nearest", "Intercept"]:
				await _draft(device, expected)
				await _tap("Commit", "mouse")
			else:
				await _tap("Quick", device)
				await _tap(key, device)
			assert_bool(_room.playing).override_failure_message(device + key).is_true()
			var receipt: Dictionary = _room._sim._receipts.values()[0]
			assert_dict(receipt.chart).is_equal(Practice.chart(before, expected))
			receipts.append(receipt)
			assert_dict(receipt).is_equal(receipts[0])
			_room.arena._process(4.0)
			assert_dict(_room.state).is_equal(receipt.result.state)
			assert_array(_room._seen).is_equal(receipt.result.trace)


func _add_strike(id: String, device: String) -> void:
	if device == "keyboard":
		var code: Key = KEY_A if id == "A" else KEY_B
		var key := TestSupport.key_event(code, true)
		key.shift_pressed = true
		get_viewport().push_input(key)
		TestSupport.release(self, code)
	else:
		var at: Vector2 = _room.arena.global_position + _room.arena.badge_rect(id).get_center()
		for down in [true, false]:
			if device == "touch":
				StatusSupport.send_touch(self, 4, at, down)
			else:
				var event := InputEventMouseButton.new()
				event.position = at
				event.pressed = down
				event.button_index = MOUSE_BUTTON_LEFT
				get_viewport().push_input(event)
	await get_tree().process_frame
	await get_tree().process_frame


func test_ordered_pilot_drafts_match_both_chart_formats() -> void:
	for layout in [Practice.REVISION, Practice.FLANK]:
		for tactic in ["Nearest", "Intercept"]:
			var baseline := {}
			for device in ["keyboard", "touch", "mouse", tactic]:
				await _fresh(layout)
				var ids := ["A", "B"]
				if layout == Practice.FLANK:
					# Equal distance after B closes. Only Intercept leads its motion.
					_formation({"A": Vector2(-64, 0), "B": Vector2(0, -96)})
					TestSupport.press(self, KEY_W)
					TestSupport.release(self, KEY_W)
					_room.arena._process(4.0)
					assert_vector(_room.state.positions.B).is_equal(Vector2(0, -64))
					if tactic == "Intercept":
						ids.reverse()
				var expected := ids if layout == Practice.REVISION else ids.map(S.strike)
				if device == tactic:
					await _draft(tactic, expected)
					await _tap("Commit", "mouse")
				else:
					for id in ids:
						await _add_strike(id, device)
					await _tap("Commit", device)
				var receipt: Dictionary = _room._sim._receipts.values().back()
				assert_dict(receipt.chart).is_equal(Practice.chart(_room.state, expected))
				if baseline.is_empty():
					baseline = receipt
				assert_dict(receipt).is_equal(baseline)
				_room.arena._process(4.0)
				assert_array(_room._seen).is_equal(baseline.result.trace)
				assert_dict(_room.state).is_equal(baseline.result.state)


func test_mixed_effort_condition_and_reservation() -> void:
	var actions := [
		BACK,
		S.strike("A").merged({"push": true, "section": "reached"}),
		{
			"kind": "reserve",
			"span": 364,
			"prefer": Vector2i.ZERO,
			"repeat": false,
			"response": "parry"
		}
	]
	var expected := {}
	for device in ["keyboard", "mouse", "touch", "Nearest"]:
		await _fresh(Practice.APPROACH)
		var edit: String = device
		if device == "Nearest":
			# Keep the pilot's first strike. A person edits the rest.
			await _draft(device, [S.strike("A"), S.strike("B")])
			edit = "keyboard"
			for key in ["Undo", "Back", "Earlier"]:
				await _tap(key, edit)
		else:
			await _tap("Back", device)
			await _add_strike("A", device)
		for key in ["Push2", "Section2", "Section2", "Defense", "Reserve", "Commit"]:
			await _tap(key, edit)
		var receipt: Dictionary = _room._sim._receipts.values()[0]
		if expected.is_empty():
			expected = receipt
		assert_dict(receipt.chart).is_equal(Practice.chart(receipt.before, actions))
		assert_dict(receipt).is_equal(expected)
		_room.arena._process(4.0)
		assert_array(_room._seen).is_equal(expected.result.trace)
		assert_dict(_room.state).is_equal(expected.result.state)


func test_reuse_requires_correction_and_preserves_point() -> void:
	await _fresh(Practice.REVISION)
	TestSupport.press(self, KEY_A)
	TestSupport.release(self, KEY_A)
	assert_array(_room._seen).is_empty()
	assert_bool(_room._marks[0].has("outcome")).is_false()
	assert_bool(_room.arena._marks[0].has("outcome")).is_false()
	_room.arena._process(2.0)
	await _tap("Reuse", "touch")
	assert_bool(_button("Commit").disabled).is_true()
	assert_str(_room.editor._rows.get_node("Strike1/Caption").text).is_equal("A missing")
	var frozen: Dictionary = _room.state.duplicate(true)
	_room._commit(["A"])
	assert_dict(_room._sim.snapshot()).is_equal(frozen)
	await _tap("Remove", "mouse")
	await _tap("Retry", "mouse")
	await _tap("Reuse", "mouse")
	assert_array(_room.editor._targets).is_equal(["A"])
	assert_bool(_button("Commit").disabled).is_false()
	await _fresh(Practice.WAVE_REVISION)
	TestSupport.press(self, KEY_E)
	TestSupport.release(self, KEY_E)
	_room.arena._process(2.0)
	await _tap("Reuse", "mouse")
	assert_str(_room.editor._rows.get_node("Action1/Caption").text).is_equal("E missing")
	assert_bool(_button("Commit").disabled).is_true()
	await _tap("Remove", "touch")
	var input := TestSupport.key_event(KEY_D, true)
	input.shift_pressed = true
	get_viewport().push_input(input)
	TestSupport.release(self, KEY_D)
	assert_bool(_button("Commit").disabled).is_false()
	var place := Vector2(32, 0)
	var baseline := {}
	# Only a person can specify a fixed point.
	for device in ["keyboard", "touch", "mouse"]:
		await _fresh(Practice.APPROACH)
		await _tap("Place", device)
		if device == "keyboard":
			for key in [KEY_RIGHT, KEY_P]:
				TestSupport.press(self, key)
				TestSupport.release(self, key)
		else:
			var at: Vector2 = _room.arena.global_position + _room.arena._camera * place
			for down in [true, false]:
				if device == "touch":
					StatusSupport.send_touch(self, 5, at, down)
				else:
					var click := InputEventMouseButton.new()
					click.position = at
					click.pressed = down
					click.button_index = MOUSE_BUTTON_LEFT
					get_viewport().push_input(click)
		TestSupport.press(self, KEY_ENTER)
		TestSupport.release(self, KEY_ENTER)
		var receipt: Dictionary = _room._sim._receipts.values()[0]
		assert_dict(receipt.chart).is_equal(Practice.chart(receipt.before, [S.point(place)]))
		if baseline.is_empty():
			baseline = receipt
		assert_dict(receipt).is_equal(baseline)
		_room.arena._process(4.0)
		assert_array(_room._seen).is_equal(baseline.result.trace)
		assert_dict(_room.state).is_equal(baseline.result.state)
	await _tap("Retry", "touch")
	await _tap("Reuse", "touch")
	assert_array(_room.editor._targets).is_equal([S.point(Vector2(32, 0))])


func test_hold_only_repeats_at_quiet_finish() -> void:
	await _fresh()
	_room.arena._process(300)
	assert_int(_room.state.tick).is_zero()
	TestSupport.press(self, KEY_DOWN)
	var echo := TestSupport.key_event(KEY_DOWN, true)
	echo.echo = true
	get_viewport().push_input(echo)
	TestSupport.press(self, KEY_R)
	TestSupport.release(self, KEY_R)
	assert_int(_room._sim._receipts.size()).is_equal(1)
	_room.arena._process(2.0)
	assert_bool(_room.playing).is_true()
	assert_int(_room._sim._receipts.size()).is_equal(2)
	TestSupport.release(self, KEY_DOWN)
	_room.arena._process(2.0)
	assert_bool(_room.playing).is_false()
	assert_vector(_room.state.player).is_equal(Vector2(0, 64))
	get_viewport().push_input(echo)
	assert_int(_room._sim._receipts.size()).is_equal(2)
	assert_bool(_room.editor._status.text.contains("Stopped")).is_true()
	assert_array(EventSink.events()).is_empty()
	await _fresh()
	TestSupport.press(self, KEY_UP)
	_room.arena._process(2.0)
	assert_bool(_room.playing).is_false()
	assert_bool(_room.editor._status.text.contains("Occupied")).is_true()
	TestSupport.release(self, KEY_UP)


func test_release_cancel_focus_and_witness_latch() -> void:
	for stop in ["cancel", "focus", "change", "Stop", "sight"]:
		await _fresh(Practice.FLANK if stop in ["sight", "change"] else Practice.SOLO)
		if stop == "change":
			# Same visible roster at both ends. Only delivered rows can stop travel.
			_formation({"D": Vector2(112, 0)})
			_room._sim._charts.D = [
				{"kind": "step", "direction": Vector2i.LEFT},
				{"kind": "step", "direction": Vector2i.RIGHT}
			]
		await _tap("Quick", "touch")
		var at := _button("QuickBack").get_global_rect().get_center()
		StatusSupport.send_touch(self, 7, at, true)
		StatusSupport.send_touch(self, 6, at, false)
		assert_bool(_room.editor.quick.held).is_true()
		match stop:
			"cancel":
				var cancel := InputEventScreenTouch.new()
				cancel.canceled = true
				cancel.index = 7
				get_viewport().push_input(cancel)
			"focus":
				_room.editor.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
			"Stop":
				await _tap("Stop", "mouse")
		_room.arena._process(4.0)
		assert_bool(_room.playing).is_false()
		assert_int(_room._sim._receipts.size()).is_equal(1)
		assert_bool(_room.editor._status.text.contains("Stopped")).is_true()
		if stop == "change":
			var sight := S.rows({"trace": _room._seen}, "sight")
			assert_array(S.column(sight, "outcome")).is_equal(["seen", "lost"])
			assert_bool(_room.state.hp.is_empty()).is_true()
			assert_str(_room.editor.quick.reason).is_equal("Sight changed")
		StatusSupport.send_touch(self, 7, at, false)


func test_keyboard_entry_scroll_and_edit_at_both_sizes() -> void:
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		await _fresh(Practice.APPROACH)
		_room.size = dimensions
		assert_bool(get_viewport().gui_get_focus_owner() == null).is_true()
		await _tap("Defense", "keyboard")
		for i in 5:
			await _tap("Wait", "keyboard")
		await _add_strike("A", "keyboard")
		var scroll: ScrollContainer = _room.editor._rows.get_parent()
		var last: Button = _room.editor._rows.get_node("Action6/Remove")
		var bounds := scroll.get_global_rect()
		assert_bool(bounds.encloses(last.get_global_rect())).is_false()
		S.navigate(self, last)
		await get_tree().process_frame
		assert_int(scroll.scroll_vertical).is_greater(0)
		assert_bool(bounds.encloses(last.get_global_rect())).is_true()
		assert_bool(_button("Commit").disabled).is_true()
		TestSupport.press(self, KEY_SPACE)
		TestSupport.release(self, KEY_SPACE)
		assert_int(_room.editor._targets.size()).is_equal(5)
		await _tap("Commit", "keyboard")
		assert_bool(_room.playing).is_true()
		_room.arena._process(4.0)


func test_pages_focus_and_retry_at_both_sizes() -> void:
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		await _fresh(Practice.BROKEN)
		_room.size = dimensions
		await _tap("More", "keyboard")
		await _tap("Balanced", "keyboard")
		await _tap("Retry", "touch")
		assert_float(_room.state.con).is_equal(57.0)
		assert_array(_room.editor._targets).is_empty()
		for page in ["Quick", "Quick", "More", "More"]:
			await _tap(page, "keyboard")
			var panel: Rect2 = _room.editor.get_global_rect()
			var bounds := []
			for button: Button in _room.editor.find_children("*", "Button", true, false):
				if button.is_visible_in_tree():
					assert_bool(button.text.is_empty()).is_false()
					assert_int(button.focus_mode).is_equal(Control.FOCUS_ALL)
					var rect := button.get_global_rect()
					(
						assert_bool(panel.encloses(rect))
						. override_failure_message(button.name)
						. is_true()
					)
					for other in bounds:
						assert_bool(rect.intersects(other)).is_false()
					bounds.append(rect)
			for id in _room.state.hp:
				(
					assert_bool(
						Rect2(Vector2.ZERO, _room.arena.size).encloses(_room.arena.badge_rect(id))
					)
					. is_true()
				)
		await _tap("Starter", "mouse")
		await _tap("More", "keyboard")
		await _tap("Solo", "keyboard")
		assert_str(_room.state.fixture).is_equal(Practice.SOLO)
		await _tap("More", "keyboard")
		await _tap("Flank", "keyboard")
		assert_bool(_room.state.hp.has("D")).is_false()
		await _tap("Quick", "keyboard")
		await _tap("Intercept", "keyboard")
		assert_bool(_room._log.text.begins_with("Est.")).is_true()
		await _tap("Commit", "keyboard")
		_room.arena._process(4.0)
		assert_bool(_room._log.text.begins_with("Observed")).is_true()
		await _tap("Approach", "keyboard")
		await _tap("BrokenRoute", "keyboard")


func test_long_wave_estimates_after_quick_back() -> void:
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		await _fresh(Practice.WAVE_REVISION)
		get_window().size = Vector2i(dimensions)
		_room.size = dimensions
		await get_tree().process_frame
		await get_tree().process_frame
		await _tap("More", "mouse")
		await _tap("Unspent", "touch")
		assert_str(_room._profile).is_equal(Practice.UNSPENT)
		await _tap("Quick", "keyboard")
		await _tap("QuickBack", "mouse")
		_room.arena._process(4.0)
		var arena: PracticeArena = _room.arena
		var before: Dictionary = _room._sim.snapshot()
		var trace: Array = _room._seen.duplicate(true)
		assert_vector(before.player).is_equal(Vector2.DOWN * Practice.PITCH)
		assert_int(_room._sim._receipts.size()).is_equal(1)
		assert_array(S.column(S.own({"trace": trace}, "start"), "kind")).is_equal(["step"])
		var estimates: Dictionary = _room._view.estimates.duplicate()
		var clock := arena.elapsed_tick()
		arena.queue_redraw()
		await get_tree().process_frame
		var layout := arena.estimate_layout()
		var bounds := Rect2(0, 66, arena.size.x, arena.size.y - 66 - PracticeArena.LOG_HEIGHT)
		var boxes := []
		for id in ["D", "F"]:
			assert_bool(layout.has(id)).is_true()
			var label: Dictionary = layout[id]
			var box: Rect2 = label.box
			assert_str(label.text).is_equal("Est. " + id)
			assert_vector(label.point).is_equal(
				arena._camera * (before.positions[id] + before.motion[id])
			)
			assert_bool(bounds.encloses(box)).is_true()
			(
				assert_bool(
					StatusSupport.circle_misses_rect(arena._camera * before.player, 23, box)
				)
				. is_true()
			)
			for other in before.hp:
				(
					assert_bool(
						StatusSupport.circle_misses_rect(
							arena.target_center(other), arena._radius(other), box
						)
					)
					. is_true()
				)
			for prior in boxes:
				assert_bool(box.intersects(prior)).is_false()
			boxes.append(box)
		_room.size = Vector2(1024, 640)
		_room.size = dimensions
		assert_dict(arena.estimate_layout()).is_equal(layout)
		assert_dict(_room._sim.snapshot()).is_equal(before)
		assert_array(_room._seen).is_equal(trace)
		assert_float(arena.elapsed_tick()).is_equal(clock)
		for marks in [{}, estimates]:
			arena.show_marks([], true, marks)
			for id in ["D", "F"]:
				for point in [arena.target_center(id), arena.badge_rect(id).get_center()]:
					assert_str(arena._pick_at(point)).is_equal(id)
					for device in ["touch", "mouse"]:
						_room.editor._targets.clear()
						for down in [true, false]:
							if device == "touch":
								StatusSupport.send_touch(
									self, 3, arena.global_position + point, down
								)
							else:
								var event := InputEventMouseButton.new()
								event.button_index = MOUSE_BUTTON_LEFT
								event.pressed = down
								event.position = arena.global_position + point
								get_viewport().push_input(event)
						assert_array(_room.editor._targets).is_equal([S.strike(id)])
						_room.editor._clear()
						arena.show_marks([], true, marks)
		assert_dict(_room._sim.snapshot()).is_equal(before)
		await get_tree().process_frame
