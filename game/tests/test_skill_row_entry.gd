extends GdUnitTestSuite

# RFC 0018 H3 (#1087): the skill row's input. A desktop click on the row, the touch tap helper
# that `TouchControls` routes through, the fall-through when the row is hidden, and the strike
# guard for a mouse-bound press. No test here hits a model (D-LLM).

const SKILL_A := "skill:entry-a"

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_panel()._fit_to(Vector2(1152.0, 648.0))
	_row().set_process(false)


func after_test() -> void:
	SkillLedger.clear()
	Input.action_release("strike")
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _row() -> SkillRow:
	return _panel().skill_row()


func _grant(skill_id: String, cost: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "costs": {"mana": cost}})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


func _cell_point(index: int) -> Vector2:
	return Vector2(
		UITokens.SKILL_ROW_WIDTH * 0.5,
		UITokens.SKILL_ROW_HEADER_HEIGHT + UITokens.SKILL_ROW_LINE_HEIGHT * (index + 0.5)
	)


func _click(local: Vector2) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = true
	event.position = local
	_row()._gui_input(event)


# --- Desktop ------------------------------------------------------------------


func test_a_click_on_a_line_that_can_fire_opens_build() -> void:
	_grant(SKILL_A, 0.0)
	TestSupport.set_pools(_player, 100.0, 20.0)
	_panel().refresh()
	var build := _player.screens.build_screen()
	assert_bool(build.visible).is_false()
	_click(_cell_point(0))
	assert_bool(build.visible).is_true()


func test_a_click_on_a_dim_line_shows_the_reason_and_does_not_open_build() -> void:
	_grant(SKILL_A, 12.0)
	TestSupport.set_pools(_player, 100.0, 7.0)
	_panel().refresh()
	var build := _player.screens.build_screen()
	_click(_cell_point(0))
	assert_bool(build.visible).is_false()
	assert_bool(_row().reason_visible()).is_true()


func test_a_click_on_the_armed_entry_opens_armed_and_does_not_open_build() -> void:
	_arena.run_state.start_run(20261115)
	_grant(SKILL_A, 0.0)
	_panel().refresh()
	var build := _player.screens.build_screen()
	var armed_point := Vector2(
		UITokens.SKILL_ROW_WIDTH - UITokens.SKILL_ROW_ARMED_WIDTH * 0.5,
		UITokens.SKILL_ROW_HEADER_HEIGHT * 0.5
	)
	_click(armed_point)
	assert_bool(build.visible).is_false()
	assert_bool(_player.screens.is_armed_screen_open()).is_true()


# --- Touch --------------------------------------------------------------------


func test_a_tap_on_the_row_is_taken_and_opens_build() -> void:
	_grant(SKILL_A, 0.0)
	_panel().refresh()
	var row := _row()
	var at: Vector2 = row.get_global_transform() * (_cell_point(0))
	assert_bool(SkillRowEntry.tap(_player, at)).is_true()
	assert_bool(_player.screens.build_screen().visible).is_true()


func test_a_tap_off_the_row_falls_through() -> void:
	_grant(SKILL_A, 0.0)
	_panel().refresh()
	assert_bool(SkillRowEntry.tap(_player, Vector2(-500.0, -500.0))).is_false()
	assert_bool(SkillRowEntry.tap(null, Vector2.ZERO)).is_false()


func test_a_hidden_panel_lets_a_tap_fall_through() -> void:
	_grant(SKILL_A, 0.0)
	_panel().refresh()
	_panel().visible = false
	var at: Vector2 = _row().get_global_transform() * (_cell_point(0))
	assert_bool(SkillRowEntry.tap(_player, at)).is_false()


# --- Strike guard -------------------------------------------------------------


func test_the_row_is_the_only_hud_control_the_guard_recognises() -> void:
	assert_bool(SkillRow.is_hud_control(_row())).is_true()
	assert_bool(SkillRow.is_hud_control(_panel())).is_false()
	assert_bool(SkillRow.is_hud_control(null)).is_false()


func test_a_keyboard_strike_over_the_row_is_not_swallowed() -> void:
	Input.action_press("strike")
	assert_bool(SkillRow.swallows_press(&"strike", _row())).is_false()
	Input.action_release("strike")


func test_a_mouse_strike_over_the_row_is_swallowed_and_one_elsewhere_is_not() -> void:
	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = true
	Input.parse_input_event(button)
	Input.flush_buffered_events()
	assert_bool(SkillRow.swallows_press(&"strike", _row())).is_true()
	assert_bool(SkillRow.swallows_press(&"strike", null)).is_false()
	assert_bool(SkillRow.swallows_press(&"strike", _panel())).is_false()
	button.pressed = false
	Input.parse_input_event(button)
	Input.flush_buffered_events()


func test_the_viewport_reports_the_hovered_control_in_this_engine() -> void:
	assert_bool(ClassDB.class_has_method("Viewport", "gui_get_hovered_control")).is_true()
