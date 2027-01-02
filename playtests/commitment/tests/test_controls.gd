extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const ROOM := preload("res://commitment/room.tscn")
const BACK := {"kind": "step", "direction": Vector2i.DOWN}

var _room: Control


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
	if is_instance_valid(_room):
		_room.free()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func _button(key: String) -> Button:
	return _room.editor.find_child(key, true, false) as Button


func _tap(key: String, device: String) -> void:
	var button := _button(key)
	assert_bool(button.is_visible_in_tree()).override_failure_message(key).is_true()
	var at := button.get_global_rect().get_center()
	if device == "keyboard":
		button.grab_focus()
		TestSupport.press(self, KEY_SPACE)
		TestSupport.release(self, KEY_SPACE)
	else:
		if device == "mouse":
			var motion := InputEventMouseMotion.new()
			motion.position = at
			get_viewport().push_input(motion)
		for down in [true, false]:
			if device == "touch":
				StatusSupport.send_touch(self, 3, at, down)
			else:
				var event := InputEventMouseButton.new()
				event.position = at
				event.pressed = down
				event.button_index = MOUSE_BUTTON_LEFT
				get_viewport().push_input(event)
	await get_tree().process_frame
	await get_tree().process_frame


func test_quick_charts_match_pilot_receipts() -> void:
	for key in ["QuickBack", "QuickA", "QuickWait"]:
		var expected: Array = {
			"QuickBack": [BACK], "QuickA": [S.strike("A")], "QuickWait": [{"kind": "wait"}]
		}[key]
		var receipts := []
		for device in ["keyboard", "touch", "mouse", "pilot"]:
			await _fresh()
			var before: Dictionary = _room.state.duplicate(true)
			if device == "keyboard":
				var code: Key = {"QuickBack": KEY_DOWN, "QuickA": KEY_A, "QuickWait": KEY_W}[key]
				TestSupport.press(self, code)
				TestSupport.release(self, code)
			elif device == "pilot":
				if key == "QuickA":
					await _tap("Quick", "mouse")
					await _tap("Nearest", "mouse")
					assert_bool(_room.playing).is_false()
					assert_array(_room.editor._targets).is_equal(expected)
					await _tap("Commit", "mouse")
				else:
					_room.editor.submit(expected)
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
	for device in ["pilot", "keyboard", "mouse", "touch"]:
		await _fresh(Practice.APPROACH)
		if device == "pilot":
			_room.editor.submit(actions)
		else:
			await _tap("Back", device)
			if device == "keyboard":
				var key := TestSupport.key_event(KEY_A, true)
				key.shift_pressed = true
				get_viewport().push_input(key)
				TestSupport.release(self, KEY_A)
			else:
				var at: Vector2 = (
					_room.arena.global_position + _room.arena.badge_rect("A").get_center()
				)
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
			for key in ["Push2", "Section2", "Section2", "Defense", "Reserve", "Commit"]:
				await _tap(key, device)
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
	for device in ["pilot", "keyboard", "touch", "mouse"]:
		await _fresh(Practice.APPROACH)
		if device == "pilot":
			_room.editor.submit([S.point(place)])
		else:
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
			var trial := Practice.active(Practice.FLANK, false, _room.state.revision)
			trial.positions = {"D": Vector2(112, 0)}
			trial.hp = {"D": 10.0}
			_room._sim = PracticeResolver.new(trial)
			_room._sim._charts.D = [
				{"kind": "step", "direction": Vector2i.LEFT},
				{"kind": "step", "direction": Vector2i.RIGHT}
			]
			_room.state = _room._sim.snapshot()
			_room.arena.reset(_room.state)
			_room._preview([])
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


func test_pages_focus_and_retry_at_both_sizes() -> void:
	await _fresh(Practice.BROKEN)
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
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
