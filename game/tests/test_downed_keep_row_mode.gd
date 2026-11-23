extends GdUnitTestSuite

# #1194: a downed body's keep row on a phone (`TouchTopRow.applies`). In row mode the keep band is
# one
# row of 36 px circles under the status band, clear of the pool row, the stick zone and the action
# row, and it pages (a swipe on the row, or a tap on a pager target at its right end) when it holds
# fewer circles than there are options. The literals are the plan's arithmetic written as numbers:
# stick zone clear = 144 s + 18 + 36, first centre = the larger of 92 and where that zone ends at
# the
# circles' height, edge = the screen edge when the row is vertically clear of the action row's tops
# (keep bottom + 18 at or above them) else the action pager's left less 18.
# Non-row output is pinned node for node, with and without a bottom margin. No test hits a model.

const GUARD := 84.0
const GUARDED := Vector4(0.0, 0.0, 0.0, GUARD)
const FONT_SIZE := TouchKeepLayout.TEXT_FONT_SIZE
## Viewport, scale, unpaged and paged capacity (guard on), first centre x, keep pager's left x.
const CASES := [
	[Vector2(844.0, 390.0), 0.51875, 9, 8, 208.553, 800.0],
	[Vector2(667.0, 375.0), 0.471875, 7, 6, 195.640, 623.0],
	[Vector2(640.0, 360.0), 0.425, 6, 6, 182.604, 596.0],
	[Vector2(576.0, 390.0), 0.51875, 5, 4, 208.553, 532.0],
	[Vector2(844.0, 344.0), 44.0 / 108.0, 9, 9, 183.27, 800.0],
	[Vector2(844.0, 340.0), 44.0 / 108.0, 5, 4, 185.07, 480.67],
	[Vector2(800.0, 300.0), 44.0 / 108.0, 4, 3, 193.54, 436.67],
]
## The same four phone viewports with the guard off: unpaged, paged.
const GUARDLESS := [
	[Vector2(844.0, 390.0), 8, 7],
	[Vector2(667.0, 375.0), 6, 6],
	[Vector2(640.0, 360.0), 6, 5],
	[Vector2(576.0, 390.0), 7, 6],
]
## Main's capacity at the four named viewports, the floor every new capacity meets.
const MAIN_CAPACITY := [8, 6, 6, 4]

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
	_panel()._fit_to(StatusSupport.DESKTOP)


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _downed_rig(viewport: Vector2, phone := true, skills := 12) -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, "six", skills)
	StatusSupport.down_with_keep(self, _arena, _player)
	await StatusSupport.settle(self)


func _tap(index: int, at: Vector2) -> void:
	StatusSupport.send_touch(self, index, at, true)
	StatusSupport.send_touch(self, index, at, false)


func _keep_pages() -> Array:
	var seen: Array = []
	_controls.keep_pager.reset()
	_controls.downed_keep_actions()
	for _page: int in _controls.keep_pager.count():
		seen.append_array(_controls.downed_keep_actions())
		_controls.keep_pager.go(1)
	_controls.keep_pager.reset()
	return seen


func _keep_insets() -> Vector4:
	return TouchKeepLayout.with_bottom_margin(
		_controls.safe_insets(), _controls.safe_bottom_margin()
	)


# --- Capacity and geometry, pure --------------------


func test_capacity_unpaged_and_paged_at_the_phone_viewports_with_the_guard_on() -> void:
	for case: Array in CASES:
		var size: Vector2 = case[0]
		(
			assert_int(TouchKeepLayout.capacity(size, GUARDED))
			. override_failure_message("unpaged %s" % size)
			. is_equal(case[2])
		)
		(
			assert_int(TouchKeepLayout.capacity(size, GUARDED, 99))
			. override_failure_message("paged %s" % size)
			. is_equal(case[3])
		)
		(
			assert_int(TouchKeepLayout.capacity(size, GUARDED, case[2]))
			. override_failure_message("exactly full %s" % size)
			. is_equal(case[2])
		)
		assert_int(TouchKeepLayout.capacity(size, GUARDED, int(case[2]) + 1)).is_equal(case[3])


func test_capacity_is_never_under_mains_at_the_four_named_viewports() -> void:
	for index: int in MAIN_CAPACITY.size():
		var size: Vector2 = CASES[index][0]
		assert_int(TouchKeepLayout.capacity(size, GUARDED)).is_greater_equal(MAIN_CAPACITY[index])
		assert_int(TouchKeepLayout.capacity(size, GUARDED, 99)).is_greater_equal(
			MAIN_CAPACITY[index]
		)


func test_capacity_with_the_guard_off() -> void:
	for case: Array in GUARDLESS:
		var size: Vector2 = case[0]
		(
			assert_int(TouchKeepLayout.capacity(size, Vector4.ZERO))
			. override_failure_message("unpaged %s" % size)
			. is_equal(case[1])
		)
		(
			assert_int(TouchKeepLayout.capacity(size, Vector4.ZERO, 99))
			. override_failure_message("paged %s" % size)
			. is_equal(case[2])
		)
	for index: int in MAIN_CAPACITY.size():
		assert_int(TouchKeepLayout.capacity(GUARDLESS[index][0], Vector4.ZERO)).is_greater_equal(
			MAIN_CAPACITY[index]
		)


func test_capacity_with_side_insets() -> void:
	var insets := Vector4(47.0, 0.0, 47.0, GUARD)
	var size := Vector2(844.0, 390.0)
	assert_int(TouchKeepLayout.capacity(size, insets)).is_equal(8)
	assert_int(TouchKeepLayout.capacity(size, insets, 99)).is_equal(7)
	assert_float(TouchKeepLayout.center(0, size, insets).x).is_equal_approx(255.553, 0.05)


func test_the_first_centre_the_last_centre_and_the_pager_rect() -> void:
	for case: Array in CASES:
		var size: Vector2 = case[0]
		var first := TouchKeepLayout.center(0, size, GUARDED)
		assert_vector(first).override_failure_message("first %s" % size).is_equal_approx(
			Vector2(case[4], 140.0), Vector2.ONE * 0.05
		)
		var pager := TouchKeepLayout.pager_rect(size, GUARDED)
		(
			assert_float(pager.position.x)
			. override_failure_message("pager x %s" % size)
			. is_equal_approx(case[5], 0.05)
		)
		assert_float(pager.position.y).is_equal_approx(104.0, 0.001)
		assert_vector(pager.size).is_equal(Vector2(44.0, 72.0))
		var unpaged: int = case[2]
		var paged: int = case[3]
		assert_float(TouchKeepLayout.center(unpaged - 1, size, GUARDED).x).is_less_equal(
			size.x - 36.0 + 0.05
		)
		assert_float(TouchKeepLayout.center(paged - 1, size, GUARDED).x).is_less_equal(
			pager.position.x - 4.0 - 36.0 + 0.05
		)
		for slot: int in paged:
			assert_float(TouchKeepLayout.center(slot, size, GUARDED).y).is_equal(140.0)


func test_a_page_local_slot_wraps_to_the_row() -> void:
	var size := Vector2(844.0, 390.0)
	assert_vector(TouchKeepLayout.center(0, size, GUARDED)).is_equal(
		TouchKeepLayout.center(9, size, GUARDED)
	)


func test_the_text_band_starts_under_the_circles_in_row_mode() -> void:
	var size := Vector2(844.0, 390.0)
	assert_float(TouchKeepLayout.band_bottom(size, GUARDED)).is_equal_approx(176.0, 0.001)
	var left := TouchKeepLayout.text_left(size, GUARDED)
	assert_float(left).is_greater_equal(
		TouchLayout.stick_center(size, GUARDED, GUARD).x + 144.0 * 0.51875 + 18.0 - 0.05
	)


# --- Clearance, real controls --------------------


func _assert_every_page_clear(label: String, options: int, paged: int, expect_pages: int) -> void:
	var seen := _keep_pages()
	assert_int(_controls._keep.entries().size()).is_equal(options)
	assert_int(_controls.keep_pager.count()).override_failure_message(label + " pages").is_equal(
		expect_pages
	)
	assert_int(seen.size()).is_equal(options)
	assert_array(seen).is_equal(_controls._keep.entries())
	for page: int in expect_pages:
		var shown := _controls.downed_keep_actions()
		assert_int(shown.size()).is_less_equal(paged)
		StatusSupport.assert_keep_page_clear(self, _controls, "%s page %d" % [label, page])
		_controls.keep_pager.go(1)
	_controls.keep_pager.reset()


func _clear_case(index: int, phone: bool) -> void:
	var case: Array = CASES[index]
	await _downed_rig(case[0], phone)
	var label := "%s guard %s" % [case[0], phone]
	var paged: int = case[3]
	if not phone:
		paged = GUARDLESS[index][2] if index < GUARDLESS.size() else paged
	_assert_every_page_clear(label, 12, paged, int(ceil(12.0 / float(paged))))


func test_844x390_every_page_is_clear_with_the_guard_on() -> void:
	await _clear_case(0, true)


func test_667x375_every_page_is_clear_with_the_guard_on() -> void:
	await _clear_case(1, true)


func test_640x360_every_page_is_clear_with_the_guard_on() -> void:
	await _clear_case(2, true)


func test_576x390_every_page_is_clear_with_the_guard_on() -> void:
	await _clear_case(3, true)


func test_844x390_every_page_is_clear_with_the_guard_off() -> void:
	await _clear_case(0, false)


func test_576x390_every_page_is_clear_with_the_guard_off() -> void:
	await _clear_case(3, false)


func test_844x344_is_vertically_clear_and_pages_nine_a_page() -> void:
	await _clear_case(4, true)


func test_844x340_pages_four_a_page_and_reaches_every_option() -> void:
	await _clear_case(5, true)


func test_800x300_pages_three_a_page_and_reaches_every_option() -> void:
	await _clear_case(6, true)


func test_the_side_inset_case_is_clear_on_every_page() -> void:
	var size := Vector2(844.0, 390.0)
	_controls = await StatusSupport.phone_rig(self, _player, size, true, "six", 12)
	_controls._safe_insets = Vector4(47.0, 0.0, 47.0, 0.0)
	StatusSupport.down_with_keep(self, _arena, _player)
	assert_int(TouchKeepLayout.capacity(size, _keep_insets(), 99)).is_equal(7)
	_assert_every_page_clear("inset", 12, 7, 2)


func test_unpaged_at_844x390() -> void:
	await _one_page_case(0)


func test_unpaged_at_667x375() -> void:
	await _one_page_case(1)


func test_unpaged_at_640x360() -> void:
	await _one_page_case(2)


func test_unpaged_at_576x390() -> void:
	await _one_page_case(3)


func _one_page_case(index: int) -> void:
	var viewport: Vector2 = CASES[index][0]
	await _downed_rig(viewport, true, 5)
	_controls.downed_keep_actions()
	assert_int(_controls.keep_pager.count()).is_equal(1)
	assert_bool(_controls.keep_pager.visible()).is_false()
	assert_int(_controls.downed_keep_actions().size()).is_equal(5)
	StatusSupport.assert_keep_page_clear(self, _controls, "%s unpaged" % viewport)


# --- Swipe and tap --------------------


func _keep_centre(slot: int) -> Vector2:
	return TouchKeepLayout.center(slot, _controls.size, _keep_insets())


func test_a_left_swipe_on_a_keep_circle_pages_and_toggles_nothing() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_controls.downed_keep_actions()
	var events := EventSink.events().size()
	var at := _keep_centre(2)
	StatusSupport.send_touch(self, 1, at, true)
	StatusSupport.send_drag(self, 1, at + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_touch(self, 1, at + Vector2(-60.0, 0.0), false)
	assert_int(_controls.keep_pager.page()).is_equal(1)
	assert_array(_controls._keep.ids).is_empty()
	StatusSupport.send_touch(self, 1, at, true)
	StatusSupport.send_drag(self, 1, at + Vector2(60.0, 0.0), Vector2(60.0, 0.0))
	StatusSupport.send_touch(self, 1, at + Vector2(60.0, 0.0), false)
	assert_int(_controls.keep_pager.page()).is_equal(0)
	assert_array(_controls._keep.ids).is_empty()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_str(_controls._turn_feedback).is_empty()
	assert_bool(_player.is_downed).is_true()


func test_a_tap_on_a_keep_circle_toggles_it_on_release() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	var entries := _controls.downed_keep_actions()
	var at := _keep_centre(1)
	StatusSupport.send_touch(self, 1, at, true)
	assert_array(_controls._keep.ids).is_empty()
	StatusSupport.send_touch(self, 1, at, false)
	assert_bool(_controls._keep.is_on(entries[1])).is_true()


func test_a_tap_on_the_keep_pager_pages_and_wraps() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_controls.downed_keep_actions()
	var target := TouchKeepLayout.pager_rect(_controls.size, _keep_insets()).get_center()
	var events := EventSink.events().size()
	_tap(1, target)
	assert_int(_controls.keep_pager.page()).is_equal(1)
	_tap(1, target)
	assert_int(_controls.keep_pager.page()).is_equal(0)
	assert_array(_controls._keep.ids).is_empty()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_str(_controls._turn_feedback).is_empty()


func test_an_unpaged_keep_row_keeps_press_on_touch_down() -> void:
	await _downed_rig(Vector2(844.0, 390.0), true, 5)
	var entries := _controls.downed_keep_actions()
	var at := _keep_centre(0)
	StatusSupport.send_touch(self, 1, at, true)
	assert_bool(_controls._keep.is_on(entries[0])).is_true()
	StatusSupport.send_touch(self, 1, at, false)


# --- The open list --------------------


func test_the_keep_row_yields_to_the_open_list_and_comes_back() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	var centres: Array[Vector2] = []
	for slot: int in 3:
		centres.append(_keep_centre(slot))
	assert_int(_controls.downed_keep_actions().size()).is_equal(8)
	_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	StatusSupport.quiet(_player, _panel())
	var list := _panel().get_node("StatusList") as StatusList
	assert_bool(list.is_open()).is_true()
	assert_array(_controls.downed_keep_actions()).is_empty()
	for at: Vector2 in centres:
		(
			assert_bool(TouchStatusTap.claimed(_controls, at))
			. override_failure_message("%s" % at)
			. is_false()
		)
	StatusSupport.send_touch(self, 1, centres[0], true)
	assert_bool(list.is_open()).is_true()
	assert_array(_controls._keep.ids).is_empty()
	StatusSupport.send_touch(self, 1, centres[0], false)
	assert_array(_controls._keep.ids).is_empty()
	if not list.is_open():
		_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	assert_bool(list.is_open()).is_false()
	assert_int(_controls.downed_keep_actions().size()).is_equal(8)


# --- Text --------------------


func _assert_text_clear(viewport: Vector2) -> void:
	await _downed_rig(viewport)
	var font := ThemeDB.fallback_font
	var insets := _keep_insets()
	var s := TouchLayout.scale_of(_controls)
	var stick := _controls.stick_center()
	var pager := (
		TouchBottomRow
		. pager_rect(_controls.size, _controls.safe_insets(), _controls.safe_bottom_margin())
		. grow(18.0)
	)
	var circles_bottom := TouchKeepLayout.center(0, _controls.size, insets).y + 36.0
	var blocks := TouchKeepLayout.text_blocks(font, _controls._keep, _controls.size, insets)
	var result := TouchDownedResult.block(
		font, "last: the hit landed", _controls.size, insets, _controls._keep
	)
	if not result.is_empty():
		blocks.append(result)
	for block: Dictionary in blocks:
		if String(block["text"]).is_empty():
			continue
		var rect := Rect2(
			Vector2(block["left"], block["top"]),
			Vector2(
				float(block["right"]) - float(block["left"]),
				float(block["bottom"]) - float(block["top"])
			)
		)
		var where := "%s %s" % [viewport, block["text"]]
		(
			assert_float(rect.position.y)
			. override_failure_message(where + " under the circles")
			. is_greater_equal(circles_bottom + 4.0 - 0.001)
		)
		(
			assert_bool(
				StatusSupport.circle_misses_rect(
					stick, 144.0 * s + 18.0 - StatusSupport.TANGENT_PX, rect
				)
			)
			. override_failure_message(where + " in the stick zone")
			. is_true()
		)
		(
			assert_bool(rect.intersects(pager))
			. override_failure_message(where + " meets the action pager")
			. is_false()
		)
		assert_bool(Rect2(Vector2.ZERO, viewport).encloses(rect)).is_true()


func test_the_text_lines_clear_the_stick_and_the_pager_at_844x390() -> void:
	await _assert_text_clear(Vector2(844.0, 390.0))


func test_the_text_lines_clear_the_stick_and_the_pager_at_667x375() -> void:
	await _assert_text_clear(Vector2(667.0, 375.0))


func test_the_text_lines_clear_the_stick_and_the_pager_at_576x390() -> void:
	await _assert_text_clear(Vector2(576.0, 390.0))


func test_the_pager_targets_list_the_keep_pager_only_while_the_row_pages() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_controls.downed_keep_actions()
	var targets := TouchBottomRow.pager_targets(_controls)
	assert_int(targets.size()).is_equal(2)
	var keep_rect := TouchKeepLayout.pager_rect(_controls.size, _keep_insets())
	assert_bool(targets[1]["rect"] == keep_rect).is_true()
	assert_int(targets[1]["count"]).is_equal(2)
	assert_int(targets[1]["page"]).is_equal(0)
	assert_bool(TouchStatusTap.claimed(_controls, keep_rect.get_center())).is_true()
	_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	StatusSupport.quiet(_player, _panel())
	assert_int(TouchBottomRow.pager_targets(_controls).size()).is_equal(1)
	assert_bool(TouchBottomRow.claims(_controls, keep_rect.get_center())).is_false()


func test_an_unpaged_keep_row_lists_no_keep_pager() -> void:
	await _downed_rig(Vector2(844.0, 390.0), true, 5)
	_controls.downed_keep_actions()
	assert_int(TouchBottomRow.pager_targets(_controls).size()).is_equal(1)


func test_standing_up_returns_the_keep_row_to_its_first_page() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_controls.downed_keep_actions()
	_controls.keep_pager.go(1)
	assert_int(_controls.keep_pager.page()).is_equal(1)
	_player.is_downed = false
	_controls._process(0.0)
	assert_int(_controls.keep_pager.page()).is_equal(0)


func test_the_draw_yields_the_keep_row_while_the_list_is_open() -> void:
	# `_draw` cannot be driven off the render thread, so this pins its guard in the source.
	var source := FileAccess.get_file_as_string("res://ui/touch_controls.gd")
	var start := source.find("func _draw() -> void:")
	assert_int(start).is_greater_equal(0)
	var body := source.substr(start, source.find("\nfunc ", start + 1) - start)
	var guard := body.find("if not TouchBottomRow.list_open(self):")
	assert_int(guard).is_greater_equal(0)
	assert_int(body.find("TouchKeepLayout.draw(", guard)).is_greater(guard)
	assert_int(body.find("TouchDownedResult.draw(", guard)).is_greater(guard)
	assert_int(body.find("TouchBottomRow.draw_pagers(")).is_greater(guard)


# --- Non-row mode, node for node --------------------


func _shown_row() -> DownedKeepRow:
	var row := DownedKeepRow.new()
	row.sync(
		{RunSlots.HELD_KEY: 2, RunSlots.UNLOCKED_KEY: false, RunSlots.NEXT_PRICE_KEY: 0.0},
		[{"id": "skill:a"}, {"id": "skill:b"}, {"id": "skill:c"}]
	)
	assert_bool(row.shown()).is_true()
	return row


func test_non_row_geometry_ignores_the_bottom_margin() -> void:
	var row := _shown_row()
	var font := ThemeDB.fallback_font
	for size: Vector2 in [Vector2(1152.0, 648.0), Vector2(2640.0, 1080.0), Vector2(880.0, 900.0)]:
		var bare := Vector4.ZERO
		var guarded := Vector4(0.0, 0.0, 0.0, GUARD)
		assert_bool(TouchTopRow.applies(size, bare)).is_false()
		assert_int(TouchKeepLayout.columns(size, guarded)).is_equal(
			TouchKeepLayout.columns(size, bare)
		)
		assert_int(TouchKeepLayout.capacity(size, guarded)).is_equal(
			TouchKeepLayout.capacity(size, bare)
		)
		assert_int(TouchKeepLayout.capacity(size, guarded, 99)).is_equal(
			TouchKeepLayout.capacity(size, bare, 99)
		)
		for index: int in TouchKeepLayout.capacity(size, bare):
			assert_vector(TouchKeepLayout.center(index, size, guarded)).is_equal(
				TouchKeepLayout.center(index, size, bare)
			)
		assert_float(TouchKeepLayout.band_bottom(size, guarded)).is_equal(
			TouchKeepLayout.band_bottom(size, bare)
		)
		assert_float(TouchKeepLayout.text_left(size, guarded)).is_equal(
			TouchKeepLayout.text_left(size, bare)
		)
		assert_array(TouchKeepLayout.text_blocks(font, row, size, guarded)).is_equal(
			TouchKeepLayout.text_blocks(font, row, size, bare)
		)
		assert_bool(TouchKeepLayout.pager_rect(size, guarded) == Rect2()).is_true()


func test_the_desktop_keep_row_equals_the_literals_in_the_keep_suite() -> void:
	var size := Vector2(1152.0, 648.0)
	var row := _shown_row()
	assert_int(TouchKeepLayout.columns(size, Vector4.ZERO)).is_equal(6)
	assert_vector(TouchKeepLayout.center(0, size, Vector4.ZERO)).is_equal(Vector2(92.0, 44.0))
	assert_vector(TouchKeepLayout.center(6, size, Vector4.ZERO)).is_equal(Vector2(92.0, 116.0))
	assert_float(TouchKeepLayout.band_bottom(size, Vector4.ZERO)).is_equal(152.0)
	var blocks := TouchKeepLayout.text_blocks(ThemeDB.fallback_font, row, size, Vector4.ZERO)
	assert_float(float(blocks[0]["top"])).is_equal(156.0)


func test_with_bottom_margin_replaces_only_the_bottom_inset() -> void:
	assert_vector(TouchKeepLayout.with_bottom_margin(Vector4(1.0, 2.0, 3.0, 4.0), 84.0)).is_equal(
		Vector4(1.0, 2.0, 3.0, 84.0)
	)
