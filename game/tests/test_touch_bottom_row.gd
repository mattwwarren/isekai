extends GdUnitTestSuite

# #1194: the phone bottom row. Where `TouchTopRow.applies`, the action grid is one row of up to four
# circles on the bottom margin, right of the D-pad, and the old grid rows are pages of it that a
# swipe or the pager target moves between. Real `TouchControls` and real pushed touches, through
# `StatusSupport.phone_rig`. The scales and rects are written from the design arithmetic
# (s = (vy/2 - 84 - 28) / 160 at the four phone viewports, baseline vy - 84 - 40 s), not read back
# from `TouchBottomRow`. Desktop and wide viewports are pinned node for node. No test hits a model.

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const GUARD := 84.0
const TANGENT := 0.5
const HIT := 18.0
## Viewport and the one cluster scale at that viewport with the guard on.
const CASES := [
	[Vector2(844.0, 390.0), 0.51875],
	[Vector2(667.0, 375.0), 0.471875],
	[Vector2(640.0, 360.0), 0.425],
	[Vector2(576.0, 390.0), 0.51875],
]
const FIGHT_LIST := ["strike", "observe", "dodge", "block", "jump", "social_menu", TouchHold.ACTION]

var _arena: Arena
var _player: PlayerActor
var _controls: TouchControls = null
var _probe: EnemySquare = null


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
	_probe = auto_free(TestSupport.make_enemy("enemy:probe"))
	_panel().set_process(false)
	_panel()._fit_to(DESKTOP)


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	for action: String in TouchControls.BUTTON_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _rig(viewport: Vector2, phone := true, skills := 3) -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, "six", skills)
	_panel().refresh()


func _fight(gap := Arena.TILE_PX) -> void:
	var menu := await StatusSupport.touch_fight(self, _arena, _player, gap)
	assert_object(menu).is_not_null()


func _tick() -> void:
	_controls.call("_physics_process", 0.0)


## Every action across every page, page 0 first, left where it started (`StatusSupport.row_pages`).
func _all_pages() -> Array[String]:
	return StatusSupport.row_pages(_controls)["actions"]


func _pager_rect() -> Rect2:
	return TouchBottomRow.pager_rect(
		_controls.size, _controls.safe_insets(), _controls.safe_bottom_margin()
	)


func _tap(index: int, at: Vector2) -> void:
	StatusSupport.tap(self, index, at)


func _pressed_actions() -> Array[String]:
	var out: Array[String] = []
	var all: Array[String] = []
	all.assign(TouchControls.BUTTON_ACTIONS)
	all.append_array(TouchControls.TURN_MOVE_ACTIONS)
	for action: String in all:
		if Input.is_action_pressed(action):
			out.append(action)
	return out


func _turn_strip() -> TurnStrip:
	var turn := _player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	turn._process(0.0)
	turn.refresh()
	return turn


func _hostile(offset_tiles: Vector2) -> Rect2:
	return StatusSupport.hostile_square(_controls, offset_tiles, _probe)


# --- Layout ------------------------------------------------------------------------


func _assert_the_row(label: String, viewport: Vector2, s: float, fight: bool) -> void:
	var size := viewport
	(
		assert_float(TouchLayout.scale_of(_controls))
		. override_failure_message(label + " scale")
		. is_equal_approx(s, 0.0001)
	)
	var baseline := size.y - GUARD - 40.0 * s
	var centre_y := baseline - 60.0 * s
	var stick := _controls.stick_center()
	assert_float(stick.y).override_failure_message(label + " stick y").is_equal_approx(
		size.y - GUARD - 176.0 * s, 0.01
	)
	assert_float(stick.x).is_equal_approx(200.0 * s, 0.01)
	var dpad_bottom := 0.0
	for action: String in _controls.turn_move_actions():
		var button := _controls.turn_move_button_center(action)
		dpad_bottom = maxf(dpad_bottom, button.y + TouchLayout.dpad_button_radius(_controls))
	assert_float(dpad_bottom).override_failure_message(label + " d-pad baseline").is_equal_approx(
		baseline, 0.01
	)
	var panel := _panel()
	var row := StatusSupport.top_row_rect(panel)
	var band := TouchTopRow.band_rect(size, _controls.safe_insets())
	var pager := _pager_rect()
	var squares := [_hostile(Vector2.LEFT), _hostile(Vector2.RIGHT), _hostile(Vector2.UP)]
	var turn_rect := _turn_strip().panel_rect() if fight else Rect2()
	var pages := _controls.row_pager.count()
	var radius := TouchLayout.button_radius(_controls)
	for page: int in pages:
		var centres: Array[Vector2] = []
		for action: String in _controls.visible_button_actions():
			var at := _controls.button_center(action)
			centres.append(at)
			var where := "%s page %d %s" % [label, page, action]
			assert_float(at.y).override_failure_message(where + " y").is_equal_approx(
				centre_y, 0.01
			)
			assert_float(at.y + radius).override_failure_message(where + " bottom").is_equal_approx(
				baseline, 0.01
			)
			assert_float(at.y + radius).is_less_equal(size.y - GUARD + TANGENT)
			assert_float(radius * 2.0).is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH - 0.001)
			(
				assert_float(at.distance_to(size * 0.5))
				. override_failure_message(where + " centre")
				. is_greater(radius)
			)
			for rect: Rect2 in [row, band, pager] + squares:
				(
					assert_bool(StatusSupport.circle_misses_rect(at, radius, rect))
					. override_failure_message("%s meets %s" % [where, rect])
					. is_true()
				)
			if fight and turn_rect.size.x > 0.0:
				(
					assert_bool(StatusSupport.circle_misses_rect(at, radius, turn_rect))
					. override_failure_message(where + " meets the turn strip")
					. is_true()
				)
		for first: int in centres.size():
			for second: int in range(first + 1, centres.size()):
				assert_float(centres[first].distance_to(centres[second])).is_greater(2.0 * radius)
		assert_float(stick.distance_to(centres[0])).is_greater(
			TouchLayout.pad_radius(_controls) + radius
		)
		_controls.row_pager.go(1)
	_controls.row_pager.reset()


func _layout_case(index: int, fight: bool) -> void:
	var case: Array = CASES[index]
	await _rig(case[0])
	if fight:
		await _fight()
	var label := "%s %s" % ["fight" if fight else "explore", case[0]]
	_assert_the_row(label, case[0], case[1], fight)
	StatusSupport.assert_circles_fit(self, _controls, label, case[0])


func test_844x390_exploring_row() -> void:
	await _layout_case(0, false)


func test_667x375_exploring_row() -> void:
	await _layout_case(1, false)


func test_640x360_exploring_row() -> void:
	await _layout_case(2, false)


func test_576x390_exploring_row() -> void:
	await _layout_case(3, false)


func test_844x390_fight_row_with_a_hostile_one_tile_right() -> void:
	await _layout_case(0, true)


func test_667x375_fight_row_with_a_hostile_one_tile_right() -> void:
	await _layout_case(1, true)


func test_640x360_fight_row_with_a_hostile_one_tile_right() -> void:
	await _layout_case(2, true)


func test_576x390_fight_row_with_a_hostile_one_tile_right() -> void:
	await _layout_case(3, true)


func test_the_pager_target_and_the_row_are_where_the_arithmetic_puts_them() -> void:
	await _rig(CASES[0][0])
	# Row left edge 844 - 612 s = 526.525, so the target (44 wide, gaps of 8) starts at 474.525.
	var pager := _pager_rect()
	var s: float = CASES[0][1]
	assert_float(pager.position.x).is_equal_approx(844.0 - 612.0 * s - 52.0, 0.01)
	assert_float(pager.position.y).is_equal_approx(390.0 - GUARD - 160.0 * s, 0.01)
	assert_float(pager.size.x).is_equal(44.0)
	assert_float(pager.size.y).is_equal_approx(120.0 * s, 0.01)
	(
		assert_float(TouchBottomRow.circle_top_y(Vector2(844.0, 390.0), Vector4.ZERO, GUARD))
		. is_equal_approx(223.0, 0.01)
	)
	var strike := _controls.button_center("strike")
	assert_vector(strike).is_equal_approx(
		Vector2(844.0 - 60.0 * s - 60.0 * s - 3.0 * 144.0 * s, 254.125), Vector2.ONE * 0.01
	)
	assert_vector(strike).is_equal_approx(Vector2(557.65, 254.125), Vector2.ONE * 0.01)
	# The same row at the guardless headless rig: fit_x binds at 844x390.
	assert_float(TouchLayout.scale_for(Vector2(844.0, 390.0), Vector4.ZERO, 0.0)).is_equal_approx(
		0.816667, 0.0005
	)
	assert_float(TouchLayout.scale_for(Vector2(867.0, 390.0), Vector4.ZERO, 0.0)).is_equal_approx(
		0.840625, 0.0005
	)


# --- Paging reaches everything ------------------------------------------------------


func test_exploring_pages_reach_all_twelve_actions() -> void:
	await _rig(CASES[0][0])
	var seen := _all_pages()
	assert_array(seen).is_equal(TouchControls.BUTTON_ACTIONS)
	assert_int(seen.size()).is_equal(12)
	assert_int(_controls.row_pager.count()).is_equal(3)
	assert_bool(_controls.row_pager.visible()).is_true()
	assert_int(_controls.visible_button_actions().size()).is_equal(4)


func test_a_fight_pages_reach_every_combat_action() -> void:
	await _rig(CASES[0][0])
	await _fight()
	assert_array(_all_pages()).is_equal(FIGHT_LIST)
	assert_array(_controls.visible_button_actions()).is_equal(
		["strike", "observe", "dodge", "block"]
	)


func test_downed_pages_reach_the_options_in_order_then_every_payer_entry() -> void:
	await _rig(CASES[0][0])
	_player.is_downed = true
	await StatusSupport.settle(self)
	assert_array(_all_pages()).is_equal(DownedResolver.OPTIONS)
	assert_array(_controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS.slice(0, 4))
	var entries := _controls._downed_source_actions()
	assert_int(entries.size()).is_equal(5)
	assert_int(_controls.row_pager.count()).is_equal(4)
	var seen: Array[Dictionary] = []
	_controls.row_pager.go(1)
	_controls.row_pager.go(1)
	for _page: int in 2:
		_controls.visible_button_actions()
		for entry: Dictionary in entries:
			if _controls.row_pager.slot(TouchPager.KIND_PAYER, entries.find(entry)) >= 0:
				seen.append(entry)
				var at := _controls.downed_source_button_center(entry)
				assert_float(at.y).is_equal_approx(390.0 - GUARD - 100.0 * CASES[0][1], 0.01)
		_controls.row_pager.go(1)
	assert_array(seen).is_equal(entries)
	_controls.row_pager.go(-5)
	assert_array(_controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS.slice(0, 4))


func test_the_social_overlay_takes_the_row_slots_and_back_returns_to_its_page() -> void:
	await _rig(CASES[0][0])
	await _fight()
	_controls.row_pager.go(1)
	assert_array(_controls.visible_button_actions()).is_equal(["jump", "social_menu", "hold"])
	_controls._social_menu_open = true
	assert_array(_controls.visible_button_actions()).is_empty()
	assert_bool(_controls.row_pager.overlay()).is_true()
	assert_bool(_controls.row_pager.visible()).is_true()
	var s: float = CASES[0][1]
	for index: int in TouchControls.SOCIAL_ACTIONS.size():
		var at := _controls.social_button_center(TouchControls.SOCIAL_ACTIONS[index])
		assert_float(at.y).is_equal_approx(390.0 - GUARD - 100.0 * s, 0.01)
		assert_vector(at).is_equal_approx(
			TouchLayout.button_center(index, _controls.size, _controls.safe_insets(), GUARD),
			Vector2.ONE * 0.01
		)
	var back := _pager_rect().get_center()
	_tap(7, back)
	assert_bool(_controls._social_menu_open).is_false()
	assert_array(_controls.visible_button_actions()).is_equal(["jump", "social_menu", "hold"])
	assert_int(_controls.row_pager.page()).is_equal(1)


func test_paging_submits_nothing() -> void:
	await _rig(CASES[0][0])
	await _fight()
	var events := EventSink.events().size()
	var status := _controls.turn_status_text()
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 1, strike, true)
	StatusSupport.send_drag(self, 1, strike + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_touch(self, 1, strike + Vector2(-60.0, 0.0), false)
	_tap(2, _pager_rect().get_center())
	_tick()
	_tick()
	assert_int(_controls.row_pager.page()).is_equal(0)
	assert_array(_pressed_actions()).is_empty()
	assert_dict(_controls._button_touches).is_empty()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_str(_controls.turn_status_text()).is_equal(status)
	assert_str(_controls._turn_feedback).is_empty()
	assert_bool(_arena.turn_controller.is_player_turn(_player)).is_true()


# --- Swipe and tap -------------------------------------------------------------------


func test_a_swipe_from_strike_pages_and_presses_nothing() -> void:
	await _rig(CASES[0][0])
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 1, strike, true)
	assert_array(_pressed_actions()).is_empty()
	StatusSupport.send_drag(self, 1, strike + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_touch(self, 1, strike + Vector2(-60.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(1)
	assert_array(_controls.visible_button_actions()).is_equal(
		["jump", "talk", "social_menu", "build_menu"]
	)
	assert_array(_pressed_actions()).is_empty()
	assert_dict(_controls._button_touches).is_empty()
	_tick()
	_tick()
	assert_array(_pressed_actions()).is_empty()


func test_a_swipe_that_runs_into_the_pad_never_starts_the_stick() -> void:
	await _rig(CASES[0][0])
	var strike := _controls.button_center("strike")
	var pad := _controls.stick_center()
	StatusSupport.send_touch(self, 1, strike, true)
	StatusSupport.send_drag(self, 1, strike + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_drag(self, 1, pad, pad - strike)
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 1, pad, false)
	assert_int(_controls._stick_index).is_equal(-1)
	assert_vector(_controls.last_stick_direction()).is_equal(Vector2.ZERO)
	assert_int(_controls.row_pager.page()).is_equal(1)


func test_a_swipe_on_the_row_keeps_a_finger_on_the_stick() -> void:
	await _rig(CASES[0][0])
	var pad := _controls.stick_center()
	StatusSupport.send_touch(self, 1, pad + Vector2(-55.0, -55.0), true)
	assert_int(_controls._stick_index).is_equal(1)
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 2, strike, true)
	StatusSupport.send_drag(self, 2, strike + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_touch(self, 2, strike + Vector2(-60.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(1)
	assert_int(_controls._stick_index).is_equal(1)
	StatusSupport.send_touch(self, 1, pad + Vector2(-55.0, -55.0), false)
	assert_int(_controls._stick_index).is_equal(-1)


func test_a_swipe_that_starts_between_circles_in_the_row_is_swipe_only() -> void:
	await _rig(CASES[0][0])
	var strike := _controls.button_center("strike")
	var observe := _controls.button_center("observe")
	var gap := (strike + observe) * 0.5 + Vector2(0.0, -TouchLayout.button_radius(_controls) - 8.0)
	(
		assert_bool(
			TouchBottomRow.row_rect(_controls.size, _controls.safe_insets(), GUARD).has_point(gap)
		)
		. is_true()
	)
	StatusSupport.send_touch(self, 1, gap, true)
	assert_bool(_controls.has_active_pointer()).is_false()
	StatusSupport.send_drag(self, 1, gap + Vector2(-40.0, 0.0), Vector2(-40.0, 0.0))
	StatusSupport.send_touch(self, 1, gap + Vector2(-40.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(1)


func test_a_tap_on_strike_in_a_fight_submits_on_release() -> void:
	await _rig(CASES[0][0])
	await _fight()
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 1, strike, true)
	assert_str(_controls._turn_feedback).is_empty()
	StatusSupport.send_touch(self, 1, strike, false)
	assert_str(_controls._turn_feedback).is_equal("STRIKE")


func _assert_tap_length_press(action: String, page: int) -> void:
	_controls.row_pager.go(page)
	var at := _controls.button_center(action)
	StatusSupport.send_touch(self, 1, at, true)
	(
		assert_bool(Input.is_action_pressed(action))
		. override_failure_message(action + " pressed at touch-down")
		. is_false()
	)
	StatusSupport.send_touch(self, 1, at, false)
	(
		assert_bool(Input.is_action_pressed(action))
		. override_failure_message(action + " pressed after release")
		. is_true()
	)
	assert_bool(_controls._button_touches.has(1)).is_false()
	_tick()
	(
		assert_bool(Input.is_action_pressed(action))
		. override_failure_message(action + " still held one tick on")
		. is_true()
	)
	_tick()
	(
		assert_bool(Input.is_action_pressed(action))
		. override_failure_message(action + " released on the second tick")
		. is_false()
	)
	assert_dict(_controls._button_touches).is_empty()


func test_a_tap_on_jump_presses_after_release_and_lasts_two_ticks() -> void:
	await _rig(CASES[0][0])
	_assert_tap_length_press("jump", 1)


func test_block_and_dodge_exploring_are_tap_length_presses() -> void:
	await _rig(CASES[0][0])
	_assert_tap_length_press("block", 0)
	_assert_tap_length_press("dodge", 0)


func test_a_tap_on_the_pager_target_pages_next_and_wraps() -> void:
	await _rig(CASES[0][0])
	var target := _pager_rect().get_center()
	_tap(1, target)
	assert_int(_controls.row_pager.page()).is_equal(1)
	_tap(1, target)
	_tap(1, target)
	assert_int(_controls.row_pager.page()).is_equal(0)
	assert_array(_pressed_actions()).is_empty()


func test_a_tap_on_a_payer_circle_on_a_payer_page_selects_that_payer() -> void:
	await _rig(CASES[0][0])
	_player.is_downed = true
	await StatusSupport.settle(self)
	var entries := _controls._downed_source_actions()
	var fifth: Dictionary = entries[4]
	_controls.row_pager.go(3)
	_controls.visible_button_actions()
	var at := _controls.downed_source_button_center(fifth)
	assert_bool(is_finite(at.x)).is_true()
	StatusSupport.send_touch(self, 4, at, true)
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_DEFAULT)
	StatusSupport.send_touch(self, 4, at, false)
	assert_str(_controls._downed_source).is_equal(DownedResolver.source_of_entry(fifth))
	assert_str(_controls._downed_skill_id).is_equal(DownedResolver.skill_id_of_entry(fifth))
	var off_page := _controls.downed_source_button_center(entries[0])
	assert_bool(is_inf(off_page.x)).is_true()


func test_a_tap_on_a_social_circle_in_the_overlay_acts_on_release() -> void:
	await _rig(CASES[0][0])
	await _fight()
	_controls.row_pager.go(1)
	_controls._social_menu_open = true
	_controls._set_turn_feedback("SOCIAL ACTIONS")
	var at := _controls.social_button_center("persuade")
	StatusSupport.send_touch(self, 3, at, true)
	assert_str(_controls._turn_feedback).is_equal("SOCIAL ACTIONS")
	StatusSupport.send_touch(self, 3, at, false)
	assert_str(_controls._turn_feedback).is_equal("PERSUADE")
	assert_bool(_controls._social_menu_open).is_false()


func test_stick_and_d_pad_keep_press_on_touch_down() -> void:
	await _rig(CASES[0][0])
	var pad := _controls.stick_center()
	StatusSupport.send_touch(self, 1, pad + Vector2(-55.0, -55.0), true)
	assert_int(_controls._stick_index).is_equal(1)
	StatusSupport.send_touch(self, 1, pad + Vector2(-55.0, -55.0), false)
	var right := _controls.turn_move_button_center("move_right")
	StatusSupport.send_touch(self, 2, right, true)
	assert_bool(_controls._turn_move_touches.has(2)).is_true()
	StatusSupport.send_touch(self, 2, right, false)


# --- Unchanged elsewhere -------------------------------------------------------------


func test_desktop_keeps_the_grid_and_presses_on_touch_down() -> void:
	await _rig(DESKTOP, false)
	assert_int(_controls.visible_button_actions().size()).is_equal(12)
	assert_vector(_controls.button_center("strike")).is_equal(Vector2(600.0, 548.0))
	assert_bool(_controls.row_pager.visible()).is_false()
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 1, strike, true)
	assert_bool(Input.is_action_pressed("strike")).is_true()
	StatusSupport.send_touch(self, 1, strike, false)
	assert_bool(Input.is_action_pressed("strike")).is_false()
	for disc: Dictionary in TouchCluster.discs(_controls):
		assert_float(float(disc["radius"])).is_not_equal(0.0)
	assert_int(TouchCluster.discs(_controls).size()).is_equal(13)


func test_wide_keeps_the_grid_and_presses_on_touch_down() -> void:
	await _rig(WIDE, false)
	assert_int(_controls.visible_button_actions().size()).is_equal(12)
	assert_vector(_controls.button_center("strike")).is_equal(Vector2(2088.0, 980.0))
	assert_bool(_controls.row_pager.visible()).is_false()
	var strike := _controls.button_center("strike")
	StatusSupport.send_touch(self, 1, strike, true)
	assert_bool(Input.is_action_pressed("strike")).is_true()
	StatusSupport.send_touch(self, 1, strike, false)
	assert_int(TouchCluster.discs(_controls).size()).is_equal(13)


# --- The open list --------------------------------------------------------------------


func _slot() -> Dictionary:
	var panel := _panel()
	return PoolPanel.list_slot(
		panel._fit_size, panel.pool_block_height(), Vector4.ZERO, INF, _controls
	)


func _list_case(index: int, kind: StringName, want: Rect2) -> void:
	var viewport: Vector2 = CASES[index][0]
	await _rig(viewport)
	var slot := _slot()
	var label := "%s" % viewport
	assert_str(String(slot["kind"])).override_failure_message(label + " kind").is_equal(
		String(kind)
	)
	var rect: Rect2 = slot["rect"]
	assert_float(rect.position.x).override_failure_message(label + " x").is_equal_approx(
		want.position.x, 0.5
	)
	assert_float(rect.position.y).is_equal_approx(want.position.y, 0.5)
	assert_float(rect.size.x).is_equal_approx(want.size.x, 0.5)
	assert_float(rect.size.y).override_failure_message(label + " h").is_equal_approx(
		want.size.y, 0.5
	)
	var span := TouchCluster.middle_span(_controls, UITokens.SPACE_3)
	if kind == &"beside_pad":
		assert_float(span.y - span.x).override_failure_message(label + " span").is_less(224.0)
	else:
		assert_float(span.y - span.x).is_greater_equal(224.0)
	assert_bool(Rect2(Vector2.ZERO, viewport).encloses(rect)).is_true()
	assert_float(rect.position.y).is_equal_approx(
		TouchTopRow.band_rect(viewport, Vector4.ZERO).end.y, 0.5
	)
	(
		assert_array(StatusSupport.discs_touching(_controls, rect))
		. override_failure_message(label + " touches")
		. is_empty()
	)
	assert_bool(rect.intersects(_pager_rect())).is_false()
	var reach := TouchLayout.button_radius(_controls) + HIT
	for action: String in _controls.visible_button_actions():
		(
			assert_bool(
				StatusSupport.circle_misses_rect(_controls.button_center(action), reach, rect)
			)
			. override_failure_message(label + " reach of " + action)
			. is_true()
		)


func test_the_open_list_at_844x390_is_the_middle() -> void:
	await _list_case(0, &"middle", Rect2(207.45, 86.0, 224.0, 220.0))


func test_the_open_list_at_667x375_sits_beside_the_pad() -> void:
	await _list_case(1, &"beside_pad", Rect2(176.21, 86.0, 224.0, 107.5))


func test_the_open_list_at_640x360_sits_beside_the_pad() -> void:
	await _list_case(2, &"beside_pad", Rect2(159.90, 86.0, 224.0, 100.0))


func test_the_open_list_at_576x390_sits_beside_the_pad() -> void:
	await _list_case(3, &"beside_pad", Rect2(192.525, 86.0, 224.0, 115.0))


func test_the_pager_target_is_a_disc_for_the_cluster_in_row_mode_only() -> void:
	await _rig(CASES[0][0])
	var discs := TouchCluster.discs(_controls)
	assert_int(discs.size()).is_equal(1 + 4 + 1)
	var pager := _pager_rect()
	var last: Dictionary = discs.back()
	assert_vector(last["center"]).is_equal_approx(pager.get_center(), Vector2.ONE * 0.01)
	assert_float(float(last["radius"])).is_equal_approx(pager.size.length() * 0.5, 0.01)


# --- The pager target ---------------------------------------------------------------------------


func test_the_pager_target_is_listed_claimed_and_wins_over_the_circle_beside_it() -> void:
	await _rig(CASES[0][0])
	var rect := _pager_rect()
	var targets := TouchBottomRow.pager_targets(_controls)
	assert_int(targets.size()).is_equal(1)
	assert_bool(targets[0]["rect"] == rect).is_true()
	assert_int(targets[0]["page"]).is_equal(0)
	assert_int(targets[0]["count"]).is_equal(3)
	assert_bool(targets[0]["back"]).is_false()
	assert_bool(TouchStatusTap.claimed(_controls, rect.get_center())).is_true()
	(
		assert_bool(TouchBottomRow.claims(_controls, rect.get_center() + Vector2(0.0, 100.0)))
		. is_false()
	)
	# The right edge of the target is inside the Strike circle's reach; the target still wins.
	var edge := Vector2(rect.end.x - 1.0, rect.get_center().y)
	var reach := TouchLayout.button_radius(_controls) + HIT
	assert_float(edge.distance_to(_controls.button_center("strike"))).is_less(reach)
	_tap(1, edge)
	assert_int(_controls.row_pager.page()).is_equal(1)
	assert_array(_pressed_actions()).is_empty()
	_tick()
	_tick()
	assert_array(_pressed_actions()).is_empty()


func test_the_pager_target_reads_back_while_the_social_overlay_is_up() -> void:
	await _rig(CASES[0][0])
	await _fight()
	_controls._social_menu_open = true
	_controls.visible_button_actions()
	var targets := TouchBottomRow.pager_targets(_controls)
	assert_int(targets.size()).is_equal(1)
	assert_bool(targets[0]["back"]).is_true()


func test_reset_inputs_returns_the_row_to_its_first_page() -> void:
	await _rig(CASES[0][0])
	_controls.row_pager.go(2)
	assert_int(_controls.row_pager.page()).is_equal(2)
	_controls.reset_inputs()
	assert_int(_controls.row_pager.page()).is_equal(0)


func test_the_open_list_has_no_beside_pad_when_the_row_leaves_under_a_unit() -> void:
	# 600x280: s is the 44 px floor, the row's tops are at 280 - 84 - 65.2 = 130.8, so 22 px above
	# them is 108.8 and the run from the band's bottom (86) is 22.8, under one 28 px list unit.
	await _rig(Vector2(600.0, 280.0))
	(
		assert_float(TouchBottomRow.circle_top_y(Vector2(600.0, 280.0), Vector4.ZERO, GUARD))
		. is_equal_approx(130.8, 0.05)
	)
	var slot := _slot()
	assert_str(String(slot["kind"])).is_not_equal("beside_pad")
	assert_str(String(slot["kind"])).is_not_equal("middle")
	var span := TouchCluster.middle_span(_controls, UITokens.SPACE_3)
	assert_float(span.y - span.x).is_less(224.0)


func test_going_down_returns_the_row_to_its_first_page() -> void:
	await _rig(CASES[0][0])
	_controls.row_pager.go(2)
	assert_array(_controls.visible_button_actions()).is_equal(
		TouchControls.BUTTON_ACTIONS.slice(8, 12)
	)
	_player.is_downed = true
	assert_array(_controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS.slice(0, 4))
	assert_int(_controls.row_pager.page()).is_equal(0)


# --- Keep circles on the row (#1197) -------------------------------------------------


func _keep_page_rig() -> Array[Dictionary]:
	await _rig(CASES[0][0], true, 12)
	StatusSupport.down_with_keep(self, _arena, _player)
	await StatusSupport.settle(self)
	_controls.visible_button_actions()
	_controls.row_pager.go(2)
	var entries := _controls.downed_keep_actions()
	assert_int(entries.size()).is_equal(TouchPager.PAGE_SIZE)
	return entries


func test_hit_at_a_keep_circle_on_a_keep_page_is_a_keep_hit_on_the_action_row() -> void:
	var entries := await _keep_page_rig()
	var at := _controls.downed_keep_button_center(entries[0])
	assert_dict(TouchBottomRow.hit_at(_controls, at, "", {}, "")).is_equal(
		{"kind": TouchPager.KIND_KEEP, "value": entries[0], "row": TouchPager.ROW_ACTION}
	)
	var row := TouchBottomRow.row_rect(
		_controls.size, _controls.safe_insets(), _controls.safe_bottom_margin()
	)
	var corner := Vector2(row.end.x - 1.0, row.position.y + 1.0)
	assert_dict(TouchBottomRow.hit_at(_controls, corner, "", {}, "")).is_equal(
		{"kind": TouchPager.KIND_NONE, "value": null, "row": TouchPager.ROW_ACTION}
	)
	assert_dict(TouchBottomRow.hit_at(_controls, _controls.size * 0.5, "", {}, "")).is_empty()


func test_a_keep_circle_commits_on_release_not_on_touch_down() -> void:
	var entries := await _keep_page_rig()
	var at := _controls.downed_keep_button_center(entries[1])
	StatusSupport.send_touch(self, 1, at, true)
	assert_array(_controls._keep.ids).is_empty()
	StatusSupport.send_touch(self, 1, at, false)
	assert_bool(_controls._keep.is_on(entries[1])).is_true()
	_tick()
	_tick()
