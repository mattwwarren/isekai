extends GdUnitTestSuite

# RFC 0018 H2 (#1085, operator resolution R8): the strip's open list. "+N more", the
# summary line or a compact entry opens an overlay in the panel's own column that lists
# every entry, one per line, most urgent first, "name, turns left" each, the opened
# entry adding its "what it does and what caused it" line. It runs from the skill
# row's top to the lower of the viewport bottom and the bar's top, scrolls when the
# entries exceed that room, and closes on a second tap or click, on Esc, or when the
# pointer leaves it on a desktop. No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const SUMMARY_VIEWPORT := Vector2(1152.0, 454.0)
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
	LedgerSupport.grant_many(self, _player.actor_id, 3)


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _strip() -> StatusStrip:
	return _panel().status_strip()


func _list() -> StatusList:
	return _strip().list()


## Refreshes the strip, past the callout's time, and hands the panel's room to it.
func _quiet() -> void:
	_strip().refresh(_player, 1000)
	_panel()._apply_room()
	_strip().refresh(_player, 1000 + UITokens.CALLOUT_MS + 1)
	_panel()._apply_room()


## Fits the panel to `viewport` and builds the states: "many" (ten), "six" or "none".
func _build(viewport: Vector2, states: String) -> void:
	_panel()._fit_to(viewport)
	_quiet()
	if states == "many":
		StatusSupport.many_states(self, _player)
	elif states == "six":
		StatusSupport.six_states(_player)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()


func _all() -> Array[Dictionary]:
	return StatusReadout.entries(_player, StatusFeed.view_for(_player))


func _ordered() -> Array[Dictionary]:
	return StatusReadout.urgent(_all(), _strip()._seen)


func _ids(entries: Array) -> Array:
	var ids: Array = []
	for entry: Dictionary in entries:
		ids.append(entry["id"])
	return ids


## A point 4 px inside line `index`'s left edge.
func _line_point(index: int) -> Vector2:
	var rect := _list().line_rect(index)
	return Vector2(rect.position.x + 4.0, rect.get_center().y)


# --- Opening ------------------------------------------------------------------


func _assert_lists_every_entry() -> void:
	var list := _list()
	var ordered := _ordered()
	assert_bool(list.is_open()).is_true()
	assert_array(list.line_ids()).is_equal(_ids(ordered))
	assert_str(list._header.text).is_equal(StatusReadout.list_header(ordered.size()))
	for index: int in ordered.size():
		assert_str(list._lines[index].text).is_equal(StatusReadout.row_text(ordered[index]))
	assert_str(_strip().callout_text()).is_empty()


func test_more_opens_the_list_of_every_entry_in_the_full_form() -> void:
	await _build(DESKTOP, "many")
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_FULL)
	_strip().activate(StatusStrip.TARGET_MORE)
	_assert_lists_every_entry()
	assert_int(_list().line_ids().size()).is_equal(10)
	assert_bool(_list()._detail.visible).is_false()


func test_more_opens_the_list_in_the_compact_form_and_a_compact_entry_opens_its_detail() -> void:
	await _build(PHONE, "six")
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_COMPACT)
	_strip().activate(StatusStrip.TARGET_MORE)
	_assert_lists_every_entry()
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_bool(_list().is_open()).is_false()
	_strip().activate(1)
	_assert_lists_every_entry()
	var open_id := str(_strip().entry_keys()[1])
	assert_str(_strip().pinned_key()).is_equal(open_id)
	assert_bool(_list()._detail.visible).is_true()
	var entry := _all()[1]
	assert_str(_list()._detail.text).is_equal(str(entry["detail"]))


func test_the_summary_line_opens_the_list_in_a_fight() -> void:
	await _build(DESKTOP, "six")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	# #1169: the bar is 108 px tall, so 454 px of height puts its top at the old 1152x648 top (326)
	# and the strip is squeezed to its summary room as before.
	menu._fit_to(SUMMARY_VIEWPORT)
	_panel()._fit_to(SUMMARY_VIEWPORT)
	_quiet()
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_SUMMARY)
	_strip()._summary.pressed.emit()
	_assert_lists_every_entry()


func test_a_full_form_entry_opens_the_inline_detail_not_the_list() -> void:
	await _build(DESKTOP, "many")
	_strip().activate(0)
	assert_bool(_list().is_open()).is_false()
	assert_str(_strip().detail_text(0)).is_not_empty()


func test_the_list_is_ordered_fewest_turns_first_then_newest() -> void:
	await _build(DESKTOP, "none")
	_arena.run_state.scars = 1
	_quiet()
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	_quiet()
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 1)
	EffectSupport.apply_effects(_player, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	_quiet()
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_array(_list().line_ids()).is_equal(["rider:heat", "regen:hp", "streak:strike", "scar"])


## RFC 0020 B4, R1: behind four earlier states a held opening leaves the strip, but it
## is still counted by "+N more" and still listed.
func test_an_opening_behind_four_earlier_states_is_counted_and_listed() -> void:
	await _build(DESKTOP, "none")
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var drift := {"id": "backlash:test", "op": ContractBacklashChecks.OP_AIM_DRIFT}
	drift.merge({"duration_turns": 3, "drift": 0.2})
	BacklashRemap.apply(_player, drift, rng)
	_player.exhaustion_component.current = 20.0
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 3)
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:open", Vector2(40.0, 0.0))
	enemy.set_physics_process(false)
	_player.opening_component.record(enemy)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()

	var expected := ["will_break", "backlash:aim_drift", "woozy", "rider:heat", "opening"]
	assert_array(_ids(_all())).is_equal(expected)
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_FULL)
	assert_array(Array(_strip().entry_keys())).is_equal(expected.slice(0, 4))
	assert_str(_strip().more_text()).is_equal("+1 more")
	_strip().activate(StatusStrip.TARGET_MORE)
	_assert_lists_every_entry()
	assert_int(_list().line_ids().size()).is_equal(5)
	var line := Array(_list().line_ids()).find("opening")
	assert_int(line).is_greater_equal(0)
	assert_str(_list()._lines[line].text).is_equal("Opening, 2 turns left")


# --- Every entry is on a visible line, within the room ------------------------


func test_every_entry_is_on_a_visible_line_at_844x390() -> void:
	await _build(PHONE, "six")
	_strip().activate(0)
	await StatusSupport.settle(self)
	var list := _list()
	assert_array(list.visible_line_ids()).contains_exactly_in_any_order(_ids(_all()))
	assert_float(list.scroll_max()).is_equal(0.0)
	for index: int in list.line_ids().size():
		assert_bool(list.list_rect().grow(1.0).encloses(list.line_rect(index))).is_true()


func test_the_list_starts_at_the_skill_rows_top_and_covers_the_rows_under_it() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE, PHONE, SMALL]:
		await _build(viewport, "six")
		var panel := _panel()
		var strip := _strip()
		strip.activate(StatusStrip.TARGET_MORE)
		await StatusSupport.settle(self)
		var list := _list()
		var block := panel.pool_block_height()
		var top := panel.position.y + PoolPanel.lower_top(block) * panel.scale.x
		var row := panel.skill_row()
		var row_rect := Rect2(
			row.global_position, row.size * row.get_global_transform().get_scale()
		)
		var label := str(viewport)
		assert_float(list.list_rect().position.y).override_failure_message(label).is_equal_approx(
			top, 1.0
		)
		assert_float(list.list_rect().position.y).override_failure_message(label).is_equal_approx(
			row_rect.position.y, 1.0
		)
		# It is not the bottom of the pool block, which counts the bottom margin too.
		var block_bottom := panel.position.y + block * panel.scale.x
		assert_float(block_bottom - list.list_rect().position.y).is_equal_approx(
			(UITokens.SPACE_2 - UITokens.SPACE_1) * panel.scale.x, 1.0
		)
		# No sliver: the skill row and every visible strip row lie inside the list.
		var bounds := list.list_rect().grow(1.0)
		assert_bool(bounds.encloses(row_rect)).override_failure_message(label).is_true()
		for index: int in strip.entry_keys().size():
			if strip._rows[index].visible:
				assert_bool(bounds.encloses(strip.entry_rect(index))).is_true()
		var just_below := Vector2(row_rect.position.x + 6.0, row_rect.position.y + 1.0)
		assert_int(strip.target_at(just_below)).is_equal(StatusStrip.TARGET_LIST)
		(
			assert_bool(Rect2(Vector2.ZERO, viewport).encloses(list.list_rect()))
			. override_failure_message(label)
			. is_true()
		)
		var room := PoolPanel.list_room(viewport, block)
		(
			assert_float(list.list_rect().size.y / panel.scale.x)
			. override_failure_message(label)
			. is_less_equal(room + 0.5)
		)
		var lower := panel.panel_rect().end.y
		assert_float(list.list_rect().end.y).override_failure_message(label).is_greater_equal(
			lower - 1.0
		)
		assert_float(list.list_rect().end.x).is_less_equal(
			maxf(0.30 * viewport.x, panel.panel_rect().end.x)
		)
		strip.activate(StatusStrip.TARGET_MORE)


func test_the_list_stays_clear_of_the_bar_in_a_fight() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	for viewport: Vector2 in [DESKTOP, WIDE]:
		menu._fit_to(viewport)
		_panel()._fit_to(viewport)
		_quiet()
		await StatusSupport.settle(self)
		_strip().activate(StatusStrip.TARGET_MORE)
		await StatusSupport.settle(self)
		var bar_top := (menu.get_node("Panel") as Control).get_global_rect().position.y
		var list := _list()
		assert_float(list.list_rect().end.y).override_failure_message(str(viewport)).is_less_equal(
			bar_top + 0.5
		)
		var room := PoolPanel.list_room(
			viewport, _panel().pool_block_height(), Vector4.ZERO, bar_top
		)
		assert_float(list.list_rect().size.y / _panel().scale.x).is_less_equal(room + 0.5)
		_strip().activate(StatusStrip.TARGET_MORE)


func test_a_mana_red_line_moves_the_lists_top_and_shrinks_its_room() -> void:
	await _build(PHONE, "six")
	var panel := _panel()
	var base_top := panel.skill_row().global_position.y
	var base_room := PoolPanel.list_room(PHONE, panel.pool_block_height())
	_player.mana_component.spend(130.0)
	panel.refresh()
	await StatusSupport.settle(self)
	panel.refresh()
	await StatusSupport.settle(self)
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	var grown := panel.skill_row().global_position.y - base_top
	assert_float(grown).is_greater(12.0)
	assert_float(_list().list_rect().position.y).is_equal_approx(
		panel.skill_row().global_position.y, 1.0
	)
	assert_float(PoolPanel.list_room(PHONE, panel.pool_block_height())).is_equal_approx(
		base_room - grown, 1.0
	)
	assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(_list().list_rect())).is_true()


# --- Scrolling ----------------------------------------------------------------


func test_the_list_scrolls_when_the_entries_exceed_the_room() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(DESKTOP)
	_panel()._fit_to(DESKTOP)
	_quiet()
	var strip := _strip()
	strip.activate(StatusStrip.TARGET_MORE)
	strip._on_list_selected(2)
	await StatusSupport.settle(self)
	var list := _list()
	var bar_top := (menu.get_node("Panel") as Control).get_global_rect().position.y
	assert_float(list.scroll_max()).is_greater(0.0)
	assert_int(list.visible_line_ids().size()).is_less(list.line_ids().size())
	assert_float(list.list_rect().end.y).is_less_equal(bar_top + 0.5)
	assert_float(list._thumb.visible as float).is_equal(1.0)
	list.scroll_by(-10000.0)
	assert_float(list._scroll).is_equal(0.0)
	list.scroll_by(1.0e6)
	assert_float(list._scroll).is_equal_approx(list.scroll_max(), 0.001)
	assert_array(list.visible_line_ids()).contains([list.line_ids()[list.line_ids().size() - 1]])
	list.scroll_by(-1.0e6)
	list.reveal(list.line_ids().size() - 1)
	(
		assert_bool(list.list_rect().grow(1.0).encloses(list.line_rect(list.line_ids().size() - 1)))
		. is_true()
	)
	# The wheel scrolls through the GUI path.
	list.scroll_by(-1.0e6)
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.pressed = true
	list._gui_input(wheel)
	assert_float(list._scroll).is_greater(0.0)


func test_reopening_the_list_starts_at_the_top() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	# #1169: a list only scrolls in the room the old bar left, so use the same short viewport.
	menu._fit_to(SUMMARY_VIEWPORT)
	_panel()._fit_to(SUMMARY_VIEWPORT)
	_quiet()
	_strip().activate(StatusStrip.TARGET_MORE)
	_list().scroll_by(1.0e6)
	assert_float(_list()._scroll).is_greater(0.0)
	_list().close()
	assert_float(_list()._scroll).is_equal(0.0)
	_list()._scroll = 20.0
	_list().open()
	assert_float(_list()._scroll).is_equal(0.0)


func test_a_list_that_fits_shows_no_scroll_thumb() -> void:
	await _build(DESKTOP, "six")
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_float(_list().scroll_max()).is_equal(0.0)
	assert_bool(_list()._thumb.visible).is_false()


func test_the_status_key_cycle_reveals_each_entry_it_opens() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(SUMMARY_VIEWPORT)
	_panel()._fit_to(SUMMARY_VIEWPORT)
	_quiet()
	var strip := _strip()
	var order := _ids(_ordered())
	for index: int in order.size():
		strip.cycle()
		assert_bool(_list().is_open()).is_true()
		assert_str(strip._list_entry).is_equal(str(order[index]))
		var rect := _list().line_rect(index)
		(
			assert_bool(_list().list_rect().grow(1.0).encloses(rect))
			. override_failure_message(str(index))
			. is_true()
		)
	strip.cycle()
	assert_bool(_list().is_open()).is_false()


# --- Closing (R8) -------------------------------------------------------------


func test_a_second_press_closes_and_so_do_the_header_and_blank_space() -> void:
	await _build(PHONE, "six")
	var strip := _strip()
	strip.activate(StatusStrip.TARGET_MORE)
	strip._more.pressed.emit()
	assert_bool(_list().is_open()).is_false()
	strip.activate(StatusStrip.TARGET_MORE)
	var header := _list()._header
	strip.activate(StatusStrip.TARGET_LIST, header.global_position + Vector2(4.0, 4.0))
	assert_bool(_list().is_open()).is_false()
	strip.activate(StatusStrip.TARGET_MORE)
	var rect := _list().list_rect()
	strip.activate(StatusStrip.TARGET_LIST, Vector2(rect.position.x + 4.0, rect.end.y - 2.0))
	assert_bool(_list().is_open()).is_false()


func test_a_click_on_a_line_toggles_its_detail_and_leaves_the_list_open() -> void:
	await _build(PHONE, "six")
	var strip := _strip()
	strip.activate(StatusStrip.TARGET_MORE)
	strip.activate(StatusStrip.TARGET_LIST, _line_point(0))
	assert_bool(_list().is_open()).is_true()
	assert_bool(_list()._detail.visible).is_true()
	var first := _ordered()[0]
	assert_str(strip.pinned_key()).is_equal(str(first["key"]))
	strip.activate(StatusStrip.TARGET_LIST, _line_point(0))
	assert_bool(_list()._detail.visible).is_false()
	assert_str(strip.pinned_key()).is_equal(StatusStrip.MORE_KEY)
	# The list's own GUI path selects through the same hit test.
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = _list().get_global_transform().affine_inverse() * _line_point(1)
	_list()._gui_input(press)
	assert_bool(_list()._detail.visible).is_true()


func test_escape_closes_the_open_list_and_is_left_alone_when_it_is_closed() -> void:
	await _build(PHONE, "six")
	var strip := _strip()
	strip._unhandled_input(TestSupport.key_event(KEY_ESCAPE, true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	strip.activate(StatusStrip.TARGET_MORE)
	# Another key, or an Esc release, leaves it be.
	strip._unhandled_input(TestSupport.key_event(KEY_A, true))
	strip._unhandled_input(TestSupport.key_event(KEY_ESCAPE, false))
	assert_bool(_list().is_open()).is_true()
	assert_bool(get_viewport().is_input_handled()).is_false()
	strip._unhandled_input(TestSupport.key_event(KEY_ESCAPE, true))
	assert_bool(_list().is_open()).is_false()
	assert_bool(get_viewport().is_input_handled()).is_true()
	get_viewport().push_input(InputEventAction.new())
	# The status key still cycles, and closes after the last entry.
	TestSupport.press(self, KEY_V)
	TestSupport.release(self, KEY_V)
	assert_bool(_list().is_open()).is_true()
	for _step: int in _all().size():
		TestSupport.press(self, KEY_V)
		TestSupport.release(self, KEY_V)
	assert_bool(_list().is_open()).is_false()


func test_leaving_the_list_closes_one_a_pointer_opened_but_not_a_key_or_touch_one() -> void:
	await _build(PHONE, "six")
	var strip := _strip()
	strip._more.pressed.emit()
	assert_bool(_list().is_open()).is_true()
	_list().mouse_exited.emit()
	assert_bool(_list().is_open()).is_false()
	strip.activate(StatusStrip.TARGET_MORE)
	_list().mouse_exited.emit()
	assert_bool(_list().is_open()).is_true()
	strip.activate(StatusStrip.TARGET_MORE)
	strip.cycle()
	_list().mouse_exited.emit()
	assert_bool(_list().is_open()).is_true()


func test_closing_restores_the_callout_and_the_layout() -> void:
	await _build(PHONE, "none")
	var strip := _strip()
	strip.refresh(_player, 1000)
	StatusSupport.six_states(_player)
	strip.refresh(_player, 1100)
	_panel()._apply_room()
	await StatusSupport.settle(self)
	assert_str(strip.callout_text()).is_not_empty()
	var base := _panel().panel_rect().size.y
	strip.activate(StatusStrip.TARGET_MORE)
	assert_str(strip.callout_text()).is_empty()
	strip.activate(StatusStrip.TARGET_MORE)
	assert_str(strip.callout_text()).is_not_empty()
	await StatusSupport.settle(self)
	assert_float(_panel().panel_rect().size.y).is_equal_approx(base, 0.5)


# --- Click safety and the layout under the list -------------------------------


func test_a_click_on_the_list_never_also_strikes() -> void:
	await _build(PHONE, "six")
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_int(_list().mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
	for child: Node in _list().find_children("*", "Control", true, false):
		assert_int((child as Control).mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = true
	Input.parse_input_event(button)
	Input.flush_buffered_events()
	assert_bool(StatusStrip.swallows_press(&"strike", _list())).is_true()
	button.pressed = false
	Input.parse_input_event(button)
	Input.flush_buffered_events()


func test_an_entry_that_expires_drops_out_of_the_open_list_and_closes_its_detail() -> void:
	await _build(PHONE, "none")
	StatModifiers.set_timed(_player, "rider:heat", 0, "attr.con", -3.0, 3)
	_arena.run_state.scars = 1
	_quiet()
	var strip := _strip()
	strip.activate(StatusStrip.TARGET_MORE)
	strip._on_list_selected(0)
	assert_str(strip.pinned_key()).is_equal("rider:heat")
	assert_int(_list().line_ids().size()).is_equal(2)
	_player.stat_modifiers = []
	_quiet()
	assert_bool(_list().is_open()).is_true()
	assert_array(_list().line_ids()).is_equal(["scar"])
	assert_str(strip.pinned_key()).is_equal(StatusStrip.MORE_KEY)
	_arena.run_state.scars = 0
	_quiet()
	assert_bool(_list().is_open()).is_false()


# --- Touch route --------------------------------------------------------------


func _rig() -> TouchStatusTap:
	_controls = StatusSupport.touch_rig(_player, _panel(), DESKTOP)
	return _player.get_node("TouchStatusTapLayer/TouchStatusTap") as TouchStatusTap


func _touch(index: int, at: Vector2, pressed: bool) -> InputEventScreenTouch:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	return event


func _clear_flag() -> void:
	_controls.visible = false
	get_viewport().push_input(InputEventAction.new())
	_controls.visible = true


## An unclaimed point on line `index` of the open list, or the origin when every point is
## claimed (the case then fails on its assertion).
func _free_line_point(index: int) -> Vector2:
	var rect := _list().line_rect(index)
	for x: float in [4.0, 40.0, 100.0, 180.0]:
		var point := Vector2(rect.position.x + x, rect.get_center().y)
		if not TouchStatusTap.claimed(_controls, point):
			return point
	return Vector2.ZERO


func test_a_tap_in_the_list_activates_on_release_and_never_reaches_the_controls() -> void:
	await _build(DESKTOP, "many")
	var tap := _rig()
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	var point := _free_line_point(0)
	assert_bool(point != Vector2.ZERO).is_true()
	_clear_flag()
	tap._input(_touch(1, point, true))
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(_list()._detail.visible).is_false()
	_clear_flag()
	tap._input(_touch(1, point, false))
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(_list()._detail.visible).is_true()
	assert_int(_controls._stick_index).is_equal(-1)
	# The header closes it.
	var header := _list()._header
	var header_point := Vector2(header.global_position.x + 4.0, header.global_position.y + 4.0)
	assert_bool(TouchStatusTap.claimed(_controls, header_point)).is_false()
	tap._input(_touch(2, header_point, true))
	tap._input(_touch(2, header_point, false))
	assert_bool(_list().is_open()).is_false()


func test_a_drag_in_the_list_scrolls_it_and_its_release_is_not_a_tap() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(DESKTOP)
	_panel()._fit_to(DESKTOP)
	_quiet()
	var tap := _rig()
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	assert_float(_list().scroll_max()).is_greater(0.0)
	var point := _free_line_point(1)
	assert_bool(point != Vector2.ZERO).is_true()
	var open_before := _strip().pinned_key()
	tap._input(_touch(3, point, true))
	var drag := InputEventScreenDrag.new()
	drag.index = 3
	drag.position = point + Vector2(0.0, -40.0)
	drag.relative = Vector2(0.0, -40.0)
	_clear_flag()
	tap._input(drag)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_float(_list()._scroll).is_greater(0.0)
	_clear_flag()
	tap._input(_touch(3, point + Vector2(0.0, -40.0), false))
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_str(_strip().pinned_key()).is_equal(open_before)
	assert_bool(_list().is_open()).is_true()


func test_a_press_outside_the_list_and_every_target_is_not_taken() -> void:
	await _build(DESKTOP, "many")
	var tap := _rig()
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	_clear_flag()
	tap._input(_touch(4, Vector2(700.0, 40.0), true))
	assert_bool(get_viewport().is_input_handled()).is_false()
	tap._input(_touch(4, Vector2(700.0, 40.0), false))


# --- The list's ground and its placement under the touch cluster (R2′, round 3) --------


func test_the_lists_ground_is_solid_over_the_summary_line() -> void:
	await _build(DESKTOP, "many")
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(SUMMARY_VIEWPORT)
	_panel()._fit_to(SUMMARY_VIEWPORT)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	assert_int(_strip().form()).is_equal(StatusStrip.FORM_SUMMARY)
	var summary := _strip().more_rect()
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	assert_bool(_list().list_rect().grow(1.0).encloses(summary)).is_true()
	var ground := _list().get_theme_stylebox("panel") as StyleBoxFlat
	assert_object(ground).is_not_null()
	TestSupport.assert_color(self, ground.bg_color, UITokens.GROUND_PANEL_SOLID, "list ground")
	assert_float(ground.bg_color.a).is_equal(1.0)
	_strip().activate(StatusStrip.TARGET_MORE)


## The touch rig at `viewport` with six states and the list opened by "+N more".
func _placed(viewport: Vector2, phone: bool, fight := false) -> void:
	await _build(viewport, "six")
	_controls = StatusSupport.touch_rig(_player, _panel(), viewport, phone)
	if fight:
		# A touch player hides the docked bar (`PlayerLocalSurfaces` sets the flag), so the
		# fight's six buttons, not the bar, bound the list.
		var menu := StatusSupport.enter_fight(self, _arena, _player)
		menu.touch_controls_active = true
		menu._process(0.0)
		assert_bool(menu.visible).is_false()
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	assert_bool(_list().is_open()).is_true()


## The list's rect meets no control circle, lies in the viewport, and every entry's line is
## reachable by scrolling and reads that entry.
func _assert_clear_and_reachable(viewport: Vector2, label: String) -> void:
	var list := _list()
	var rect := list.list_rect()
	(
		assert_array(StatusSupport.discs_touching(_controls, rect))
		. override_failure_message("%s: the open list meets a control at %s" % [label, rect])
		. is_empty()
	)
	assert_bool(Rect2(Vector2.ZERO, viewport).grow(0.5).encloses(rect)).is_true()
	var ordered := _ordered()
	assert_int(list.line_ids().size()).is_equal(ordered.size())
	for index: int in ordered.size():
		list.reveal(index)
		(
			assert_bool(rect.grow(1.0).encloses(list.line_rect(index)))
			. override_failure_message("%s: line %d is not reachable" % [label, index])
			. is_true()
		)
		assert_str(list._lines[index].text).is_equal(StatusReadout.row_text(ordered[index]))


func _column_top() -> float:
	var panel := _panel()
	return panel.position.y + PoolPanel.lower_top(panel.pool_block_height()) * panel.scale.x


func _pad_top() -> float:
	return _controls.stick_center().y - TouchCluster.PAD_DRAWN_RADIUS_PX


func test_at_844x390_headless_the_list_takes_the_column_and_every_line_fits() -> void:
	# #1194: guardless, the one scale is (844 - 60) / 960 = 49 / 60 and the pager target's disc
	# leaves no free middle, so the list opens right of the pad (x 348s + 12 = 296.2, 224 wide),
	# from the band's bottom (86) to a hit margin and a gap above the row's tops (390 - 160s less
	# 22 = 237.3).
	for fight: bool in [false, true]:
		await _placed(PHONE, false, fight)
		var rect := _list().list_rect()
		var label := "rig A fight=%s" % fight
		assert_str(String(_slot_kind())).override_failure_message(label).is_equal("beside_pad")
		assert_float(rect.position.x).override_failure_message(label).is_equal_approx(296.2, 1.0)
		assert_float(rect.end.x).is_equal_approx(520.2, 1.0)
		assert_float(rect.position.y).override_failure_message(label).is_equal_approx(86.0, 1.0)
		assert_float(rect.end.y).override_failure_message(label).is_equal_approx(237.33, 1.0)
		assert_float(_list().scroll_max()).override_failure_message(label).is_greater(0.0)
		_assert_clear_and_reachable(PHONE, label)
		_strip().activate(StatusStrip.TARGET_MORE)
		_controls.get_parent().queue_free()
		_controls = null
		await StatusSupport.settle(self)


func test_at_844x390_on_a_phone_the_list_takes_the_column_and_every_line_fits() -> void:
	# The guard rig (s = 83 / 160): the free span between the pad and the action grid is wide
	# enough, so the list opens under the band (y 86) and ends at the gesture guard (390 - 84).
	await _placed(PHONE, true)
	var list := _list()
	var rect := list.list_rect()
	assert_str(String(_slot_kind())).is_equal("middle")
	assert_float(rect.position.x).is_greater(8.0)
	assert_float(rect.size.x).is_equal_approx(UITokens.PANEL_POOLS.x, 0.5)
	assert_float(rect.position.y).is_equal_approx(86.0, 1.0)
	# The list is as tall as its content up to the room: the six lines fit, so no scroll and no
	# line runs past the guard.
	assert_float(rect.end.y).is_less_equal(306.0 + 0.5)
	assert_float(list.scroll_max()).is_equal(0.0)
	_assert_clear_and_reachable(PHONE, "rig B")


func test_at_640x360_the_list_meets_no_disc_in_either_rig() -> void:
	# 640x360 is in the top-row layout (#1192). Guardless (s = 266 / 448 = 0.594): the pad's chord
	# bounds the run from above (y 135.4), so the band's bottom (86) to 135.4 is the tallest run.
	# With the guard (s = 0.407, the floor): the chord bounds it from below (y 272.8 to the bottom).
	for phone: bool in [false, true]:
		await _placed(SMALL, phone)
		var rect := _list().list_rect()
		var label := "640x360 phone=%s" % phone
		# Under the band in both rigs (the list never drops to the bottom), and above the gesture
		# guard on a phone. The bottom is the free span's (middle) or the run's (gap) end.
		assert_float(rect.position.y).override_failure_message(label).is_equal_approx(86.0, 1.0)
		assert_float(rect.end.y).override_failure_message(label).is_less_equal(
			360.0 - (84.0 if phone else 0.0) + 0.5
		)
		_assert_clear_and_reachable(SMALL, label)
		_strip().activate(StatusStrip.TARGET_MORE)
		_controls.get_parent().queue_free()
		_controls = null
		await StatusSupport.settle(self)


func test_at_2640x1080_with_touch_the_list_stays_in_the_column_above_the_cluster() -> void:
	for phone: bool in [false, true]:
		await _placed(WIDE, phone)
		var rect := _list().list_rect()
		var label := "2640x1080 phone=%s" % phone
		assert_float(rect.position.x).override_failure_message(label).is_equal_approx(32.0, 1.0)
		assert_float(rect.position.y).override_failure_message(label).is_equal_approx(
			_column_top(), 1.0
		)
		assert_float(_pad_top()).is_equal_approx(648.0 if phone else 732.0, 0.5)
		assert_float(rect.end.y).override_failure_message(label).is_less_equal(_pad_top() + 0.5)
		assert_float(_list().scroll_max()).is_equal(0.0)
		_assert_clear_and_reachable(WIDE, label)
		_strip().activate(StatusStrip.TARGET_MORE)
		_controls.get_parent().queue_free()
		_controls = null
		await StatusSupport.settle(self)


func test_at_1152x648_with_touch_the_list_stays_in_the_column_and_scrolls() -> void:
	await _placed(DESKTOP, false)
	var rect := _list().list_rect()
	assert_float(rect.position.y).is_equal_approx(_column_top(), 1.0)
	assert_float(rect.end.y).is_less_equal(300.5)
	assert_float(_list().scroll_max()).is_greater(0.0)
	_assert_clear_and_reachable(DESKTOP, "1152x648 touch")


func test_the_list_sits_in_the_free_middle_where_one_exists() -> void:
	var viewport := Vector2(1600.0, 400.0)
	await _placed(viewport, false)
	var panel := _panel()
	var slot := PoolPanel.list_slot(
		viewport, panel.pool_block_height(), Vector4.ZERO, INF, _controls
	)
	assert_str(String(slot["kind"])).is_equal("middle")
	var span := TouchCluster.middle_span(_controls, UITokens.SPACE_3)
	var rect := _list().list_rect()
	assert_float(span.y - span.x).is_greater_equal(UITokens.PANEL_POOLS.x * panel.scale.x)
	assert_float(rect.position.x).is_greater_equal(span.x - 0.5)
	assert_float(rect.end.x).is_less_equal(span.y + 0.5)
	assert_float(rect.get_center().x).is_equal_approx((span.x + span.y) / 2.0, 1.0)
	assert_float(rect.position.y).is_equal_approx(0.0, 0.5)
	_assert_clear_and_reachable(viewport, "free middle")


func test_the_placement_ladder() -> void:
	# Below the top-row floor (560x360, usable under 576) the legacy cluster keeps the gap and none
	# rungs. 640x360 and 844x390 are top-row layouts (#1192): their list takes the band's run.
	await _build(SMALL, "six")
	var block := _panel().pool_block_height()
	var bare := PoolPanel.list_slot(SMALL, block, Vector4.ZERO, INF, null)
	assert_str(String(bare["kind"])).is_equal("column")
	assert_float((bare["rect"] as Rect2).size.y).is_equal_approx(
		PoolPanel.list_room(SMALL, block), 0.5
	)
	var in_fight := PoolPanel.list_slot(DESKTOP, block, Vector4.ZERO, 326.0, null)
	assert_str(String(in_fight["kind"])).is_equal("column")
	_controls = StatusSupport.touch_rig(_player, _panel(), StatusSupport.NARROW, false)
	var gap := PoolPanel.list_slot(StatusSupport.NARROW, block, Vector4.ZERO, INF, _controls)
	assert_str(String(gap["kind"])).is_equal("gap")
	# A bar at y 340 leaves the gap (from y 332) 8 px, under one list line: no placement.
	var none := PoolPanel.list_slot(StatusSupport.NARROW, block, Vector4.ZERO, 340.0, _controls)
	assert_str(String(none["kind"])).is_equal("none")
	# The top row at 640x360 (#1194): no free middle, so the list sits beside the pad (x 348s + 12
	# with s = 580 / 960 = 0.604167, 224 wide, down to 22 px above the row's tops at 360 - 160s),
	# and none once a bar leaves under one line.
	_controls.size = SMALL
	_quiet()
	var row_side := PoolPanel.list_slot(SMALL, block, Vector4.ZERO, INF, _controls)
	assert_str(String(row_side["kind"])).is_equal("beside_pad")
	var side_rect: Rect2 = row_side["rect"]
	assert_float(side_rect.position.x).is_equal_approx(348.0 * 0.604167 + 12.0, 0.5)
	assert_float(side_rect.position.y).is_equal_approx(86.0, 0.5)
	assert_float(side_rect.size.x).is_equal_approx(224.0, 0.5)
	assert_float(side_rect.end.y).is_equal_approx(360.0 - 160.0 * 0.604167 - 22.0, 0.5)
	var row_none := PoolPanel.list_slot(SMALL, block, Vector4.ZERO, 100.0, _controls)
	assert_str(String(row_none["kind"])).is_equal("none")
	_controls.size = StatusSupport.NARROW
	_quiet()
	_controls.size = Vector2(StatusSupport.NARROW.x, StatusSupport.NARROW.y + 30.0)
	_quiet()
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_bool(_list().is_open()).override_failure_message("no slot, so no list").is_false()
	_controls.size = StatusSupport.NARROW
	_quiet()
	_strip().activate(StatusStrip.TARGET_MORE)
	assert_bool(_list().is_open()).is_true()
	assert_str(String(_slot_kind())).is_equal("gap")
	# A list already open closes when its placement goes away.
	_controls.size = Vector2(StatusSupport.NARROW.x, StatusSupport.NARROW.y + 30.0)
	_quiet()
	(
		assert_bool(_list().is_open())
		. override_failure_message("the slot went; the list stays")
		. is_false()
	)
	assert_bool(_strip()._list_open).is_false()


func _slot_kind() -> StringName:
	var panel := _panel()
	return (
		PoolPanel
		. list_slot(panel._fit_size, panel.pool_block_height(), Vector4.ZERO, INF, _controls)["kind"]
	)
