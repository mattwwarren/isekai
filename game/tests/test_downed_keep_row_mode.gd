extends GdUnitTestSuite

# #1197: a downed body's keep choices on a phone (`TouchTopRow.applies`) are pages of the one
# bottom row. The row's pages run: the downed options, then the keep group, then the payers, four
# to a page in the action row's own slots and at its circle size, behind the one pager target
# (`› p/N`). Nothing draws between the status band and the row: the keep status, the price and
# the last result are one clipped line in the band. The literals are the plan's arithmetic
# written as numbers: with the 84 px guard the row's centre y is `vy - 84 - 100 s` and its radius
# `60 s`; 12 skills on two held slots (buy hidden) is 2 + 3 + 4 = 9 pages, and the payers are 14
# (12 skills, the ceiling and the scar). Non-row output is pinned node for node, with and without
# a bottom margin. No test hits a model.

const GUARD := 84.0
const GUARDED := Vector4(0.0, 0.0, 0.0, GUARD)
const A := TouchPager.KIND_ACTION
const K := TouchPager.KIND_KEEP
const P := TouchPager.KIND_PAYER
## The page kinds of a 12-skill, two-slot downed row.
const KINDS := [A, A, K, K, K, P, P, P, P]
const FIRST_KEEP_PAGE := 2
const PAGES := 9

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


func _downed_rig(
	viewport: Vector2, phone := true, skills := 12, held := 2, insets := Vector4.ZERO
) -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, "six", skills)
	_controls._safe_insets = insets
	StatusSupport.down_with_keep(self, _arena, _player, held)
	await StatusSupport.settle(self)
	_controls.visible_button_actions()


func _keep_insets() -> Vector4:
	return TouchKeepLayout.with_bottom_margin(
		_controls.safe_insets(), _controls.safe_bottom_margin()
	)


func _go_to(page: int) -> void:
	_controls.visible_button_actions()
	_controls.row_pager.go(page - _controls.row_pager.page())
	assert_int(_controls.row_pager.page()).is_equal(page)


func _pager_centre() -> Vector2:
	return (
		TouchBottomRow
		. pager_rect(_controls.size, _controls.safe_insets(), _controls.safe_bottom_margin())
		. get_center()
	)


func _width(text: String) -> float:
	return (
		ThemeDB
		. fallback_font
		. get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, TouchControls.LABEL_FONT_SIZE)
		. x
	)


# --- The matrix: every viewport, every page --------------------


## `s` above zero is the plan's scale with the guard on, and pins the row's y and radius to the
## arithmetic; otherwise they are read off the action circles of page 0.
func _matrix(
	label: String, viewport: Vector2, s: float, phone := true, insets := Vector4.ZERO
) -> void:
	await _downed_rig(viewport, phone, 12, 2, insets)
	var size := viewport
	# (a) Reach: every option, keep entry and payer once, in order, on the literal pages.
	var walk := StatusSupport.row_pages(_controls)
	assert_array(walk["actions"]).override_failure_message(label + " options").is_equal(
		DownedResolver.OPTIONS
	)
	var keep := _controls._keep.entries()
	assert_int(keep.size()).override_failure_message(label + " keep size").is_equal(12)
	assert_array(walk["keep"]).override_failure_message(label + " keep").is_equal(keep)
	var payers := _controls._downed_source_actions()
	assert_int(payers.size()).is_equal(14)
	assert_array(walk["payers"]).override_failure_message(label + " payers").is_equal(payers)
	assert_int(_controls.row_pager.count()).override_failure_message(label + " pages").is_equal(
		PAGES
	)
	assert_array(walk["kinds"]).override_failure_message(label + " kinds").is_equal(KINDS)
	# (b) One y and one radius for every circle on every page.
	var row_y := _controls.button_center(DownedResolver.OPTIONS[0]).y
	var radius := TouchLayout.button_radius(_controls)
	if s > 0.0:
		assert_float(row_y).override_failure_message(label + " row y").is_equal_approx(
			size.y - GUARD - 100.0 * s, 0.01
		)
		assert_float(radius).is_equal_approx(60.0 * s, 0.001)
	var circle_top := TouchBottomRow.circle_top_y(
		size, _controls.safe_insets(), _controls.safe_bottom_margin()
	)
	var player_square := Rect2(size * 0.5 - Vector2.ONE * 24.0, Vector2.ONE * 48.0)
	for page: int in PAGES:
		_go_to(page)
		var where := "%s page %d" % [label, page]
		for action: String in _controls.visible_button_actions():
			assert_float(_controls.button_center(action).y).is_equal_approx(row_y, 0.01)
		for index: int in payers.size():
			if _controls.row_pager.slot(P, index) >= 0:
				var at := _controls.downed_source_button_center(payers[index])
				assert_float(at.y).override_failure_message(where + " payer").is_equal_approx(
					row_y, 0.01
				)
		var shown := _controls.downed_keep_actions()
		assert_bool(shown.is_empty()).override_failure_message(where + " keep shown").is_equal(
			KINDS[page] != K
		)
		(
			assert_float(TouchKeepLayout.circle_radius(size, _keep_insets()))
			. override_failure_message(where + " keep radius")
			. is_equal_approx(radius, 0.001)
		)
		for entry: Dictionary in shown:
			var at := _controls.downed_keep_button_center(entry)
			assert_float(at.y).override_failure_message(where + " keep y").is_equal_approx(
				row_y, 0.01
			)
			# (c) Nothing in the gap: the circle's top is the row's.
			assert_float(at.y - radius).is_greater_equal(circle_top - 0.01)
			# (d) The player's square is uncovered.
			(
				assert_bool(StatusSupport.circle_misses_rect(at, radius, player_square))
				. override_failure_message(where + " covers the player")
				. is_true()
			)
			assert_float(at.distance_to(size * 0.5)).is_greater(radius)
		if KINDS[page] == K:
			StatusSupport.assert_keep_page_in_row(self, _controls, where)
	# (c) No keep text and no result block under the band; the band line stays in the band.
	var font := ThemeDB.fallback_font
	_go_to(FIRST_KEEP_PAGE)
	(
		assert_array(TouchKeepLayout.text_blocks(font, _controls._keep, size, _keep_insets()))
		. is_empty()
	)
	(
		assert_dict(TouchDownedResult.block(font, "x", size, _keep_insets(), _controls._keep))
		. is_empty()
	)
	var band := TouchBottomRow.band_block(_controls, font, _controls._keep, "the hit landed")
	assert_dict(band).override_failure_message(label + " band block").is_not_empty()
	var rect: Rect2 = band["rect"]
	(
		assert_bool(TouchTopRow.band_rect(size, _controls.safe_insets()).encloses(rect))
		. override_failure_message("%s band rect %s" % [label, rect])
		. is_true()
	)
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	# (e) A real tap on a keep circle toggles it on release, through `DownedKeepRow.toggle`.
	var entry: Dictionary = _controls.downed_keep_actions()[0]
	var at := _controls.downed_keep_button_center(entry)
	StatusSupport.send_touch(self, 1, at, true)
	assert_array(_controls._keep.ids).override_failure_message(label + " on press").is_empty()
	StatusSupport.send_touch(self, 1, at, false)
	var skill_name := _controls._keep.name_of(entry)
	assert_bool(_controls._keep.ids.has(String(entry["skill_id"]))).is_true()
	assert_str(_controls._keep.status_line()).is_equal(DownedKeepRow.STATUS_LINE % skill_name)


func test_844x390_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("844x390", Vector2(844.0, 390.0), 0.51875)


func test_667x375_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("667x375", Vector2(667.0, 375.0), 0.471875)


func test_640x360_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("640x360", Vector2(640.0, 360.0), 0.425)


func test_576x390_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("576x390", Vector2(576.0, 390.0), 0.51875)


func test_800x300_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("800x300", Vector2(800.0, 300.0), 44.0 / 108.0)


func test_844x344_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("844x344", Vector2(844.0, 344.0), 44.0 / 108.0)


func test_844x340_downed_keep_pages_in_the_bottom_row() -> void:
	await _matrix("844x340", Vector2(844.0, 340.0), 44.0 / 108.0)


func test_844x390_downed_keep_pages_in_the_bottom_row_with_the_guard_off() -> void:
	await _matrix("844x390 guard off", Vector2(844.0, 390.0), 0.0, false)


func test_576x390_downed_keep_pages_in_the_bottom_row_with_the_guard_off() -> void:
	await _matrix("576x390 guard off", Vector2(576.0, 390.0), 0.0, false)


func test_844x390_downed_keep_pages_in_the_bottom_row_with_side_insets() -> void:
	await _matrix("844x390 side insets", Vector2(844.0, 390.0), 0.0, true, Vector4(47, 0, 47, 0))


# --- Paging, tapping and the marker --------------------


func test_a_left_swipe_on_a_keep_circle_pages_and_toggles_nothing() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(FIRST_KEEP_PAGE)
	var events := EventSink.events().size()
	var at := _controls.downed_keep_button_center(_controls.downed_keep_actions()[2])
	StatusSupport.send_touch(self, 1, at, true)
	StatusSupport.send_drag(self, 1, at + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
	StatusSupport.send_touch(self, 1, at + Vector2(-60.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(FIRST_KEEP_PAGE + 1)
	assert_array(_controls._keep.ids).is_empty()
	StatusSupport.send_touch(self, 1, at, true)
	StatusSupport.send_drag(self, 1, at + Vector2(60.0, 0.0), Vector2(60.0, 0.0))
	StatusSupport.send_touch(self, 1, at + Vector2(60.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(FIRST_KEEP_PAGE)
	assert_array(_controls._keep.ids).is_empty()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_str(_controls._turn_feedback).is_empty()
	assert_bool(_player.is_downed).is_true()


func test_a_tap_on_the_pager_target_from_a_keep_page_pages_and_wraps() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(FIRST_KEEP_PAGE)
	var events := EventSink.events().size()
	for page: int in range(FIRST_KEEP_PAGE + 1, FIRST_KEEP_PAGE + 4):
		StatusSupport.tap(self, 1, _pager_centre())
		assert_int(_controls.row_pager.page()).is_equal(page)
	assert_str(String(_controls.row_pager.current()["kind"])).is_equal(P)
	_go_to(PAGES - 1)
	StatusSupport.tap(self, 1, _pager_centre())
	assert_int(_controls.row_pager.page()).is_equal(0)
	assert_array(_controls._keep.ids).is_empty()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_str(_controls._turn_feedback).is_empty()


func test_paging_across_the_keep_pages_submits_nothing() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	var events := EventSink.events().size()
	for _step: int in PAGES:
		StatusSupport.tap(self, 1, _pager_centre())
	assert_int(_controls.row_pager.page()).is_equal(0)
	_go_to(FIRST_KEEP_PAGE)
	for _step: int in 2:
		var at := _controls.downed_keep_button_center(_controls.downed_keep_actions()[0])
		StatusSupport.send_touch(self, 2, at, true)
		StatusSupport.send_drag(self, 2, at + Vector2(-60.0, 0.0), Vector2(-60.0, 0.0))
		StatusSupport.send_touch(self, 2, at + Vector2(-60.0, 0.0), false)
	assert_int(_controls.row_pager.page()).is_equal(FIRST_KEEP_PAGE + 2)
	assert_int(EventSink.events().size()).is_equal(events)
	assert_bool(_player.is_downed).is_true()
	assert_array(_controls._keep.ids).is_empty()
	assert_str(_controls._turn_feedback).is_empty()


func test_the_pager_targets_list_one_target_and_the_marker_reads_p_over_n() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(FIRST_KEEP_PAGE)
	var targets := TouchBottomRow.pager_targets(_controls)
	assert_int(targets.size()).is_equal(1)
	assert_int(targets[0]["page"]).is_equal(FIRST_KEEP_PAGE)
	assert_int(targets[0]["count"]).is_equal(PAGES)
	assert_bool(targets[0]["back"]).is_false()


func test_option_n_is_still_the_nth_downed_option() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(0)
	assert_array(_controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS.slice(0, 4))
	_go_to(1)
	assert_array(_controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS.slice(4))


func test_the_keep_circles_stay_while_the_list_is_open() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	StatusSupport.quiet(_player, _panel())
	var list := _panel().get_node("StatusList") as StatusList
	assert_bool(list.is_open()).is_true()
	_go_to(FIRST_KEEP_PAGE)
	var shown := _controls.downed_keep_actions()
	assert_int(shown.size()).is_equal(TouchPager.PAGE_SIZE)
	var radius := TouchLayout.button_radius(_controls)
	for entry: Dictionary in shown:
		var at := _controls.downed_keep_button_center(entry)
		(
			assert_bool(StatusSupport.circle_misses_rect(at, radius, list.list_rect()))
			. override_failure_message("%s under the list" % at)
			. is_true()
		)
		assert_bool(TouchStatusTap.claimed(_controls, at)).is_true()


func test_a_hidden_keep_row_adds_no_keep_pages() -> void:
	await _downed_rig(Vector2(844.0, 390.0), true, 3, 1)
	assert_bool(_controls._keep.shown()).is_false()
	var walk := StatusSupport.row_pages(_controls)
	assert_array(walk["kinds"]).is_equal([A, A, P, P])
	assert_array(walk["keep"]).is_empty()
	var font := ThemeDB.fallback_font
	var band := TouchBottomRow.band_block(_controls, font, _controls._keep, "Strike landed.")
	assert_str(String(band["text"])).is_equal("Strike landed.")
	assert_dict(TouchBottomRow.band_block(_controls, font, _controls._keep, "")).is_empty()


func test_standing_up_returns_the_row_to_page_zero() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(FIRST_KEEP_PAGE + 1)
	_player.is_downed = false
	_controls._process(0.0)
	_controls.visible_button_actions()
	assert_int(_controls.row_pager.page()).is_equal(0)
	assert_array(StatusSupport.row_pages(_controls)["kinds"]).is_equal([A, A, A])
	assert_array(_controls.downed_keep_actions()).is_empty()


func test_dropping_skills_on_a_payer_page_clamps_and_submits_nothing() -> void:
	await _downed_rig(Vector2(844.0, 390.0))
	_go_to(PAGES - 1)
	var events := EventSink.events().size()
	var kept := PackedStringArray()
	for index: int in 8:
		kept.append("skill:s%02d" % index)
	SkillLedger.keep_only(_player.actor_id, kept)
	_controls._process(0.0)
	_controls.visible_button_actions()
	# 8 skills: two option pages, two keep pages, and 10 payers on three pages.
	assert_int(_controls.row_pager.count()).is_equal(7)
	assert_int(_controls.row_pager.page()).is_equal(6)
	assert_str(String(_controls.row_pager.current()["kind"])).is_equal(P)
	assert_int(EventSink.events().size()).is_equal(events)
	assert_bool(_player.is_downed).is_true()


# --- Pure geometry and the band line --------------------


func test_entry_at_picks_the_nearest_circle_between_two() -> void:
	var size := Vector2(844.0, 390.0)
	var s := 0.51875
	var first := DownedKeepRow.skill_entry("skill:a")
	var second := DownedKeepRow.skill_entry("skill:b")
	var entries: Array[Dictionary] = [first, second]
	var c0 := TouchKeepLayout.center(0, size, GUARDED)
	var c1 := TouchKeepLayout.center(1, size, GUARDED)
	assert_vector(c1 - c0).is_equal_approx(Vector2(144.0 * s, 0.0), Vector2.ONE * 0.01)
	var at := c0.lerp(c1, 0.6)
	var reach := TouchKeepLayout.circle_radius(size, GUARDED) + TouchControls.BUTTON_HIT_MARGIN_PX
	assert_float(at.distance_to(c0)).is_less_equal(reach)
	assert_dict(TouchKeepLayout.entry_at(at, entries, size, GUARDED)).is_equal(second)
	assert_dict(TouchKeepLayout.entry_at(c0, entries, size, GUARDED)).is_equal(first)
	# Inside the hit margin, outside the drawn circle: still the circle's, as for an action circle.
	var below := c0 + Vector2(0.0, 60.0 * s + TouchControls.BUTTON_HIT_MARGIN_PX * 0.5)
	assert_dict(TouchKeepLayout.entry_at(below, entries, size, GUARDED)).is_equal(first)
	var outside := c0 + Vector2(0.0, 60.0 * s + TouchControls.BUTTON_HIT_MARGIN_PX + 1.0)
	assert_dict(TouchKeepLayout.entry_at(outside, entries, size, GUARDED)).is_empty()


func _buy_row() -> DownedKeepRow:
	var row := DownedKeepRow.new()
	var owned: Array = []
	for skill: Array in [["skill:a", "Alpha"], ["skill:b", "Beta"], ["skill:c", "Gamma"]]:
		owned.append({"id": skill[0], "name": skill[1], "proficiency": 50.0})
	owned.append({"id": "skill:d", "name": "Delta", "proficiency": 50.0})
	row.sync(
		{RunSlots.HELD_KEY: 2, RunSlots.UNLOCKED_KEY: true, RunSlots.NEXT_PRICE_KEY: 10.0}, owned
	)
	assert_bool(row.entries().has(DownedKeepRow.buy_entry())).is_true()
	assert_bool(row.toggle_skill("skill:a")).is_true()
	return row


func test_the_band_line_leads_with_what_the_page_is_about() -> void:
	var row := _buy_row()
	var status := "keeping: Alpha"
	var price := RunSlots.PRICE_LINE % 10.0
	var sep := TurnStatus.SEP
	assert_str(TouchKeepLayout.band_line(row, "R", true)).is_equal(status + sep + price + sep + "R")
	assert_str(TouchKeepLayout.band_line(row, "R", false)).is_equal(
		"R" + sep + status + sep + price
	)
	assert_str(TouchKeepLayout.band_line(row, "", true)).is_equal(status + sep + price)
	assert_str(TouchKeepLayout.band_line(row, "", false)).is_equal(status + sep + price)


func test_a_hidden_row_gives_only_the_result_and_nothing_gives_nothing() -> void:
	var hidden := DownedKeepRow.new()
	assert_str(TouchKeepLayout.band_line(hidden, "R", true)).is_equal("R")
	assert_str(TouchKeepLayout.band_line(hidden, "R", false)).is_equal("R")
	assert_str(TouchKeepLayout.band_line(hidden, "", false)).is_equal("")
	assert_str(TouchKeepLayout.band_line(hidden, "", true)).is_equal("")


func test_a_shown_row_with_no_circles_still_says_it_keeps_nothing() -> void:
	var row := DownedKeepRow.new()
	row.sync({RunSlots.HELD_KEY: 2}, [])
	assert_bool(row.shown()).is_true()
	assert_array(row.entries()).is_empty()
	assert_str(TouchKeepLayout.band_line(row, "", true)).is_equal(DownedKeepRow.STATUS_NOTHING)
	assert_str(TouchKeepLayout.band_line(row, "R", false)).is_equal(
		"R" + TurnStatus.SEP + DownedKeepRow.STATUS_NOTHING
	)


func test_a_twelve_name_status_clips_with_an_ellipsis_inside_the_band() -> void:
	await _downed_rig(Vector2(667.0, 375.0), true, 12, 12)
	_controls.downed_keep_actions()
	for index: int in 12:
		assert_bool(_controls._keep.toggle_skill("skill:s%02d" % index)).is_true()
	_go_to(FIRST_KEEP_PAGE)
	var band := TouchBottomRow.band_block(
		_controls, ThemeDB.fallback_font, _controls._keep, "the hit landed"
	)
	var text := String(band["text"])
	assert_str(text).ends_with(TouchKeepLayout.ELLIPSIS)
	assert_str(text).starts_with("keeping: ")
	assert_float(_width(text)).is_less_equal(TouchLayout.status_avail(_controls))
	var rect: Rect2 = band["rect"]
	assert_float(_width(text)).is_less_equal(rect.size.x - TouchLayout.STATUS_PAD_PX * 2.0)
	(
		assert_bool(TouchTopRow.band_rect(_controls.size, _controls.safe_insets()).encloses(rect))
		. is_true()
	)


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
		assert_float(TouchKeepLayout.circle_radius(size, guarded)).is_equal(
			TouchKeepLayout.RADIUS_PX
		)


func test_the_desktop_keep_row_equals_the_literals_in_the_keep_suite() -> void:
	var size := Vector2(1152.0, 648.0)
	var row := _shown_row()
	assert_int(TouchKeepLayout.columns(size, Vector4.ZERO)).is_equal(6)
	assert_vector(TouchKeepLayout.center(0, size, Vector4.ZERO)).is_equal(Vector2(92.0, 44.0))
	assert_vector(TouchKeepLayout.center(6, size, Vector4.ZERO)).is_equal(Vector2(92.0, 116.0))
	assert_float(TouchKeepLayout.band_bottom(size, Vector4.ZERO)).is_equal(152.0)
	var blocks := TouchKeepLayout.text_blocks(ThemeDB.fallback_font, row, size, Vector4.ZERO)
	assert_float(float(blocks[0]["top"])).is_equal(156.0)


func test_desktop_1152x648_downed_keep_row_is_unchanged() -> void:
	var size := StatusSupport.DESKTOP
	await _downed_rig(size, false)
	assert_bool(TouchTopRow.applies(size, _controls.safe_insets())).is_false()
	assert_int(_controls.row_pager.count()).is_equal(1)
	assert_array(_controls.visible_button_actions()).is_equal(_controls._state_button_actions())
	var insets := _keep_insets()
	var shown := _controls.downed_keep_actions()
	assert_int(shown.size()).is_equal(12)
	assert_array(shown).is_equal(_controls._keep.entries(TouchKeepLayout.capacity(size, insets)))
	for index: int in shown.size():
		assert_vector(_controls.downed_keep_button_center(shown[index])).is_equal(
			TouchKeepLayout.center(index, size, insets)
		)
	assert_vector(_controls.downed_keep_button_center(shown[0])).is_equal(Vector2(92.0, 44.0))
	assert_vector(_controls.downed_keep_button_center(shown[1])).is_equal(Vector2(164.0, 44.0))
	assert_vector(_controls.downed_keep_button_center(shown[6])).is_equal(Vector2(92.0, 116.0))
	var font := ThemeDB.fallback_font
	var blocks := TouchKeepLayout.text_blocks(font, _controls._keep, size, insets)
	assert_float(float(blocks[0]["top"])).is_equal(156.0)
	assert_dict(TouchBottomRow.band_block(_controls, font, _controls._keep, "x")).is_empty()


func test_with_bottom_margin_replaces_only_the_bottom_inset() -> void:
	assert_vector(TouchKeepLayout.with_bottom_margin(Vector4(1.0, 2.0, 3.0, 4.0), 84.0)).is_equal(
		Vector4(1.0, 2.0, 3.0, 84.0)
	)
