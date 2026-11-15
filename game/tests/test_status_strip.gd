extends GdUnitTestSuite

# RFC 0018 H2 (#1085): the status strip, a row of the H1 pool panel on the local
# body only (D-SELF). Entries, expansion by hover, key and tap, the callout, the
# fit at four viewports, and the touch yield that keeps the stick, the D-pad and
# the action buttons live where the panel overlaps them at 844x390 (operator
# resolution R3). Setup follows test_pool_panel.gd. No test hits a model (D-LLM).

const DESKTOP := Vector2(1152.0, 648.0)
const WIDE := Vector2(2640.0, 1080.0)
const PHONE := Vector2(844.0, 390.0)
const SMALL := Vector2(640.0, 360.0)
const STYLEBOXES := ["normal", "hover", "pressed", "focus", "disabled"]

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback
var _controls: TouchControls = null
var _digit := RegEx.create_from_string("\\d")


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
	_net = NetLoopback.new(get_tree())
	_controls = null


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	Input.action_release("move_up")
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _strip() -> StatusStrip:
	return _panel().status_strip()


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


## Refreshes the strip now, at `at` (the panel's own `_process` does the same).
func _refresh(now_ms := 1000) -> void:
	_strip().refresh(_player, now_ms)


## The touch layer and the strip's tap node, the pair `PlayerLocalSurfaces`
## attaches on a touch device, sized to `viewport` with the panel fitted to it.
func _touch_rig(viewport: Vector2) -> TouchStatusTap:
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	_controls = TouchControls.new()
	_controls.name = "TouchControls"
	_controls.player = _player
	layer.add_child(_controls)
	_player.add_child(layer)
	_controls.size = viewport
	var tap_layer := TouchStatusTap.attach(_player, _strip())
	_panel()._fit_to(viewport)
	return tap_layer.get_node("TouchStatusTap") as TouchStatusTap


func _touch(index: int, at: Vector2, pressed: bool) -> InputEventScreenTouch:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	return event


func _send_touch(index: int, at: Vector2, pressed: bool) -> void:
	get_viewport().push_input(_touch(index, at, pressed))


func _send_drag(index: int, at: Vector2) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = at
	get_viewport().push_input(event)


## Clears the viewport's handled flag the way the engine does: one inert event.
## The touch layer, if any, is hidden for it: under a modal it takes every event.
func _clear_flag() -> void:
	var was_visible := _controls != null and is_instance_valid(_controls) and _controls.visible
	if was_visible:
		_controls.visible = false
	get_viewport().push_input(InputEventAction.new())
	if was_visible:
		_controls.visible = true


func _four_states() -> void:
	_player.exhaustion_component.current = 85.0


## Ten live states: a break, a backlash, four checkpoints, a rider, a streak, a regen
## and a scar.
func _many_states() -> void:
	_player.last_social_verb = VerbParams.INTIMIDATE
	_player.enter_break_state(SocialParams.BETRAY_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	BacklashRemap.apply(
		_player,
		{
			"id": "backlash:sub",
			"op": "verb_substitute",
			"from": "intimidate",
			"to": "persuade",
			"duration_turns": 3
		},
		rng
	)
	_player.exhaustion_component.current = 85.0
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 3)
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	EffectSupport.apply_effects(_player, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	_arena.run_state.scars = 1


# --- Presence -----------------------------------------------------------------


func test_the_strip_lives_in_the_local_panel_only() -> void:
	assert_object(_strip()).is_not_null()
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(enemy, true)
	var npc: NPCSquare = auto_free(TestSupport.make_npc())
	_arena.actors.add_child(npc, true)
	assert_object(enemy.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_LAYER)).is_null()
	assert_object(npc.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_LAYER)).is_null()
	var pair: Array = await _net.join_player_pair()
	var server_mirror: Actor = pair[0]
	var client_own: Actor = pair[1]
	assert_object(server_mirror.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_LAYER)).is_null()
	assert_array(server_mirror.find_children("*", "StatusStrip", true, false)).is_empty()
	var own_panel := client_own.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	assert_object(own_panel.status_strip()).is_not_null()


func test_with_no_state_the_strip_is_hidden_and_adds_no_height() -> void:
	var panel := _panel()
	panel._fit_to(DESKTOP)
	panel.set_process(false)
	_refresh()
	await _settle()
	var base := panel.panel_rect().size.y
	assert_bool(_strip().visible).is_false()
	_four_states()
	_refresh(1100)
	await _settle()
	assert_float(panel.panel_rect().size.y).is_greater(base)
	_player.exhaustion_component.current = 0.0
	_refresh(9000)
	await _settle()
	assert_bool(_strip().visible).is_false()
	assert_float(panel.panel_rect().size.y).is_equal_approx(base, 0.5)


func test_entries_show_their_row_text_and_no_detail_until_expanded() -> void:
	_player.stat_modifiers = []
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 2)
	_refresh()
	var strip := _strip()
	assert_array(strip.entry_keys()).is_equal(["rider:heat"])
	assert_str(strip.entry_text(0)).is_equal("Heat, 2 turns left")
	assert_str(strip.detail_text(0)).is_empty()


# --- Expansion ----------------------------------------------------------------


func test_hover_shows_and_hides_an_entrys_detail() -> void:
	_four_states()
	_refresh()
	var strip := _strip()
	strip._rows[1].mouse_entered.emit()
	assert_str(strip.detail_text(1)).is_not_empty()
	assert_str(strip.detail_text(0)).is_empty()
	strip._rows[1].mouse_exited.emit()
	assert_str(strip.detail_text(1)).is_empty()


func test_the_status_key_cycles_the_open_entry_then_collapses() -> void:
	var strip := _strip()
	_refresh()
	TestSupport.press(self, KEY_V)
	TestSupport.release(self, KEY_V)
	assert_str(strip.pinned_key()).is_empty()
	_four_states()
	_refresh()
	var keys := strip.entry_keys()
	for index: int in keys.size():
		TestSupport.press(self, KEY_V)
		TestSupport.release(self, KEY_V)
		assert_str(strip.pinned_key()).is_equal(keys[index])
		assert_str(strip.detail_text(index)).is_not_empty()
	TestSupport.press(self, KEY_V)
	TestSupport.release(self, KEY_V)
	assert_str(strip.pinned_key()).is_empty()


func test_a_tap_on_an_entry_toggles_it_and_a_miss_is_not_taken() -> void:
	var tap := _touch_rig(DESKTOP)
	_four_states()
	_refresh()
	await _settle()
	var strip := _strip()
	var centre := strip.entry_rect(2).get_center()
	_clear_flag()
	tap._input(_touch(3, centre, true))
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[2])
	_clear_flag()
	tap._input(_touch(3, centre, false))
	assert_bool(get_viewport().is_input_handled()).override_failure_message("release").is_true()
	_clear_flag()
	tap._input(_touch(4, Vector2(700.0, 40.0), true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	tap._input(_touch(4, Vector2(700.0, 40.0), false))
	assert_bool(get_viewport().is_input_handled()).is_false()
	tap._input(_touch(5, strip.entry_rect(0).get_center(), true))
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[0])
	assert_str(strip.detail_text(2)).is_empty()
	tap._input(_touch(5, strip.entry_rect(0).get_center(), false))
	tap._input(_touch(6, strip.entry_rect(0).get_center(), true))
	assert_str(strip.pinned_key()).is_empty()
	tap._input(_touch(6, strip.entry_rect(0).get_center(), false))


func test_only_one_entry_is_open_at_a_time() -> void:
	_four_states()
	_refresh()
	var strip := _strip()
	strip.toggle(0)
	strip._rows[2].mouse_entered.emit()
	var open := 0
	for index: int in strip.entry_keys().size():
		if not strip.detail_text(index).is_empty():
			open += 1
	assert_int(open).is_equal(1)


# --- Touch precedence ---------------------------------------------------------


func test_the_tap_node_runs_before_the_touch_controls() -> void:
	_touch_rig(DESKTOP)
	var names: Array[String] = []
	for child: Node in _player.get_children():
		names.append(child.name)
	var controls_at := names.find("TouchControlsLayer")
	var tap_at := names.find(TouchStatusTap.LAYER_NAME)
	assert_int(controls_at).is_greater_equal(0)
	assert_int(tap_at).is_greater(controls_at)
	assert_object(_player.get_node_or_null("TouchStatusTapLayer/TouchStatusTap")).is_not_null()


func test_a_tap_on_an_entry_is_taken_by_the_strip_and_never_reaches_the_controls() -> void:
	_touch_rig(DESKTOP)
	_four_states()
	_refresh()
	await _settle()
	var strip := _strip()
	var centre := strip.entry_rect(1).get_center()
	assert_bool(TouchStatusTap.claimed(_controls, centre)).is_false()
	_send_touch(2, centre, true)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[1])
	assert_int(_controls._stick_index).is_equal(-1)
	assert_dict(_controls._turn_move_touches).is_empty()
	assert_dict(_controls._button_touches).is_empty()
	assert_bool(_controls.has_active_pointer()).is_false()
	_send_touch(2, centre, false)
	assert_bool(_controls.has_active_pointer()).is_false()


func test_a_tap_under_a_modal_is_ignored() -> void:
	var tap := _touch_rig(DESKTOP)
	_four_states()
	_refresh()
	await _settle()
	var modal := _player.get_node_or_null("WarpMenu") as Control
	assert_object(modal).is_not_null()
	modal.visible = true
	assert_object(_player.screens.active_touch_surface()).is_not_null()
	_clear_flag()
	tap._input(_touch(1, _strip().entry_rect(0).get_center(), true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	assert_str(_strip().pinned_key()).is_empty()
	modal.visible = false


func test_the_tap_rect_follows_the_panel_scale() -> void:
	var tap := _touch_rig(WIDE)
	_four_states()
	_refresh()
	await _settle()
	assert_float(_panel().scale.x).is_greater(1.0)
	var strip := _strip()
	var rect := strip.entry_rect(0)
	tap._input(_touch(1, rect.end - Vector2(2.0, 2.0), true))
	assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[0])
	tap._input(_touch(1, rect.end - Vector2(2.0, 2.0), false))
	strip.toggle(0)
	_clear_flag()
	tap._input(_touch(2, rect.end + Vector2(2.0, 2.0), true))
	assert_str(strip.pinned_key()).is_empty()
	assert_bool(get_viewport().is_input_handled()).is_false()


# --- Stick geometry at 844x390 (R3) ---------------------------------------------


func test_the_stick_centre_and_the_area_around_it_keep_their_input_at_phone_size() -> void:
	_touch_rig(PHONE)
	_four_states()
	_refresh()
	await _settle()
	var strip := _strip()
	assert_int(strip.entry_keys().size()).is_equal(4)
	var centre := _controls.stick_center()
	var probes: Array[Vector2] = [centre]
	for radius: float in [TouchControls.STICK_DEAD_ZONE_PX, TouchStatusTap.STICK_CLEAR_PX - 1.0]:
		for step: int in 8:
			probes.append(centre + Vector2.from_angle(TAU * float(step) / 8.0) * radius)
	for index: int in strip.entry_keys().size():
		var row := strip.entry_rect(index)
		probes.append(Vector2(clampf(centre.x, row.position.x, row.end.x), row.get_center().y))
	var overlapped := false
	for probe: Vector2 in probes:
		if strip.entry_at(probe) >= 0 and TouchStatusTap.claimed(_controls, probe):
			overlapped = true
	(
		assert_bool(overlapped)
		. override_failure_message(
			"the strip no longer overlaps the stick region at 844x390; re-read the geometry"
		)
		. is_true()
	)
	var touch_index := 10
	for probe: Vector2 in probes:
		if not TouchStatusTap.claimed(_controls, probe):
			continue
		touch_index += 1
		_send_touch(touch_index, probe, true)
		assert_str(strip.pinned_key()).override_failure_message(str(probe)).is_empty()
		assert_bool(get_viewport().is_input_handled()).is_true()
		if not _controls._turn_move_at(probe).is_empty():
			assert_bool(_controls._turn_move_touches.has(touch_index)).is_true()
			assert_int(_controls._stick_index).is_equal(-1)
		else:
			assert_int(_controls._stick_index).override_failure_message(str(probe)).is_equal(
				touch_index
			)
			assert_bool(_controls._turn_move_touches.has(touch_index)).is_false()
		_send_touch(touch_index, probe, false)
		_controls.reset_inputs()


func test_the_exact_stick_centre_starts_the_stick_at_phone_size() -> void:
	_touch_rig(PHONE)
	_four_states()
	_refresh()
	await _settle()
	var centre := _controls.stick_center()
	assert_str(_controls._turn_move_at(centre)).is_empty()
	_send_touch(1, centre, true)
	assert_int(_controls._stick_index).is_equal(1)
	_send_drag(1, centre + Vector2(0.0, -48.0))
	assert_bool(Input.is_action_pressed("move_up")).is_true()
	_send_touch(1, centre + Vector2(0.0, -48.0), false)
	assert_str(_strip().pinned_key()).is_empty()


func test_the_d_pad_and_the_buttons_keep_their_input_at_phone_size() -> void:
	_touch_rig(PHONE)
	_four_states()
	_refresh()
	await _settle()
	var strip := _strip()
	var index := 20
	for action: String in _controls.turn_move_actions():
		index += 1
		var at := _controls.turn_move_button_center(action)
		assert_str(_controls._turn_move_at(at)).is_equal(action)
		_send_touch(index, at, true)
		assert_str(strip.pinned_key()).is_empty()
		assert_bool(_controls._turn_move_touches.has(index)).is_true()
		_send_touch(index, at, false)
		_controls.reset_inputs()
	var reached_a_button := false
	for action: String in _controls.visible_button_actions():
		if action in TouchControls.LOCAL_MENU_ACTIONS:
			continue
		index += 1
		var at := _controls.button_center(action)
		_send_touch(index, at, true)
		assert_str(strip.pinned_key()).override_failure_message(action).is_empty()
		assert_bool(get_viewport().is_input_handled()).override_failure_message(action).is_true()
		if action in TouchControls.TOGGLE_ACTIONS:
			pass
		elif not _controls._turn_move_at(at).is_empty():
			(
				assert_bool(_controls._turn_move_touches.has(index))
				. override_failure_message(action)
				. is_true()
			)
		elif (
			at.distance_to(_controls.stick_center())
			<= TouchControls.STICK_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX
		):
			assert_int(_controls._stick_index).override_failure_message(action).is_equal(index)
		else:
			(
				assert_bool(_controls._button_touches.has(index))
				. override_failure_message(action)
				. is_true()
			)
			reached_a_button = true
		_send_touch(index, at, false)
		_controls.reset_inputs()
	(
		assert_bool(reached_a_button)
		. override_failure_message("no held button took its press at 844x390; re-read the geometry")
		. is_true()
	)


# --- Callout ------------------------------------------------------------------


func test_a_new_state_calls_out_and_clears_after_the_callout_time() -> void:
	var panel := _panel()
	panel.set_process(false)
	var strip := _strip()
	strip.refresh(_player, 1000)
	assert_str(strip.callout_text()).is_empty()
	_four_states()
	strip.refresh(_player, 2000)
	assert_str(strip.callout_text()).is_not_empty()
	strip.refresh(_player, 2000 + UITokens.CALLOUT_MS - 1)
	assert_str(strip.callout_text()).is_not_empty()
	strip.refresh(_player, 2000 + UITokens.CALLOUT_MS)
	assert_str(strip.callout_text()).is_empty()


## A strip's first refresh is its baseline: states already there are not news.
func test_the_first_refresh_is_a_silent_baseline() -> void:
	_four_states()
	var strip: StatusStrip = auto_free(StatusStrip.new())
	add_child(strip)
	strip.refresh(_player, 1000)
	assert_array(strip.entry_keys()).has_size(4)
	assert_str(strip.callout_text()).is_empty()


## An open entry's detail takes the callout's place; closing it brings the callout
## back while its time lasts.
func test_an_open_entry_hides_the_callout_until_it_closes() -> void:
	_panel().set_process(false)
	var strip := _strip()
	strip.refresh(_player, 1000)
	_four_states()
	strip.refresh(_player, 1100)
	assert_str(strip.callout_text()).is_not_empty()
	strip.toggle(0)
	assert_str(strip.callout_text()).is_empty()
	assert_str(strip.detail_text(0)).is_not_empty()
	strip.toggle(0)
	assert_str(strip.callout_text()).is_not_empty()


func test_a_streak_reset_calls_out_its_verb() -> void:
	_panel().set_process(false)
	var strip := _strip()
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	strip.refresh(_player, 1000)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	strip.refresh(_player, 1100)
	_player.take_damage(5.0, "enemy:test")
	strip.refresh(_player, 1200)
	assert_str(strip.callout_text()).contains("Streak ended: strike")


# --- No overflow --------------------------------------------------------------


func test_the_worst_state_fits_at_four_viewports() -> void:
	var panel := _panel()
	panel.set_process(false)
	var strip := _strip()
	strip.refresh(_player, 1000)
	_many_states()
	strip.refresh(_player, 1100)
	assert_str(strip.more_text()).is_not_empty()
	var longest := _longest_detail_index()
	# Both worst states: the callout showing, and the longest detail open in its place.
	for case: Array in [
		[DESKTOP, false],
		[DESKTOP, true],
		[WIDE, false],
		[WIDE, true],
		[PHONE, false],
		[PHONE, true],
		[SMALL, false],
		[SMALL, true],
	]:
		var viewport: Vector2 = case[0]
		var expanded: bool = case[1]
		if (strip.pinned_key() != "") != expanded:
			strip.toggle(longest)
		panel._fit_to(viewport)
		strip.refresh(_player, 1200)
		await _settle()
		strip.refresh(_player, 1200)
		if expanded:
			assert_str(strip.detail_text(longest)).is_not_empty()
		else:
			assert_str(strip.callout_text()).is_not_empty()
		(
			assert_bool(Rect2(Vector2.ZERO, viewport).encloses(panel.panel_rect()))
			. override_failure_message("panel leaves viewport at %s" % viewport)
			. is_true()
		)
		(
			assert_float(strip.get_combined_minimum_size().y)
			. override_failure_message("strip is taller than its token")
			. is_less_equal(UITokens.STATUS_STRIP_MAX_HEIGHT)
		)
		assert_int(strip.entry_keys().size()).is_less_equal(UITokens.STATUS_MAX_ENTRIES)
		for detail: Label in strip._details:
			if detail.visible:
				assert_int(detail.get_line_count()).is_less_equal(UITokens.STATUS_DETAIL_LINES)
	panel._fit_to(PHONE)
	assert_float(panel.scale.x).is_equal_approx(1.0, 0.001)


func test_the_panel_clears_the_docked_battle_bar_expanded_and_collapsed() -> void:
	var menu: BattleActionMenu = auto_free(TestSupport.make_battle_menu(_arena, _player))
	add_child(menu)
	var panel := _panel()
	panel.set_process(false)
	var strip := _strip()
	strip.refresh(_player, 1000)
	_many_states()
	strip.refresh(_player, 1100)
	menu._fit_to(DESKTOP)
	panel._fit_to(DESKTOP)
	await _settle()
	var bar_top := (menu.get_node("Panel") as Control).get_global_rect().position.y
	assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)
	strip.toggle(_longest_detail_index())
	strip.refresh(_player, 1200)
	await _settle()
	assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)


func test_row_text_joins_name_and_tail_and_the_worst_rows_fit_unclipped() -> void:
	_many_states()
	_refresh()
	var strip := _strip()
	var entries := StatusReadout.entries(_player, StatusFeed.view_for(_player))
	for index: int in strip.entry_keys().size():
		var entry: Dictionary = entries[index]
		var expected: String = (
			entry["name"]
			if str(entry["tail"]).is_empty()
			else "%s, %s" % [entry["name"], entry["tail"]]
		)
		assert_str(strip.entry_text(index)).is_equal(expected)
	var row: Button = strip._rows[0]
	var font := row.get_theme_font("font")
	var width := UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	var longest_verb := ""
	for verb: String in VerbParams.VERB_IDS:
		if verb.length() > longest_verb.length():
			longest_verb = verb
	var worst: Array[String] = [
		"Chain open, 100 turns left",
		"Streak, %s ×999" % longest_verb,
	]
	for key: String in StatusReadout.NAMES:
		worst.append("%s, %s" % [StatusReadout.NAMES[key]["name"], "3 turns left"])
	for text: String in worst:
		var measured := (
			font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, UITokens.FONT_CAPTION).x
		)
		assert_float(measured).override_failure_message(text).is_less_equal(width)


# --- Mouse filters and look ---------------------------------------------------


func test_only_the_entry_rows_take_the_mouse_and_they_draw_no_ground() -> void:
	_four_states()
	_refresh()
	var panel := _panel()
	var rows: Array = []
	rows.assign(_strip()._rows)
	for child: Node in panel.find_children("*", "Control", true, false):
		var control := child as Control
		if rows.has(control):
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_PASS)
			assert_int(control.focus_mode).is_equal(Control.FOCUS_NONE)
			for style: String in STYLEBOXES:
				(
					assert_bool(control.get_theme_stylebox(style) is StyleBoxEmpty)
					. override_failure_message(style)
					. is_true()
				)
		else:
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)


func test_a_regen_row_draws_in_its_pool_hue_and_other_rows_in_ink() -> void:
	EffectSupport.apply_effects(_player, "skill:hp", [EffectSupport.regen("hp", 5.0, 3)])
	EffectSupport.apply_effects(_player, "skill:will", [EffectSupport.regen("will", 5.0, 3)])
	_arena.run_state.scars = 1
	_refresh()
	var strip := _strip()
	var keys := strip.entry_keys()
	TestSupport.assert_color(self, strip.entry_color(keys.find("regen:hp")), UITokens.POOL_HP, "hp")
	TestSupport.assert_color(
		self, strip.entry_color(keys.find("regen:will")), UITokens.POOL_WILL, "will"
	)
	TestSupport.assert_color(self, strip.entry_color(keys.find("scar")), UITokens.INK, "scar")


func test_exhaustion_rows_show_no_number() -> void:
	_four_states()
	_refresh()
	var strip := _strip()
	for index: int in strip.entry_keys().size():
		assert_object(_digit.search(strip.entry_text(index))).is_null()
		strip.toggle(index)
		assert_object(_digit.search(strip.detail_text(index))).is_null()


# --- Helpers ------------------------------------------------------------------


func _longest_detail_index() -> int:
	var entries := StatusReadout.shown(StatusReadout.entries(_player, StatusFeed.view_for(_player)))
	var best := 0
	for index: int in entries.size():
		if str(entries[index]["detail"]).length() > str(entries[best]["detail"]).length():
			best = index
	return best
