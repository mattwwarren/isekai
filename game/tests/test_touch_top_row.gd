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

	# Nine action buttons occupy all three grid rows. The social palette stays in the dedicated
	# lane to their left, and the real touch path still reaches each overflow circle.
	var layer: CanvasLayer = auto_free(CanvasLayer.new()) as CanvasLayer
	add_child(layer)
	var controls := TouchControls.new()
	layer.add_child(controls)
	controls.size = PHONE
	controls._touch_surface_enabled = true
	controls._social_menu_open = true
	var grid_radius := TouchControls.BUTTON_RADIUS_PX * S844
	var grid: Array[Vector2] = []
	for index: int in 9:
		grid.append(TouchLayout.button_center(index, PHONE, Vector4.ZERO, GUARD))
	for index: int in TouchControls.SOCIAL_ACTIONS.size():
		var social := controls.social_button_center(TouchControls.SOCIAL_ACTIONS[index])
		for grid_centre: Vector2 in grid:
			(
				assert_float(social.distance_to(grid_centre))
				. override_failure_message("social %d overlaps the nine-button grid" % index)
				. is_greater(2.0 * grid_radius)
			)
		var touch := InputEventScreenTouch.new()
		touch.index = index + 10
		touch.position = social
		touch.pressed = true
		controls._input(touch)
		assert_str(controls._social_touches[index + 10]).is_equal(
			TouchControls.SOCIAL_ACTIONS[index]
		)
		touch.pressed = false
		controls._input(touch)
		controls._social_menu_open = true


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


func _turn_strip() -> TurnStrip:
	var turn := _player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	turn._process(0.0)
	turn.refresh()
	return turn


## The status line's rect as `TouchControls` draws it, from the real text's width.
func _status_rect(social_open := false) -> Rect2:
	var font := ThemeDB.fallback_font
	var text := _controls.turn_status_text()
	var width := (
		font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, TouchControls.LABEL_FONT_SIZE).x
	)
	return TouchLayout.status_rect(_controls, width, social_open)


## In a fight with an INCOMING tell the turn line and the status line share the band, each in its
## own span: the turn line misses the pool row, the state slot, the status line and every circle.
func _assert_the_turn_line_has_its_own_span(viewport: Vector2) -> void:
	await _rig(viewport, true)
	await _fight()
	var turn := _turn_strip()
	var rect := turn.panel_rect()
	assert_float(rect.size.x).is_greater(0.0)
	assert_int(turn.rows().size()).is_equal(1)
	assert_str(_controls.turn_status_text()).starts_with(TurnStatus.INTENT_INCOMING % 1)
	var insets := _controls.safe_insets()
	var band := TouchTopRow.band_rect(viewport, insets)
	assert_bool(Rect2(Vector2.ZERO, viewport).encloses(rect)).is_true()
	assert_bool(TouchTopRow.row_rect(viewport, insets).intersects(rect)).is_false()
	assert_bool(TouchTopRow.state_slot_rect(viewport, insets).intersects(rect)).is_false()
	assert_float(rect.position.y).is_greater_equal(band.position.y - TANGENT)
	assert_float(rect.end.y).is_less_equal(band.end.y + TANGENT)
	for social: bool in [false, true]:
		var status := _status_rect(social)
		assert_float(status.size.x).is_greater(0.0)
		(
			assert_bool(status.intersects(rect))
			. override_failure_message("%s: status %s meets turn %s" % [viewport, status, rect])
			. is_false()
		)
		assert_bool(TouchTopRow.state_slot_rect(viewport, insets).intersects(status)).is_false()
	for disc: Dictionary in _all_circles():
		(
			assert_bool(StatusSupport.circle_misses_rect(disc["center"], disc["radius"], rect))
			. is_true()
		)


func test_844x390_fight_turn_strip_is_one_line_in_the_band_clear_of_the_row() -> void:
	await _assert_the_turn_line_has_its_own_span(PHONE)


func test_576_fight_turn_strip_keeps_off_the_status_line_and_the_circles() -> void:
	await _assert_the_turn_line_has_its_own_span(Vector2(576.0, 390.0))


## At the floor the INCOMING intent is wider than the band's free part, so the status line takes
## every pixel the turn slot leaves and the turn line (clipped in its own slot) gives way.
func test_the_status_line_takes_every_pixel_the_turn_slot_leaves_at_576() -> void:
	var viewport := Vector2(576.0, 390.0)
	await _rig(viewport, true)
	await _fight()
	_turn_strip()
	var free := TouchTopRow.status_limits(viewport, _controls.safe_insets(), true)
	var status := _status_rect()
	assert_float(status.position.x).is_equal_approx(free.position.x, 0.5)
	assert_float(status.end.x).is_equal_approx(free.end.x, 0.5)


func test_leaving_the_top_row_returns_the_turn_strip_to_the_top_centre() -> void:
	await _rig(PHONE, true)
	await _fight()
	var turn := _turn_strip()
	assert_float(turn.panel_rect().size.x).is_greater(0.0)
	assert_float(turn.panel_rect().position.y).is_greater_equal(
		TouchTopRow.band_rect(PHONE, Vector4.ZERO).position.y
	)
	_panel()._fit_to(DESKTOP)
	turn = _turn_strip()
	assert_float(turn.panel_rect().position.y).is_equal_approx(TurnStrip.PANEL_MARGIN_PX, 0.5)


## One layout's circles: the pad, the four D-pad buttons, `buttons` grid buttons and `subs`
## sub-menu items above them (the social row, a downed body's payer row).
func _layout_circles(
	viewport: Vector2, insets: Vector4, bottom: float, buttons: int, subs: int
) -> Array[Dictionary]:
	var scale := TouchLayout.scale_for(viewport, insets, bottom)
	var stick := TouchLayout.stick_center(viewport, insets, bottom)
	var out: Array[Dictionary] = [
		{
			"name": "pad",
			"center": stick,
			"radius": TouchCluster.PAD_DRAWN_RADIUS_PX * scale,
			# The pad is the movement backdrop; D-pad buttons intentionally sit on it.
			"pair": false
		}
	]
	var radius := TouchControls.BUTTON_RADIUS_PX * scale
	for index: int in buttons:
		var centre := TouchLayout.button_center(index, viewport, insets, bottom)
		out.append({"name": "button %d" % index, "center": centre, "radius": radius, "pair": true})
	var rows := ceili(float(buttons) / float(TouchControls.BUTTON_COLUMNS))
	for index: int in subs:
		var centre := TouchLayout.above_grid_center(index, rows, viewport, insets, bottom)
		out.append({"name": "sub %d" % index, "center": centre, "radius": radius, "pair": true})
	var offset := TouchControls.TURN_MOVE_BUTTON_OFFSET_PX * scale
	for direction: Vector2 in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
		var centre := stick + direction * offset
		var d_radius := TouchControls.TURN_MOVE_BUTTON_RADIUS_PX * scale
		out.append({"name": "dpad", "center": centre, "radius": d_radius, "pair": true})
	return out


## Every viewport width from the row's floor to where it stops applying, at the heights a phone has:
## no circle (grid, pad, D-pad, the sub-menu rows) holds the viewport's middle, every circle is on
## the screen inside the safe insets and at least 44 px across, and no two circles overlap.
func test_the_middle_is_free_at_every_width_the_row_applies() -> void:
	var insets_cases: Array[Vector4] = [
		Vector4.ZERO,
		Vector4(47.0, 0.0, 47.0, 0.0),
		Vector4(47.0, 32.0, 47.0, 0.0),
		Vector4(0.0, 0.0, 47.0, 0.0),
		Vector4(47.0, 0.0, 0.0, 0.0),
	]
	var checked := 0
	for insets: Vector4 in insets_cases:
		for height: float in [360.0, 390.0, 430.0]:
			for bottom: float in [0.0, GUARD]:
				for width_step: int in range(0, 20):
					var viewport := Vector2(
						(
							TouchTopRow.MIN_USABLE_WIDTH_PX
							+ insets.x
							+ insets.z
							+ float(width_step) * 16.0
						),
						height
					)
					if not TouchTopRow.applies(viewport, insets):
						continue
					checked += 1
					for shape: Vector2i in [
						Vector2i(12, 0),
						Vector2i(6, 4),
						Vector2i(9, 4),
						Vector2i(5, 8),
						Vector2i(12, 4)
					]:
						_assert_layout_clear(viewport, insets, bottom, shape.x, shape.y)
	assert_int(checked).is_greater(100)


func _assert_layout_clear(
	viewport: Vector2, insets: Vector4, bottom: float, buttons: int, subs: int
) -> void:
	var label := (
		"%s insets %s bottom %s buttons %d subs %d" % [viewport, insets, bottom, buttons, subs]
	)
	var circles := _layout_circles(viewport, insets, bottom, buttons, subs)
	var screen := Rect2(
		Vector2(insets.x, 0.0), Vector2(viewport.x - insets.x - insets.z, viewport.y - bottom)
	)
	var middle := viewport * 0.5
	var top := TouchTopRow.cluster_top(viewport, insets)
	for first: int in circles.size():
		var disc: Dictionary = circles[first]
		var centre: Vector2 = disc["center"]
		var radius: float = disc["radius"]
		var box := Rect2(centre - Vector2.ONE * radius, Vector2.ONE * radius * 2.0)
		(
			assert_bool(screen.grow(0.01).encloses(box))
			. override_failure_message(
				"%s: %s %s off the screen %s" % [label, disc["name"], box, screen]
			)
			. is_true()
		)
		# At the 44 px floor the circles win over the band (a short viewport), by design.
		if TouchLayout.scale_for(viewport, insets, bottom) > TouchTopRow.MIN_SCALE + 0.0001:
			(
				assert_float(centre.y - radius)
				. override_failure_message("%s: %s rises into the band" % [label, disc["name"]])
				. is_greater_equal(top - TANGENT)
			)
		(
			assert_float(radius * 2.0)
			. override_failure_message("%s: %s under the touch minimum" % [label, disc["name"]])
			. is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH - 0.001)
		)
		(
			assert_float(middle.distance_to(centre))
			. override_failure_message("%s: %s holds the middle" % [label, disc["name"]])
			. is_greater(radius)
		)
		if not disc["pair"]:
			continue
		for second: int in range(first + 1, circles.size()):
			var other: Dictionary = circles[second]
			if not other["pair"]:
				continue
			(
				assert_float(centre.distance_to(other["center"]))
				. override_failure_message(
					"%s: %s overlaps %s" % [label, disc["name"], other["name"]]
				)
				. is_greater(radius + float(other["radius"]))
			)


func test_an_empty_top_row_state_slot_draws_no_box() -> void:
	await _rig(PHONE, true, "none")
	var panel := _panel()
	assert_bool(panel.status_strip().visible).is_false()
	assert_bool((panel._state_panel as Control).visible).is_false()


# --- Narrow widths and wide screens --------------------------------------------


func test_the_576_row_is_still_all_four_pools() -> void:
	await _rig(Vector2(576.0, 390.0), true)
	_assert_four_pools_in_row(Vector2(576.0, 390.0))
	var midpoint := Vector2(288.0, 195.0)
	for disc: Dictionary in _all_circles():
		assert_float(midpoint.distance_to(disc["center"])).is_greater(float(disc["radius"]))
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
