extends GdUnitTestSuite

# RFC 0018 H2 (#1085): the status strip, a row of the H1 pool panel on the local
# body only (D-SELF). Entries, expansion by hover and key, "+N more" and the summary
# line, the callout, and the strip's three forms against the room the panel measures
# (R-FIT, R7, R9): the panel never scales to fit, and the strip compacts instead.
# The touch cases are in test_status_touch.gd and the open list's are in
# test_status_list.gd. Setup follows test_pool_panel.gd. No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
const SMALL := StatusSupport.SMALL
## The pool block's measured height with no red line (4 rows x 18 + 3 x 4 + 16), read off the
## live rows by the Room case. A font change that moves it fails there first.
const POOL_BLOCK_NO_RED := 100.0
const STYLEBOXES := ["normal", "hover", "pressed", "focus", "disabled"]
## #1169: the bar is 108 px tall now, not 302. At 454 px of height its top is at 326, the same
## bar top the old fixed bar gave at 1152x648, so the strip is squeezed to the same summary room.
const SUMMARY_VIEWPORT := Vector2(1152.0, 454.0)

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback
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
	# A headless viewport is 64x64, so the full form is set explicitly, and the suite steps
	# the strip's clock itself.
	_panel().set_process(false)
	_panel()._fit_to(DESKTOP)


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _strip() -> StatusStrip:
	return _panel().status_strip()


## Refreshes the strip at `now_ms`, then lets the panel hand it the room (the panel's own
## `_process` does both every frame).
func _sync(now_ms := 1000) -> void:
	_strip().refresh(_player, now_ms)
	_panel()._apply_room()


## Runs a refresh past the callout's time, so a case that is not about the callout sees the
## rows (a compact strip's callout takes their place) and the plain summary text.
func _quiet() -> void:
	_sync(1000)
	_sync(1000 + UITokens.CALLOUT_MS + 1)


## Fits the panel to `viewport` with H3's three-skill row granted, and settles.
func _fit(viewport: Vector2) -> void:
	_grant_three()
	_panel()._fit_to(viewport)
	_sync()
	await StatusSupport.settle(self)
	_sync()


func _grant_three() -> void:
	if SkillLedger.skills_for(_player.actor_id).size() >= 3:
		return
	LedgerSupport.grant_many(self, _player.actor_id, 3)
	var fireable := ArmedHand.fireable(_player, SkillLedger.skills_for(_player.actor_id))
	assert_int(fireable.size()).is_equal(3)


func _four_states() -> void:
	_player.exhaustion_component.current = 85.0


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
	await _fit(DESKTOP)
	var panel := _panel()
	var base := panel.panel_rect().size.y
	assert_bool(_strip().visible).is_false()
	_four_states()
	_sync(1100)
	await StatusSupport.settle(self)
	assert_float(panel.panel_rect().size.y).is_greater(base)
	_player.exhaustion_component.current = 0.0
	_sync(9000)
	await StatusSupport.settle(self)
	assert_bool(_strip().visible).is_false()
	assert_float(panel.panel_rect().size.y).is_equal_approx(base, 0.5)


func test_entries_show_their_row_text_and_no_detail_until_expanded() -> void:
	_player.stat_modifiers = []
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 2)
	_sync()
	var strip := _strip()
	assert_array(strip.entry_keys()).is_equal(["rider:heat"])
	assert_str(strip.entry_text(0)).is_equal("Heat, 2 turns left")
	assert_str(strip.detail_text(0)).is_empty()


func test_the_strip_is_visible_whenever_a_state_is_active_in_every_form() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE, PHONE, SMALL]:
		await _fit(viewport)
		for count: int in [1, 4, 10]:
			_player.stat_modifiers = []
			_player.exhaustion_component.current = 0.0
			_arena.run_state.scars = 0
			if count == 1:
				_arena.run_state.scars = 1
			elif count == 4:
				_four_states()
			else:
				StatusSupport.many_states(self, _player)
			_sync()
			(
				assert_bool(_strip().visible)
				. override_failure_message("hidden with %d states at %s" % [count, viewport])
				. is_true()
			)


# --- Expansion ----------------------------------------------------------------


func test_hover_shows_and_hides_an_entrys_detail() -> void:
	_four_states()
	_sync()
	var strip := _strip()
	strip._rows[1].mouse_entered.emit()
	assert_str(strip.detail_text(1)).is_not_empty()
	assert_str(strip.detail_text(0)).is_empty()
	strip._rows[1].mouse_exited.emit()
	assert_str(strip.detail_text(1)).is_empty()


func test_the_status_key_cycles_the_open_entry_then_collapses() -> void:
	var strip := _strip()
	_sync()
	TestSupport.press(self, KEY_V)
	TestSupport.release(self, KEY_V)
	assert_str(strip.pinned_key()).is_empty()
	_four_states()
	_sync()
	var keys := strip.entry_keys()
	for index: int in keys.size():
		TestSupport.press(self, KEY_V)
		TestSupport.release(self, KEY_V)
		assert_str(strip.pinned_key()).is_equal(keys[index])
		assert_str(strip.detail_text(index)).is_not_empty()
	TestSupport.press(self, KEY_V)
	TestSupport.release(self, KEY_V)
	assert_str(strip.pinned_key()).is_empty()


func test_after_the_last_shown_entry_the_key_opens_the_list_then_collapses() -> void:
	StatusSupport.many_states(self, _player)
	_sync()
	var strip := _strip()
	assert_str(strip.more_text()).is_equal("+6 more")
	for index: int in strip.entry_keys().size():
		strip.cycle()
		assert_str(strip.pinned_key()).is_equal(strip.entry_keys()[index])
	strip.cycle()
	assert_str(strip.pinned_key()).is_equal(StatusStrip.MORE_KEY)
	assert_bool(strip.list().is_open()).is_true()
	strip.cycle()
	assert_str(strip.pinned_key()).is_empty()
	assert_bool(strip.list().is_open()).is_false()


func test_only_one_entry_is_open_at_a_time() -> void:
	_four_states()
	_sync()
	var strip := _strip()
	strip.toggle(0)
	strip._rows[2].mouse_entered.emit()
	var open := 0
	for index: int in strip.entry_keys().size():
		if not strip.detail_text(index).is_empty():
			open += 1
	assert_int(open).is_equal(1)


func test_the_list_counts_as_the_open_thing() -> void:
	StatusSupport.many_states(self, _player)
	_sync()
	var strip := _strip()
	strip.toggle(0)
	assert_str(strip.detail_text(0)).is_not_empty()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_bool(strip.list().is_open()).is_true()
	assert_str(strip.detail_text(0)).is_empty()
	strip.toggle(1)
	assert_bool(strip.list().is_open()).is_false()
	assert_str(strip.detail_text(1)).is_not_empty()
	# Opening the list drops the inline detail for good: closing it brings nothing back, and a
	# hover that lands on a row under the open list is not remembered either.
	strip.activate(StatusStrip.TARGET_MORE)
	strip._rows[2].mouse_entered.emit()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_str(strip.detail_text(1)).is_empty()
	assert_str(strip.detail_text(2)).is_empty()
	assert_str(strip.pinned_key()).is_empty()


func test_more_and_the_summary_line_are_the_click_targets_and_a_second_press_closes() -> void:
	StatusSupport.many_states(self, _player)
	_sync()
	var strip := _strip()
	assert_int(strip.form()).is_equal(StatusStrip.FORM_FULL)
	strip._more.pressed.emit()
	assert_bool(strip.list().is_open()).is_true()
	strip._more.pressed.emit()
	assert_bool(strip.list().is_open()).is_false()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_bool(strip.list().is_open()).is_true()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_bool(strip.list().is_open()).is_false()
	# The summary form's one line is the same control.
	await _fit(PHONE)
	strip.set_room(30.0)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	strip._summary.pressed.emit()
	assert_bool(strip.list().is_open()).is_true()
	strip._summary.pressed.emit()
	assert_bool(strip.list().is_open()).is_false()


func test_swallows_press_covers_the_more_line_the_summary_line_and_the_list() -> void:
	StatusSupport.many_states(self, _player)
	_sync()
	var strip := _strip()
	var row := _panel().skill_row()
	# A keyboard-bound strike is never swallowed, and nothing is held yet.
	Input.action_press("strike")
	assert_bool(StatusStrip.swallows_press(&"strike", strip._more)).is_false()
	Input.action_release("strike")
	assert_bool(StatusStrip.swallows_press(&"strike", strip._more)).is_false()
	# A headless run has no pointer: the held half is a parsed press of the bound button.
	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = true
	Input.parse_input_event(button)
	Input.flush_buffered_events()
	assert_bool(StatusStrip.swallows_press(&"strike", strip._more)).is_true()
	assert_bool(StatusStrip.swallows_press(&"strike", strip._summary)).is_true()
	assert_bool(StatusStrip.swallows_press(&"strike", strip.list())).is_true()
	assert_bool(StatusStrip.swallows_press(&"strike", strip._rows[0])).is_false()
	assert_bool(StatusStrip.swallows_press(&"strike", row)).is_false()
	assert_bool(StatusStrip.swallows_press(&"strike", null)).is_false()
	button.pressed = false
	Input.parse_input_event(button)
	Input.flush_buffered_events()
	assert_bool(StatusStrip.swallows_press(&"strike", strip._more)).is_false()


# --- Room (R-FIT, R9) -----------------------------------------------------------


func _live_block() -> float:
	var total := UITokens.SPACE_2 * 2.0 + UITokens.SPACE_1 * (PoolReadout.POOLS.size() - 1)
	for id: StringName in PoolReadout.POOLS:
		total += (_panel()._rows[id]["column"] as Control).get_combined_minimum_size().y
	return total


func test_the_pool_block_is_measured_from_the_live_rows() -> void:
	await _fit(DESKTOP)
	var panel := _panel()
	assert_float(panel.pool_block_height()).is_equal_approx(POOL_BLOCK_NO_RED, 1.0)
	assert_float(panel.pool_block_height()).is_equal_approx(_live_block(), 2.0)
	# The skill row's real top: the bottom margin sits after the whole stack, not above the row.
	var top := (panel.skill_row().get_global_rect().position.y - panel.position.y) / panel.scale.x
	assert_float(PoolPanel.lower_top(panel.pool_block_height())).is_equal_approx(top, 1.0)
	var gap := panel.pool_block_height() - PoolPanel.lower_top(panel.pool_block_height())
	assert_float(gap).is_equal_approx(UITokens.SPACE_2 - UITokens.SPACE_1, 0.001)


func test_the_room_numbers_come_from_the_live_block_at_four_viewports() -> void:
	var cases := {
		DESKTOP: [1.0, 376.0, 536.0],
		WIDE: [2.0, 268.0, 428.0],
		PHONE: [1.0, 118.0, 278.0],
		SMALL: [1.0, 88.0, 248.0]
	}
	for viewport: Vector2 in cases:
		await _fit(viewport)
		var panel := _panel()
		var block := panel.pool_block_height()
		var scale: float = cases[viewport][0]
		var room := PoolPanel.strip_room(viewport, block)
		assert_float(panel.scale.x).is_equal_approx(scale, 0.001)
		assert_float(room).override_failure_message(str(viewport)).is_equal_approx(
			cases[viewport][1], 1.0
		)
		assert_float(PoolPanel.list_room(viewport, block)).is_equal_approx(cases[viewport][2], 1.0)
		var expected := (
			(viewport.y - UITokens.SPACE_4 * scale) / scale
			- block
			- UITokens.SPACE_1
			- SkillRow.design_height()
		)
		assert_float(room).is_equal_approx(expected, 0.001)
		assert_float(room).is_equal_approx(
			PoolPanel.list_room(viewport, block) - UITokens.SPACE_2 - SkillRow.design_height(),
			0.001
		)
		assert_float(_strip()._room).is_equal_approx(room, 0.001)


func test_a_negative_inset_never_widens_the_room() -> void:
	await _fit(PHONE)
	var block := _panel().pool_block_height()
	var bare := PoolPanel.strip_room(PHONE, block)
	var negative := Vector4(-30.0, -30.0, -30.0, -30.0)
	assert_float(PoolPanel.strip_room(PHONE, block, negative)).is_equal_approx(bare, 0.001)
	assert_float(PoolPanel.list_room(PHONE, block, negative)).is_equal_approx(
		PoolPanel.list_room(PHONE, block), 0.001
	)


func test_the_room_waits_for_a_fit_and_an_equal_room_does_not_relayout() -> void:
	await _fit(PHONE)
	StatusSupport.six_states(_player)
	_quiet()
	var panel := _panel()
	var strip := _strip()
	var room := strip._room
	panel._fit_size = Vector2.ZERO
	panel._apply_room()
	assert_float(strip._room).is_equal(room)
	panel._fit_size = PHONE
	# An equal room is a no-op: a poked layout is left as it was, not rebuilt.
	strip._shown = []
	strip.set_room(strip._room)
	assert_array(strip._shown).is_empty()
	strip.set_room(strip._room + 30.0)
	assert_array(strip._shown).is_not_empty()


func test_an_entry_that_vanishes_is_newest_when_it_returns() -> void:
	_arena.run_state.scars = 1
	_sync(1000)
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	_sync(1100)
	var strip := _strip()
	var ids := StatusReadout.urgent(strip._all, strip._seen).map(
		func(e: Dictionary) -> Variant: return e["id"]
	)
	assert_array(ids).is_equal(["streak:strike", "scar"])
	_arena.run_state.scars = 0
	_sync(1200)
	_arena.run_state.scars = 1
	_sync(1300)
	ids = StatusReadout.urgent(strip._all, strip._seen).map(
		func(e: Dictionary) -> Variant: return e["id"]
	)
	assert_array(ids).is_equal(["scar", "streak:strike"])


func test_the_safe_inset_is_in_the_room() -> void:
	var touch: TouchControls = auto_free(TouchControls.new())
	touch.name = "TouchControls"
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	_player.add_child(layer)
	layer.add_child(touch)
	touch.player = _player
	touch._safe_insets = Vector4(40.0, 24.0, 0.0, 34.0)
	# Below the top-row floor (#1192): usable 520 is under 576, so the column layout keeps the
	# legacy room this case pins. The top row's own safe-inset geometry is in test_touch_top_row.
	await _fit(StatusSupport.NARROW)
	var panel := _panel()
	var block := panel.pool_block_height()
	var inset := Vector4(40.0, 24.0, 0.0, 34.0)
	var open := PoolPanel.strip_room(StatusSupport.NARROW, block)
	assert_float(PoolPanel.strip_room(StatusSupport.NARROW, block, inset)).is_equal_approx(
		open - 24.0 - 34.0, 0.001
	)
	assert_float(_strip()._room).is_equal_approx(open - 24.0 - 34.0, 0.001)
	assert_float(panel.panel_rect().end.y).is_less_equal(StatusSupport.NARROW.y - 34.0)


func test_a_fight_with_the_bar_docked_bounds_the_room_by_the_bars_top() -> void:
	var panel := _panel()
	await _fit(DESKTOP)
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	for viewport: Vector2 in [DESKTOP, WIDE]:
		menu._fit_to(viewport)
		panel._fit_to(viewport)
		await StatusSupport.settle(self)
		var live := (menu.get_node("Panel") as Control).get_global_rect().position.y
		assert_bool(menu.visible).is_true()
		assert_float(menu.bar_top()).is_equal_approx(live, 0.5)
		var room := PoolPanel.strip_room(viewport, panel.pool_block_height(), Vector4.ZERO, live)
		assert_float(_strip()._room).is_equal_approx(room, 0.5)
	menu._fit_to(DESKTOP)
	panel._fit_to(DESKTOP)
	await StatusSupport.settle(self)
	# #1169: the bar is shorter than the old fixed 302 px, so the strip has at least the old room.
	assert_float(_strip()._room).is_greater_equal(54.0 - 1.0)
	menu._fit_to(WIDE)
	panel._fit_to(WIDE)
	await StatusSupport.settle(self)
	assert_float(_strip()._room).is_greater_equal(107.0 - 1.0)
	# Touch controls hide the bar, so it bounds nothing there.
	menu.touch_controls_active = true
	menu._process(0.0)
	assert_bool(menu.visible).is_false()
	panel._fit_to(DESKTOP)
	assert_float(_strip()._room).is_equal_approx(376.0, 1.0)


# --- Forms (R-FIT, R7, R9) ------------------------------------------------------


func test_the_full_form_shows_four_rows_at_1152x648_and_2640x1080() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE]:
		await _fit(viewport)
		StatusSupport.many_states(self, _player)
		_sync()
		await StatusSupport.settle(self)
		var panel := _panel()
		var strip := _strip()
		assert_float(panel.scale.x).is_equal_approx(2.0 if viewport == WIDE else 1.0, 0.001)
		assert_int(strip.form()).is_equal(StatusStrip.FORM_FULL)
		assert_int(strip.entry_keys().size()).is_equal(4)
		assert_str(strip.more_text()).is_equal("+6 more")
		for index: int in 4:
			assert_float(strip.entry_rect(index).size.y).is_equal_approx(
				UITokens.STATUS_ROW_HEIGHT * panel.scale.x, 0.5
			)
		assert_float(strip.get_combined_minimum_size().y).is_less_equal(
			UITokens.STATUS_STRIP_MAX_HEIGHT
		)
		_player.stat_modifiers = []
		_arena.run_state.scars = 0
		_player.exhaustion_component.current = 0.0


func test_the_compact_form_at_844x390_shows_single_line_entries_and_a_more_line() -> void:
	await _fit(PHONE)
	StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	var panel := _panel()
	var strip := _strip()
	var shown: int = StatusReadout.fit(6, strip._room)["shown"]
	assert_float(panel.scale.x).is_equal_approx(1.0, 0.001)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	assert_int(strip.entry_keys().size()).is_equal(shown)
	assert_int(shown).is_equal(3)
	for index: int in shown:
		assert_str(strip.entry_text(index)).not_contains("\n")
		assert_float(strip.entry_rect(index).size.y).is_equal_approx(
			UITokens.STATUS_COMPACT_ROW_HEIGHT, 0.5
		)
	assert_str(strip.more_text()).is_equal("+%d more" % (6 - shown))
	assert_str(strip.more_text()).is_equal("+3 more")
	(
		assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(panel.panel_rect()))
		. override_failure_message("panel leaves the viewport: %s" % panel.panel_rect())
		. is_true()
	)
	assert_float(strip.get_combined_minimum_size().y).is_less_equal(strip._room)


func test_the_compact_form_at_640x360_shows_two_entries() -> void:
	await _fit(SMALL)
	StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	var strip := _strip()
	assert_float(_panel().scale.x).is_equal_approx(1.0, 0.001)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	assert_int(strip.entry_keys().size()).is_equal(2)
	assert_str(strip.more_text()).is_equal("+4 more")
	assert_bool(Rect2(Vector2.ZERO, SMALL).encloses(_panel().panel_rect())).is_true()


func test_a_room_that_holds_every_entry_shows_no_more_line() -> void:
	await _fit(PHONE)
	_four_states()
	_quiet()
	await StatusSupport.settle(self)
	var strip := _strip()
	assert_int(strip.entry_keys().size()).is_equal(4)
	assert_str(strip.more_text()).is_empty()
	await _fit(SMALL)
	_player.exhaustion_component.current = 45.0
	_quiet()
	await StatusSupport.settle(self)
	assert_int(strip.entry_keys().size()).is_equal(2)
	_player.exhaustion_component.current = 65.0
	_quiet()
	await StatusSupport.settle(self)
	assert_int(strip.entry_keys().size()).is_equal(3)
	assert_str(strip.more_text()).is_empty()


func test_the_fight_at_1152x648_shows_one_summary_line_clear_of_the_bar() -> void:
	var panel := _panel()
	await _fit(DESKTOP)
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(SUMMARY_VIEWPORT)
	panel._fit_to(SUMMARY_VIEWPORT)
	StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	var strip := _strip()
	var bar_top := (menu.get_node("Panel") as Control).get_global_rect().position.y
	assert_float(strip._room).is_less(
		StatusReadout.COMPACT_MIN_LINES * UITokens.STATUS_COMPACT_UNIT_PX
	)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	assert_bool(strip._summary.visible).is_true()
	assert_str(strip._summary.text).is_equal("Heat, +5 more")
	for row: Button in strip._rows:
		assert_bool(row.visible).is_false()
	assert_bool(strip._more.visible).is_false()
	assert_float(strip._summary.size.y).is_between(
		UITokens.STATUS_CAPTION_LINE_PX, UITokens.STATUS_COMPACT_ROW_HEIGHT
	)
	assert_float(strip.get_combined_minimum_size().y).is_less_equal(strip._room)
	assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)
	# One entry only fits as a compact entry, not a summary.
	_player.exhaustion_component.current = 0.0
	_player.stat_modifiers = []
	_quiet()
	await StatusSupport.settle(self)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	assert_int(strip.entry_keys().size()).is_equal(1)


func test_the_summary_line_sizes_to_the_room() -> void:
	_four_states()
	_sync()
	var strip := _strip()
	for room: float in [20.0, 24.0, 40.0, 50.0]:
		strip.set_room(room)
		assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
		var expected := clampf(
			room - UITokens.SPACE_1,
			UITokens.STATUS_CAPTION_LINE_PX,
			UITokens.STATUS_COMPACT_ROW_HEIGHT
		)
		assert_float(strip._summary.custom_minimum_size.y).is_equal_approx(expected, 0.001)
		assert_int(strip._summary.get_theme_font_size("font_size")).is_equal(UITokens.FONT_CAPTION)
	strip.set_room(UITokens.STATUS_SUMMARY_MIN_ROOM_PX - 8.0)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	assert_float(strip._summary.custom_minimum_size.y).is_equal(UITokens.STATUS_CAPTION_LINE_PX)


func test_a_mana_deficit_shrinks_the_room_and_the_panel_stays_in_the_viewport() -> void:
	await _fit(PHONE)
	StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	var panel := _panel()
	var strip := _strip()
	var base_block := panel.pool_block_height()
	var base_room := strip._room
	assert_int(strip.entry_keys().size()).is_equal(3)
	# `refresh` runs the pools and the strip on the wall clock: nothing new begins, so no callout.
	_player.mana_component.spend(130.0)
	panel.refresh()
	await StatusSupport.settle(self)
	panel.refresh()
	await StatusSupport.settle(self)
	assert_bool(panel.red_line_visible(&"mana")).is_true()
	assert_float(panel.pool_block_height()).is_greater(base_block + 12.0)
	assert_float(strip._room).is_less(base_room - 12.0)
	assert_float(strip._room).is_equal_approx(
		base_room - (panel.pool_block_height() - base_block), 1.0
	)
	assert_bool(strip.form() != StatusStrip.FORM_FULL).is_true()
	assert_bool(strip.visible).is_true()
	assert_bool(strip.entry_keys().size() >= 1 or strip._summary.visible).is_true()
	assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(panel.panel_rect())).is_true()
	# A body deficit as well degrades the strip to the summary line, still inside the viewport.
	_player.body_component.spend(_player.body_component.body_params.max_body + 25.0)
	panel.refresh()
	await StatusSupport.settle(self)
	panel.refresh()
	await StatusSupport.settle(self)
	assert_bool(panel.red_line_visible(&"body")).is_true()
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	assert_bool(strip.visible).is_true()
	assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(panel.panel_rect())).is_true()
	# Clearing both restores the room and the three-entry form (one frame of lag, so it settles).
	_player.mana_component.current = 50.0
	_player.body_component.current = 50.0
	panel.refresh()
	await StatusSupport.settle(self)
	panel.refresh()
	await StatusSupport.settle(self)
	assert_float(strip._room).is_equal_approx(base_room, 1.0)
	assert_int(strip.entry_keys().size()).is_equal(3)


func test_the_panel_never_scales_to_fit_the_strip() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE, PHONE, SMALL]:
		await _fit(viewport)
		_player.stat_modifiers = []
		_arena.run_state.scars = 0
		_player.exhaustion_component.current = 0.0
		_sync()
		var bare := _panel().scale.x
		StatusSupport.many_states(self, _player)
		_sync()
		await StatusSupport.settle(self)
		assert_float(_panel().scale.x).is_equal_approx(bare, 0.0001)
		assert_float(_panel().scale.x).is_greater_equal(1.0)
		_player.stat_modifiers = []
		_arena.run_state.scars = 0
		_player.exhaustion_component.current = 0.0


func test_in_the_compact_form_a_tap_opens_the_list_and_a_hover_opens_nothing() -> void:
	await _fit(PHONE)
	StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	var strip := _strip()
	strip._rows[0].mouse_entered.emit()
	assert_str(strip.detail_text(0)).is_empty()
	assert_bool(strip.list().is_open()).is_false()
	strip.activate(0)
	assert_bool(strip.list().is_open()).is_true()


# --- Callout ------------------------------------------------------------------


func test_a_new_state_calls_out_and_clears_after_the_callout_time() -> void:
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


func test_an_open_list_hides_the_callout_until_it_closes() -> void:
	var strip := _strip()
	strip.refresh(_player, 1000)
	StatusSupport.many_states(self, _player)
	strip.refresh(_player, 1100)
	assert_str(strip.callout_text()).is_not_empty()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_str(strip.callout_text()).is_empty()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_str(strip.callout_text()).is_not_empty()


func test_a_streak_reset_calls_out_its_verb() -> void:
	var strip := _strip()
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	strip.refresh(_player, 1000)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	strip.refresh(_player, 1100)
	_player.take_damage(5.0, "enemy:test")
	strip.refresh(_player, 1200)
	assert_str(strip.callout_text()).contains("Streak ended: strike")


func test_the_compact_callout_takes_the_rows_place_and_the_more_line_stays() -> void:
	await _fit(PHONE)
	var strip := _strip()
	StatusSupport.six_states(_player)
	_sync(1100)
	await StatusSupport.settle(self)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	assert_str(strip.callout_text()).is_not_empty()
	for row: Button in strip._rows:
		assert_bool(row.visible).is_false()
	assert_bool(strip._more.visible).is_true()
	assert_int(strip._callout.max_lines_visible).is_less_equal(
		mini(UITokens.STATUS_DETAIL_LINES, StatusReadout.slot_lines(strip._room - 28.0))
	)
	assert_float(strip.get_combined_minimum_size().y).is_less_equal(strip._room)
	_sync(1100 + UITokens.CALLOUT_MS)
	assert_bool(strip._rows[0].visible).is_true()
	assert_str(strip.callout_text()).is_empty()


func test_in_the_summary_form_the_callout_text_replaces_the_summary_text_on_its_line() -> void:
	await _fit(PHONE)
	var strip := _strip()
	_sync(1000)
	StatusSupport.six_states(_player)
	strip.set_room(30.0)
	strip.refresh(_player, 1100)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	assert_bool(strip._summary.visible).is_true()
	assert_str(strip._summary.text).contains("failed red roll")
	assert_str(strip.callout_text()).is_not_empty()
	strip.refresh(_player, 1100 + UITokens.CALLOUT_MS)
	assert_str(strip._summary.text).is_equal(StatusReadout.summary_text(strip._urgent(), 6))
	assert_bool(strip._summary.visible).is_true()


## #1171: a failed red roll from 19 to 21 calls woozy out with its cause.
func test_a_failed_red_roll_crossing_woozy_calls_out_the_cause() -> void:
	_player.exhaustion_component.current = 19.0
	_quiet()
	_player.exhaustion_component.credit_failure(2.0)
	_sync(9000)
	assert_str(_strip().callout_text()).is_equal("Woozy: failed red roll")


func test_the_first_rise_past_the_early_cue_calls_out_once() -> void:
	var component := _player.exhaustion_component
	component.current = 9.0
	_quiet()
	component.credit_failure(2.0)
	_sync(9000)
	assert_str(_strip().callout_text()).is_equal("Tiring: failed red roll")
	_sync(9000 + UITokens.CALLOUT_MS + 1)
	component.credit_failure(2.0)
	_sync(20000)
	assert_str(_strip().callout_text()).is_empty()


## R2: meditation's own call takes woozy back to tiring with no callout.
func test_meditating_back_into_tiring_shows_the_entry_without_a_callout() -> void:
	_player.exhaustion_component.current = 25.0
	_quiet()
	_player.exhaustion_component.clear_to_depth(10.0)
	_sync(9000)
	assert_array(_strip().entry_keys()).is_equal(["tiring"])
	assert_str(_strip().callout_text()).is_empty()


func test_the_expanded_entrys_detail_carries_the_cause() -> void:
	_player.exhaustion_component.current = 25.0
	_quiet()
	_strip().toggle(0)
	var cause := "Failed red rolls tire you. Meditate to recover."
	assert_str(_strip().detail_text(0)).ends_with(cause)


# --- No overflow --------------------------------------------------------------


func test_the_worst_state_fits_at_four_viewports() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE, PHONE, SMALL]:
		await _fit(viewport)
		var strip := _strip()
		var panel := _panel()
		_player.stat_modifiers = []
		_arena.run_state.scars = 0
		_player.exhaustion_component.current = 0.0
		strip.refresh(_player, 1000)
		StatusSupport.many_states(self, _player)
		for expanded: bool in [false, true]:
			strip.refresh(_player, 1100)
			panel._apply_room()
			await StatusSupport.settle(self)
			strip.refresh(_player, 1100)
			if strip.form() == StatusStrip.FORM_FULL:
				if expanded:
					strip.toggle(_longest_detail_index())
					await StatusSupport.settle(self)
					assert_str(strip.detail_text(_longest_detail_index())).is_not_empty()
				else:
					assert_str(strip.callout_text()).is_not_empty()
			else:
				assert_str(strip.callout_text()).is_not_empty()
			(
				assert_bool(Rect2(Vector2.ZERO, viewport).encloses(panel.panel_rect()))
				. override_failure_message("panel leaves viewport at %s" % viewport)
				. is_true()
			)
			var ceiling := (
				UITokens.STATUS_STRIP_MAX_HEIGHT
				if strip.form() == StatusStrip.FORM_FULL
				else strip._room
			)
			(
				assert_float(strip.get_combined_minimum_size().y)
				. override_failure_message("strip is taller than its room at %s" % viewport)
				. is_less_equal(ceiling)
			)
			assert_int(strip.entry_keys().size()).is_less_equal(UITokens.STATUS_MAX_ENTRIES)
			for detail: Label in strip._details:
				if detail.visible:
					assert_int(detail.get_line_count()).is_less_equal(UITokens.STATUS_DETAIL_LINES)
			if strip.pinned_key() != "":
				strip.toggle(_longest_detail_index())


func test_the_panel_clears_the_docked_battle_bar_with_entries_in_a_fight() -> void:
	var panel := _panel()
	await _fit(DESKTOP)
	var strip := _strip()
	strip.refresh(_player, 1000)
	StatusSupport.many_states(self, _player)
	# The states first: a fight's turns can end a streak.
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	for viewport: Vector2 in [DESKTOP, WIDE]:
		menu._fit_to(viewport)
		panel._fit_to(viewport)
		strip.refresh(_player, 1100)
		panel._apply_room()
		await StatusSupport.settle(self)
		var bar_top := (menu.get_node("Panel") as Control).get_global_rect().position.y
		assert_bool(menu.visible).is_true()
		assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)
		strip.activate(StatusStrip.TARGET_MORE)
		await StatusSupport.settle(self)
		assert_bool(strip.list().is_open()).is_true()
		assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)
		assert_float(strip.list().list_rect().end.y).is_less_equal(bar_top + 0.5)
		strip.activate(StatusStrip.TARGET_MORE)
		strip.refresh(_player, 1200)
		assert_float(panel.panel_rect().end.y).is_less_equal(bar_top)


func test_row_text_joins_name_and_tail_and_the_worst_rows_fit_unclipped() -> void:
	StatusSupport.many_states(self, _player)
	_sync()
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
		worst.append("%s, +9 more" % StatusReadout.NAMES[key]["name"])
	for text: String in worst:
		var measured := (
			font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, UITokens.FONT_CAPTION).x
		)
		assert_float(measured).override_failure_message(text).is_less_equal(width)


# --- Mouse filters and look ---------------------------------------------------


func test_only_the_entry_rows_and_the_two_lines_take_the_mouse_and_draw_no_ground() -> void:
	_four_states()
	_sync()
	var panel := _panel()
	var strip := _strip()
	var passes: Array = []
	passes.assign(strip._rows)
	passes.append(strip._more)
	passes.append(strip._summary)
	for child: Node in panel.find_children("*", "Control", true, false):
		var control := child as Control
		if control == panel.skill_row() or control.is_ancestor_of(panel.skill_row()):
			continue
		if passes.has(control):
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_PASS)
			assert_int(control.focus_mode).is_equal(Control.FOCUS_NONE)
			for style: String in STYLEBOXES:
				(
					assert_bool(control.get_theme_stylebox(style) is StyleBoxEmpty)
					. override_failure_message(style)
					. is_true()
				)
		elif control == strip.list():
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
		elif strip.list().is_ancestor_of(control) or control == _panel().skill_row():
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
		elif not _panel().skill_row().is_ancestor_of(control):
			assert_int(control.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)


func test_a_regen_row_draws_in_its_pool_hue_and_other_rows_in_ink() -> void:
	EffectSupport.apply_effects(_player, "skill:hp", [EffectSupport.regen("hp", 5.0, 3)])
	EffectSupport.apply_effects(_player, "skill:will", [EffectSupport.regen("will", 5.0, 3)])
	_arena.run_state.scars = 1
	_sync()
	var strip := _strip()
	var keys := strip.entry_keys()
	TestSupport.assert_color(self, strip.entry_color(keys.find("regen:hp")), UITokens.POOL_HP, "hp")
	TestSupport.assert_color(
		self, strip.entry_color(keys.find("regen:will")), UITokens.POOL_WILL, "will"
	)
	TestSupport.assert_color(self, strip.entry_color(keys.find("scar")), UITokens.INK, "scar")


func test_exhaustion_rows_show_no_number() -> void:
	var strip := _strip()
	for depth: float in [12.0, 85.0]:
		_player.exhaustion_component.current = depth
		_sync()
		for index: int in strip.entry_keys().size():
			assert_object(_digit.search(strip.entry_text(index))).is_null()
			strip.toggle(index)
			assert_object(_digit.search(strip.detail_text(index))).is_null()
			strip.toggle(index)


# --- Helpers ------------------------------------------------------------------


func _longest_detail_index() -> int:
	var entries := StatusReadout.shown(StatusReadout.entries(_player, StatusFeed.view_for(_player)))
	var best := 0
	for index: int in entries.size():
		if str(entries[index]["detail"]).length() > str(entries[best]["detail"]).length():
			best = index
	return best
