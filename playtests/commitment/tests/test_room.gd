extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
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


func _compare_active(rate: float, specialist := true, fps := 0) -> Dictionary:
	var sim := PracticeResolver.new(
		Practice.active(_room.state.fixture, specialist, _room.state.revision)
	)
	var expected := S.play(sim, _room.editor._targets)
	_observed.clear()
	_room.playback_rate = rate
	if fps == 60:
		for down in [true, false]:
			var event := InputEventKey.new()
			event.keycode = KEY_ENTER
			event.physical_keycode = KEY_ENTER
			event.pressed = down
			get_viewport().push_input(event)
	else:
		_press("Commit")
	assert_bool(_room.playing).is_true()
	_room.arena._process(0.1 / rate)
	assert_bool(_room._log.text.contains("released")).is_false()
	var frozen: Array = _room.editor._targets.duplicate(true)
	_pick("A")
	_press("Clear")
	assert_array(_room.editor._targets).is_equal(frozen)
	if fps:
		for frame in ceili(fps * 2.0 / rate):
			_room.arena._process(1.0 / fps)
	else:
		_room.arena._process(2.0 / rate)
	assert_array(_observed).is_equal(expected.trace)
	assert_dict(_room.state).is_equal(expected.state)
	return expected


func _check_frozen_layout() -> void:
	var before: Dictionary = _room._sim.snapshot()
	var charts: Dictionary = _room._sim._charts.duplicate(true)
	_room._process(31.0)
	_room.arena._process(31.0)
	assert_dict(_room._sim.snapshot()).is_equal(before)
	assert_dict(_room._sim._charts).is_equal(charts)
	await get_tree().process_frame
	await get_tree().process_frame
	var panel: Rect2 = _room.editor.get_global_rect()
	var bounds := []
	for button: Button in _room.editor.find_children("*", "Button", true, false):
		if button.is_visible_in_tree():
			var rect := button.get_global_rect()
			assert_bool(panel.encloses(rect)).override_failure_message(button.name).is_true()
			assert_bool(rect.size.x >= button.get_minimum_size().x).is_true()
			for other: Rect2 in bounds:
				assert_bool(rect.intersects(other)).override_failure_message(button.name).is_false()
			bounds.append(rect)
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()


func test_gap_sealed_and_return_to_approach() -> void:
	_press("ActiveWave")
	_press("Gap")
	var prior := []
	for fps in [30, 60, 0]:
		_room.size = Vector2(844, 390) if fps != 60 else Vector2(1280, 720)
		_press("Retry")
		if prior.is_empty():
			_press("Wait")
			_press("Pass")
			_press("Earlier")
			_press("Undo")
		else:
			_press("Reuse")
		await _check_frozen_layout()
		assert_bool(_room._marks[0]["pass"]).is_true()
		assert_str(_room.arena.role("A")).is_equal("Guard")
		var result := _compare_active(0.5 if fps == 30 else 2.0, false, fps)
		if not prior.is_empty():
			assert_array(result.trace).is_equal(prior)
		prior = result.trace
		assert_vector(_room.arena._player).is_equal(Vector2(16, 0))
		assert_bool(_room._log.text.contains("Contested")).is_true()
		assert_bool(_room.editor._status.text.contains("guard 840")).is_true()
	_press("FloorFive")
	_press("Reuse")
	_compare_active(2.0)
	assert_vector(_room.arena._player).is_equal(Vector2(64, 0))
	_press("Sealed")
	_press("Reuse")
	_compare_active(2.0)
	assert_vector(_room.arena._player).is_equal(Vector2(16, 0))
	_press("Approach")
	_press("Reuse")
	assert_bool(_room.editor._commit_button.disabled).is_true()
	assert_bool(_room.editor.find_child("Pass", true, false).is_visible_in_tree()).is_false()


func test_crossing_mouse_touch_quick_and_late_review() -> void:
	_press("Approach")
	_press("Crossing")
	var prior := []
	for fps in [30, 60, 0]:
		_room.size = Vector2(844, 390) if fps != 60 else Vector2(1280, 720)
		_press("Retry")
		_press("Pull")
		_tap(_room.arena.target_center("A"))
		var draft: Array = _room.editor._targets.duplicate(true)
		_press("Undo")
		_click(_room.arena.target_center("A"))
		assert_array(_room.editor._targets).is_equal(draft)
		await _check_frozen_layout()
		assert_str(_room.arena.role("B")).is_equal("Ally")
		assert_int(_room._living).is_equal(1)
		var result := _compare_active(2.0 if fps == 60 else 0.5, false, fps)
		if not prior.is_empty():
			assert_array(result.trace).is_equal(prior)
		prior = result.trace
		assert_array(_room._swings).is_empty()
		assert_bool(_room._log.text.contains("pulled")).is_true()
		assert_bool(_room.editor._status.text.contains("278 · pulled")).is_true()
		assert_str(_room.editor._rows.get_node("Action1/Timing").text).is_equal("Pulled")
	_press("Retry")
	_press("Pull")
	_observed.clear()
	_pick("A", true)
	_room.arena._process(4.0)
	assert_array(_observed).is_equal(prior)
	_press("CrossLate")
	_press("Reuse")
	_compare_active(2.0, false)
	assert_bool(_room._log.text.contains("too late")).is_true()
	assert_int(_room._living).is_equal(1)
	_press("Review")
	assert_str(_room.arena._review.target).is_equal("B")
	_press("StationaryFour")
	assert_bool(_room.editor.find_child("Pull", true, false).is_visible_in_tree()).is_false()


func test_active_approach_controls_and_trade() -> void:
	_press("FloorFive")
	_press("Approach")
	for setup in ["OnTime", "Late", "OnTime"]:
		_press(setup)
		_press("Person")
		var ids := ["A", "B", "D", "C"]
		var trade: bool = setup == "OnTime" and not _observed.is_empty()
		if trade:
			ids = ["A", "B", "C", "D"]
		for id: String in ids:
			_tap(_room.arena.badge_rect(id).get_center())
		var result := _compare_active(0.5 if setup == "Late" else 2.0)
		assert_int(S.own(result, "release")[2].tick).is_equal(839)
		assert_int(S.rows(result, "arrival")[0].tick).is_equal(841 if setup == "Late" else 840)
		assert_bool(_room._log.text.contains("839  you  released")).is_true()
		if trade:
			var simultaneous := S.rows(result, "impact").filter(func(row): return row.tick == 1190)
			assert_array(S.column(simultaneous, "actor")).is_equal(["D", "you"])
		elif setup == "Late":
			for i in 3:
				_press("Review")
			assert_int(_room.arena._review.release).is_equal(839)
			assert_vector(_room.arena._review.observed).is_equal(Vector2(96, 40))
			assert_str(_room.arena._review.reason).is_equal("Out of reach")
			await get_tree().process_frame
			assert_bool(_room._log.text.contains("miss")).is_true()
			_press("Reuse")
			assert_bool(_room.editor._commit_button.disabled).is_true()
			assert_str(_room.editor._targets[0].target).is_equal("A")
			_press("Clear")
		else:
			assert_int(_room._living).is_zero()
			assert_bool(_room.editor._commit_button.disabled).is_true()
		_press("Retry")
		assert_int(_room.state.tick).is_zero()


func test_section_edit_only_changes_the_selected_wait() -> void:
	_press("Approach")
	_press("Wait")
	_press("Left")
	_press("Wait")
	_press("Section3")  # Continue → Always
	_press("Section3")  # Always → If reached
	assert_dict(_room.editor._targets[0]).is_equal({"kind": "wait"})
	assert_str(_room.editor._targets[2].section).is_equal("reached")
	assert_bool(_room._view.valid).is_true()
	_press("Retry")
	_press("Wait")
	assert_array(_room.editor._targets).is_equal([{"kind": "wait"}])
	assert_bool(_room._view.valid).is_true()


func test_active_route_at_both_sizes() -> void:
	_press("Approach")
	_press("BrokenRoute")
	for dimensions in [Vector2(844, 390), Vector2(1280, 720)]:
		_room.size = dimensions
		for conditional in [false, true]:
			_press("Retry")
			if conditional:
				_press("Section3")
			await get_tree().process_frame
			await get_tree().process_frame
			var panel: Rect2 = _room.editor.get_global_rect()
			for button: Button in _room.editor.find_children("*", "Button", true, false):
				if button.is_visible_in_tree():
					(
						assert_bool(panel.encloses(button.get_global_rect()))
						. override_failure_message(button.name)
						. is_true()
					)
					assert_bool(button.size.x >= button.get_minimum_size().x).is_true()
			var result := _compare_active(2.0)
			assert_int(S.own(result, "arrival")[0].tick).is_equal(980)
			assert_vector(result.state.player).is_equal(Vector2.ZERO)
			assert_int(S.own(result, "skip").size()).is_equal(1 if conditional else 0)
			assert_int(S.own(result, "start").back().tick).is_equal(980 if conditional else 1330)
			assert_bool(_room._log.text.contains("Occupied")).is_true()
			assert_int(_room._log.text.count("counter")).is_equal(1)
			assert_int(_room._log.text.count("stumble")).is_equal(1)
			assert_int(_room._log.text.count("−10 Body")).is_equal(1)
			assert_bool(_room._log.text.contains("pressure")).is_false()


func test_place_reuse_edit_and_active_wave() -> void:
	_press("FloorFive")
	_press("Approach")
	_pick("A")
	_pick("B")
	_press("Place")
	_tap(_room.arena._camera * Vector2(64, 40))
	assert_float(_room._marks[2].point.distance_to(Vector2(64, 40))).is_less(0.01)
	var result := _compare_active(0.5)
	assert_str(S.own(result, "impact")[2].target).is_equal("D")
	_press("Retry")
	_press("Reuse")
	_press("Undo")
	_press("Earlier")
	assert_str(_room._marks[0].target).is_equal("B")
	_press("Clear")
	_press("ActiveWave")
	_room.arena._process(31.0)
	assert_int(_room.state.tick).is_zero()
	_pick("E", true)
	_room.arena._process(4.0)
	assert_bool(_room.state.player_hp < 100.0).is_true()
	assert_bool(multiplayer.multiplayer_peer is OfflineMultiplayerPeer).is_true()
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()
	_press("LongWave")
	assert_bool(_room.state.incoming).is_false()
	_press("StationaryFour")
	assert_bool(_room.state.reactions).is_false()


func test_carry_and_defeat_play_each_instant_once() -> void:
	_press("FloorFive")
	_press("Approach")
	for i in 4:
		_press("Wait")
	_pick("A")
	_press("Commit")
	_room.arena._process(1.45)
	assert_int(_room.state.ready).is_equal(1470)
	assert_int(_room._cycles).is_zero()
	_press("Wait")
	_press("Commit")
	_room.arena._process(0.071)
	assert_int(_room._cycles).is_equal(1)
	_room.arena._process(1.5)
	_press("ActiveWave")
	for i in 2:
		if _room._cleared:
			break
		_observed.clear()
		_press("Wait")
		_press("Commit")
		_room.arena._process(2.0)
	assert_str(_room.state.terminal).is_equal("defeat")
	assert_int(_observed.back().tick).is_equal(_room.state.tick)
	assert_bool(_room.editor._commit_button.disabled).is_true()
	assert_bool(_room._log.text.contains("you  down")).is_true()
	_press("Retry")
	assert_float(_room.state.player_hp).is_equal(100.0)


func test_defense_panel_and_reused_stationary_plan() -> void:
	_press("ActiveWave")
	_press("Defense")
	_press("Charge")
	var prior := []
	var prior_state := {}
	for rate: float in [0.5, 2.0]:
		_room.size = Vector2(844, 390) if prior.is_empty() else Vector2(1280, 720)
		if prior.is_empty():
			_press("Priority")
			_press("Span")
			_press("Wait")
			_press("Reserve")
			_press("Earlier")
			assert_int(_room._marks[0].start).is_zero()
			assert_str(_room._marks[0].kind).is_equal("reserve")
			_press("Undo")
			assert_int(_room._marks.size()).is_equal(1)
			_press("Clear")
			_press("Span")
			_press("Span")
			_press("Span")
			_press("Reserve")
		else:
			_press("Reuse")
		await get_tree().process_frame
		await get_tree().process_frame
		var panel: Rect2 = _room.editor.get_global_rect()
		for button: Button in _room.editor.find_children("*", "Button", true, false):
			if button.is_visible_in_tree():
				(
					assert_bool(panel.encloses(button.get_global_rect()))
					. override_failure_message(button.name)
					. is_true()
				)
		assert_int(_room._marks[0].end).is_equal(1400)
		_observed.clear()
		_room.playback_rate = rate
		_press("Commit")
		assert_bool(_room.editor.find_child("Reserve", true, false).disabled).is_true()
		_room.arena._process(2.0 / rate)
		assert_bool(_room._log.text.contains("Left")).is_true()
		assert_bool(_room._log.text.contains("−10 Body")).is_true()
		assert_bool(_room._log.text.contains("−15 Body")).is_true()
		assert_int(_room.state.ready).is_equal(1820)
		assert_dict(_room.state.openings).is_empty()
		var current: Dictionary = _room.state.duplicate(true)
		current.erase("revision")
		if not prior.is_empty():
			assert_array(_observed).is_equal(prior)
			assert_dict(current).is_equal(prior_state)
		prior_state = current
		prior = _observed.duplicate(true)
		_press("Retry")
	_press("Waiting")
	_press("Reuse")
	_press("Commit")
	_room.arena._process(2.0)
	assert_bool(_room._log.text.contains("unused")).is_true()
	assert_float(_room.state.body).is_equal(150.0)
	_press("Defense")
	_press("FloorFive")
	_press("Defense")
	_press("Duel")
	for i in 3:
		_press("Span")
	_press("Reserve")
	_tap(_room.arena.badge_rect("A").get_center())
	_press("Commit")
	_room.arena._process(2.0)
	assert_int(_room.state.ready).is_equal(2100)
	assert_bool(_room._log.text.contains("stagger until 2100")).is_true()


func test_dodge_status_mastery_and_reset() -> void:
	_press("Approach")
	_press("Defense")
	_press("Charge")
	_press("Response")
	_press("Evade")
	_press("Repeat")
	_press("Reserve")
	_press("Commit")
	_room.arena._process(2.0)
	assert_int(_room.state.openings.size()).is_equal(1)
	assert_dict(_room._openings).is_equal(_room.state.openings)
	assert_bool(_room.editor.find_child("Reserve", true, false).disabled).is_false()
	assert_bool(_room._log.text.contains("−22 Body")).is_true()
	assert_bool(_room._log.text.contains("pressure") or _room._log.text.contains("%")).is_false()
	assert_array(S.rows({"trace": _observed}, "reaction")).is_empty()
	_press("Wait")
	_press("Commit")
	_room.arena._process(2.0)
	assert_dict(_room.state.openings).is_empty()
	assert_dict(_room._openings).is_empty()
	_press("Retry")
	_press("Mastery")
	_press("Response")
	_press("Reserve")
	_press("Commit")
	_room.arena._process(2.0)
	assert_int(_room.state.ordinal).is_equal(1)
	assert_int(_room._cycles).is_zero()
	assert_bool(_room._log.text.contains("return")).is_true()
	_press("LongWave")
	assert_bool(_room.state.incoming).is_false()
	assert_bool(OracleLink.is_active()).is_false()
	assert_array(EventSink.events()).is_empty()


func test_push_controls_edit_scroll_reuse_and_quick_input() -> void:
	_press("FloorFive")
	for id in ["D", "E", "F", "C", "G"]:
		_pick(id)
	assert_bool(_room.editor._commit_button.disabled).is_true()
	_press("Effort")
	_press("PushAll")
	assert_int(_room._view.ready).is_equal(1680)
	assert_bool(_room.editor._commit_button.disabled).is_false()
	var scroll: ScrollContainer = _room.editor._rows.get_parent()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_bool(_room._log.text.contains("100 Body (+25)")).is_true()
	assert_bool(_room._log.text.contains("280/1400")).is_true()
	assert_int(_room._log.get_content_height()).is_less_equal(int(_room._log.size.y) - 8)
	scroll.scroll_vertical = 1000
	await get_tree().process_frame
	(
		assert_bool(
			scroll.get_global_rect().encloses(_room.editor._rows.get_child(4).get_global_rect())
		)
		. is_true()
	)
	_press("PushAll")
	assert_bool(_room._marks[4].outside).is_true()
	_press("Push1")
	assert_bool(_room._view.valid).is_true()
	_press("Earlier")
	assert_bool(_room._marks[1].push).is_true()
	_press("Undo")
	_press("Clear")
	_press("PushMove")
	_press("Back")
	_pick("D")
	assert_bool(_room._marks[0].push).is_true()
	assert_bool(_room._marks[1].has("push")).is_false()
	_press("Clear")
	_press("PushStrike")
	_pick("D", true)
	assert_bool(_room.playing).is_true()
	_room.arena._process(2.0)
	assert_float(_observed[0].cost).is_equal(20.0)
	_press("Approach")
	_press("Effort")
	_press("PushStrike")
	_tap(_room.arena.target_center("A"))
	_press("Back")
	_compare_active(2.0)
	_press("Retry")
	_press("Reuse")
	_press("Push1")
	assert_bool(_room._marks[0].has("push")).is_false()
	_press("Reuse")
	assert_bool(_room._marks[0].push).is_true()
	assert_bool(_room._marks[1].has("push")).is_false()


func test_push_witness_speed_and_locked_controls() -> void:
	_press("FloorFive")
	var prior := []
	for rate in [0.5, 2.0]:
		_observed.clear()
		_room.playback_rate = rate
		_room.size = Vector2(844, 390) if rate == 0.5 else Vector2(1280, 720)
		_press("Effort")
		_press("PushAll")
		await _check_frozen_layout()
		for id in ["D", "E", "F", "C"]:
			_click(_room.arena.target_center(id))
		_press("Back")
		var expected := S.play(PracticeResolver.new(_room.state), _room.editor._targets)
		_press("Commit")
		_press("PushAll")
		_press("Push1")
		assert_bool(_room.editor._targets[0].push).is_true()
		_room.arena._process(1.32 / rate)
		assert_vector(_room.arena._player).is_equal(Vector2.ZERO)
		_room.arena._process(0.2 / rate)
		assert_vector(_room.arena._player).is_equal(Vector2(0, 64))
		assert_array(_observed).is_equal(expected.trace)
		if not prior.is_empty():
			assert_array(_observed).is_equal(prior)
		prior = _observed.duplicate(true)
		assert_int(_room._log.text.count("Extra recovery")).is_equal(1)
		assert_bool(_room._log.text.contains("Overshoot")).is_true()
		_press("Retry")
	for rate in [0.5, 2.0]:
		_press("ActiveWave")
		_room.size = Vector2(844, 390) if rate == 0.5 else Vector2(1280, 720)
		_press("Effort")
		_press("PushAll")
		for id in ["D", "E", "F", "C", "G"]:
			_pick(id)
		await get_tree().process_frame
		await get_tree().process_frame
		var scroll: ScrollContainer = _room.editor._rows.get_parent()
		scroll.scroll_vertical = 1000
		await get_tree().process_frame
		var last: Control = _room.editor._rows.get_child(4)
		assert_bool(scroll.get_global_rect().encloses(last.get_global_rect())).is_true()
		assert_int(_room._log.get_content_height()).is_less_equal(int(_room._log.size.y) - 8)
		var result := _compare_active(rate)
		assert_int(result.state.ready).is_equal(2030)
		assert_int(_room._log.text.count("stumble +350")).is_equal(1)
		assert_int(_room._log.text.count("Extra recovery")).is_equal(1)
		assert_bool(_room._log.text.contains("deflected")).is_true()
		_press("Retry")


func test_effort_aftermath_and_explicit_retry() -> void:
	_press("FloorFive")
	_press("Approach")
	var initial: Dictionary = _room.state.duplicate(true)
	var seed_before: int = _room._sim._state.seed
	var prior := []
	for rate in [0.5, 2.0]:
		_press("Effort")
		_press("PushAll")
		for id in ["A", "B", "C", "D"]:
			_pick(id)
		var result := _compare_active(rate)
		assert_str(result.state.terminal).is_equal("clear")
		assert_bool(_room._log.text.contains("Spent 80 Body (+20)")).is_true()
		assert_int(result.state.first_free).is_equal(1344)
		assert_bool(_room._log.text.contains("Last kill 952 · owed 224")).is_true()
		assert_bool(_room.editor._commit_button.disabled).is_true()
		if not prior.is_empty():
			assert_array(result.trace).is_equal(prior)
		prior = result.trace
		assert_bool(_room._log.visible).is_true()
		assert_bool(_room._log.text.contains("First free")).is_true()
		assert_bool(_room._log.text.contains("strain")).is_true()
		var attempt: int = _room._attempt
		_room._process(30.0)
		assert_int(_room._attempt).is_equal(attempt)
		_press("Retry")
		assert_int(_room._attempt).is_equal(attempt + 1)
		initial.revision = _room.state.revision
		assert_dict(_room.state).is_equal(initial)
		assert_int(_room._sim._state.seed).is_equal(seed_before)
		assert_bool(_room.state.has("seed")).is_false()
		assert_dict(_room._sim._ordinals).is_empty()
		assert_dict(_room._sim._pending).is_empty()
		assert_bool(_room.editor._targets.is_empty()).is_true()
		assert_bool(_room.editor._commit_button.disabled).is_true()
		assert_bool(OracleLink.is_active()).is_false()
		assert_array(EventSink.events()).is_empty()
	_press("LongWave")
	_press("Effort")
	_press("PushAll")
	for group in ["DEFC", "GB", "H", "", "AI"]:
		if group.is_empty():
			_press("Wait")
		for id in group:
			_tap(_room.arena.badge_rect(id).get_center())
		_press("Commit")
		assert_bool(_room.playing).is_true()
		_room.arena._process(4.0)
	assert_bool(_room._cleared).is_true()
	assert_bool(_room._log.text.contains("Last kill 5992 · owed 112")).is_true()
	assert_bool(_room._log.text.contains("First free 6272")).is_true()
	_press("Retry")
	assert_dict(_room.state).is_equal(Practice.wave(true, _room.state.revision))
	_pick("D")
	assert_bool(_room._marks[0].has("push")).is_false()
