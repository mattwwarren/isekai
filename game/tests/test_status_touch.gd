extends GdUnitTestSuite

# RFC 0018 H2 (#1085): the status strip's touch route. Real `TouchControls` and
# `TouchStatusTap`, pushed real touches through the viewport (the path real input
# takes), built by `StatusSupport.touch_rig`. `TouchControls` takes every touch, so
# the tap node sits after it and yields to the stick core, the D-pad discs, the
# action buttons and a downed body's keep circles (operator resolutions R3, R8). After
# H3's merge `TouchControls._input` asks the skill row first, so the order a press
# takes is: modal, the skill row, the D-pad discs, the stick, the buttons. The 844x390
# frame is an owed capture. No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
const SMALL := StatusSupport.SMALL

var _arena: Arena
var _player: PlayerActor
var _controls: TouchControls = null


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_controls = null
	_panel().set_process(false)
	_panel()._fit_to(DESKTOP)


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	Input.action_release("move_up")
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _strip() -> StatusStrip:
	return _panel().status_strip()


func _tap() -> TouchStatusTap:
	return _player.get_node("TouchStatusTapLayer/TouchStatusTap") as TouchStatusTap


## Refreshes the strip, past the callout's time, and hands the panel's room to it.
func _quiet() -> void:
	_strip().refresh(_player, 1000)
	_panel()._apply_room()
	_strip().refresh(_player, 1000 + UITokens.CALLOUT_MS + 1)
	_panel()._apply_room()


## The rig at `viewport`, three granted skills (H3's row in the stack) and `states`.
func _rig(viewport: Vector2, phone := false, states := "six") -> void:
	LedgerSupport.grant_many(self, _player.actor_id, 3)
	_controls = StatusSupport.touch_rig(_player, _panel(), viewport, phone)
	_quiet()
	if states == "six":
		StatusSupport.six_states(_player)
	elif states == "four":
		_player.exhaustion_component.current = 85.0
	elif states == "many":
		StatusSupport.many_states(self, _player)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()


## Clears the viewport's handled flag the way the engine does: one inert event.
## The touch layer, if any, is hidden for it: under a modal it takes every event.
func _clear_flag() -> void:
	var was_visible := _controls != null and is_instance_valid(_controls) and _controls.visible
	if was_visible:
		_controls.visible = false
	get_viewport().push_input(InputEventAction.new())
	if was_visible:
		_controls.visible = true


func _touch(index: int, at: Vector2, pressed: bool) -> InputEventScreenTouch:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	return event


## A point 4 px inside row `index`'s left edge: at least 90 px from every D-pad disc.
func _edge(rect: Rect2) -> Vector2:
	return Vector2(rect.position.x + 4.0, rect.get_center().y)


func _skill_rect() -> Rect2:
	var row := _panel().skill_row()
	return Rect2(row.global_position, row.size * row.get_global_transform().get_scale())


func _close_build() -> void:
	_player.screens.build_screen().visible = false


# --- Tap on an entry ----------------------------------------------------------


func test_a_tap_on_an_entry_toggles_it_and_a_miss_is_not_taken() -> void:
	# Tall, so the touch cluster (R2′) leaves the strip its full form at scale 1.0.
	await _rig(StatusSupport.TALL, false, "four")
	var tap := _tap()
	var strip := _strip()
	assert_int(strip.form()).is_equal(StatusStrip.FORM_FULL)
	var point := _edge(strip.entry_rect(2))
	assert_bool(TouchStatusTap.claimed(_controls, point)).is_false()
	_clear_flag()
	tap._input(_touch(3, point, true))
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[2])
	_clear_flag()
	tap._input(_touch(3, point, false))
	assert_bool(get_viewport().is_input_handled()).override_failure_message("release").is_true()
	_clear_flag()
	tap._input(_touch(4, Vector2(700.0, 40.0), true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	tap._input(_touch(4, Vector2(700.0, 40.0), false))
	assert_bool(get_viewport().is_input_handled()).is_false()
	tap._input(_touch(5, _edge(strip.entry_rect(0)), true))
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[0])
	tap._input(_touch(5, _edge(strip.entry_rect(0)), false))
	tap._input(_touch(6, _edge(strip.entry_rect(0)), true))
	assert_str(strip.pinned_key()).is_empty()
	tap._input(_touch(6, _edge(strip.entry_rect(0)), false))


func test_a_tap_on_a_compact_entry_and_on_more_opens_the_list() -> void:
	# The phone geometry (rig B): the headless one's pad makes the strip its summary line (R2′).
	await _rig(PHONE, true)
	var tap := _tap()
	var strip := _strip()
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	var point := _edge(strip.entry_rect(1))
	assert_bool(TouchStatusTap.claimed(_controls, point)).is_false()
	tap._input(_touch(2, point, true))
	assert_bool(strip.list().is_open()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[1])
	tap._input(_touch(2, point, false))
	strip.activate(StatusStrip.TARGET_MORE)
	assert_bool(strip.list().is_open()).is_false()


# --- Touch precedence ---------------------------------------------------------


func test_the_tap_node_runs_before_the_touch_controls() -> void:
	await _rig(DESKTOP, false, "none")
	var names: Array[String] = []
	for child: Node in _player.get_children():
		names.append(child.name)
	var controls_at := names.find("TouchControlsLayer")
	var tap_at := names.find(TouchStatusTap.LAYER_NAME)
	assert_int(controls_at).is_greater_equal(0)
	assert_int(tap_at).is_greater(controls_at)
	assert_object(_player.get_node_or_null("TouchStatusTapLayer/TouchStatusTap")).is_not_null()


func test_a_tap_on_an_entry_is_taken_by_the_strip_and_never_reaches_the_controls() -> void:
	await _rig(StatusSupport.TALL, false, "four")
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_FULL)
	var strip := _strip()
	var point := _edge(strip.entry_rect(1))
	assert_bool(TouchStatusTap.claimed(_controls, point)).is_false()
	StatusSupport.send_touch(self, 2, point, true)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[1])
	assert_int(_controls._stick_index).is_equal(-1)
	assert_dict(_controls._turn_move_touches).is_empty()
	assert_dict(_controls._button_touches).is_empty()
	assert_bool(_controls.has_active_pointer()).is_false()
	StatusSupport.send_touch(self, 2, point, false)
	assert_bool(_controls.has_active_pointer()).is_false()


func test_a_tap_under_a_modal_is_ignored() -> void:
	await _rig(StatusSupport.TALL, false, "four")
	var modal := _player.get_node_or_null("WarpMenu") as Control
	assert_object(modal).is_not_null()
	modal.visible = true
	assert_object(_player.screens.active_touch_surface()).is_not_null()
	_clear_flag()
	_tap()._input(_touch(1, _edge(_strip().entry_rect(0)), true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	assert_str(_strip().pinned_key()).is_empty()
	modal.visible = false


func test_a_press_on_the_skill_row_is_not_a_strip_target() -> void:
	await _rig(StatusSupport.TALL, false, "four")
	var strip := _strip()
	var on_row := _skill_rect().get_center()
	assert_int(strip.target_at(on_row)).is_equal(StatusStrip.TARGET_NONE)
	_clear_flag()
	_tap()._input(_touch(1, on_row, true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	assert_str(strip.pinned_key()).is_empty()
	assert_bool(strip.list().is_open()).is_false()


func test_the_tap_rect_follows_the_panel_scale() -> void:
	await _rig(StatusSupport.TALL_WIDE, false, "four")
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_FULL)
	assert_float(_panel().scale.x).is_greater(1.0)
	var strip := _strip()
	var rect := strip.entry_rect(0)
	var tap := _tap()
	var inside := rect.end - Vector2(2.0, 2.0)
	if TouchStatusTap.claimed(_controls, inside):
		# The wide touch rig may claim the far corner; the left edge pins the same scale.
		inside = Vector2(rect.position.x + 2.0, rect.end.y - 2.0)
	assert_bool(TouchStatusTap.claimed(_controls, inside)).is_false()
	tap._input(_touch(1, inside, true))
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[0])
	tap._input(_touch(1, inside, false))
	strip.toggle(0)
	_clear_flag()
	var outside := inside + Vector2(0.0, 4.0 + 2.0)
	tap._input(_touch(2, outside, true))
	assert_str(strip.pinned_key()).is_empty()


# --- No bar yield, pinned (R7 vs R3) --------------------------------------------


func test_a_touch_player_hides_the_bar_so_the_tap_node_never_overlaps_it() -> void:
	await _rig(DESKTOP, false, "none")
	var menu := _player.screens.battle_action_menu()
	menu.touch_controls_active = true
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	TestSupport.make_combat_arena(_arena, _player)
	menu._process(0.0)
	assert_bool(menu.visible).is_false()


func test_a_press_on_the_docked_bar_is_not_taken_by_the_tap_node() -> void:
	await _rig(DESKTOP, false, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu.touch_controls_active = false
	menu._fit_to(DESKTOP)
	_panel()._fit_to(DESKTOP)
	_quiet()
	await StatusSupport.settle(self)
	var bar := (menu.get_node("Panel") as Control).get_global_rect()
	assert_bool(menu.visible).is_true()
	_clear_flag()
	_tap()._input(_touch(1, bar.get_center(), true))
	assert_bool(get_viewport().is_input_handled()).is_false()


# --- Stick geometry at 844x390 (R3) ---------------------------------------------


## The first probe of the path `_begin_touch` would give a press at `p`, by its own order.
func _path_of(p: Vector2) -> String:
	if _skill_rect().has_point(p):
		return "row"
	if not _controls._turn_move_at(p).is_empty():
		return "dpad"
	if (
		p.distance_to(_controls.stick_center())
		<= TouchLayout.stick_radius(_controls) + TouchControls.BUTTON_HIT_MARGIN_PX
	):
		return "stick"
	return "button"


## Presses `p` as touch `index`, asserts it went down the derived path and left the strip
## alone, then releases it and closes anything a row press opened.
func _press_and_check(index: int, p: Vector2, label: String) -> String:
	var path := _path_of(p)
	var strip := _strip()
	var before := strip.pinned_key()
	_clear_flag()
	StatusSupport.send_touch(self, index, p, true)
	assert_str(strip.pinned_key()).override_failure_message(label).is_equal(before)
	assert_bool(get_viewport().is_input_handled()).override_failure_message(label).is_true()
	match path:
		"row":
			# H3 owns its rect: the press is the row's (Build, a reason, the armed screen), never the
			# stick's and never the strip's.
			assert_int(_controls._stick_index).override_failure_message(label).is_equal(-1)
		"dpad":
			(
				assert_bool(_controls._turn_move_touches.has(index))
				. override_failure_message(label)
				. is_true()
			)
			assert_int(_controls._stick_index).override_failure_message(label).is_equal(-1)
		"stick":
			assert_int(_controls._stick_index).override_failure_message(label).is_equal(index)
		_:
			pass
	StatusSupport.send_touch(self, index, p, false)
	_controls.reset_inputs()
	_close_build()
	return path


func test_rig_a_no_strip_row_is_under_a_control_at_844x390() -> void:
	# #1166: the compact cluster starts right of the panel, so at 844x390 headless the strip
	# no longer overlaps the stick region (it did at full size, and still does at 640x360).
	await _rig(PHONE, false)
	var strip := _strip()
	var rects: Array[Rect2] = []
	for index: int in strip.entry_keys().size():
		rects.append(strip.entry_rect(index))
	rects.append(strip.more_rect())
	for r: Rect2 in rects:
		for probe: Vector2 in [
			_edge(r),
			r.get_center(),
			Vector2(clampf(_controls.stick_center().x, r.position.x, r.end.x), r.get_center().y),
		]:
			(
				assert_bool(_skill_rect().has_point(probe))
				. override_failure_message(str(probe))
				. is_false()
			)
			(
				assert_bool(TouchStatusTap.claimed(_controls, probe))
				. override_failure_message(str(probe))
				. is_false()
			)
	_clear_flag()
	StatusSupport.send_touch(self, 11, _edge(rects[0]), true)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[0])
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 11, _edge(rects[0]), false)


func test_rig_a_the_stick_centre_and_the_d_pad_are_the_controls_and_not_the_skill_rows() -> void:
	# At 844x390 headless the skill row owned the stick centre; now the pad is right of the panel.
	await _rig(PHONE, false)
	var c := _controls.stick_center()
	var points: Array[Vector2] = [c]
	for action: String in _controls.turn_move_actions():
		points.append(_controls.turn_move_button_center(action))
	var index := 20
	for point: Vector2 in points:
		index += 1
		assert_bool(_skill_rect().has_point(point)).override_failure_message(str(point)).is_false()
		(
			assert_bool(TouchStatusTap.claimed(_controls, point))
			. override_failure_message(str(point))
			. is_true()
		)
		_clear_flag()
		StatusSupport.send_touch(self, index, point, true)
		(
			assert_bool(_player.screens.build_screen().visible)
			. override_failure_message(str(point))
			. is_false()
		)
		assert_str(_strip().pinned_key()).is_empty()
		StatusSupport.send_touch(self, index, point, false)
		_controls.reset_inputs()


func test_rig_a_the_more_line_is_a_pocket_clear_of_the_controls() -> void:
	await _rig(PHONE, false)
	var strip := _strip()
	var more := strip.more_rect()
	var point := Vector2(more.position.x + 4.0, more.get_center().y)
	assert_int(strip.target_at(point)).is_equal(StatusStrip.TARGET_MORE)
	var claimed := TouchStatusTap.claimed(_controls, point)
	_clear_flag()
	StatusSupport.send_touch(self, 40, point, true)
	if not claimed:
		assert_bool(strip.list().is_open()).override_failure_message("branch: unclaimed").is_true()
		assert_bool(get_viewport().is_input_handled()).is_true()
		assert_int(_controls._stick_index).is_equal(-1)
	else:
		assert_bool(strip.list().is_open()).override_failure_message("branch: claimed").is_false()
	StatusSupport.send_touch(self, 40, point, false)
	_controls.reset_inputs()


func test_rig_b_the_stick_centre_and_the_ring_around_it_keep_their_input_on_a_phone() -> void:
	await _rig(PHONE, true)
	var strip := _strip()
	var c := _controls.stick_center()
	(
		assert_bool(_skill_rect().has_point(c))
		. override_failure_message("the row now covers the stick centre")
		. is_false()
	)
	# The compact D-pad's reach discs (51.7 px out, 52 px reach) just cover the stick centre, so a
	# press there is the D-pad's: claimed, and not the strip's. The stick starts from a point of its
	# disc outside the four reaches, up to 90.7 + 18 px from the centre.
	assert_bool(TouchStatusTap.claimed(_controls, c)).is_true()
	_clear_flag()
	var start := c + Vector2(60.0, 60.0)
	StatusSupport.send_touch(self, 1, start, true)
	assert_int(_controls._stick_index).is_equal(1)
	StatusSupport.send_drag(self, 1, c + Vector2(0.0, -48.0), Vector2(-60.0, -108.0))
	assert_bool(Input.is_action_pressed("move_up")).is_true()
	StatusSupport.send_touch(self, 1, c + Vector2(0.0, -48.0), false)
	_controls.reset_inputs()
	Input.action_release("move_up")
	assert_str(strip.pinned_key()).is_empty()
	var off_row := 0
	var index := 50
	# The dead zone and the stick-yield radius at the cluster's scale (11.3 and 45.4 px here).
	var scale := TouchLayout.scale_of(_controls)
	var radii: Array[float] = [
		TouchControls.STICK_DEAD_ZONE_PX * scale, TouchStatusTap.STICK_CLEAR_PX * scale - 1.0
	]
	for radius: float in radii:
		for step: int in 8:
			var point := c + Vector2.from_angle(TAU * float(step) / 8.0) * radius
			index += 1
			if not _skill_rect().has_point(point):
				off_row += 1
			_press_and_check(index, point, "ring %s" % point)
	assert_int(off_row).override_failure_message("every ring point is on the row").is_greater(0)


func test_rig_b_the_d_pad_and_the_buttons_keep_their_input_on_a_phone() -> void:
	await _rig(PHONE, true)
	var strip := _strip()
	var index := 80
	for action: String in _controls.turn_move_actions():
		index += 1
		var at := _controls.turn_move_button_center(action)
		if _skill_rect().has_point(at):
			_press_and_check(index, at, "row at %s" % action)
			continue
		assert_str(_controls._turn_move_at(at)).is_equal(action)
		_clear_flag()
		StatusSupport.send_touch(self, index, at, true)
		assert_str(strip.pinned_key()).is_empty()
		assert_bool(_controls._turn_move_touches.has(index)).is_true()
		StatusSupport.send_touch(self, index, at, false)
		_controls.reset_inputs()
	var reached_a_button := false
	for action: String in _controls.visible_button_actions():
		if action in TouchControls.LOCAL_MENU_ACTIONS:
			continue
		index += 1
		var at := _controls.button_center(action)
		var path := _path_of(at)
		_clear_flag()
		StatusSupport.send_touch(self, index, at, true)
		assert_str(strip.pinned_key()).override_failure_message(action).is_empty()
		assert_bool(get_viewport().is_input_handled()).override_failure_message(action).is_true()
		if action in TouchControls.TOGGLE_ACTIONS:
			pass
		elif path == "row":
			_close_build()
		elif path == "dpad":
			(
				assert_bool(_controls._turn_move_touches.has(index))
				. override_failure_message(action)
				. is_true()
			)
		elif path == "stick":
			assert_int(_controls._stick_index).override_failure_message(action).is_equal(index)
		else:
			(
				assert_bool(_controls._button_touches.has(index))
				. override_failure_message(action)
				. is_true()
			)
			reached_a_button = true
		StatusSupport.send_touch(self, index, at, false)
		_controls.reset_inputs()
	(
		assert_bool(reached_a_button)
		. override_failure_message("no held button took its press at 844x390; re-read the geometry")
		. is_true()
	)


func test_rig_b_every_strip_row_and_the_more_line_are_tappable_on_a_phone() -> void:
	await _rig(PHONE, true)
	var strip := _strip()
	var rects: Array[Rect2] = []
	for index: int in strip.entry_keys().size():
		rects.append(strip.entry_rect(index))
	for r: Rect2 in rects:
		var point := _edge(r)
		(
			assert_bool(TouchStatusTap.claimed(_controls, point))
			. override_failure_message(str(point))
			. is_false()
		)
	var more := strip.more_rect()
	assert_bool(TouchStatusTap.claimed(_controls, _edge(more))).is_false()
	_clear_flag()
	StatusSupport.send_touch(self, 5, _edge(rects[0]), true)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(strip.list().is_open()).is_true()
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 5, _edge(rects[0]), false)
	strip.activate(StatusStrip.TARGET_MORE)
	assert_bool(strip.list().is_open()).is_false()
	_clear_flag()
	StatusSupport.send_touch(self, 6, _edge(more), true)
	assert_bool(strip.list().is_open()).is_true()
	StatusSupport.send_touch(self, 6, _edge(more), false)


# --- The open list leaves the controls alone (R8 vs R3, round 3) -------------------


func _open_list_with_rig(phone: bool) -> void:
	await _rig(PHONE, phone)
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)


## Round 3: the open list never draws over the stick, the D-pad or the action buttons, so no
## point of it is a control's, and a press on it is the list's alone.
func _check_list_clear(phone: bool) -> void:
	await _open_list_with_rig(phone)
	var strip := _strip()
	var list := strip.list()
	var panel := _panel()
	assert_bool(list.is_open()).is_true()
	var bounds := list.list_rect()
	var column_top := (
		panel.position.y + PoolPanel.lower_top(panel.pool_block_height()) * panel.scale.x
	)
	# 844x390 is compact (#1166): the list sits in the panel's own column, where no control is.
	(
		assert_float(bounds.position.y)
		. override_failure_message("the list is not in the column at 844x390")
		. is_equal_approx(column_top, 1.0)
	)
	assert_array(StatusSupport.discs_touching(_controls, bounds)).is_empty()
	var claimed := 0
	var x := bounds.position.x
	while x <= bounds.end.x:
		var y := bounds.position.y
		while y <= bounds.end.y:
			if TouchStatusTap.claimed(_controls, Vector2(x, y)):
				claimed += 1
			y += 8.0
		x += 8.0
	assert_int(claimed).override_failure_message("a control claims a point of the list").is_equal(0)
	var free := Vector2(bounds.position.x + 6.0, bounds.end.y - 6.0)
	_clear_flag()
	StatusSupport.send_touch(self, 150, free, true)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_int(_controls._stick_index).is_equal(-1)
	assert_dict(_controls._turn_move_touches).is_empty()
	assert_dict(_controls._button_touches).is_empty()
	_clear_flag()
	StatusSupport.send_touch(self, 150, free, false)
	assert_bool(get_viewport().is_input_handled()).override_failure_message("release").is_true()
	assert_int(_controls._stick_index).is_equal(-1)


func test_the_open_list_draws_over_no_stick_d_pad_or_button_headless() -> void:
	await _check_list_clear(false)


func test_the_open_list_draws_over_no_stick_d_pad_or_button_on_a_phone() -> void:
	await _check_list_clear(true)


func test_a_downed_bodys_keep_circles_keep_their_input_under_the_open_list() -> void:
	_arena.run_state.start_run(20261007)
	# A phone-wide, tall frame just past the compact limit (880 wide: the grid is full size, #1166):
	# the keep circles wrap to two rows as at the old 844x390, and the column has room above the
	# pad, so the list stays in it.
	await _rig(Vector2(880.0, StatusSupport.TALL.y), false)
	# Three skills in two slots, so the downed body names which two to keep.
	RunSlots.store(
		_arena.run_state.body_slots,
		_player.actor_id,
		{RunSlots.HELD_KEY: 2, RunSlots.UNLOCKED_KEY: false, RunSlots.NEXT_PRICE_KEY: 0.0}
	)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var strip := _strip()
	var keep := _controls.downed_keep_actions()
	(
		assert_array(keep)
		. override_failure_message("no keep circles; re-read `TouchKeepLayout`")
		. is_not_empty()
	)
	strip.activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	var bounds := strip.list().list_rect()
	var panel := _panel()
	assert_float(bounds.position.y).is_equal_approx(
		panel.position.y + PoolPanel.lower_top(panel.pool_block_height()) * panel.scale.x, 1.0
	)
	var reaches := false
	for entry: Dictionary in keep:
		var centre := _controls.downed_keep_button_center(entry)
		assert_bool(TouchStatusTap.claimed(_controls, centre)).is_true()
		if bounds.has_point(centre):
			reaches = true
	(
		assert_bool(reaches)
		. override_failure_message("the keep row no longer reaches the list; re-read the geometry")
		. is_true()
	)
	# A point 40 px from a circle's centre that no other control claims is not claimed.
	var far := Vector2(1.0e6, 1.0e6)
	assert_bool(TouchStatusTap.claimed(_controls, far)).is_false()
	# A press on a circle inside the list is not taken by the tap node: the list stays open.
	for entry: Dictionary in keep:
		var centre := _controls.downed_keep_button_center(entry)
		if not bounds.has_point(centre):
			continue
		_clear_flag()
		StatusSupport.send_touch(self, 160, centre, true)
		assert_bool(strip.list().is_open()).is_true()
		assert_str(strip.pinned_key()).is_equal(StatusStrip.MORE_KEY)
		if _player.screens.build_screen().visible:
			_close_build()
		StatusSupport.send_touch(self, 160, centre, false)
		_controls.reset_inputs()
	# Once the body is no longer downed the circles are gone and nothing claims their centre.
	var centres: Array[Vector2] = []
	for entry: Dictionary in keep:
		centres.append(_controls.downed_keep_button_center(entry))
	_player.is_downed = false
	assert_array(_controls.downed_keep_actions()).is_empty()
	var unclaimed := 0
	for centre: Vector2 in centres:
		if not TouchStatusTap.claimed(_controls, centre):
			unclaimed += 1
	assert_int(unclaimed).is_greater(0)


func _check_social_clear(viewport: Vector2) -> void:
	await _rig(viewport, false)
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu.touch_controls_active = true
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	var bounds := _strip().list().list_rect()
	assert_bool(_strip().list().is_open()).is_true()
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls.social_button_center(action)
		var reach := TouchLayout.button_radius(_controls) + TouchControls.BUTTON_HIT_MARGIN_PX
		var nearest := Vector2(
			clampf(centre.x, bounds.position.x, bounds.end.x),
			clampf(centre.y, bounds.position.y, bounds.end.y)
		)
		(
			assert_float(centre.distance_to(nearest))
			. override_failure_message(
				"%s overlaps the list at %s; `claimed` needs a term" % [action, viewport]
			)
			. is_greater(reach)
		)


func test_the_social_and_payer_discs_stay_clear_of_the_list_at_844x390() -> void:
	await _check_social_clear(PHONE)


func test_the_social_and_payer_discs_stay_clear_of_the_list_at_640x360() -> void:
	await _check_social_clear(SMALL)
