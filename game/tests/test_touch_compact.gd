extends GdUnitTestSuite

# #1166: the touch cluster at 844x390. The pad and the action grid used to cover the pool
# panel; below the width where the grid sits beside the panel the whole cluster now scales
# (`TouchLayout`) and moves right of it, so nothing on the panel is under a finger target.
# Real `TouchControls` and real pushed touches, the rig `StatusSupport.phone_rig` builds. The
# literals at 844x390 are written out from the design's arithmetic, not read back from the
# layout code. Wide viewports are pinned node for node. No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
## The cluster scale at 844x390: (844 - 256 - 16) / 908.
const S844 := 572.0 / 908.0
## The narrowest viewport that still compacts: the scale reaches its 0.5 floor.
const FLOOR_VIEWPORT := Vector2(726.0, 390.0)
const GUARD := 84.0
const STRIP_TOP := 18.0
const STRIP_HEIGHT := 34.0
const STRIP_PAD := 16.0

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


func _rig(viewport: Vector2, phone := true, states := "six") -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, states)


func _quiet() -> void:
	StatusSupport.quiet(_player, _panel())


## A mana red line up, every measurement settled.
func _red_line() -> void:
	_player.mana_component.current = -5.0
	_panel().refresh()
	await StatusSupport.settle(self)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	assert_bool(_panel().red_line_visible(&"mana")).is_true()


## The fight the way a touch build runs it: the docked bar hidden, as `_attach_touch_controls` does.
func _fight() -> void:
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu.touch_controls_active = true
	menu._process(0.0)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()


func _all_circles() -> Array[Dictionary]:
	var out: Array[Dictionary] = [
		{
			"name": "pad",
			"center": _controls.stick_center(),
			"radius": TouchLayout.pad_radius(_controls)
		}
	]
	for action: String in _controls.visible_button_actions():
		out.append(
			{
				"name": action,
				"center": _controls.button_center(action),
				"radius": TouchLayout.button_radius(_controls)
			}
		)
	return out


## Every control circle misses the panel's box, its pool rows, its skill row and every strip row,
## each tested as a circle; stays on screen and above the gesture guard line; and touches no
## other circle. Checked twice over: through `StatusSupport.discs_touching` and again with the
## design's own radii (148 and 60 times the scale), so the two cannot share one mistake.
func _assert_clear(label: String, viewport: Vector2) -> void:
	var panel := _panel()
	var strip := panel.status_strip()
	var rects := {
		"panel": panel.panel_rect(),
		"pools": StatusSupport.pool_rows_rect(panel),
		"skills": StatusSupport.scaled_rect(panel.skill_row()),
		"strip summary": strip.more_rect(),
	}
	for index: int in strip.entry_keys().size():
		rects["strip %d" % index] = strip.entry_rect(index)
	assert_float(panel.panel_rect().end.x).is_less_equal(240.5)
	var scale := TouchLayout.scale_of(_controls)
	for key: String in rects:
		var rect: Rect2 = rects[key]
		(
			assert_array(StatusSupport.discs_touching(_controls, rect))
			. override_failure_message("%s: %s %s is under a circle" % [label, key, rect])
			. is_empty()
		)
		var centre := _controls.stick_center()
		(
			assert_bool(StatusSupport.circle_misses_rect(centre, 148.0 * scale, rect))
			. override_failure_message("%s: the pad meets %s %s" % [label, key, rect])
			. is_true()
		)
		for action: String in _controls.visible_button_actions():
			(
				assert_bool(
					StatusSupport.circle_misses_rect(
						_controls.button_center(action), 60.0 * scale, rect
					)
				)
				. override_failure_message("%s: %s meets %s %s" % [label, action, key, rect])
				. is_true()
			)
	var circles := _all_circles()
	var screen := Rect2(Vector2.ZERO, viewport)
	for first: int in circles.size():
		var disc: Dictionary = circles[first]
		var centre: Vector2 = disc["center"]
		var radius: float = disc["radius"]
		var box := Rect2(centre - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
		(
			assert_bool(screen.encloses(box))
			. override_failure_message(
				"%s: %s leaves the viewport: %s" % [label, disc["name"], box]
			)
			. is_true()
		)
		(
			assert_float(centre.y + radius)
			. override_failure_message("%s: %s reaches the gesture guard" % [label, disc["name"]])
			. is_less_equal(viewport.y - GUARD + 3.0)
		)
		for second: int in range(first + 1, circles.size()):
			var other: Dictionary = circles[second]
			(
				assert_float(centre.distance_to(other["center"]))
				. override_failure_message(
					"%s: %s overlaps %s" % [label, disc["name"], other["name"]]
				)
				. is_greater(radius + float(other["radius"]))
			)


# --- The scale, as a table -------------------------------------------------------


func test_the_scale_table_for_the_pad_and_grid() -> void:
	var cases := [
		[Vector2(1152.0, 648.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(2640.0, 1080.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(868.0, 390.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(640.0, 360.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(64.0, 64.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2.ZERO, Vector4.ZERO, 0.0, 1.0],
		[Vector2(867.0, 390.0), Vector4.ZERO, 0.0, 595.0 / 908.0],
		[Vector2(844.0, 390.0), Vector4.ZERO, 0.0, S844],
		[Vector2(726.0, 390.0), Vector4.ZERO, 0.0, 0.5],
		[Vector2(725.0, 390.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(844.0, 390.0), Vector4(47.0, 0.0, 47.0, 0.0), 0.0, 478.0 / 908.0],
		[Vector2(844.0, 390.0), Vector4.ZERO, GUARD, S844],
		[Vector2(844.0, 360.0), Vector4.ZERO, GUARD, (360.0 - GUARD) / 448.0],
		[Vector2(800.0, 300.0), Vector4.ZERO, GUARD, 0.5],
	]
	for row: Array in cases:
		(
			assert_float(TouchLayout.scale_for(row[0], row[1], row[2]))
			. override_failure_message("%s, insets %s, bottom %s" % [row[0], row[1], row[2]])
			. is_equal_approx(row[3], 0.0005)
		)
	assert_float(TouchLayout.scale_for(PHONE, Vector4.ZERO)).is_equal_approx(S844, 0.0005)
	assert_float(TouchLayout.MIN_SCALE).is_equal(0.5)


func test_the_static_column_agrees_with_the_nodes_at_844x390() -> void:
	await _rig(PHONE)
	var first: String = _controls.visible_button_actions()[0]
	assert_float(_controls.button_center(first).x).is_equal_approx(844.0 - 552.0 * S844, 0.01)
	assert_float(TouchControls._grid_column_x(PHONE, Vector4.ZERO, 0, GUARD)).is_equal_approx(
		_controls.button_center(first).x, 0.01
	)
	assert_float(TouchKeepLayout.grid_left_x(PHONE, Vector4.ZERO)).is_equal_approx(
		_controls.button_center(first).x, 0.01
	)


## Where the height binds (below 366 px at 844 wide with the guard), the static column must
## see the guard too, or it would disagree with the buttons it places.
func test_the_static_column_agrees_with_the_nodes_where_the_height_binds() -> void:
	var short := Vector2(844.0, 360.0)
	await _rig(short)
	var first: String = _controls.visible_button_actions()[0]
	var fit_y := (360.0 - GUARD) / 448.0
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(fit_y, 0.0005)
	assert_float(_controls.button_center(first).x).is_equal_approx(844.0 - 552.0 * fit_y, 0.01)
	assert_float(TouchControls._grid_column_x(short, Vector4.ZERO, 0, GUARD)).is_equal_approx(
		_controls.button_center(first).x, 0.01
	)
	# The keep row passes no gesture guard: the documented residual, the fit_x column.
	assert_float(TouchKeepLayout.grid_left_x(short, Vector4.ZERO)).is_equal_approx(
		844.0 - 552.0 * S844, 0.01
	)
	# Given the bottom inset it does hold, the keep row sees the same scale as the buttons.
	assert_float(TouchKeepLayout.grid_left_x(short, Vector4(0.0, 0.0, 0.0, GUARD))).is_equal_approx(
		_controls.button_center(first).x, 0.01
	)


# --- 844x390 as literals ---------------------------------------------------------


func test_the_phone_cluster_at_844x390_literals() -> void:
	await _rig(PHONE, true)
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(S844, 0.0005)
	assert_vector(_controls.stick_center()).is_equal_approx(
		Vector2(349.23, 180.0), Vector2(0.05, 0.05)
	)
	assert_float(TouchLayout.pad_radius(_controls)).is_equal_approx(93.23, 0.05)
	assert_float(TouchLayout.stick_radius(_controls)).is_equal_approx(90.71, 0.05)
	assert_float(TouchLayout.button_radius(_controls)).is_equal_approx(37.80, 0.05)
	assert_float(TouchLayout.dpad_button_radius(_controls)).is_equal_approx(34.02, 0.05)
	assert_float(TouchLayout.dpad_offset(_controls)).is_equal_approx(51.65, 0.05)
	var actions := _controls.visible_button_actions()
	assert_int(actions.size()).is_equal(12)
	var columns := [496.27, 586.98, 677.70, 768.41]
	var rows := [243.0, 152.3, 61.6]
	for index: int in actions.size():
		(
			assert_vector(_controls.button_center(actions[index]))
			. override_failure_message(actions[index])
			. is_equal_approx(Vector2(columns[index % 4], rows[index / 4]), Vector2(0.05, 0.05))
		)
	assert_vector(_controls.turn_move_button_center("move_right")).is_equal_approx(
		Vector2(349.23 + 51.65, 180.0), Vector2(0.05, 0.05)
	)
	assert_vector(_controls.turn_move_button_center("move_up")).is_equal_approx(
		Vector2(349.23, 180.0 - 51.65), Vector2(0.05, 0.05)
	)


func test_the_guardless_rig_at_844x390_literals() -> void:
	await _rig(PHONE, false)
	assert_vector(_controls.stick_center()).is_equal_approx(
		Vector2(349.23, 264.0), Vector2(0.05, 0.05)
	)
	var actions := _controls.visible_button_actions()
	var rows := [327.0, 236.3, 145.6]
	for index: int in actions.size():
		assert_float(_controls.button_center(actions[index]).y).is_equal_approx(
			rows[index / 4], 0.05
		)


func test_the_cluster_at_1152x648_is_node_for_node_as_it_was() -> void:
	await _rig(DESKTOP, false)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 448.0))
	assert_vector(_controls.button_center("strike")).is_equal(Vector2(600.0, 548.0))
	assert_vector(_controls.button_center("observe")).is_equal(Vector2(744.0, 548.0))
	assert_float(TouchLayout.button_radius(_controls)).is_equal(60.0)
	assert_float(TouchLayout.dpad_button_radius(_controls)).is_equal(54.0)
	assert_float(TouchLayout.stick_radius(_controls)).is_equal(144.0)
	assert_float(TouchLayout.pad_radius(_controls)).is_equal(148.0)
	assert_float(TouchLayout.dpad_offset(_controls)).is_equal(82.0)


func test_the_phone_cluster_at_1152x648_is_node_for_node_as_it_was() -> void:
	await _rig(DESKTOP, true)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 364.0))


func test_the_cluster_at_2640x1080_is_node_for_node_as_it_was() -> void:
	await _rig(WIDE, false)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 880.0))
	assert_float(_controls.stick_center().y - TouchLayout.pad_radius(_controls)).is_equal(732.0)


func test_the_phone_cluster_at_2640x1080_is_node_for_node_as_it_was() -> void:
	await _rig(WIDE, true)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 796.0))
	assert_float(_controls.stick_center().y - TouchLayout.pad_radius(_controls)).is_equal(648.0)


# --- Clear of the panel ----------------------------------------------------------


func test_844x390_out_of_a_fight_is_clear_of_the_panel() -> void:
	await _rig(PHONE, true)
	_assert_clear("phone, out of a fight", PHONE)


func test_844x390_in_a_fight_is_clear_of_the_panel() -> void:
	await _rig(PHONE, true)
	await _fight()
	assert_int(_controls.visible_button_actions().size()).is_between(6, 9)
	_assert_clear("phone, in a fight", PHONE)


func test_844x390_with_a_red_line_is_clear_of_the_panel() -> void:
	await _rig(PHONE, true)
	await _red_line()
	_assert_clear("phone, red line", PHONE)
	await _fight()
	_assert_clear("phone, red line in a fight", PHONE)


func test_844x390_without_the_gesture_guard_is_clear_of_the_panel() -> void:
	await _rig(PHONE, false)
	var scale := TouchLayout.scale_of(_controls)
	assert_float(scale).is_equal_approx(S844, 0.0005)
	var panel := _panel()
	for rect: Rect2 in [
		panel.panel_rect(),
		StatusSupport.pool_rows_rect(panel),
		StatusSupport.scaled_rect(panel.skill_row()),
	]:
		assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	await _red_line()
	assert_array(StatusSupport.discs_touching(_controls, panel.panel_rect())).is_empty()
	await _fight()
	assert_array(StatusSupport.discs_touching(_controls, panel.panel_rect())).is_empty()


func test_the_social_menu_circles_in_a_fight_are_clear_and_on_screen() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._social_menu_open = true
	var screen := Rect2(Vector2.ZERO, PHONE)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls.social_button_center(action)
		var radius := TouchLayout.button_radius(_controls)
		(
			assert_bool(
				screen.encloses(
					Rect2(centre - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
				)
			)
			. override_failure_message("%s at %s" % [action, centre])
			. is_true()
		)
		(
			assert_bool(StatusSupport.circle_misses_rect(centre, radius, _panel().panel_rect()))
			. is_true()
		)
		(
			assert_bool(
				StatusSupport.circle_misses_rect(
					centre, radius, StatusSupport.pool_rows_rect(_panel())
				)
			)
			. is_true()
		)
		for other: String in _controls.visible_button_actions():
			assert_float(centre.distance_to(_controls.button_center(other))).is_greater(
				radius * 2.0
			)
	_controls._social_menu_open = false


func test_the_third_row_comes_on_screen_out_of_a_fight() -> void:
	await _rig(PHONE, true)
	for action: String in ["warp_menu", "crouch", "sneak", TouchArmedEntry.ACTION]:
		var centre := _controls.button_center(action)
		assert_float(centre.y - TouchLayout.button_radius(_controls)).is_greater(0.0)


# --- Sizes -----------------------------------------------------------------------


func test_no_circle_is_below_the_touch_minimum_at_the_floor() -> void:
	await _rig(FLOOR_VIEWPORT, true)
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(0.5, 0.0005)
	assert_float(TouchLayout.button_radius(_controls)).is_equal_approx(30.0, 0.001)
	_assert_minimum_sizes()


func test_no_circle_is_below_the_touch_minimum_with_a_notch() -> void:
	await _rig(PHONE, true)
	_controls._safe_insets = Vector4(47.0, 0.0, 47.0, 0.0)
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(478.0 / 908.0, 0.0005)
	_assert_minimum_sizes()


func _assert_minimum_sizes() -> void:
	assert_float(TouchLayout.button_radius(_controls)).is_greater_equal(30.0 - 0.001)
	assert_float(TouchLayout.dpad_button_radius(_controls)).is_greater_equal(27.0 - 0.001)
	assert_float(TouchLayout.stick_radius(_controls)).is_greater_equal(72.0 - 0.001)
	for radius: float in [
		TouchLayout.button_radius(_controls), TouchLayout.dpad_button_radius(_controls)
	]:
		assert_float(radius * 2.0).is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH)


func test_the_cluster_reads_its_scaled_circles() -> void:
	await _rig(PHONE, true)
	var discs := TouchCluster.discs(_controls)
	assert_float(float(discs[0]["radius"])).is_equal(TouchLayout.pad_radius(_controls))
	assert_float(float(discs[0]["radius"])).is_less(TouchCluster.PAD_DRAWN_RADIUS_PX)
	for index: int in range(1, discs.size()):
		assert_float(float(discs[index]["radius"])).is_equal(TouchLayout.button_radius(_controls))


# --- Input at the compact scale --------------------------------------------------


func test_a_press_at_each_scaled_button_reaches_it_and_the_hit_reach_is_the_scaled_radius() -> void:
	await _rig(PHONE, true)
	var index := 10
	for action: String in ["strike", "observe", "dodge", "block", "jump"]:
		index += 1
		var centre := _controls.button_center(action)
		StatusSupport.send_touch(self, index, centre, true)
		assert_bool(Input.is_action_pressed(action)).override_failure_message(action).is_true()
		StatusSupport.send_touch(self, index, centre, false)
		assert_bool(Input.is_action_pressed(action)).override_failure_message(action).is_false()
	# Reach: the scaled radius plus the 18 px margin, no more.
	var strike := _controls.button_center("strike")
	assert_str(_controls._button_at(strike + Vector2(0.0, 55.0))).is_equal("strike")
	assert_str(_controls._button_at(strike + Vector2(0.0, 57.0))).is_empty()
	var right := _controls.turn_move_button_center("move_right")
	assert_str(_controls._turn_move_at(right + Vector2(51.0, 0.0))).is_equal("move_right")
	assert_str(_controls._turn_move_at(right + Vector2(53.0, 0.0))).is_empty()


func test_the_stick_starts_inside_its_scaled_reach_and_not_outside_it() -> void:
	await _rig(PHONE, true)
	var centre := _controls.stick_center()
	# Straight up, clear of the D-pad's four discs: 108 is inside 90.71 + 18, 112 is outside.
	StatusSupport.send_touch(self, 1, centre + Vector2(0.0, -108.0), true)
	assert_int(_controls._stick_index).is_equal(1)
	StatusSupport.send_touch(self, 1, centre + Vector2(0.0, -108.0), false)
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 2, centre + Vector2(0.0, -112.0), true)
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 2, centre + Vector2(0.0, -112.0), false)


func test_a_drag_to_the_scaled_radius_is_full_strength_and_a_sprint() -> void:
	await _rig(PHONE, true)
	var centre := _controls.stick_center()
	var start := centre + Vector2(60.0, 60.0)
	StatusSupport.send_touch(self, 3, start, true)
	assert_int(_controls._stick_index).is_equal(3)
	# 84.9 px of a 90.71 px stick is a sprint; it would be 0.59 of the old 144 px one.
	assert_bool(Input.is_action_pressed("sprint")).is_true()
	var edge := centre + Vector2(TouchLayout.stick_radius(_controls), 0.0)
	StatusSupport.send_drag(self, 3, edge, edge - start)
	assert_float(Input.get_action_strength("move_right")).is_equal_approx(1.0, 0.001)
	StatusSupport.send_touch(self, 3, edge, false)
	assert_float(Input.get_action_strength("move_right")).is_equal(0.0)


func test_the_dead_zone_scales_with_the_stick() -> void:
	await _rig(PHONE, true)
	var centre := _controls.stick_center()
	_controls._update_stick(centre + Vector2(10.0, 0.0))
	assert_vector(_controls.last_stick_direction()).is_equal(Vector2.ZERO)
	_controls._update_stick(centre + Vector2(13.0, 0.0))
	assert_vector(_controls.last_stick_direction()).is_equal(Vector2.RIGHT)
	_controls.reset_inputs()


func test_a_status_tap_claims_the_scaled_reach_and_not_the_old_one() -> void:
	await _rig(PHONE, true)
	var strike := _controls.button_center("strike")
	assert_bool(TouchStatusTap.claimed(_controls, strike + Vector2(0.0, 54.0))).is_true()
	# 65 px out is inside the old 78 px reach and outside the scaled 55.8 px one.
	assert_bool(TouchStatusTap.claimed(_controls, strike + Vector2(0.0, 65.0))).is_false()
	var down := _controls.turn_move_button_center("move_down")
	assert_bool(TouchStatusTap.claimed(_controls, down + Vector2(0.0, 51.0))).is_true()
	assert_bool(TouchStatusTap.claimed(_controls, down + Vector2(0.0, 60.0))).is_false()


func test_the_stick_yield_radius_scales_with_the_cluster() -> void:
	assert_float(TouchStatusTap.STICK_CLEAR_PX).is_equal(72.0)
	# At the floor the D-pad discs are small enough that the yield radius is what is left
	# around the stick: 68 px out on a diagonal is past the scaled 36 px and outside every disc,
	# and inside the old 72 px.
	await _rig(FLOOR_VIEWPORT, true)
	var diagonal := Vector2.from_angle(PI / 4.0) * 68.0
	assert_bool(TouchStatusTap.claimed(_controls, _controls.stick_center() + diagonal)).is_false()
	assert_bool(TouchStatusTap.claimed(_controls, _controls.stick_center())).is_true()


# --- #1184: the status strip clears the pool panel and the discs -----------------


func _no_discs() -> Array[Dictionary]:
	var none: Array[Dictionary] = []
	return none


func _line_width(text: String) -> float:
	return (
		ThemeDB
		. fallback_font
		. get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, TouchControls.LABEL_FONT_SIZE)
		. x
	)


func test_the_strip_at_844x390_with_no_discs_centres_in_the_free_span() -> void:
	# The natural rect (x 200.5) starts left of the panel's 256 clear line, so the strip takes
	# the free span [256, 828] and centres its 443 px rect in it: 256 + (572 - 443) / 2.
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 411.0, _no_discs())
	assert_vector(rect.position).is_equal(Vector2(320.5, STRIP_TOP))
	assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_the_strip_at_1152x648_and_2640x1080_keeps_its_natural_rect() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE]:
		var rect := TouchLayout.status_rect_for(viewport, Vector4.ZERO, 411.0, _no_discs())
		var natural_x := viewport.x * 0.5 - 411.0 * 0.5 - STRIP_PAD
		assert_vector(rect.position).is_equal(Vector2(natural_x, STRIP_TOP))
		assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_a_wide_text_takes_the_whole_free_span_at_844x390() -> void:
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 900.0, _no_discs())
	assert_vector(rect.position).is_equal(Vector2(256.0, STRIP_TOP))
	assert_vector(rect.size).is_equal(Vector2(572.0, STRIP_HEIGHT))


func test_a_notch_moves_the_strip_down_and_off_the_pad() -> void:
	var insets := Vector4(47.0, 47.0, 47.0, 0.0)
	var scale := TouchLayout.scale_for(PHONE, insets, GUARD)
	var pad := {
		"center": TouchLayout.stick_center(PHONE, insets, GUARD),
		"radius": TouchCluster.PAD_DRAWN_RADIUS_PX * scale,
	}
	var discs: Array[Dictionary] = [pad]
	var rect := TouchLayout.status_rect_for(PHONE, insets, 411.0, discs)
	assert_float(rect.position.y).is_equal(47.0 + STRIP_TOP)
	(
		assert_bool(StatusSupport.circle_misses_rect(pad["center"], float(pad["radius"]), rect))
		. is_true()
	)


func test_a_span_under_the_minimum_keeps_the_natural_rect() -> void:
	# One disc of radius 300 centred in the strip band blocks every span: none is left.
	var blocker := {"center": Vector2(540.0, 35.0), "radius": 300.0}
	var discs: Array[Dictionary] = [blocker]
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 411.0, discs)
	assert_vector(rect.position).is_equal(Vector2(422.0 - 205.5 - STRIP_PAD, STRIP_TOP))
	assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_status_text_returns_an_unclipped_line_unchanged() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	assert_str(TouchLayout.status_text("short", 1000.0, measure)).is_equal("short")
	assert_str(TouchLayout.status_text("", 0.0, measure)).is_equal("")


func test_status_text_clips_to_the_longest_prefix_that_fits_with_an_ellipsis() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	var text := "INCOMING STRIKE ×1  •  answer the tell  •  fires: none"
	var clipped := TouchLayout.status_text(text, 200.0, measure)
	# 200 px at 8 px a character is 25 characters: 24 of the line and the ellipsis.
	assert_str(clipped).is_equal(text.left(24).rstrip(" ") + TouchLayout.STATUS_ELLIPSIS)
	assert_float(float(clipped.length()) * 8.0).is_less_equal(200.0)


func test_the_phone_strip_for_the_longest_real_line_is_clear_of_panel_and_discs() -> void:
	await _rig(PHONE, true)
	await _fight()
	var width := _line_width(_controls.turn_status_text())
	if width <= 0.0:
		push_warning("no font metrics headless; the table test carries the literals")
		return
	var rect := TouchLayout.status_rect(_controls, width)
	var panel := _panel()
	assert_bool(panel.panel_rect().intersects(rect)).is_false()
	assert_bool(StatusSupport.pool_rows_rect(panel).intersects(rect)).is_false()
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	var scale := TouchLayout.scale_of(_controls)
	(
		assert_bool(StatusSupport.circle_misses_rect(_controls.stick_center(), 148.0 * scale, rect))
		. is_true()
	)
	for action: String in _controls.visible_button_actions():
		var centre := _controls.button_center(action)
		assert_bool(StatusSupport.circle_misses_rect(centre, 60.0 * scale, rect)).is_true()
	assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(rect)).is_true()
	assert_float(rect.position.y).is_equal(_controls.safe_insets().y + STRIP_TOP)


func test_a_two_digit_pending_count_with_feedback_is_clear_at_844x390() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._set_turn_feedback("PAY WITH A SKILL")
	var line := _controls.turn_status_text()
	assert_bool(line.contains("ROUND")).is_false()
	var width := _line_width(line)
	var rect := TouchLayout.status_rect(_controls, width)
	assert_bool(_panel().panel_rect().intersects(rect)).is_false()
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()


func test_the_strip_with_the_social_menu_open_misses_the_social_discs() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._social_menu_open = true
	var rect := TouchLayout.status_rect(_controls, _line_width(_controls.turn_status_text()), true)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls.social_button_center(action)
		(
			assert_bool(
				StatusSupport.circle_misses_rect(centre, TouchLayout.button_radius(_controls), rect)
			)
			. override_failure_message("social %s under the strip %s" % [action, rect])
			. is_true()
		)
	assert_bool(_panel().panel_rect().intersects(rect)).is_false()
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	assert_bool(rect.end.x <= 828.5).is_true()


## #1190: the room the strip's text gets is the widest strip's, less its padding, and never more
## than the viewport (a span under the minimum keeps the huge natural rect).
func test_the_status_room_is_the_widest_strip_less_its_padding() -> void:
	assert_float(TouchLayout.status_avail_for(PHONE, Vector4.ZERO, _no_discs())).is_equal(
		572.0 - 2.0 * STRIP_PAD
	)
	for viewport: Vector2 in [PHONE, DESKTOP, WIDE]:
		var widest := TouchLayout.status_rect_for(viewport, Vector4.ZERO, 1.0e6, _no_discs())
		assert_float(TouchLayout.status_avail_for(viewport, Vector4.ZERO, _no_discs())).is_equal(
			widest.size.x - 2.0 * STRIP_PAD
		)
	var blocker := {"center": Vector2(540.0, 35.0), "radius": 300.0}
	var discs: Array[Dictionary] = [blocker]
	assert_float(TouchLayout.status_avail_for(PHONE, Vector4.ZERO, discs)).is_equal(PHONE.x)


## #1190: at 844x390 the strip keeps the INCOMING intent and the first short reason whole: the
## line is fitted to the strip's room before the strip clips it.
func test_the_phone_strip_keeps_the_intent_and_the_short_reason_whole() -> void:
	await _rig(PHONE, true)
	await _fight()
	if _line_width("W") <= 0.0:
		push_warning("no font metrics headless; the fit ladder's table cases carry the logic")
		return
	var measure := func(s: String) -> float: return _line_width(s)
	var pending := _arena.turn_controller.pending_attack_count(_player)
	assert_int(pending).is_equal(1)
	var rows := FirePreview.why(_player, false)
	assert_array(rows).is_not_empty()
	var short := FirePreview.short_text(rows[0])

	var clipped := TouchLayout.status_text(
		_controls.turn_status_text(), TouchLayout.status_avail(_controls), measure
	)

	assert_str(clipped).starts_with(TurnStatus.INTENT_INCOMING % 1)
	assert_str(clipped).contains(short)
	# Negative control: the old, unfitted line clipped to the same room loses the reason.
	var old := TurnStatus.touch_text(_player, true, "", _controls._infusion)
	var old_clipped := TouchLayout.status_text(old, TouchLayout.status_avail(_controls), measure)
	assert_str(old_clipped).not_contains(str(rows[0]["text"]))


## One rig per test: a second `phone_rig` in the same test trips the ledger's grant guard.
func _assert_strip_is_the_old_rect(viewport: Vector2) -> void:
	await _rig(viewport, true)
	await _fight()
	# The line without the fire-preview suffix (a null selector adds none): this case is about the
	# natural rect of a line that fits. With the rig's three held skills the suffix now carries
	# the first reason (#1172), a line wide enough to run under the pool panel at 1152x648, which
	# `status_rect_for` rightly relocates; the table cases above pin that path.
	var width := _line_width(TurnStatus.touch_text(_player, true, "", null))
	var rect := TouchLayout.status_rect(_controls, width)
	var expected_x := viewport.x * 0.5 - width * 0.5 - STRIP_PAD
	assert_vector(rect.position).is_equal(
		Vector2(expected_x, STRIP_TOP + _controls.safe_insets().y)
	)
	assert_vector(rect.size).is_equal(Vector2(width + STRIP_PAD * 2.0, STRIP_HEIGHT))


func test_the_strip_at_1152x648_in_a_fight_is_the_old_rect() -> void:
	await _assert_strip_is_the_old_rect(DESKTOP)


func test_the_strip_at_2640x1080_in_a_fight_is_the_old_rect() -> void:
	await _assert_strip_is_the_old_rect(WIDE)


func test_a_disc_in_the_band_over_the_natural_rect_moves_the_strip_even_when_x_is_clear() -> void:
	# At 1152x648 the natural rect (x 354.5..797.5) clears the panel and the right edge, so only
	# the disc decides. A 40 px disc centred on it blocks [528, 624]; the strip moves right.
	var blocker := {"center": Vector2(576.0, 35.0), "radius": 40.0}
	var discs: Array[Dictionary] = [blocker]
	var rect := TouchLayout.status_rect_for(DESKTOP, Vector4.ZERO, 411.0, discs)
	assert_float(rect.position.x).is_equal(624.0 + (512.0 - 443.0) * 0.5)
	(
		assert_bool(
			StatusSupport.circle_misses_rect(blocker["center"], float(blocker["radius"]), rect)
		)
		. is_true()
	)
