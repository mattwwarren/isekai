extends GdUnitTestSuite

const ROOM := preload("res://commitment/room.tscn")

var _room: Control
var _observed: Array


func before_test() -> void:
	_observed = []
	_room = ROOM.instantiate()
	_room.set_anchors_preset(Control.PRESET_TOP_LEFT)
	add_child(_room)
	_room.size = Vector2(844, 390)
	_room.arena.landed.connect(func(row: Dictionary): _observed.append(row))


func after_test() -> void:
	_room.free()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_single_strike_and_retry_preserve_isolation() -> void:
	_press("StationaryFour")
	var initial: Dictionary = _room.state.duplicate(true)
	assert_float(initial.player_extent).is_equal(12.0)
	assert_float(initial.grunt_extent).is_equal(12.0)
	_room.arena._process(31.0)
	_room._process(31.0)
	assert_dict(_room.state).is_equal(initial)
	_pick("B", true)
	assert_bool(_room.playing).is_true()
	_room.editor.select_target("C", false)
	_room._retry()
	assert_dict(_room.state).is_equal(initial)
	_room.arena._process(0.3)
	assert_int(_observed.size()).is_equal(1)
	assert_bool(_room.playing).is_true()
	_room.arena._process(1.2)
	assert_float(_room.state.hp.B).is_zero()
	assert_float(_room.state.hp.C).is_equal(10.0)
	assert_int(_room.state.tick).is_equal(1400)
	_room.editor.retried.emit()
	assert_dict(_room.state).is_equal(Practice.snapshot(false, 4))
	assert_bool(multiplayer.multiplayer_peer is OfflineMultiplayerPeer).is_true()
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()


func test_edited_chart_matches_witness_and_next_window_at_both_rates() -> void:
	_press("StationaryFour")
	for rate: float in [0.5, 2.0]:
		_room.playback_rate = rate
		_room.editor.profile_changed.emit(true)
		var original: Dictionary = _room.state.duplicate(true)
		var sim := PracticeResolver.new()
		var expected := sim.resolve(original, Practice.chart(original, ["B", "A", "D", "C"]))
		for id: String in ["A", "B", "D", "C"]:
			_pick(id)
		_room.editor.find_child("Earlier", true, false).pressed.emit()
		assert_dict(_room.state).is_equal(original)
		_room.editor.find_child("Commit", true, false).pressed.emit()
		_room.arena._process(1.5 / rate)
		assert_array(_observed).is_equal(expected.trace)
		assert_dict(_room.state).is_equal(expected.state)
		assert_bool(_room.playing).is_false()
		assert_bool(_room.editor.find_child("Commit", true, false).disabled).is_true()
		_observed.clear()


func test_room_does_not_start_a_run() -> void:
	assert_str(ProjectSettings.get_setting("application/run/main_scene")).is_equal(
		"res://commitment/room.tscn"
	)
	assert_str(ProjectSettings.get_setting("application/config/custom_user_dir_name")).is_equal(
		"DescentPracticeB1"
	)
	assert_bool(ProjectSettings.get_setting("application/config/use_custom_user_dir")).is_true()
	assert_bool(_room.find_children("*", "GameBootstrap", true, false).is_empty()).is_true()
	for arg in ["--server", "--port=1234", "--oracle=x", "--connect=x", "--oracle-token=x"]:
		assert_bool(_room.offline_args(PackedStringArray([arg]))).is_false()


func _pick(id: String, quick := false) -> void:
	var event := InputEventMouseButton.new()
	event.position = _room.arena.target_center(id)
	event.pressed = true
	event.button_index = MOUSE_BUTTON_RIGHT if quick else MOUSE_BUTTON_LEFT
	_room.arena._gui_input(event)


func _press(id: String) -> void:
	_room.editor.find_child(id, true, false).pressed.emit()


func _tap(at: Vector2, down := true) -> void:
	var event := InputEventScreenTouch.new()
	event.position = at
	event.pressed = down
	_room.arena._gui_input(event)


func _click(at: Vector2) -> void:
	var event := InputEventMouseButton.new()
	event.position = at
	event.pressed = true
	event.button_index = MOUSE_BUTTON_LEFT
	_room.arena._gui_input(event)


func _retreat() -> void:
	for id in ["D", "E", "F"]:
		_pick(id)
	_press("Back")


func test_wave_layout_picks_and_frozen_mixed_draft() -> void:
	_press("FloorFive")
	var arena: PracticeArena = _room.arena
	var frozen: Dictionary = _room._sim._charts.duplicate(true)
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		_room.size = dimensions
		await get_tree().process_frame
		await get_tree().process_frame
		var bounds := Rect2(Vector2.ZERO, arena.size)
		var previous := Rect2()
		for id in ["A", "B", "C", "D", "E", "F", "G", "H", "I"]:
			var badge := arena.badge_rect(id)
			assert_vector(badge.size).is_equal(Vector2(44, 44))
			assert_bool(bounds.encloses(badge)).is_true()
			assert_bool(previous.intersects(badge)).is_false()
			assert_float(absf(badge.get_center().x - arena.target_center(id).x)).is_less(0.1)
			previous = badge
			for point in [arena.target_center(id), badge.get_center()]:
				assert_bool(bounds.has_point(point)).is_true()
				_tap(point, false)
				for tap in [true, false]:
					if tap:
						_tap(point)
					else:
						_click(point)
					assert_int(_room._marks.size()).is_equal(1)
					assert_str(_room._marks[0].target).is_equal(id)
					_press("Undo")
			_tap(badge.end - Vector2(-3, 22))
			assert_array(_room._marks).is_empty()
		var reversed := {}
		var keys := arena._hp.keys()
		keys.reverse()
		for id in keys:
			reversed[id] = arena._hp[id]
		arena._hp = reversed
		_press("Back")
		_press("Wait")
		_press("Earlier")
		assert_str(_room._marks[0].kind).is_equal("wait")
		_press("Clear")
		_retreat()
		assert_int(_room._marks[3].start).is_equal(1050)
		assert_vector(arena._marks[3].to).is_equal(Vector2(0, 32))
		assert_int(_room._view.exposure).is_equal(1330)
		assert_int(_room._view.ready).is_equal(1330)
		for i in 3:
			assert_int(_room._marks[i].impact).is_equal(140 + i * 350)
		arena._process(31.0)
		_room._process(31.0)
		assert_int(_room.state.tick).is_zero()
		assert_dict(_room._sim._charts).is_equal(frozen)
		await get_tree().process_frame
		await get_tree().process_frame
		var panel: Rect2 = _room.editor.get_global_rect()
		for button: Button in _room.editor.find_children("*", "Button", true, false):
			if button.is_visible_in_tree():
				assert_bool(panel.encloses(button.get_global_rect())).is_true()
		var scroll: ScrollContainer = _room.editor._rows.get_parent()
		assert_bool(scroll.size.y >= _room.editor._rows.size.y).is_true()
		_press("Clear")


func test_wave_playback_rates_carry_and_survivor_picks() -> void:
	_press("FloorFive")
	for rate: float in [0.5, 2.0]:
		_room.playback_rate = rate
		var state: Dictionary = _room.state
		var sim := PracticeResolver.new(state)
		_retreat()
		var expected := sim.resolve(state, Practice.chart(state, _room.editor._targets))
		_press("Commit")
		assert_bool(_room.editor._retry_button.disabled).is_true()
		_tap(_room.arena._badge("A"))
		_pick("C", true)
		assert_int(_room.editor._targets.size()).is_equal(4)
		assert_int(_room._living).is_equal(9)
		assert_array(_room._seen).is_empty()
		assert_str(_room._log.text).is_empty()
		_room.arena._process(1.32 / rate)
		assert_dict(_room.state).is_equal(state)
		assert_vector(_room.arena._player).is_equal(Vector2.ZERO)
		assert_int(_room._living).is_equal(6)
		assert_bool(_room._log.text.contains("1330")).is_false()
		_room.arena._process(0.02 / rate)
		assert_vector(_room.arena._player).is_equal(Vector2(0, 32))
		_room.arena._process(0.1 / rate)
		assert_array(_observed).is_equal(expected.trace)
		assert_dict(_room.state).is_equal(expected.state)
		_observed.clear()
		var vacated: Vector2 = _room.arena.target_center("B")
		_press("Wait")
		expected = sim.resolve(_room.state, Practice.chart(_room.state, _room.editor._targets))
		_press("Commit")
		_room.arena._process(2.0 / rate)
		assert_array(_observed).is_equal(expected.trace)
		assert_dict(_room.state).is_equal(expected.state)
		_tap(vacated)
		for dead in ["D", "E", "F"]:
			_tap(_room.arena._badge(dead))
		assert_array(_room.editor._targets).is_empty()
		_room.size = Vector2(1280, 720)
		for id in ["A", "B", "C", "G", "H", "I"]:
			_pick(id)
			assert_str(_room._marks[0].target).is_equal(id)
			_press("Undo")
		_press("Retry")
		for id in ["D", "E", "F"]:
			_pick(id)
		_press("Wait")
		_pick("C")
		_press("Commit")
		_room.arena._process(1.5 / rate)
		assert_int(_room._view.carry.impact).is_equal(1470)
		assert_int(_room._view.ready).is_equal(1680)
		_press("Wait")
		assert_int(_room._marks[0].start).is_equal(1680)
		_press("Commit")
		_room.arena._process(2 / rate)
		assert_float(_room.state.hp.C).is_zero()
		_press("Retry")
		_observed.clear()


func test_wave_retry_profiles_and_stationary_control() -> void:
	assert_dict(_room.state).is_equal(Practice.wave())
	var stale := Practice.chart(_room.state, [{"kind": "wait"}])
	_pick("D", true)
	_room.arena._process(1.5)
	_press("Retry")
	assert_dict(_room.state).is_equal(Practice.wave(false, 3))
	assert_bool(_room._sim.resolve(_room.state, stale).valid).is_false()
	_press("FloorFive")
	assert_dict(_room.state).is_equal(Practice.wave(true, 4))
	_press("StationaryFour")
	assert_dict(_room.state).is_equal(Practice.snapshot(true, 5))
	assert_bool(_room.editor.find_child("Back", true, false).is_visible_in_tree()).is_false()
	assert_str(_room.editor._heading.text).is_equal("Strike order")
	for id in Practice.POSITIONS:
		_pick(id)
		assert_str(_room._marks.back().target).is_equal(id)
	_press("Starter")
	_press("LongWave")
	assert_dict(_room.state).is_equal(Practice.wave(false, 7))
	assert_bool(multiplayer.multiplayer_peer is OfflineMultiplayerPeer).is_true()
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()
