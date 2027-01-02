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
	assert_dict(_room.state).is_equal(Practice.snapshot(false, 3))
	assert_bool(multiplayer.multiplayer_peer is OfflineMultiplayerPeer).is_true()
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()


func test_edited_chart_matches_witness_and_next_window_at_both_rates() -> void:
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
