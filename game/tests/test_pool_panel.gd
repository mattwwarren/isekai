extends GdUnitTestSuite

# RFC 0018 H1 (#1082): the persistent pool panel, local body only. Its numbers,
# bars, red line, placement against the other local surfaces, and the over-body
# bars it replaces. Setup follows test_break_status.gd. No test here hits a model
# (D-LLM).

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	Input.action_release("move_left")
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


# --- Presence -----------------------------------------------------------------


func test_the_local_body_has_the_panel_visible_out_of_a_fight() -> void:
	var panel := _panel()
	assert_object(panel).is_not_null()
	panel._process(0.0)
	assert_bool(panel.is_visible_in_tree()).is_true()


func test_the_panel_is_visible_in_a_fight() -> void:
	TestSupport.make_combat_arena(_arena, _player)
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	var panel := _panel()
	panel._process(0.0)
	assert_bool(panel.visible).is_true()
	assert_str(panel.row_text(&"hp")).is_equal("%d/%d" % [_player.hp, _player.hp_max])


func test_no_panel_on_enemy_npc_or_a_remote_mirror() -> void:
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
	assert_object(client_own.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_LAYER)).is_not_null()


# --- Numbers, bars and hues ---------------------------------------------------


func test_each_pool_shows_a_label_a_bar_in_its_hue_and_integers() -> void:
	# A headless viewport is 64x64, so fit at the 1152x648 reference size first.
	_panel()._fit_to(Vector2(1152.0, 648.0))
	_player.hp_max = 100.0
	_player.hp = 64.0
	_player.will_max = 80.0
	_player.will = 30.0
	TestSupport.set_pools(_player, 120.0, 55.0)
	var panel := _panel()
	panel._process(0.0)

	assert_float(panel.panel_rect().size.x).is_equal_approx(UITokens.PANEL_POOLS.x, 1.0)
	assert_str(panel.row_label(&"hp")).is_equal("HP")
	assert_str(panel.row_label(&"will")).is_equal("Will")
	assert_str(panel.row_label(&"mana")).is_equal("Mana")
	assert_str(panel.row_label(&"body")).is_equal("Body")
	assert_str(panel.row_text(&"hp")).is_equal("64/100")
	assert_str(panel.row_text(&"will")).is_equal("30/80")
	assert_str(panel.row_text(&"mana")).is_equal("55/100")
	assert_str(panel.row_text(&"body")).is_equal("120/150")

	assert_bool(panel.bar_fill_color(&"hp").is_equal_approx(UITokens.POOL_HP)).is_true()
	assert_bool(panel.bar_track_color(&"hp").is_equal_approx(UITokens.POOL_HP_TRACK)).is_true()
	assert_bool(panel.bar_fill_color(&"will").is_equal_approx(UITokens.POOL_WILL)).is_true()
	assert_bool(panel.bar_fill_color(&"mana").is_equal_approx(UITokens.POOL_MANA)).is_true()
	assert_bool(panel.bar_fill_color(&"body").is_equal_approx(UITokens.POOL_BODY)).is_true()

	assert_float(panel.bar_value(&"hp")).is_equal_approx(0.64, 0.001)
	assert_float(panel.bar_value(&"will")).is_equal_approx(0.375, 0.001)
	assert_float(panel.bar_value(&"mana")).is_equal_approx(0.55, 0.001)
	assert_float(panel.bar_value(&"body")).is_equal_approx(0.8, 0.001)


func test_the_panel_updates_on_the_frame_the_pool_changes() -> void:
	var panel := _panel()
	panel._process(0.0)
	await await_idle_frame()

	_player.hp = 10.0
	await await_idle_frame()
	assert_str(panel.row_text(&"hp")).is_equal("10/100")
	assert_float(panel.bar_value(&"hp")).is_equal_approx(0.1, 0.001)

	_player.mana_component.spend(40.0)
	await await_idle_frame()
	assert_str(panel.row_text(&"mana")).is_equal("60/100")

	_player.body_component.spend(20.0)
	await await_idle_frame()
	assert_str(panel.row_text(&"body")).is_equal("130/150")

	_player.will = 5.0
	await await_idle_frame()
	assert_str(panel.row_text(&"will")).is_equal("5/100")


# --- Below zero ---------------------------------------------------------------


func test_mana_below_zero_shows_deficit_and_a_named_line() -> void:
	var panel := _panel()
	panel._process(0.0)
	await await_idle_frame()
	var before := panel.panel_rect().size.y
	_player.mana_component.spend(130.0)
	panel._process(0.0)
	# Label minimum heights settle on the next idle frame, as they do in play.
	await await_idle_frame()
	assert_str(panel.row_text(&"mana")).is_equal("-30/100")
	assert_bool(panel.red_line_visible(&"mana")).is_true()
	assert_str(panel.red_line_text(&"mana")).is_equal(
		"Mana is in the red: 30 below empty. Verbs can fail."
	)
	assert_float(panel.bar_value(&"mana")).is_equal_approx(0.0, 0.001)
	(
		assert_float(panel.panel_rect().size.y)
		. override_failure_message("the red line is clipped: panel did not grow")
		. is_greater(before)
	)


func test_body_below_zero_shows_deficit_and_a_named_line() -> void:
	var body_max := _player.body_component.body_params.max_body
	_player.body_component.spend(body_max + 25.0)
	var panel := _panel()
	panel._process(0.0)
	assert_str(panel.row_text(&"body")).is_equal("-25/%d" % int(body_max))
	assert_bool(panel.red_line_visible(&"body")).is_true()
	assert_str(panel.red_line_text(&"body")).contains("Body is in the red: 25 below empty.")


func test_the_red_line_clears_when_the_pool_recovers() -> void:
	_player.mana_component.spend(130.0)
	var panel := _panel()
	panel._process(0.0)
	assert_bool(panel.red_line_visible(&"mana")).is_true()

	_player.mana_component.refund(200.0)
	panel._process(0.0)
	assert_bool(panel.red_line_visible(&"mana")).is_false()
	assert_str(panel.row_text(&"mana")).is_equal("100/100")


func test_hp_and_will_at_zero_show_zero_and_no_red_line() -> void:
	_player.hp = 0.0
	_player.will = 0.0
	var panel := _panel()
	panel._process(0.0)
	assert_str(panel.row_text(&"hp")).is_equal("0/100")
	assert_str(panel.row_text(&"will")).is_equal("0/100")
	assert_bool(panel.red_line_visible(&"hp")).is_false()
	assert_bool(panel.red_line_visible(&"will")).is_false()


# --- Over-body bars ----------------------------------------------------------


func test_the_over_body_bars_are_hidden_on_the_local_body_only() -> void:
	var bars := ["BodyBar", "HpBarGhost", "HpBar", "WillBar", "ManaBar"]
	_player._update_bars()
	for bar_name: String in bars:
		var bar := _player.get_node(bar_name) as Control
		assert_bool(bar.visible).override_failure_message(bar_name).is_false()
	# The values keep tracking the pool: the nodes are hidden, not freed.
	assert_float((_player.get_node("HpBar") as ProgressBar).value).is_equal_approx(
		_player.hp_percent() / 100.0, 0.01
	)

	var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(enemy, true)
	for bar_name: String in bars:
		assert_bool((enemy.get_node(bar_name) as Control).visible).is_true()


# --- Input and placement ------------------------------------------------------


## The status strip's entry rows, "+N more" and summary lines (RFC 0018 H2) pass the mouse so a
## hover or a click can open something, and its list stops it; every other control under the
## panel still ignores the mouse and touch.
func test_the_panel_ignores_the_mouse_and_touch() -> void:
	# The skill row (RFC 0018 H3) is the one mouse-taking node: it stops the pointer, and its own
	# children still ignore it, so the row's hit test is the only one.
	var panel := _panel()
	assert_int(panel.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
	var row := panel.skill_row()
	assert_object(row).is_not_null()
	assert_int(row.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
	var strip := panel.status_strip()
	var passes: Array = []
	passes.assign(strip._rows)
	passes.append(strip._more)
	passes.append(strip._summary)
	assert_int(strip._rows.size()).is_equal(UITokens.STATUS_MAX_ENTRIES)
	var list := strip.list()
	assert_object(list).is_not_null()
	for child: Node in panel.find_children("*", "Control", true, false):
		if child == row:
			continue
		var expected := Control.MOUSE_FILTER_IGNORE
		if passes.has(child):
			expected = Control.MOUSE_FILTER_PASS
		elif child == list:
			expected = Control.MOUSE_FILTER_STOP
		assert_int((child as Control).mouse_filter).is_equal(expected)


func test_the_panel_fits_against_the_skill_row_design_height() -> void:
	# The fit reserves the row's fixed height, so the scale holds as skills come and go.
	var panel := _panel()
	panel._fit_to(Vector2(1152.0, 648.0))
	var at_reference := panel.scale.x
	panel._fit_to(Vector2(2640.0, 1080.0))
	assert_float(panel.scale.x).is_equal_approx(2.0, 0.001)
	panel._fit_to(Vector2(1152.0, 648.0))
	assert_float(panel.scale.x).is_equal_approx(at_reference, 0.001)
	assert_float(panel.skill_row().custom_minimum_size.y).is_equal_approx(
		SkillRow.design_height(), 0.001
	)


func test_the_panel_scales_with_the_viewport_through_ui_scale() -> void:
	var panel := _panel()
	panel._fit_to(Vector2(1152.0, 648.0))
	assert_float(panel.scale.x).is_equal_approx(1.0, 0.001)
	assert_vector(panel.panel_rect().position).is_equal_approx(
		Vector2(UITokens.SPACE_4, UITokens.SPACE_4), Vector2(0.5, 0.5)
	)
	panel._fit_to(Vector2(2640.0, 1080.0))
	assert_float(panel.scale.x).is_equal_approx(2.0, 0.001)
	panel._fit_to(Vector2(844.0, 390.0))
	assert_float(panel.scale.x).is_equal_approx(1.0, 0.001)
	for viewport: Vector2 in [Vector2(1152, 648), Vector2(2640, 1080), Vector2(844, 390)]:
		panel._fit_to(viewport)
		var rect := panel.panel_rect()
		(
			assert_bool(Rect2(Vector2.ZERO, viewport).encloses(rect))
			. override_failure_message("panel leaves viewport at %s" % viewport)
			. is_true()
		)


func test_the_panel_is_clear_of_the_touch_surface_and_the_battle_bar() -> void:
	var touch: TouchControls = auto_free(TouchControls.new())
	touch.name = "TouchControls"
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	_player.add_child(layer)
	layer.add_child(touch)
	touch.player = _player
	var panel := _panel()
	for viewport: Vector2 in [Vector2(1152, 648), Vector2(2640, 1080)]:
		touch.size = viewport
		panel._fit_to(viewport)
		var rect := panel.panel_rect()
		var stick: Vector2 = touch.stick_center()
		var stick_r := (
			TouchControls.TURN_MOVE_BUTTON_OFFSET_PX
			+ TouchControls.TURN_MOVE_BUTTON_RADIUS_PX
			+ 12.0
		)
		(
			assert_bool(StatusSupport.circle_misses_rect(stick, stick_r, rect))
			. override_failure_message("stick overlaps panel at %s" % viewport)
			. is_true()
		)
		touch.player = _player
		for action: String in touch.visible_button_actions():
			(
				assert_bool(
					StatusSupport.circle_misses_rect(
						touch.button_center(action), TouchControls.BUTTON_RADIUS_PX, rect
					)
				)
				. override_failure_message("%s overlaps panel at %s" % [action, viewport])
				. is_true()
			)
		(
			assert_float(rect.end.x)
			. override_failure_message("panel reaches the centred turn strip at %s" % viewport)
			. is_less_equal(0.30 * viewport.x)
		)


func test_the_panel_is_attached_under_the_other_local_surfaces() -> void:
	var names: Array[String] = []
	for child: Node in _player.get_children():
		names.append(child.name)
	var panel_index := names.find(PlayerLocalSurfaces.POOL_PANEL_LAYER)
	assert_int(panel_index).is_greater_equal(0)
	for later: String in [
		"BattleActionLayer",
		"TurnStripLayer",
		"BreakStatusLayer",
		"DownedPanelLayer",
		"GameOverLayer"
	]:
		var index := names.find(later)
		if index >= 0:
			(
				assert_int(panel_index)
				. override_failure_message(
					"%s draws under %s" % [PlayerLocalSurfaces.POOL_PANEL_LAYER, later]
				)
				. is_less(index)
			)


func test_the_panel_clears_the_safe_area_when_touch_controls_exist() -> void:
	var touch: TouchControls = auto_free(TouchControls.new())
	touch.name = "TouchControls"
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	_player.add_child(layer)
	layer.add_child(touch)
	touch.player = _player
	touch._safe_insets = Vector4(40.0, 24.0, 0.0, 0.0)
	var panel := _panel()
	panel._fit_to(Vector2(1152.0, 648.0))
	panel._process(0.0)
	assert_float(panel.position.x).is_greater_equal(40.0 + UITokens.SPACE_4)
	assert_float(panel.position.y).is_greater_equal(24.0 + UITokens.SPACE_4)


func test_the_panel_is_clear_of_the_docked_battle_bar() -> void:
	var menu: BattleActionMenu = auto_free(TestSupport.make_battle_menu(_arena, _player))
	add_child(menu)
	var panel := _panel()
	for viewport: Vector2 in [Vector2(1152, 648), Vector2(2640, 1080)]:
		menu._fit_to(viewport)
		panel._fit_to(viewport)
		var docked := menu.get_node("Panel") as Control
		var bar_top := docked.get_global_rect().position.y
		(
			assert_float(panel.panel_rect().end.y)
			. override_failure_message("panel reaches the battle bar at %s" % viewport)
			. is_less_equal(bar_top)
		)


# --- The refusal flash (RFC 0018 H4) ------------------------------------------


## The component arms the refusal flash in its `_process`, and the flash lasts
## `mana_gate_flash_ms` of wall clock, which a loaded host spends inside a frame or
## two. A case runs that step itself, asserts the refusal started the flash, then
## holds its deadline open while the panel repaints.
func _arm_refusal_flash() -> void:
	_player.hit_feedback_component._process(0.0)


func _hold_refusal_flash_open() -> void:
	_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() + 60_000


## A refused social verb flashes the row of the pool that was short, in that
## pool's hue, and no other row. The local body's over-body bars are hidden, so
## this row is the only place its own refusal can show.
func test_a_mana_short_refusal_lights_only_the_mana_row() -> void:
	var fight := TestSupport.make_combat_arena(_arena, _player)
	auto_free(fight["enemy"])
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	(
		assert_bool(TestSupport.pin_failed_red_roll(_arena, _player, 5000, ManaComponent.POOL))
		. is_true()
	)
	_player.body_component.current = 150.0
	var event: Dictionary = _player.verb_controller.resolve(
		"persuade", {"target": fight["enemy"], "infusion": "heat"}
	)
	assert_str(event["outcome"]).is_equal("fail")
	_arm_refusal_flash()
	assert_bool(_player.hit_feedback_component.is_pool_flashing("mana")).is_true()
	_hold_refusal_flash_open()
	await StatusSupport.settle(self)

	var panel := _panel()
	TestSupport.assert_color(
		self, panel.bar_track_color(&"mana"), UITokens.POOL_MANA, "the short mana row lights"
	)
	for id: StringName in [&"hp", &"will", &"body"]:
		TestSupport.assert_color(
			self, panel.bar_track_color(id), PoolReadout.track(id), "%s does not flash" % id
		)

	_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
	await StatusSupport.settle(self)
	for id: StringName in PoolReadout.POOLS:
		TestSupport.assert_color(
			self, panel.bar_track_color(id), PoolReadout.track(id), "%s is back to its track" % id
		)


func test_a_body_short_refusal_lights_only_the_body_row() -> void:
	var fight := TestSupport.make_combat_arena(_arena, _player)
	auto_free(fight["enemy"])
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": fight["enemy"]})
	assert_str(event["outcome"]).is_equal("fail")
	_arm_refusal_flash()
	assert_bool(_player.hit_feedback_component.is_pool_flashing("body")).is_true()
	_hold_refusal_flash_open()
	await StatusSupport.settle(self)

	var panel := _panel()
	TestSupport.assert_color(
		self, panel.bar_track_color(&"body"), UITokens.POOL_BODY, "the short body row lights"
	)
	for id: StringName in [&"hp", &"will", &"mana"]:
		TestSupport.assert_color(
			self, panel.bar_track_color(id), PoolReadout.track(id), "%s does not flash" % id
		)

	_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
	await StatusSupport.settle(self)
	for id: StringName in PoolReadout.POOLS:
		TestSupport.assert_color(
			self, panel.bar_track_color(id), PoolReadout.track(id), "%s is back to its track" % id
		)


# --- The phone top row (#1192) -------------------------------------------------


## Without touch controls the column is unmoved at 1152x648: its box at (16, 16), 224 wide, and
## its children in the column's order, HP, Will, Mana, Body, the skill row, the strip.
func test_1152x648_without_touch_controls_is_unmoved() -> void:
	var panel := _panel()
	panel._fit_to(Vector2(1152.0, 648.0))
	assert_object(panel.get_node_or_null("TopRow")).is_null()
	assert_vector(panel.panel_rect().position).is_equal_approx(
		Vector2(16.0, 16.0), Vector2(0.01, 0.01)
	)
	assert_float(panel.panel_rect().size.x).is_equal_approx(224.0, 0.01)
	var stack := panel._stack
	assert_object(stack.get_child(0)).is_same(panel._rows[&"hp"]["column"])
	assert_object(stack.get_child(1)).is_same(panel._rows[&"will"]["column"])
	assert_object(stack.get_child(2)).is_same(panel._rows[&"mana"]["column"])
	assert_object(stack.get_child(3)).is_same(panel._rows[&"body"]["column"])
	assert_object(stack.get_child(4)).is_same(panel.skill_row())
	assert_object(stack.get_child(5)).is_same(panel.status_strip())


## A touch rig at 844x390 takes the top row; widening the viewport puts every node back in the
## column, in its order. The reparent round trip keeps the pools and the strip whole.
func test_the_panel_leaves_row_mode_when_the_viewport_widens() -> void:
	var panel := _panel()
	StatusSupport.touch_rig(_player, panel, StatusSupport.PHONE, true)
	assert_bool(panel.get_node("TopRow").visible).is_true()
	assert_object(panel.status_strip().get_parent()).is_same(panel.get_node("StatePanel"))
	panel._fit_to(Vector2(1152.0, 648.0))
	assert_object(panel.get_node_or_null("TopRow")).is_null()
	var stack := panel._stack
	assert_object(stack.get_child(0)).is_same(panel._rows[&"hp"]["column"])
	assert_object(stack.get_child(4)).is_same(panel.skill_row())
	assert_object(stack.get_child(5)).is_same(panel.status_strip())
	assert_float(panel.scale.x).is_equal(PoolPanel._scale_for(Vector2(1152.0, 648.0)))


## The per-frame path, which has no `_fit_to`: the touch node going away at a height under 288
## must bring the column back at its own height scale, not at the row's 1.0.
func test_the_panel_leaves_row_mode_on_the_frame_the_touch_controls_go() -> void:
	var panel := _panel()
	var viewport := Vector2(576.0, 260.0)
	StatusSupport.touch_rig(_player, panel, viewport, true)
	assert_bool(panel.get_node("TopRow").visible).is_true()
	assert_float(PoolPanel._scale_for(viewport)).is_less(1.0)
	_player.get_node("TouchControlsLayer").queue_free()
	await StatusSupport.settle(self)
	panel._process(0.0)
	assert_object(panel.get_node_or_null("TopRow")).is_null()
	assert_float(panel.scale.x).is_equal_approx(PoolPanel._scale_for(viewport), 0.0001)
	assert_object(panel._stack.get_child(4)).is_same(panel.skill_row())
