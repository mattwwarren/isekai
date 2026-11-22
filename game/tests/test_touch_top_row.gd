extends GdUnitTestSuite

# #1192: the phone top row. Below the usable width where the full grid fits beside the pool
# column, the four pools and the skill row run across the top, the body-state strip takes the
# band under them, and the stick pad and the action grid take the room below (`TouchTopRow`).
# Real `TouchControls` and real pushed touches, through the rig `StatusSupport.phone_rig` builds.
# The literals at 844x390 are written from the design arithmetic (the plan's "Design arithmetic"),
# not read back from `TouchTopRow`. Wide viewports are pinned node for node. No test hits a model.

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
const SMALL := StatusSupport.SMALL
const NARROW := StatusSupport.NARROW
const GUARD := 84.0
## The cluster scale at 844x390 with the guard: (390 - 84 - 94) / 448 = 212 / 448.
const S844 := 212.0 / 448.0
const MIN_SCALE := 44.0 / 108.0
const TANGENT := 0.5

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
	Input.action_release("move_up")
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _rig(viewport: Vector2, phone := true, states := "six") -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, states)
	_panel().refresh()


func _quiet() -> void:
	StatusSupport.quiet(_player, _panel())


## The fight the way a touch build runs it: the docked bar hidden, as `_attach_touch_controls` does.
func _fight() -> void:
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu.touch_controls_active = true
	menu._process(0.0)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()


## A mana red line up, every measurement settled.
func _red_line() -> void:
	_player.mana_component.current = -5.0
	_panel().refresh()
	await StatusSupport.settle(self)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()
	assert_bool(_panel().red_line_visible(&"mana")).is_true()


func _all_circles() -> Array[Dictionary]:
	var out: Array[Dictionary] = [
		{
			"name": "pad",
			"center": _controls.stick_center(),
			"radius": TouchLayout.pad_radius(_controls)
		}
	]
	for action: String in _controls.visible_button_actions():
		out.append(
			{
				"name": action,
				"center": _controls.button_center(action),
				"radius": TouchLayout.button_radius(_controls)
			}
		)
	return out


## Every control circle stays on the screen, above the gesture guard, and touches no other circle.
func _assert_circles_fit(label: String, viewport: Vector2) -> void:
	var circles := _all_circles()
	var screen := Rect2(Vector2.ZERO, viewport)
	for first: int in circles.size():
		var disc: Dictionary = circles[first]
		var centre: Vector2 = disc["center"]
		var radius: float = disc["radius"]
		var box := Rect2(centre - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
		(
			assert_bool(screen.encloses(box))
			. override_failure_message("%s: %s leaves the viewport %s" % [label, disc["name"], box])
			. is_true()
		)
		(
			assert_float(radius * 2.0)
			. override_failure_message("%s: %s under the touch minimum" % [label, disc["name"]])
			. is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH - 0.001)
		)
		for second: int in range(first + 1, circles.size()):
			var other: Dictionary = circles[second]
			(
				assert_float(centre.distance_to(other["center"]))
				. override_failure_message(
					"%s: %s overlaps %s" % [label, disc["name"], other["name"]]
				)
				. is_greater(radius + float(other["radius"]))
			)


# --- The predicate ----------------------------------------------------------------


func test_applies_table() -> void:
	var on := [
		[Vector2(844.0, 390.0), Vector4.ZERO],
		[Vector2(867.0, 390.0), Vector4.ZERO],
		[Vector2(726.0, 390.0), Vector4.ZERO],
		[Vector2(725.0, 390.0), Vector4.ZERO],
		[Vector2(640.0, 360.0), Vector4.ZERO],
		[Vector2(800.0, 300.0), Vector4.ZERO],
		[Vector2(844.0, 390.0), Vector4(47.0, 0.0, 47.0, 0.0)],
	]
	var off := [
		[Vector2(868.0, 390.0), Vector4.ZERO],
		[Vector2(1152.0, 648.0), Vector4.ZERO],
		[Vector2(2640.0, 1080.0), Vector4.ZERO],
		[Vector2(64.0, 64.0), Vector4.ZERO],
		[Vector2.ZERO, Vector4.ZERO],
		[Vector2(575.0, 390.0), Vector4.ZERO],
		[NARROW, Vector4.ZERO],
	]
	for case: Array in on:
		(
			assert_bool(TouchTopRow.applies(case[0], case[1]))
			. override_failure_message("expected on: %s %s" % [case[0], case[1]])
			. is_true()
		)
	for case: Array in off:
		(
			assert_bool(TouchTopRow.applies(case[0], case[1]))
			. override_failure_message("expected off: %s %s" % [case[0], case[1]])
			. is_false()
		)


## The old #1166 compact region (fit_x of at least 0.5) is inside the row layout, so nothing that
## compacted before is left at the column layout.
func test_applies_covers_the_old_compact_region() -> void:
	for height: float in [108.0, 288.0, 360.0, 390.0, 412.0, 430.0, 648.0]:
		for insets: Vector4 in [Vector4.ZERO, Vector4(47.0, 0.0, 47.0, 0.0)]:
			var width := 576.0
			while width <= 1300.0:
				var viewport := Vector2(width, height)
				var clear_x := TouchLayout.clear_x_for(viewport, insets)
				var old_compact := (
					width - insets.z - clear_x - TouchLayout.CLEAR_GAP_PX >= 0.5 * 908.0
					and not TouchLayout.full_fits(viewport, insets)
				)
				if old_compact:
					(
						assert_bool(TouchTopRow.applies(viewport, insets))
						. override_failure_message(
							"old compact but not row: %s insets %s" % [viewport, insets]
						)
						. is_true()
					)
				width += 4.0


# --- The scale -------------------------------------------------------------------


func test_scale_table_row_mode() -> void:
	var cases := [
		[Vector2(867.0, 390.0), Vector4.ZERO, 0.0, 296.0 / 448.0],
		[Vector2(844.0, 390.0), Vector4.ZERO, GUARD, S844],
		[Vector2(844.0, 360.0), Vector4.ZERO, GUARD, MIN_SCALE],
		[Vector2(800.0, 300.0), Vector4.ZERO, GUARD, MIN_SCALE],
		[Vector2(1152.0, 648.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(2640.0, 1080.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(868.0, 390.0), Vector4.ZERO, 0.0, 1.0],
		[Vector2(64.0, 64.0), Vector4.ZERO, 0.0, 1.0],
		[NARROW, Vector4.ZERO, 0.0, 1.0],
	]
	for row: Array in cases:
		(
			assert_float(TouchLayout.scale_for(row[0], row[1], row[2]))
			. override_failure_message("%s insets %s bottom %s" % [row[0], row[1], row[2]])
			. is_equal_approx(row[3], 0.0005)
		)
	(
		assert_float(TouchTopRow.MIN_SCALE * 2.0 * TouchControls.TURN_MOVE_BUTTON_RADIUS_PX)
		. is_equal_approx(UITokens.BUTTON_HEIGHT_TOUCH, 0.001)
	)


# --- 844x390 as literals ---------------------------------------------------------


## The exploring state: the row across the top, the band with the body-state summary, the pad at
## the bottom-left and the action grid at the bottom-right, each in its place and clear of the rest.
func test_844x390_exploring_acceptance() -> void:
	await _rig(PHONE, true)
	var panel := _panel()
	assert_bool(panel.skill_row().visible).is_true()
	assert_vector(StatusSupport.top_row_rect(panel).position).is_equal(Vector2(8.0, 8.0))
	assert_vector(StatusSupport.top_row_rect(panel).size).is_equal(Vector2(828.0, 40.0))
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(S844, 0.0005)

	var row := StatusSupport.top_row_rect(panel)
	var numbers := StatusSupport.number_label_rects(panel)
	assert_int(numbers.size()).is_equal(4)
	for index: int in numbers.size():
		(
			assert_bool(row.encloses(numbers[index]))
			. override_failure_message(
				"number %d %s outside the row %s" % [index, numbers[index], row]
			)
			. is_true()
		)
		if index > 0:
			assert_float(numbers[index].position.x).is_greater(numbers[index - 1].end.x)
	var chips := StatusSupport.skill_chip_rects(panel)
	assert_int(chips.size()).is_greater(0)
	for chip: Rect2 in chips:
		(
			assert_bool(row.encloses(chip))
			. override_failure_message("chip %s outside the row %s" % [chip, row])
			. is_true()
		)
		assert_float(chip.position.x).is_greater(numbers[3].end.x)

	# The strip sits in the band under the row, above every circle.
	var band := StatusSupport.scaled_rect(panel.status_strip())
	assert_float(band.position.y).is_greater_equal(52.0 - TANGENT)
	assert_float(band.end.y).is_less_equal(86.0 + TANGENT)
	var top_circle := 1.0e9
	for disc: Dictionary in _all_circles():
		top_circle = minf(top_circle, (disc["center"] as Vector2).y - float(disc["radius"]))
	assert_float(band.end.y).is_less_equal(top_circle + TANGENT)

	# The stick pad: left edge 56s from the left, bottom 56s above the guard line.
	var stick := _controls.stick_center()
	var radius := TouchLayout.stick_radius(_controls)
	assert_float(stick.x - radius).is_equal_approx(56.0 * S844, 0.01)
	assert_float(stick.y + radius).is_equal_approx(390.0 - GUARD - 56.0 * S844, 0.01)

	# No circle covers the pool row, the band or the stick's centre cross-check (422, 195).
	for disc: Dictionary in _all_circles():
		assert_bool(StatusSupport.circle_misses_rect(disc["center"], disc["radius"], row)).is_true()
	_assert_circles_fit("exploring 844x390", PHONE)


func test_844x390_in_a_fight_with_an_incoming_tell() -> void:
	await _rig(PHONE, true)
	await _fight()
	var count := _controls.visible_button_actions().size()
	assert_int(count).is_between(6, 9)
	assert_str(_controls.turn_status_text()).starts_with(TurnStatus.INTENT_INCOMING % 1)
	_assert_circles_fit("fight 844x390", PHONE)
	assert_float(TouchLayout.scale_of(_controls)).is_equal_approx(S844, 0.0005)


func test_the_social_menu_in_a_fight_sits_inside_the_cluster_budget() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._social_menu_open = true
	var band := StatusSupport.scaled_rect(_panel().status_strip())
	var row := StatusSupport.top_row_rect(_panel())
	var radius := TouchLayout.button_radius(_controls)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls.social_button_center(action)
		assert_float(centre.y - radius).is_greater_equal(86.0 - TANGENT)
		assert_float(centre.y - radius).is_equal_approx(94.0, 0.6)
		assert_bool(StatusSupport.circle_misses_rect(centre, radius, row)).is_true()
	_controls._social_menu_open = false
	assert_bool(band.position.y >= 52.0).is_true()


## A third row above the grid uses the row-mode overflow slot, below the band and beside the pad.
func test_a_row_three_overlay_stays_on_screen() -> void:
	var centre := TouchLayout.above_grid_center(0, 3, PHONE, Vector4.ZERO, GUARD)
	assert_float(centre.y).is_equal_approx(122.39, 0.05)
	var radius := TouchControls.BUTTON_RADIUS_PX * S844
	assert_float(centre.y - radius).is_greater_equal(94.0 - TANGENT)
	assert_float(radius * 2.0).is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH)
	var row := TouchTopRow.row_rect(PHONE, Vector4.ZERO)
	var band := TouchTopRow.band_rect(PHONE, Vector4.ZERO)
	var centres: Array[Vector2] = []
	for index: int in 4:
		var item := TouchLayout.above_grid_center(index, 3, PHONE, Vector4.ZERO, GUARD)
		centres.append(item)
		assert_bool(StatusSupport.circle_misses_rect(item, radius, row)).is_true()
		assert_bool(StatusSupport.circle_misses_rect(item, radius, band)).is_true()
	for first: int in centres.size():
		for second: int in range(first + 1, centres.size()):
			assert_float(centres[first].distance_to(centres[second])).is_greater(2.0 * radius)


## A downed body has five payer entries: the fifth reaches row three and uses the same
## overflow slot as a social entry, then remains reachable through the real touch path.
func test_the_fifth_downed_payer_entry_uses_the_phone_overflow_slot() -> void:
	await _rig(PHONE, true)
	_player.is_downed = true
	await StatusSupport.settle(self)
	var entries := _controls._downed_source_actions()
	assert_int(entries.size()).is_equal(5)
	var fifth: Dictionary = entries[4]
	var centre := _controls.downed_source_button_center(fifth)
	var radius := TouchLayout.button_radius(_controls)
	assert_float(centre.y).is_equal_approx(122.39, 0.6)
	(
		assert_bool(
			Rect2(Vector2.ZERO, PHONE).encloses(
				Rect2(centre - Vector2.ONE * radius, Vector2.ONE * 2.0 * radius)
			)
		)
		. is_true()
	)
	assert_float(radius * 2.0).is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH)
	(
		assert_bool(
			(
				centre.distance_to(_controls.stick_center())
				> radius + TouchLayout.pad_radius(_controls)
			)
		)
		. is_true()
	)
	StatusSupport.send_touch(self, 4, centre, true)
	StatusSupport.send_touch(self, 4, centre, false)
	assert_str(_controls._downed_source).is_equal(DownedResolver.source_of_entry(fifth))


# --- The red line and the open list --------------------------------------------


## A red pool keeps the row at 40 px: the short word takes the bar's place on the cell.
func test_a_mana_red_line_keeps_the_row_height() -> void:
	await _rig(PHONE, true)
	var before := TouchLayout.scale_of(_controls)
	await _red_line()
	assert_float(StatusSupport.top_row_rect(_panel()).size.y).is_equal(40.0)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(before)
	var mana := _panel()._rows[&"mana"] as Dictionary
	assert_str((mana["red"] as Label).text).is_equal(PoolReadout.RED_SHORT)
	assert_bool((mana["bar"] as ProgressBar).visible).is_false()


func test_the_open_list_drops_under_the_band_and_meets_no_circle() -> void:
	await _rig(PHONE, true)
	_panel().status_strip().activate(StatusStrip.TARGET_MORE)
	await StatusSupport.settle(self)
	_quiet()
	var list := _panel().get_node("StatusList") as StatusList
	assert_bool(list.is_open()).is_true()
	var rect := list.list_rect()
	# Opens directly under the band, above the gesture guard, inside the screen, meets no circle.
	var band := TouchTopRow.band_rect(PHONE, _controls.safe_insets())
	assert_float(rect.position.y).is_equal_approx(band.end.y, TANGENT)
	assert_float(rect.end.y).is_less_equal(PHONE.y - GUARD + TANGENT)
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	assert_bool(Rect2(Vector2.ZERO, PHONE).encloses(rect)).is_true()


func test_844x390_fight_turn_strip_is_one_line_in_the_band_clear_of_the_row() -> void:
	await _rig(PHONE, true)
	await _fight()
	var turn := _player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	turn._process(0.0)
	turn.refresh()
	var rect := turn.panel_rect()
	assert_float(rect.size.x).is_greater(0.0)
	assert_int(turn.rows().size()).is_equal(1)
	var insets := _controls.safe_insets()
	var band := TouchTopRow.band_rect(PHONE, insets)
	var row := TouchTopRow.row_rect(PHONE, insets)
	assert_bool(row.intersects(rect)).is_false()
	assert_bool(TouchTopRow.state_slot_rect(PHONE, insets).intersects(rect)).is_false()
	assert_float(rect.position.y).is_greater_equal(band.position.y - TANGENT)
	assert_float(rect.end.y).is_less_equal(band.end.y + TANGENT)
	assert_float(rect.end.y).is_less_equal(TouchTopRow.cluster_top(PHONE, insets) + TANGENT)


func test_leaving_the_top_row_returns_the_turn_strip_to_the_top_centre() -> void:
	await _rig(PHONE, true)
	await _fight()
	var turn := _player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	turn._process(0.0)
	turn.refresh()
	assert_float(turn.panel_rect().size.x).is_greater(0.0)
	_panel()._fit_to(DESKTOP)
	turn._process(0.0)
	turn.refresh()
	assert_float(turn.panel_rect().position.y).is_equal_approx(TurnStrip.PANEL_MARGIN_PX, 0.5)


## One line in the band: the rows, then the away line, joined with a dot; nothing when empty.
func test_the_band_line_joins_the_rows_and_the_away_line() -> void:
	var rows: Array[String] = ["×2 Husks", "×1 Hostile"]
	assert_str(TurnStrip._band_line(rows, "×1 away")).is_equal(
		"×2 Husks  ·  ×1 Hostile  ·  ×1 away"
	)
	assert_str(TurnStrip._band_line(rows, "")).is_equal("×2 Husks  ·  ×1 Hostile")
	assert_str(TurnStrip._band_line([], "")).is_equal("")


func test_an_empty_top_row_state_slot_draws_no_box() -> void:
	await _rig(PHONE, true, "none")
	var panel := _panel()
	assert_bool(panel.status_strip().visible).is_false()
	assert_bool((panel._state_panel as Control).visible).is_false()


# --- Narrow widths and wide screens --------------------------------------------


func test_the_576_row_is_still_all_four_pools() -> void:
	await _rig(Vector2(576.0, 390.0), true)
	_assert_four_pools_in_row(Vector2(576.0, 390.0))
	var row := StatusSupport.top_row_rect(_panel())
	var chips := StatusSupport.skill_chip_rects(_panel())
	assert_int(chips.size()).is_equal(3)
	for chip: Rect2 in chips:
		assert_bool(row.encloses(chip)).is_true()
	assert_float(_panel().skill_row()._stack.get_combined_minimum_size().y).is_equal(
		UITokens.SKILL_ROW_LINE_HEIGHT
	)


func test_the_726_row_is_still_all_four_pools() -> void:
	await _rig(Vector2(726.0, 390.0), true)
	_assert_four_pools_in_row(Vector2(726.0, 390.0))


func _assert_four_pools_in_row(viewport: Vector2) -> void:
	var row := StatusSupport.top_row_rect(_panel())
	assert_bool(Rect2(Vector2.ZERO, viewport).encloses(row)).is_true()
	var numbers := StatusSupport.number_label_rects(_panel())
	for index: int in numbers.size():
		(
			assert_bool(row.encloses(numbers[index]))
			. override_failure_message("%s number %d" % [viewport, index])
			. is_true()
		)
		if index > 0:
			assert_float(numbers[index].position.x).is_greater_equal(numbers[index - 1].end.x)


func test_the_desktop_cluster_is_node_for_node_unchanged() -> void:
	await _rig(DESKTOP, false)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 448.0))
	assert_object(_panel().get_node_or_null("TopRow")).is_null()


func test_the_wide_cluster_is_node_for_node_unchanged() -> void:
	await _rig(WIDE, true)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 796.0))
	assert_object(_panel().get_node_or_null("TopRow")).is_null()


# --- Input at the row-mode scale -------------------------------------------------


## Reach at s = 212/448: strike 60s + 18 = 46.4, D-pad 54s + 18 = 43.6, stick 144s + 18 = 86.1.
func test_a_press_on_each_row_mode_target_reaches_it_at_its_scaled_reach() -> void:
	await _rig(PHONE, true)
	var strike := _controls.button_center("strike")
	assert_str(_controls._button_at(strike + Vector2(0.0, 46.0))).is_equal("strike")
	assert_str(_controls._button_at(strike + Vector2(0.0, 47.0))).is_empty()
	var right := _controls.turn_move_button_center("move_right")
	assert_str(_controls._turn_move_at(right + Vector2(43.0, 0.0))).is_equal("move_right")
	assert_str(_controls._turn_move_at(right + Vector2(44.0, 0.0))).is_empty()
	var centre := _controls.stick_center()
	StatusSupport.send_touch(self, 1, centre + Vector2(0.0, -84.0), true)
	assert_int(_controls._stick_index).is_equal(1)
	StatusSupport.send_touch(self, 1, centre + Vector2(0.0, -84.0), false)
	StatusSupport.send_touch(self, 2, centre + Vector2(0.0, -88.0), true)
	assert_int(_controls._stick_index).is_equal(-1)
	StatusSupport.send_touch(self, 2, centre + Vector2(0.0, -88.0), false)


## The dead zone is 18s = 8.5 px at this scale: 8 px is still dead, 10 px is a direction.
func test_the_dead_zone_scales_with_the_row_mode_stick() -> void:
	await _rig(PHONE, true)
	var centre := _controls.stick_center()
	_controls._update_stick(centre + Vector2(8.0, 0.0))
	assert_vector(_controls.last_stick_direction()).is_equal(Vector2.ZERO)
	_controls._update_stick(centre + Vector2(10.0, 0.0))
	assert_vector(_controls.last_stick_direction()).is_equal(Vector2.RIGHT)
	_controls.reset_inputs()
