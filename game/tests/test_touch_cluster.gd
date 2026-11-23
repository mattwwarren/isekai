extends GdUnitTestSuite

# RFC 0018 H2 (#1085, operator resolution R2′, round 3): `TouchCluster`, the pure reader of
# the touch controls' circles that bounds the status strip and places the open list. Every
# control is the circle it is drawn as, never its bounding box, so a disc that clips the
# panel's column by a few pixels bounds only the rows it truly covers. The strip-side cases
# live here, not in test_status_strip.gd, which sits near the 1000-line lint ceiling.
# No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
## The bottom row's guardless 844x390 geometry (#1194): the width fit binds, so one scale
## s = (844 - 60) / 960 = 49 / 60 sizes the pad, the D-pad, the circles and the pager target. The
## pad's centre is (200s, 390 - 176s), its radius 148s; the row's leftmost circle is at x 844 - 552s
## and the pager target (44 x 120s) sits 8 px left of the row, whose left edge is 844 - 612s.
const S_GUARDLESS := 49.0 / 60.0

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
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _strip() -> StatusStrip:
	return _panel().status_strip()


## Refreshes the strip at `now_ms`, then lets the panel hand it the room.
func _sync(now_ms := 1000) -> void:
	_strip().refresh(_player, now_ms)
	_panel()._apply_room()


## A refresh past the callout's time, so the rows (not the callout) are what is measured.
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


## The rig at `viewport` with three skills and six states, settled and quiet.
func _rig(viewport: Vector2, phone := false) -> void:
	_grant_three()
	StatusSupport.six_states(_player)
	_controls = StatusSupport.touch_rig(_player, _panel(), viewport, phone)
	_sync()
	await StatusSupport.settle(self)
	_quiet()


## A bare `TouchControls` of `viewport` for the unit cases, no states.
func _controls_at(viewport: Vector2, phone := false) -> TouchControls:
	_controls = StatusSupport.touch_rig(_player, _panel(), viewport, phone)
	return _controls


func _pad_top() -> float:
	return _controls.stick_center().y - TouchCluster.PAD_DRAWN_RADIUS_PX


## The strip's room as `_apply_room` hands it, in panel units.
func _room() -> float:
	return _strip()._room


func _assert_rows_above_pad(label: String) -> void:
	var strip := _strip()
	var rects: Array[Rect2] = []
	for index: int in strip.entry_keys().size():
		rects.append(strip.entry_rect(index))
	if strip.more_text() != "" or strip.form() == StatusStrip.FORM_SUMMARY:
		rects.append(strip.more_rect())
	assert_int(rects.size()).is_greater(0)
	for rect: Rect2 in rects:
		(
			assert_float(rect.end.y)
			. override_failure_message("%s: a strip row ends at %s, below the pad" % [label, rect])
			. is_less_equal(_pad_top() + 0.5)
		)
		assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()


# --- The helper ---------------------------------------------------------------


func test_no_controls_and_detached_controls_bound_nothing() -> void:
	assert_float(TouchCluster.clear_below(null, 0.0, 240.0, 100.0)).is_equal(INF)
	var controls := _controls_at(PHONE)
	controls.get_parent().remove_child(controls)
	auto_free(controls)
	assert_float(TouchCluster.clear_below(controls, 0.0, 240.0, 100.0)).is_equal(INF)
	assert_array(TouchCluster.discs(controls)).is_empty()
	_controls = null


## The pager target's pseudo-disc at the guardless rig, from the geometry above.
func _guardless_pager_disc() -> Dictionary:
	var left := 844.0 - 612.0 * S_GUARDLESS - 52.0
	var height := 120.0 * S_GUARDLESS
	return {
		"center": Vector2(left + 22.0, 390.0 - 160.0 * S_GUARDLESS + height * 0.5),
		"radius": 0.5 * sqrt(44.0 * 44.0 + height * height)
	}


## Where a column `[left, right]` first meets a disc, from the disc's own centre and radius.
func _chord_top(disc: Dictionary, left: float, right: float) -> float:
	var centre: Vector2 = disc["center"]
	var radius := float(disc["radius"])
	var dx := clampf(centre.x, left, right) - centre.x
	return centre.y - sqrt(radius * radius - dx * dx)


func test_the_pad_is_a_circle_in_the_headless_geometry() -> void:
	var s := S_GUARDLESS
	var controls := _controls_at(PHONE)
	var centre := controls.stick_center()
	assert_vector(centre).is_equal_approx(
		Vector2(200.0 * s, 390.0 - 176.0 * s), Vector2(0.05, 0.05)
	)
	var radius := TouchLayout.pad_radius(controls)
	assert_float(radius).is_equal_approx(148.0 * s, 0.05)
	var top := centre.y - radius
	# A column across the whole pad: its chord is the whole diameter.
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, 22.0)).is_equal_approx(
		top - 22.0, 0.5
	)
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, top + 0.5)).is_equal(0.0)
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, centre.y)).is_equal(0.0)
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, 390.0)).is_equal(INF)
	# Near the pad's right edge the chord is short: a circle, not its box.
	var chord_half := sqrt(radius * radius - (226.0 - centre.x) * (226.0 - centre.x))
	assert_float(TouchCluster.clear_below(controls, 226.0, 228.0, 100.0)).is_equal_approx(
		centre.y - chord_half - 100.0, 0.5
	)
	assert_float(TouchCluster.clear_below(controls, 226.0, 228.0, centre.y)).is_equal(0.0)
	# A column past the pad meets the pager target's pseudo-disc first, by its chord.
	assert_float(TouchCluster.clear_below(controls, 340.0, 360.0, 22.0)).is_equal_approx(
		_chord_top(_guardless_pager_disc(), 340.0, 360.0) - 22.0, 0.5
	)


func test_an_action_button_bounds_a_column_by_its_chord_not_its_box() -> void:
	var controls := _controls_at(PHONE)
	# The row's second circle (844 - 408s = 510.8, 390 - 100s = 308.3, r 49) meets the column
	# x 470..480 from y 270.2 at x 480 (its chord), though its box reaches up to y 259.3.
	var disc := {
		"center": Vector2(844.0 - 408.0 * S_GUARDLESS, 390.0 - 100.0 * S_GUARDLESS),
		"radius": 60.0 * S_GUARDLESS
	}
	var chord := _chord_top(disc, 470.0, 480.0)
	assert_float(chord).is_equal_approx(270.2, 0.05)
	assert_float(TouchCluster.clear_below(controls, 470.0, 480.0, 250.0)).is_equal_approx(
		chord - 250.0, 0.05
	)
	assert_float(TouchCluster.clear_below(controls, 470.0, 480.0, 300.0)).is_equal(0.0)
	assert_float(TouchCluster.clear_below(controls, 470.0, 480.0, 365.0)).is_equal(INF)


func test_a_column_right_of_the_pad_drops_it_and_keeps_the_buttons() -> void:
	var controls := _controls_at(PHONE)
	assert_float(controls.stick_center().x + TouchLayout.pad_radius(controls)).is_less(446.0)
	# The column 446..470 meets the row's second circle only, by its chord at x 470.
	var disc := {
		"center": Vector2(844.0 - 408.0 * S_GUARDLESS, 390.0 - 100.0 * S_GUARDLESS),
		"radius": 60.0 * S_GUARDLESS
	}
	var chord := _chord_top(disc, 446.0, 470.0)
	assert_float(chord).is_equal_approx(281.2, 0.05)
	for y: float in [22.0, 175.0, 270.0]:
		assert_float(TouchCluster.clear_below(controls, 446.0, 470.0, y)).is_equal_approx(
			chord - y, 0.05
		)


func test_a_phone_leaves_the_panels_column_free_at_every_height() -> void:
	# The guard rig at 844x390 (#1194): s = (390 / 2 - 84 - 28) / 160 = 83 / 160. The pad is at the
	# left, so the top row's open list (x 16..240) is what it has to clear, not the old column.
	var s := 83.0 / 160.0
	var controls := _controls_at(PHONE, true)
	assert_vector(controls.stick_center()).is_equal_approx(
		Vector2(200.0 * s, 390.0 - 84.0 - 176.0 * s), Vector2(0.05, 0.05)
	)
	var top := controls.stick_center().y - TouchLayout.pad_radius(controls)
	assert_float(top).is_equal_approx(137.925, 0.05)
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, 0.0)).is_equal_approx(top, 0.05)
	assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, 112.0)).is_equal_approx(
		top - 112.0, 0.05
	)
	for y: float in [200.0, 256.0, 264.0]:
		assert_float(TouchCluster.clear_below(controls, 16.0, 240.0, y)).is_equal(0.0)
	# Nothing meets a column right of the pad and left of the grid.
	assert_float(TouchCluster.clear_below(controls, 340.0, 360.0, 200.0)).is_equal(INF)


func test_the_free_gaps_and_the_middle_span_come_from_the_real_circles() -> void:
	var margin := UITokens.SPACE_3
	# Guardless 844x390 (#1194): s = 49 / 60. The pad's centre is (200s, 390 - 176s), its radius
	# 148s; the row's circles end at the pager target's disc on the left.
	var s_a := S_GUARDLESS
	var rig_a := _controls_at(PHONE)
	# The column 16..240 meets the pad's full diameter: gaps above and below its chord.
	var pad_top := 390.0 - 176.0 * s_a - 148.0 * s_a
	var pad_bottom := 390.0 - 176.0 * s_a + 148.0 * s_a
	var gaps_a := TouchCluster.free_gaps(rig_a, 16.0, 240.0, 0.0, 390.0, margin)
	assert_int(gaps_a.size()).is_equal(2)
	assert_vector(gaps_a[0]).is_equal_approx(Vector2(0.0, pad_top - margin), Vector2(0.5, 0.5))
	assert_vector(gaps_a[1]).is_equal_approx(Vector2(pad_bottom + margin, 390.0), Vector2(0.5, 0.5))
	# The middle runs from the pad's right edge plus the margin to the leftmost disc's left edge
	# (the pager target's) less it: here the pad reaches past it, so there is none.
	var pager := _guardless_pager_disc()
	var span_a := TouchCluster.middle_span(rig_a, margin)
	assert_vector(span_a).is_equal_approx(
		Vector2(
			348.0 * s_a + margin, (pager["center"] as Vector2).x - float(pager["radius"]) - margin
		),
		Vector2(0.5, 0.5)
	)
	assert_float(span_a.y - span_a.x).is_less(0.0)
	# A column over the pager target and the row's left circle: a free run above and one below.
	var pad_gaps := TouchCluster.free_gaps(rig_a, 340.0, 360.0, 0.0, 390.0, margin)
	assert_int(pad_gaps.size()).is_equal(2)
	var grown := {"center": pager["center"], "radius": float(pager["radius"]) + margin}
	assert_float(pad_gaps[0].y).is_equal_approx(_chord_top(grown, 340.0, 360.0), 0.5)
	rig_a.get_parent().queue_free()
	await StatusSupport.settle(self)

	# The guard rig at 844x390: s = 83 / 160, the pad's centre y 390 - 84 - 176s.
	var s_b := 83.0 / 160.0
	var rig_b := _controls_at(PHONE, true)
	var top_b := 390.0 - 84.0 - 176.0 * s_b - 148.0 * s_b
	var bottom_b := 390.0 - 84.0 - 176.0 * s_b + 148.0 * s_b
	var gaps_b := TouchCluster.free_gaps(rig_b, 16.0, 240.0, 0.0, 390.0, margin)
	assert_int(gaps_b.size()).is_equal(2)
	assert_vector(gaps_b[0]).is_equal_approx(Vector2(0.0, top_b - margin), Vector2(0.5, 0.5))
	assert_vector(gaps_b[1]).is_equal_approx(Vector2(bottom_b + margin, 390.0), Vector2(0.5, 0.5))
	var span_b := TouchCluster.middle_span(rig_b, margin)
	assert_vector(span_b).is_equal_approx(Vector2(348.0 * s_b + margin, 446.4), Vector2(0.5, 0.5))


func test_the_middle_span_is_wide_at_2640x1080_and_empty_with_no_controls() -> void:
	var controls := _controls_at(WIDE)
	var span := TouchCluster.middle_span(controls, UITokens.SPACE_3)
	assert_vector(span).is_equal_approx(Vector2(360.0, 2016.0), Vector2(0.5, 0.5))
	assert_vector(TouchCluster.middle_span(null, UITokens.SPACE_3)).is_equal(Vector2(-INF, INF))
	var whole := TouchCluster.free_gaps(null, 16.0, 240.0, 0.0, 390.0, UITokens.SPACE_3)
	assert_array(whole).is_equal([Vector2(0.0, 390.0)])


func test_at_2640x1080_only_the_pad_reaches_the_panels_column() -> void:
	var controls := _controls_at(WIDE)
	var pad_top := controls.stick_center().y - TouchCluster.PAD_DRAWN_RADIUS_PX
	assert_float(TouchCluster.clear_below(controls, 32.0, 480.0, 528.0)).is_equal_approx(
		pad_top - 528.0, 0.5
	)
	assert_float(TouchCluster.clear_below(controls, 32.0, 480.0, 528.0)).is_equal_approx(204.0, 0.5)
	assert_float(TouchCluster.clear_below(controls, 32.0, 480.0, 224.0)).is_equal_approx(508.0, 0.5)
	controls.get_parent().queue_free()
	await StatusSupport.settle(self)
	var phone := _controls_at(WIDE, true)
	assert_float(TouchCluster.clear_below(phone, 32.0, 480.0, 528.0)).is_equal_approx(120.0, 0.5)
	assert_float(TouchCluster.clear_below(phone, 32.0, 480.0, 224.0)).is_equal_approx(424.0, 0.5)


func test_the_pad_is_drawn_at_the_one_radius_the_discs_scale() -> void:
	# #1166: `TouchLayout.pad_radius` scales `PAD_DRAWN_RADIUS_PX`, and `TouchControls` draws the
	# pad through it, so the drawn pad and the cluster's disc cannot drift apart.
	assert_float(TouchCluster.PAD_DRAWN_RADIUS_PX).is_equal(
		TouchControls.TURN_MOVE_BUTTON_OFFSET_PX + TouchControls.TURN_MOVE_BUTTON_RADIUS_PX + 12.0
	)
	var source := FileAccess.get_file_as_string("res://ui/touch_controls.gd")
	var start := source.find("func _draw_turn_move_pad")
	assert_int(start).is_greater_equal(0)
	var end := source.find("\nfunc ", start + 1)
	var body := source.substr(start, end - start if end > start else -1)
	(
		assert_bool(body.contains("TouchLayout.pad_radius(self)"))
		. override_failure_message("the pad is no longer drawn at `TouchLayout.pad_radius`")
		. is_true()
	)
	(
		assert_bool(source.contains("TURN_MOVE_BUTTON_OFFSET_PX + TURN_MOVE_BUTTON_RADIUS_PX"))
		. override_failure_message(
			"a second copy of the pad's radius expression is back in touch_controls.gd"
		)
		. is_false()
	)
	var controls := _controls_at(PHONE)
	assert_float(TouchLayout.pad_radius(controls)).is_equal_approx(
		TouchCluster.PAD_DRAWN_RADIUS_PX * TouchLayout.scale_of(controls), 0.001
	)
	assert_float(float(TouchCluster.discs(controls)[0]["radius"])).is_equal(
		TouchLayout.pad_radius(controls)
	)


func test_the_helper_reads_and_writes_nothing() -> void:
	var controls := _controls_at(PHONE)
	var size_before := controls.size
	var stick_before := controls.stick_center()
	var buttons_before: Array[Vector2] = []
	for action: String in controls.visible_button_actions():
		buttons_before.append(controls.button_center(action))
	TouchCluster.clear_below(controls, 16.0, 240.0, 100.0)
	TouchCluster.free_gaps(controls, 16.0, 240.0, 0.0, 390.0, UITokens.SPACE_3)
	TouchCluster.middle_span(controls, UITokens.SPACE_3)
	TouchCluster.discs(controls)
	assert_vector(controls.size).is_equal(size_before)
	assert_vector(controls.stick_center()).is_equal(stick_before)
	var after: Array[Vector2] = []
	for action: String in controls.visible_button_actions():
		after.append(controls.button_center(action))
	assert_array(after).is_equal(buttons_before)


# --- The strip under the cluster -----------------------------------------------


func test_at_2640x1080_with_touch_the_strip_compacts_above_the_pad() -> void:
	await _rig(WIDE)
	var strip := _strip()
	assert_float(_pad_top()).is_equal_approx(732.0, 0.5)
	assert_float(_room()).is_equal_approx(94.0, 1.0)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_COMPACT)
	assert_int(strip.entry_keys().size()).is_equal(2)
	assert_str(strip.more_text()).is_equal("+4 more")
	_assert_rows_above_pad("2640x1080 no guard")


func test_at_2640x1080_on_a_phone_the_strip_is_its_summary_line_above_the_pad() -> void:
	await _rig(WIDE, true)
	var strip := _strip()
	assert_float(_pad_top()).is_equal_approx(648.0, 0.5)
	assert_float(_room()).is_equal_approx(52.0, 1.0)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	_assert_rows_above_pad("2640x1080 phone")


func test_at_844x390_headless_the_pad_no_longer_bounds_the_strip() -> void:
	# #1192: at 844x390 the strip lives in the band under the top row, held to its summary form
	# (one compact unit of room). The pad is at the left and no longer bounds it.
	await _rig(PHONE)
	var strip := _strip()
	assert_float(_room()).is_equal(UITokens.STATUS_COMPACT_UNIT_PX)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	var row := strip.more_rect()
	assert_array(StatusSupport.discs_touching(_controls, row)).is_empty()
	var p := Vector2(
		clampf(_controls.stick_center().x, row.position.x, row.end.x), row.get_center().y
	)
	assert_bool(TouchStatusTap.claimed(_controls, p)).is_false()


func test_at_844x390_on_a_phone_the_strip_is_unchanged_by_the_cluster() -> void:
	await _rig(PHONE, true)
	var strip := _strip()
	assert_float(_room()).is_equal(UITokens.STATUS_COMPACT_UNIT_PX)
	assert_int(strip.form()).is_equal(StatusStrip.FORM_SUMMARY)
	assert_array(StatusSupport.discs_touching(_controls, strip.more_rect())).is_empty()


func test_the_bound_is_measured_from_the_strips_own_start() -> void:
	await _rig(WIDE)
	var room_before := _room()
	var block_before := _panel().pool_block_height()
	_player.mana_component.current = -5.0
	_panel().refresh()
	await StatusSupport.settle(self)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	assert_bool(_panel().red_line_visible(&"mana")).is_true()
	var grown := _panel().pool_block_height() - block_before
	assert_float(grown).is_greater(12.0)
	assert_float(_room()).is_equal_approx(room_before - grown, 1.0)
	_assert_rows_above_pad("2640x1080 with a red line")


func test_no_touch_controls_add_no_bound() -> void:
	await _fit(DESKTOP)
	assert_float(_room()).is_equal_approx(376.0, 1.0)
	await _fit(WIDE)
	assert_float(_room()).is_equal_approx(268.0, 1.0)
	await _rig(WIDE)
	assert_float(_room()).is_less(268.0)
	_controls.get_parent().queue_free()
	_controls = null
	await StatusSupport.settle(self)
	assert_object(_player.get_node_or_null("TouchControlsLayer/TouchControls")).is_null()
	_panel()._apply_room()
	assert_float(_room()).is_equal_approx(268.0, 1.0)


func test_the_bound_follows_the_controls_into_a_fight_and_out() -> void:
	await _rig(WIDE)
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(WIDE)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	_assert_rows_above_pad("2640x1080 in a fight")
	_controls.get_parent().queue_free()
	_controls = null
	await StatusSupport.settle(self)
	_quiet()
	# #1169: the bar is shorter now, so the room is at least the old 107 px.
	assert_float(_room()).is_greater_equal(107.0 - 1.0)


# --- The whole panel against the discs at 2640x1080 on a phone (#1165, R1) -------
# The pools, the skill row and the strip all sit clear of every control circle: out of a fight
# and in one, with and without a mana red line. 844x390 is not asserted here (#1166 owns it).


## The 2640x1080 phone rig with the bar hidden as `_attach_touch_controls` hides it, a mana red
## line when `red_line`, and every measurement settled.
func _wide_phone(in_fight: bool, red_line: bool) -> void:
	await _rig(WIDE, true)
	if in_fight:
		var menu := StatusSupport.enter_fight(self, _arena, _player)
		menu.touch_controls_active = true
		menu._process(0.0)
		_quiet()
		await StatusSupport.settle(self)
		_quiet()
	if red_line:
		_player.mana_component.current = -5.0
		_panel().refresh()
		await StatusSupport.settle(self)
		_quiet()
		await StatusSupport.settle(self)
		_quiet()
		assert_bool(_panel().red_line_visible(&"mana")).is_true()


## `red_line` is true when a mana red line is up. Then the panel's own box (its drawn ground,
## which includes the empty `SPACE_2` margin under the strip) is the one thing that reaches the
## pad, by a measured 2 px at this viewport: the summary line is the strip's smallest form, so no
## room logic can lift it further. Pools, skill row and every strip row stay clear of every disc
## (R1: the cluster is not moved; the numbers go in the PR body).
func _assert_whole_panel_clear_of_the_discs(label: String, red_line: bool) -> void:
	var pools := StatusSupport.pool_rows_rect(_panel())
	var skills := StatusSupport.scaled_rect(_panel().skill_row())
	var box := _panel().panel_rect()
	var strip_end := _strip().more_rect().end.y
	var numbers := (
		"%s: pools end %s, skill row ends %s, strip ends %s, panel box %s, pad top %s, room %s"
		% [label, pools.end.y, skills.end.y, strip_end, box, _pad_top(), _room()]
	)
	(
		assert_array(StatusSupport.discs_touching(_controls, pools))
		. override_failure_message(numbers)
		. is_empty()
	)
	(
		assert_array(StatusSupport.discs_touching(_controls, skills))
		. override_failure_message(numbers)
		. is_empty()
	)
	assert_float(pools.end.y).override_failure_message(numbers).is_less(_pad_top())
	assert_float(skills.end.y).override_failure_message(numbers).is_less(_pad_top())
	assert_float(strip_end).override_failure_message(numbers).is_less_equal(_pad_top() + 0.5)
	_assert_rows_above_pad(label)
	if not red_line:
		(
			assert_array(StatusSupport.discs_touching(_controls, box))
			. override_failure_message(numbers)
			. is_empty()
		)
		return
	# Documented limit: only the empty margin under the summary line reaches the pad.
	var margin := UITokens.SPACE_2 * _panel().scale.x
	(
		assert_array(StatusSupport.discs_touching(_controls, box))
		. override_failure_message(numbers)
		. is_equal(["pad"])
	)
	assert_float(box.end.y - strip_end).override_failure_message(numbers).is_equal_approx(
		margin, 0.5
	)
	assert_float(box.end.y - _pad_top()).override_failure_message(numbers).is_equal_approx(2.0, 0.5)


func test_at_2640x1080_on_a_phone_the_whole_panel_is_clear_of_the_discs() -> void:
	await _wide_phone(false, false)
	_assert_whole_panel_clear_of_the_discs("out of a fight", false)


func test_at_2640x1080_on_a_phone_the_whole_panel_is_clear_of_the_discs_with_a_red_line() -> void:
	await _wide_phone(false, true)
	_assert_whole_panel_clear_of_the_discs("out of a fight, mana red line", true)


func test_at_2640x1080_on_a_phone_the_whole_panel_is_clear_of_the_discs_in_a_fight() -> void:
	await _wide_phone(true, false)
	_assert_whole_panel_clear_of_the_discs("in a fight", false)


func test_at_2640x1080_on_a_phone_the_whole_panel_is_clear_of_the_discs_in_a_fight_with_a_red_line(
) -> void:
	await _wide_phone(true, true)
	_assert_whole_panel_clear_of_the_discs("in a fight, mana red line", true)
