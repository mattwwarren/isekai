extends GdUnitTestSuite

# The touch layer is an input adapter for the InputMap actions outside a fight
# and a direct turn request surface for its D-pad and combat buttons. These
# cases send the same touch event shapes a phone emits and pin both paths
# without adding a second verb resolver. The D-pad's board steps are pinned in
# `test_turn_based_battle.gd`, which has the arena a step needs.

var _controls: TouchControls
var _player: PlayerActor


func before_test() -> void:
	_controls = auto_free(TouchControls.new()) as TouchControls
	add_child(_controls)
	_controls.size = Vector2(1152.0, 648.0)
	_player = auto_free(TestSupport.make_player()) as PlayerActor
	_player.position = Vector2(576.0, 324.0)
	add_child(_player)
	_controls.player = _player


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	for action in [
		"move_up",
		"move_down",
		"move_left",
		"move_right",
		"sprint",
		"jump",
		"dodge",
		"crouch",
		"sneak",
		"social_menu",
		"talk",
		"build_menu",
		"warp_menu",
		"armed_menu",
		"observe",
		"strike",
		"block",
	]:
		Input.action_release(action)
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## D-SACRIFICE on the touch surface: a downed body gets one flat row of payers —
## the ceiling, a scar, then each skill it holds — above its five options,
## with the ceiling selected until a tap picks another, and back to the ceiling
## on a reset. A body that is not downed has no payer row at all.
func test_a_downed_body_gets_a_flat_payer_row_above_its_options() -> void:
	SkillLedger.clear()
	var skill := TestSupport.make_skill({"id": "skill:tide", "proficiency": 20})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	assert_array(_controls._downed_source_actions()).is_empty()
	_player.is_downed = true

	var tide := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
	var entries: Array[Dictionary] = _controls._downed_source_actions()
	(
		assert_array(entries)
		. is_equal(
			[
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR),
				tide,
			]
		)
	)
	var option_row_y := _controls.button_center("struggle").y
	var seen: Array[Vector2] = []
	for entry: Dictionary in entries:
		var center: Vector2 = _controls.downed_source_button_center(entry)
		assert_float(center.x).is_greater(_controls.size.x * 0.5)
		assert_float(center.y).is_less(option_row_y)
		assert_bool(seen.has(center)).is_false()
		seen.append(center)
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_DEFAULT)

	_controls._begin_touch(0, _controls.downed_source_button_center(tide))
	_controls._end_touch(0)
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(_controls._downed_skill_id).is_equal("skill:tide")

	_controls.reset_inputs()
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_DEFAULT)
	assert_str(_controls._downed_skill_id).is_empty()
	_player.is_downed = false


## #348: skills whose ids are "scar" and "hp_max" are skills. Each gets its own
## touch button, pays as a skill, and is labelled by its ledger name, while the
## real scar button beside them still pays as a scar.
func test_a_skill_named_scar_is_a_separate_touch_button_and_pays_as_a_skill() -> void:
	SkillLedger.clear()
	for skill_id: String in ["scar", "hp_max"]:
		var skill := TestSupport.make_skill(
			{"id": skill_id, "name": "Quiet Fire", "proficiency": 20}
		)
		assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	_player.is_downed = true
	var scar_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	var skill_scar := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar")

	var entries: Array[Dictionary] = _controls._downed_source_actions()
	assert_int(entries.size()).is_equal(4)
	var seen: Array[Vector2] = []
	for entry: Dictionary in entries:
		var center: Vector2 = _controls.downed_source_button_center(entry)
		assert_bool(seen.has(center)).is_false()
		seen.append(center)

	_controls._begin_touch(0, _controls.downed_source_button_center(skill_scar))
	_controls._end_touch(0)
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(_controls._downed_skill_id).is_equal("scar")
	assert_dict(_controls._downed_source_entry()).is_equal(skill_scar)
	assert_str(_controls._downed_source_label(skill_scar)).is_not_equal("scar")
	assert_str(_controls._downed_source_label(skill_scar)).is_equal(
		"Quiet Fire".left(TouchControls.DOWNED_SOURCE_LABEL_CHARS)
	)

	_controls._begin_touch(0, _controls.downed_source_button_center(scar_entry))
	_controls._end_touch(0)
	assert_str(_controls._downed_source).is_equal(ContractLinkChecks.PAID_WITH_SCAR)
	assert_str(_controls._downed_skill_id).is_empty()
	assert_str(_controls._downed_source_label(scar_entry)).is_equal("scar")

	_controls.reset_inputs()
	_player.is_downed = false


func test_touch_controls_are_opt_in_on_desktop_or_available_on_touchscreen() -> void:
	assert_bool(TouchControls.should_show(false, PackedStringArray([]))).is_false()
	assert_bool(TouchControls.should_show(true, PackedStringArray([]))).is_true()
	assert_bool(TouchControls.should_show(false, PackedStringArray(["--touch"]))).is_true()


func test_touch_mode_uses_one_action_surface_instead_of_the_turn_panel() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	add_child(menu)
	menu.touch_controls_active = true
	menu._process(0.0)

	assert_bool(menu.is_open()).is_false()


func test_touch_input_does_not_emulate_mouse_clicks() -> void:
	(
		assert_bool(
			ProjectSettings.get_setting("input_devices/pointing/emulate_mouse_from_touch", true)
		)
		. is_false()
	)


func test_layout_keeps_stick_and_buttons_at_the_lower_edges_away_from_center_bars() -> void:
	var viewport_center := _controls.size * 0.5
	var stick := _controls.stick_center()
	assert_float(stick.x).is_less(viewport_center.x * 0.5)
	assert_float(stick.y).is_greater(viewport_center.y)
	for action in _controls.button_actions():
		var center := _controls.button_center(action)
		assert_float(center.x).is_greater(viewport_center.x)
	assert_float(_controls.button_center("strike").y).is_greater(viewport_center.y)
	assert_float(_controls.button_center("sneak").y).is_less(viewport_center.y)
	assert_float(_controls.button_center("strike").y + _controls.BUTTON_RADIUS_PX).is_less_equal(
		_controls.size.y - _controls.safe_bottom_margin()
	)
	assert_bool(_controls.visible_button_actions().has("build_menu")).is_true()
	assert_bool(_controls.visible_button_actions().has("warp_menu")).is_true()
	assert_int(_controls.visible_button_actions().size()).is_equal(12)


func test_safe_area_insets_scale_a_gesture_bar_out_of_the_viewport() -> void:
	var insets := TouchControls.safe_area_insets(
		Vector2(1280.0, 720.0),
		Vector2i(2560, 1440),
		Rect2i(Vector2i.ZERO, Vector2i(2560, 1320)),
		Vector2i.ZERO
	)
	assert_float(insets.w).is_equal_approx(60.0, 0.001)


func test_turn_based_touch_surface_exposes_named_social_actions() -> void:
	for action in ["strike", "observe", "dodge", "block", "jump", "talk", "social_menu"]:
		assert_bool(_controls.button_actions().has(action)).is_true()
	for action in ["persuade", "intimidate", "deceive", "soothe"]:
		var center := _controls.social_button_center(action)
		assert_float(center.x).is_greater(_controls.size.x * 0.5)
		assert_float(center.y).is_less(_controls.button_center("social_menu").y)
	assert_array(TouchControls.COMBAT_BUTTON_ACTIONS).is_equal(
		["strike", "observe", "dodge", "block", "jump", "social_menu"]
	)
	assert_array(_controls.turn_move_actions()).is_equal(
		["move_up", "move_left", "move_right", "move_down"]
	)
	for action: String in _controls.turn_move_actions():
		assert_float(_controls.turn_move_button_center(action).x).is_less(_controls.size.x * 0.5)


func test_touch_modal_routes_to_existing_buttons_without_mouse_emulation() -> void:
	var surface := auto_free(Control.new()) as Control
	surface.size = Vector2(400.0, 300.0)
	add_child(surface)
	var button := Button.new()
	button.position = Vector2(40.0, 40.0)
	button.size = Vector2(160.0, 48.0)
	surface.add_child(button)
	var pressed := [false]
	button.pressed.connect(func() -> void: pressed[0] = true)

	assert_bool(_controls._handle_modal_touch(surface, Vector2(80.0, 60.0))).is_true()
	await get_tree().process_frame
	assert_bool(pressed[0]).is_true()


func test_stick_drag_presses_directional_actions_with_strength_and_sprints_at_the_outer_radius(
) -> void:
	var center := _controls.stick_center()
	_send_touch(0, center, true)
	_send_drag(0, center + Vector2(_controls.STICK_RADIUS_PX, 0.0))

	assert_bool(Input.is_action_pressed("move_right")).is_true()
	assert_bool(Input.is_action_pressed("move_left")).is_false()
	assert_bool(Input.is_action_pressed("move_up")).is_false()
	assert_bool(Input.is_action_pressed("move_down")).is_false()
	assert_float(Input.get_action_strength("move_right")).is_equal_approx(1.0, 0.001)
	assert_bool(Input.is_action_pressed("sprint")).is_true()
	assert_float(Input.get_action_strength("sprint")).is_equal_approx(1.0, 0.001)

	_send_touch(0, center + Vector2(_controls.STICK_RADIUS_PX, 0.0), false)
	assert_bool(Input.is_action_pressed("move_right")).is_false()
	assert_bool(Input.is_action_pressed("sprint")).is_false()


func test_stick_maps_each_cardinal_direction_to_the_matching_action() -> void:
	var cases := [
		[Vector2.UP, "move_up"],
		[Vector2.DOWN, "move_down"],
		[Vector2.LEFT, "move_left"],
		[Vector2.RIGHT, "move_right"],
	]
	var index := 20
	for case: Array in cases:
		var center := _controls.stick_center()
		_send_touch(index, center, true)
		_send_drag(index, center + case[0] * 48.0)
		(
			assert_bool(Input.is_action_pressed(case[1]))
			. override_failure_message("the virtual stick should press %s" % case[1])
			. is_true()
		)
		_send_touch(index, center + case[0] * 48.0, false)
		index += 1


func test_stick_dead_zone_releases_axes_but_keeps_the_last_nonzero_direction_for_strike_aim(
) -> void:
	var center := _controls.stick_center()
	_send_touch(0, center, true)
	_send_drag(0, center + Vector2(48.0, 0.0))
	_send_drag(0, center + Vector2(4.0, 0.0))

	assert_bool(Input.is_action_pressed("move_right")).is_false()
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(
		Vector2.RIGHT, Vector2.ONE * 0.001
	)

	_send_touch(0, center + Vector2(4.0, 0.0), false)
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(
		Vector2.RIGHT, Vector2.ONE * 0.001
	)


func test_touch_buttons_drive_each_tap_and_hold_action_without_calling_actor_methods() -> void:
	for action in ["dodge", "jump", "strike", "observe", "block", "social_menu"]:
		var index: int = action.hash() & 0x7FFF
		var center := _controls.button_center(action)
		_send_touch(index, center, true)
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message("touching %s should press its existing action" % action)
			. is_true()
		)
		_send_touch(index, center, false)
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message("lifting %s should release its existing action" % action)
			. is_false()
		)


func test_crouch_and_sneak_buttons_toggle_the_existing_stance_actions() -> void:
	for action in ["crouch", "sneak"]:
		var index: int = action.hash() & 0x7FFF
		var center := _controls.button_center(action)
		_send_touch(index, center, true)
		_send_touch(index, center, false)
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message("the first %s tap should turn its stance on" % action)
			. is_true()
		)

		_send_touch(index, center, true)
		_send_touch(index, center, false)
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message("the second %s tap should turn its stance off" % action)
			. is_false()
		)


func test_a_world_pointer_overrides_the_stick_for_strike_aim_until_it_lifts() -> void:
	var stick := _controls.stick_center()
	_send_touch(0, stick, true)
	_send_drag(0, stick + Vector2(48.0, 0.0))
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(
		Vector2.RIGHT, Vector2.ONE * 0.001
	)
	_send_touch(0, stick + Vector2(48.0, 0.0), false)

	var player_screen := _player.get_global_transform_with_canvas().origin
	var pointer := player_screen + Vector2(200.0, 0.0)
	_send_touch(1, pointer, true)
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(
		Vector2.RIGHT, Vector2.ONE * 0.001
	)
	_send_drag(1, player_screen + Vector2(0.0, -200.0))
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(Vector2.UP, Vector2.ONE * 0.001)
	_send_touch(1, player_screen + Vector2(0.0, -200.0), false)
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(
		Vector2.RIGHT, Vector2.ONE * 0.001
	)


func test_player_reads_touch_aim_into_facing_without_creating_a_second_action_path() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	var controls := TouchControls.new()
	controls.name = "TouchControls"
	controls.player = _player
	layer.add_child(controls)
	_player.add_child(layer)
	controls.size = Vector2(1152.0, 648.0)

	var player_screen := _player.get_global_transform_with_canvas().origin
	_send_touch(42, player_screen + Vector2(200.0, 0.0), true, controls)
	_player.facing_direction = Vector2.DOWN
	_player._update_touch_facing()
	assert_vector(_player.facing_direction).is_equal_approx(Vector2.RIGHT, Vector2.ONE * 0.001)

	_send_touch(42, player_screen + Vector2(200.0, 0.0), false, controls)
	_player._update_touch_facing()
	assert_vector(_player.facing_direction).is_equal_approx(Vector2.RIGHT, Vector2.ONE * 0.001)


func test_world_touch_aim_wins_over_simultaneous_stick_movement_for_facing() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	var controls := TouchControls.new()
	controls.name = "TouchControls"
	controls.player = _player
	layer.add_child(controls)
	_player.add_child(layer)
	controls.size = Vector2(1152.0, 648.0)

	var stick := controls.stick_center()
	_send_touch(0, stick, true, controls)
	_send_drag(0, stick + Vector2(48.0, 0.0), controls)
	var player_screen := _player.get_global_transform_with_canvas().origin
	_send_touch(1, player_screen + Vector2(200.0, 0.0), true, controls)
	_send_drag(1, player_screen + Vector2(0.0, -200.0), controls)

	_player.facing_direction = Vector2.DOWN
	_player._update_touch_facing()
	assert_vector(_player.facing_direction).is_equal_approx(Vector2.UP, Vector2.ONE * 0.001)

	_send_touch(1, player_screen + Vector2(0.0, -200.0), false, controls)
	_send_touch(0, stick + Vector2(48.0, 0.0), false, controls)


func test_social_menu_can_hold_while_the_stick_aims_it() -> void:
	var social_index := 7
	var stick_index := 8
	_send_touch(social_index, _controls.button_center("social_menu"), true)
	_send_touch(stick_index, _controls.stick_center(), true)
	_send_drag(stick_index, _controls.stick_center() + Vector2(0.0, -48.0))
	assert_bool(Input.is_action_pressed("social_menu")).is_true()
	assert_bool(Input.is_action_pressed("move_up")).is_true()
	assert_vector(_controls.strike_aim_direction()).is_equal_approx(Vector2.UP, Vector2.ONE * 0.001)

	_send_touch(social_index, _controls.button_center("social_menu"), false)
	_send_touch(stick_index, _controls.stick_center() + Vector2(0.0, -48.0), false)
	assert_bool(Input.is_action_pressed("social_menu")).is_false()
	assert_bool(Input.is_action_pressed("move_up")).is_false()


## What `after_test()` promises the next suite: the handled flag is clear when
## this suite is done, whatever its last touch did.
func test_after_test_leaves_the_viewport_flag_clear_for_the_next_suite() -> void:
	_send_touch(0, _controls.stick_center(), true)
	assert_bool(get_viewport().is_input_handled()).is_true()

	TestSupport.assert_input_flag_clear(self)

	assert_bool(get_viewport().is_input_handled()).is_false()


## `_send_touch()`/`_send_drag()` must route through `Viewport.push_input()`
## rather than calling `_input()` directly -- a direct call never touches
## `is_input_handled()`, so a regression there would go unnoticed by every
## other case in this suite, which only assert on Input actions and facing.
func test_a_synthesized_touch_marks_the_viewport_input_as_handled() -> void:
	var viewport := get_viewport()
	_send_touch(0, _controls.stick_center(), true)
	assert_bool(viewport.is_input_handled()).is_true()
	_send_touch(0, _controls.stick_center(), false)


func _send_touch(
	index: int, position: Vector2, pressed: bool, controls: TouchControls = null
) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = position
	event.pressed = pressed
	var target := _controls if controls == null else controls
	_dispatch(target, event)


func _send_drag(index: int, position: Vector2, controls: TouchControls = null) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = position
	var target := _controls if controls == null else controls
	_dispatch(target, event)


## `Viewport.push_input()` is what actually clears `is_input_handled()` again,
## once per event -- calling `_input()` on a node directly never does, which is
## the leak this rig used to paper over from `after_test()`. Two cases below run
## a second, independent `TouchControls` alongside `_controls`; since both share
## this suite's viewport size they compute identical stick/button geometry, so
## a broadcast `push_input()` would let `_controls` also see and react to
## touches meant only for `target`. Hiding `_controls` for that one dispatch
## keeps delivery scoped to `target`, the same way only one `TouchControls`
## instance would ever exist on a real screen.
##
## `push_input()` clears the viewport's handled flag before it dispatches, and
## `TouchControls` sets it again for every touch it takes, so the suite's last
## handled touch leaves the flag set with nothing after it to clear it — which
## is what `TestSupport.assert_input_flag_clear()` is for.
func _dispatch(target: TouchControls, event: InputEvent) -> void:
	var hide_default := target != _controls and _controls != null and is_instance_valid(_controls)
	var was_visible := false
	if hide_default:
		was_visible = _controls.visible
		_controls.visible = false
	get_viewport().push_input(event)
	if hide_default:
		_controls.visible = was_visible
