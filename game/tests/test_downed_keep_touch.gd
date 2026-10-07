extends GdUnitTestSuite

# The touch surface's keep row (RFC 0011 (proposed) B1b): a downed body holding
# more than one slot, or offered a buy, names what it keeps by tapping small
# circles in the free band above the D-pad, and touch draws the same status line
# the panel shows. The panel's row is `test_downed_let_go.gd`; the rules both
# surfaces share, and the layout's pure arithmetic, are `test_downed_keep.gd`.
#
# Split out of `test_downed_let_go.gd`, which would otherwise pass gdlint's
# file-length ceiling. gdUnit suites share nothing but `TestSupport`, which is
# frozen at its own ceiling, so the rig and the private helpers below are copies
# of that suite's (`before_test`, `_grant`, `_touch_controls`, `_tap`,
# `_record_panel`) and of `test_build_screen_slots.gd:_store` (`_store_slots`).

const SEED := 20261007
## The smallest supported viewport, where every geometry case is pinned.
const VIEW := Vector2(1152.0, 648.0)
## The safe-area insets every geometry case sweeps, as `Vector4(left, top,
## right, bottom)`: none, a notch on either side, both, and a large left one
## with a top inset.
const INSET_SETS := [
	Vector4(0.0, 0.0, 0.0, 0.0),
	Vector4(48.0, 0.0, 0.0, 0.0),
	Vector4(0.0, 0.0, 48.0, 0.0),
	Vector4(48.0, 0.0, 48.0, 0.0),
	Vector4(100.0, 20.0, 0.0, 0.0),
]
## The least clearance any text line keeps from what it sits beside. A literal,
## so lowering `TouchKeepLayout.TEXT_GAP_PX` under it fails here.
const MIN_TEXT_CLEARANCE_PX := 4.0
## The band's right edge the operator's region allows (x 56-520).
const BAND_RIGHT_PX := 520.0
## The circle band's bottom: two rows of radius-36 circles from y 8.
const BAND_BOTTOM_PX := 152.0

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_touch_held_two_taps_name_two_in_click_order_and_let_go_keeps_them() -> void:
	_arena.run_state.start_run(SEED)
	_grant("skill:a", 30.0, "Tide")
	_grant("skill:b", 20.0, "Ember")
	_grant("skill:c", 10.0, "Gale")
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	_tap(controls.downed_keep_button_center(_keep_entry("skill:c")))
	_tap(controls.downed_keep_button_center(_keep_entry("skill:a")))
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_equal(
		PackedStringArray(["skill:c", "skill:a"])
	)
	assert_bool(_player._pending_death_bought_slot).is_false()
	await _finish_death(controls)
	var kept := PackedStringArray()
	for skill: Dictionary in SkillLedger.skills_for(_player.actor_id):
		kept.append(String(skill["id"]))
	assert_array(kept).is_equal(PackedStringArray(["skill:a", "skill:c"]))


func test_touch_third_tap_is_refused_and_a_named_tap_removes() -> void:
	for skill_id: String in ["skill:a", "skill:b", "skill:c"]:
		_grant(skill_id, 10.0)
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	for skill_id: String in ["skill:c", "skill:a", "skill:b"]:
		_tap(controls.downed_keep_button_center(_keep_entry(skill_id)))
	assert_array(controls._keep.named()).is_equal(PackedStringArray(["skill:c", "skill:a"]))

	_tap(controls.downed_keep_button_center(_keep_entry("skill:c")))
	assert_array(controls._keep.named()).is_equal(PackedStringArray(["skill:a"]))


func test_touch_held_two_naming_nothing_keeps_nothing() -> void:
	_arena.run_state.start_run(SEED)
	_grant("skill:a", 30.0)
	_grant("skill:b", 20.0)
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	await _finish_death(controls)
	assert_array(SkillLedger.skills_for(_player.actor_id)).is_empty()


## R4: once the row is shown, the payer row's skill is not what let go keeps.
func test_touch_payer_row_does_not_feed_the_list_once_the_row_is_shown() -> void:
	_grant("skill:a", 30.0)
	_grant("skill:b", 20.0)
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	_tap(controls.downed_source_button_center(_payer("skill:b")))
	assert_str(controls._downed_skill_id).is_equal("skill:b")
	_tap(controls.downed_keep_button_center(_keep_entry("skill:a")))
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:a"]))


func test_touch_buy_circle_appears_and_buy_needs_held_plus_one() -> void:
	_grant("skill:a", 30.0)
	_grant("skill:b", 30.0)
	_grant("skill:c", 15.0)
	_store_slots(1, true, 10.0)
	var controls := _downed_controls()
	assert_bool(controls.downed_keep_actions().has(DownedKeepRow.buy_entry())).is_true()

	_tap(controls.downed_keep_button_center(DownedKeepRow.buy_entry()))
	_tap(controls.downed_keep_button_center(_keep_entry("skill:a")))
	assert_bool(controls._keep.buy).is_true()
	assert_bool(controls._downed_option_payable(DownedResolver.LET_GO)).is_false()
	_tap(controls.button_center(DownedResolver.LET_GO))
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()

	_tap(controls.downed_keep_button_center(_keep_entry("skill:b")))
	assert_bool(controls._downed_option_payable(DownedResolver.LET_GO)).is_true()
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_bool(_player._pending_death_bought_slot).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(
		PackedStringArray(["skill:a", "skill:b"])
	)


func test_touch_buy_circle_absent_when_locked_unaffordable_or_at_five() -> void:
	for index: int in 6:
		_grant("skill:%d" % index, 30.0)
	_store_slots(2, false, 10.0)
	var controls := _downed_controls()
	var buy := DownedKeepRow.buy_entry()
	for slots: Array in [[2, false, 10.0], [2, true, 1000.0], [5, true, 1.0]]:
		_store_slots(int(slots[0]), bool(slots[1]), float(slots[2]))
		var actions := controls.downed_keep_actions()
		assert_bool(actions.is_empty()).override_failure_message(str(slots)).is_false()
		assert_bool(actions.has(buy)).override_failure_message(str(slots)).is_false()
		assert_vector(controls.downed_keep_button_center(buy)).is_equal(Vector2(-INF, -INF))

	_store_slots(1, false, 1.0)
	assert_array(controls.downed_keep_actions()).is_empty()


## The unchanged path, touch side (R4's grep, superseded): with no slots object
## or a locked single slot nothing is added, nothing moves, and let go keeps the
## skill parked on the payer row.
func test_touch_held_one_and_no_slots_are_identical_to_today() -> void:
	_grant("skill:tide", 30.0)
	var controls := _downed_controls()
	for locked: bool in [false, true]:
		if locked:
			_store_slots(1, false, 0.0)

		assert_array(controls.downed_keep_actions()).is_empty()
		assert_str(TouchKeepLayout.status_line(controls._keep)).is_empty()
		assert_bool(controls._downed_option_payable(DownedResolver.LET_GO)).is_true()
		assert_vector(controls.button_center(DownedResolver.STRUGGLE)).is_equal(
			Vector2(600.0, 548.0)
		)
		assert_vector(controls.button_center(DownedResolver.LET_GO)).is_equal(Vector2(600.0, 404.0))
		var ceiling := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT)
		assert_vector(controls.downed_source_button_center(ceiling)).is_equal(Vector2(600.0, 260.0))

	_tap(controls.downed_source_button_center(_payer("skill:tide")))
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:tide"]))


func test_touch_status_line_says_keeping_nothing_for_held_two_before_any_tap() -> void:
	_grant("skill:a", 30.0)
	_grant("skill:b", 20.0)
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	assert_int(controls.downed_keep_actions().size()).is_equal(2)
	assert_str(TouchKeepLayout.status_line(controls._keep)).is_equal(DownedKeepRow.STATUS_NOTHING)


func test_touch_status_line_names_two_in_click_order() -> void:
	_grant("skill:a", 30.0, "Tide")
	_grant("skill:b", 20.0, "Ember")
	_grant("skill:c", 10.0, "Gale")
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	_tap(controls.downed_keep_button_center(_keep_entry("skill:c")))
	_tap(controls.downed_keep_button_center(_keep_entry("skill:a")))

	assert_str(controls._keep.name_of(_keep_entry("skill:c"))).is_not_equal("skill:c")
	assert_str(TouchKeepLayout.status_line(controls._keep)).is_equal(
		DownedKeepRow.STATUS_LINE % "Gale, Tide"
	)


func test_touch_status_line_with_the_buy_on_names_held_plus_one() -> void:
	_grant("skill:a", 30.0, "Tide")
	_grant("skill:b", 30.0, "Ember")
	_grant("skill:c", 30.0, "Gale")
	_grant("skill:d", 30.0, "Moss")
	_store_slots(2, true, 10.0)
	var controls := _downed_controls()

	_tap(controls.downed_keep_button_center(DownedKeepRow.buy_entry()))
	for skill_id: String in ["skill:a", "skill:b", "skill:c"]:
		_tap(controls.downed_keep_button_center(_keep_entry(skill_id)))

	assert_str(TouchKeepLayout.status_line(controls._keep)).is_equal(
		DownedKeepRow.STATUS_LINE % "Tide, Ember, Gale"
	)


## Behaviour note (f): a held-1 body shown the row for its buy keeps only what
## the row names, so a skill picked on the payer row is not kept, and the line
## says so before the player lets go.
func test_touch_status_line_is_present_only_when_the_row_is_shown() -> void:
	_grant("skill:a", 30.0)
	_grant("skill:b", 30.0)
	_grant("skill:c", 15.0)
	var controls := _downed_controls()
	assert_array(controls.downed_keep_actions()).is_empty()
	assert_str(TouchKeepLayout.status_line(controls._keep)).is_empty()

	_store_slots(1, true, 10.0)
	assert_bool(controls.downed_keep_actions().has(DownedKeepRow.buy_entry())).is_true()
	_tap(controls.downed_source_button_center(_payer("skill:a")))

	assert_str(TouchKeepLayout.status_line(controls._keep)).is_equal(DownedKeepRow.STATUS_NOTHING)
	_tap(controls.button_center(DownedResolver.LET_GO))
	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_empty()


## The state the panel's `KeepStatus` label reads `keeping nothing` for: touch
## draws that line even with no circle to draw.
func test_touch_status_line_is_drawn_for_a_shown_row_with_no_skills() -> void:
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()

	assert_array(controls.downed_keep_actions()).is_empty()
	var blocks := TouchKeepLayout.text_blocks(
		ThemeDB.fallback_font, controls._keep, controls.size, controls.safe_insets()
	)
	assert_int(blocks.size()).is_equal(1)
	assert_str(String(blocks[0]["text"])).is_equal(DownedKeepRow.STATUS_NOTHING)


## R7 at 1152x648 with 8 skills and the buy circle, at the test margin (0) and a
## device's (84), over every inset set: each circle is on screen and clear of
## the stick, the D-pad, the option grid, the payer row and its neighbours.
func test_touch_keep_circles_clear_the_pad_the_stick_and_the_grid() -> void:
	for index: int in 8:
		_grant("skill:%d" % index, 30.0)
	_store_slots(2, true, 10.0)
	var controls := _downed_controls()
	_assert_reference_geometry(controls)
	for device: bool in [false, true]:
		controls._touch_surface_enabled = device
		for insets: Vector4 in INSET_SETS:
			controls._safe_insets = (
				insets + (Vector4(0.0, 0.0, 0.0, 21.0) if device else Vector4.ZERO)
			)
			_assert_keep_circles_clear(controls, 9)

	for index: int in range(8, 14):
		_grant("skill:%d" % index, 30.0)
	controls._touch_surface_enabled = false
	for case: Array in [[Vector4.ZERO, 12], [Vector4(48.0, 0.0, 48.0, 0.0), 10]]:
		controls._safe_insets = case[0]
		var actions := controls.downed_keep_actions()
		assert_int(actions.size()).is_equal(int(case[1]))
		assert_dict(actions[-1]).is_equal(DownedKeepRow.buy_entry())
		_assert_keep_circles_clear(controls, 15)


## The status and price lines sit between the circle band and the stick, each
## one clipped line clear of the grid, wherever the insets put the rest.
func test_touch_keep_text_clears_the_circles_the_stick_the_pad_and_the_grid() -> void:
	var names := ["Tide", "Ember", "Gale", "Moss", "Flame Lash", "Flame Burst", "Quiet", "Ash"]
	for index: int in names.size():
		_grant("skill:%d" % index, 30.0, String(names[index]))
	_store_slots(2, true, 10.0)
	var controls := _downed_controls()
	controls.downed_keep_actions()
	assert_bool(controls._keep.toggle_buy()).is_true()
	for index: int in 3:
		assert_bool(controls._keep.toggle_skill("skill:%d" % index)).is_true()
	_assert_text_clear(controls, 2)

	SkillLedger.clear()
	var twelve := ["Abcdefghijkl", "Bcdefghijklm", "Cdefghijklmn"]
	twelve.append_array(["Defghijklmno", "Efghijklmnop", "Fghijklmnopq"])
	for index: int in twelve.size():
		_grant("skill:%d" % index, 10.0, String(twelve[index]))
	_store_slots(6, false, 0.0)
	controls._keep.reset()
	controls.downed_keep_actions()
	for index: int in twelve.size():
		assert_bool(controls._keep.toggle_skill("skill:%d" % index)).is_true()
	var raw := controls._keep.status_line()
	assert_float(_width(raw, TouchKeepLayout.TEXT_FONT_SIZE)).is_greater(
		TouchKeepLayout.text_width(controls.size, Vector4.ZERO)
	)
	_assert_text_clear(controls, 1)


## The gate that settles `TouchKeepLayout.NAME_CHARS`: every cut name, numbered
## or not, and the buy label fit inside a keep circle at the label font size.
func test_touch_keep_labels_fit_inside_their_circle() -> void:
	var limit := 2.0 * TouchKeepLayout.RADIUS_PX - 8.0
	var cut := TouchKeepLayout.NAME_CHARS
	var labels := PackedStringArray([TouchKeepLayout.BUY_LABEL])
	for skill_name: String in ["Flame Lash", "Flame Burst", "Abcdefghijkl", "Tide"]:
		labels.append(skill_name.left(cut))
		for order: int in range(1, 10):
			labels.append(TouchKeepLayout.ORDER_LABEL % [order, skill_name.left(cut - 1)])
	_grant("skill:a", 30.0, "Flame Lash")
	_grant("skill:b", 30.0, "Abcdefghijkl")
	_store_slots(2, false, 0.0)
	var controls := _downed_controls()
	var entries := controls.downed_keep_actions()
	for entry: Dictionary in entries:
		labels.append(TouchKeepLayout.label(entry, controls._keep))
	_tap(controls.downed_keep_button_center(_keep_entry("skill:b")))
	for entry: Dictionary in entries:
		labels.append(TouchKeepLayout.label(entry, controls._keep))

	for label: String in labels:
		var width := _width(label, TouchControls.LABEL_FONT_SIZE)
		assert_float(width).override_failure_message("%s measured nothing" % label).is_greater(0.0)
		(
			assert_float(width)
			. override_failure_message("%s is %.0f px, over %.0f" % [label, width, limit])
			. is_less_equal(limit)
		)


func test_touch_reset_inputs_clears_the_keep_row() -> void:
	for skill_id: String in ["skill:a", "skill:b", "skill:c", "skill:d"]:
		_grant(skill_id, 30.0)
	_store_slots(2, true, 10.0)
	var controls := _downed_controls()
	_tap(controls.downed_keep_button_center(_keep_entry("skill:a")))
	_tap(controls.downed_keep_button_center(DownedKeepRow.buy_entry()))
	assert_array(controls._keep.named()).is_equal(PackedStringArray(["skill:a"]))
	assert_bool(controls._keep.buy).is_true()

	controls.reset_inputs()

	assert_array(controls._keep.named()).is_empty()
	assert_bool(controls._keep.buy).is_false()


## Pins the tree's grid, stick and payer row at zero insets, at the test margin
## and a device's, so a change to any of them fails here rather than silently
## moving what the keep band is measured against.
func _assert_reference_geometry(controls: TouchControls) -> void:
	controls._safe_insets = Vector4.ZERO
	var first_payer := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT)
	for case: Array in [[false, 448.0, 548.0, 404.0, 260.0], [true, 364.0, 464.0, 320.0, 176.0]]:
		controls._touch_surface_enabled = bool(case[0])
		assert_vector(controls.stick_center()).is_equal(Vector2(200.0, float(case[1])))
		assert_vector(controls.button_center(DownedResolver.STRUGGLE)).is_equal(
			Vector2(600.0, float(case[2]))
		)
		assert_float(controls.button_center(DownedResolver.LET_GO).y).is_equal(float(case[3]))
		assert_vector(controls.downed_source_button_center(first_payer)).is_equal(
			Vector2(600.0, float(case[4]))
		)
	assert_float(TouchKeepLayout.grid_left_x(controls.size, Vector4.ZERO)).is_equal(600.0)
	assert_int(controls._downed_source_actions().size()).is_greater_equal(10)


func _assert_keep_circles_clear(controls: TouchControls, offered: int) -> void:
	var insets := controls.safe_insets()
	var actions := controls.downed_keep_actions()
	var radius := TouchKeepLayout.RADIUS_PX
	var hit := TouchControls.BUTTON_HIT_MARGIN_PX
	var context := "insets %s, margin %.0f" % [str(insets), controls.safe_bottom_margin()]
	assert_int(actions.size()).override_failure_message(context).is_equal(
		mini(offered, TouchKeepLayout.capacity(controls.size, insets))
	)
	var others: Array = []
	others.append([controls.stick_center(), TouchControls.STICK_RADIUS_PX + hit + radius])
	for action: String in controls.turn_move_actions():
		others.append(
			[
				controls.turn_move_button_center(action),
				TouchControls.TURN_MOVE_BUTTON_RADIUS_PX + hit + radius
			]
		)
	for action: String in controls.visible_button_actions():
		others.append(
			[controls.button_center(action), TouchControls.BUTTON_RADIUS_PX + hit + radius]
		)
	for source: Dictionary in controls._downed_source_actions():
		others.append(
			[
				controls.downed_source_button_center(source),
				TouchControls.BUTTON_RADIUS_PX + hit + radius
			]
		)
	var failures := PackedStringArray()
	var circles: Array[Vector2] = []
	for entry: Dictionary in actions:
		var at := controls.downed_keep_button_center(entry)
		var screen := Rect2(Vector2.ZERO, controls.size)
		if not screen.encloses(Rect2(at - Vector2.ONE * radius, Vector2.ONE * 2.0 * radius)):
			failures.append("%s at %s leaves the screen" % [str(entry), str(at)])
		for other: Array in others:
			var other_at: Vector2 = other[0]
			if at.distance_to(other_at) < float(other[1]):
				failures.append(
					(
						"%s at %s is %.1f from %s, needs %.0f"
						% [str(entry), str(at), at.distance_to(other_at), str(other_at), other[1]]
					)
				)
		for circle: Vector2 in circles:
			if at.distance_to(circle) < 2.0 * radius - 0.001:
				failures.append(
					"%s at %s overlaps the circle at %s" % [str(entry), str(at), circle]
				)
		circles.append(at)
	assert_array(failures).override_failure_message(context + "\n" + "\n".join(failures)).is_empty()


## Every gate on the text blocks, at both margins over every inset set; the
## blocks' vertical positions must be the same whatever the insets.
func _assert_text_clear(controls: TouchControls, block_count: int) -> void:
	var font := ThemeDB.fallback_font
	var size := TouchKeepLayout.TEXT_FONT_SIZE
	for device: bool in [false, true]:
		controls._touch_surface_enabled = device
		var reference: Array[Dictionary] = []
		for insets: Vector4 in INSET_SETS:
			controls._safe_insets = (
				insets + (Vector4(0.0, 0.0, 0.0, 21.0) if device else Vector4.ZERO)
			)
			var blocks := TouchKeepLayout.text_blocks(font, controls._keep, controls.size, insets)
			var context := "insets %s, margin %.0f" % [str(insets), controls.safe_bottom_margin()]
			assert_int(blocks.size()).override_failure_message(context).is_equal(block_count)
			if reference.is_empty():
				reference = blocks
			var stick := controls.stick_center()
			var floor_y := minf(
				stick.y - (TouchControls.STICK_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX),
				stick.y - 148.0
			)
			var grid_hit_edge := (
				TouchKeepLayout.grid_left_x(controls.size, insets)
				- TouchControls.BUTTON_RADIUS_PX
				- TouchControls.BUTTON_HIT_MARGIN_PX
			)
			var above := BAND_BOTTOM_PX
			for index: int in blocks.size():
				var block := blocks[index]
				var text := String(block["text"])
				assert_float(_width(text, size)).override_failure_message(context).is_greater(0.0)
				(
					assert_float(float(block["top"]) - above)
					. override_failure_message(context)
					. is_greater_equal(MIN_TEXT_CLEARANCE_PX)
				)
				assert_float(float(block["bottom"]) - float(block["top"])).is_equal(
					font.get_height(size)
				)
				assert_float(float(block["left"])).is_greater_equal(TouchKeepLayout.left_px(insets))
				assert_float(float(block["right"])).override_failure_message(context).is_less_equal(
					minf(BAND_RIGHT_PX, grid_hit_edge)
				)
				assert_float(float(block["top"])).is_equal(float(reference[index]["top"]))
				above = float(block["bottom"])
			assert_float(floor_y - above).override_failure_message(context).is_greater_equal(
				MIN_TEXT_CLEARANCE_PX
			)
	var status := String(
		TouchKeepLayout.text_blocks(font, controls._keep, controls.size, Vector4.ZERO)[0]["text"]
	)
	if _width(controls._keep.status_line(), size) > TouchKeepLayout.text_width(VIEW, Vector4.ZERO):
		assert_str(status).ends_with(TouchKeepLayout.ELLIPSIS)
	else:
		assert_str(status).is_equal(controls._keep.status_line())


## The death beat, then the touch layer hidden: once the body is dead a modal
## surface is up, and `TouchControls._input` consumes every event under one,
## `after_test`'s own input-flag probe included.
func _finish_death(controls: TouchControls) -> void:
	await TestSupport.finish_death(self, _arena)
	controls.visible = false


func _downed_controls() -> TouchControls:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	return _touch_controls()


func _grant(skill_id: String, proficiency: float, skill_name := "") -> void:
	var named := (
		skill_name if not skill_name.is_empty() else skill_id.trim_prefix("skill:").capitalize()
	)
	var skill := TestSupport.make_skill({"id": skill_id, "name": named, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


func _store_slots(held: int, unlocked: bool, price: float) -> void:
	RunSlots.store(
		_arena.run_state.body_slots,
		_player.actor_id,
		{RunSlots.HELD_KEY: held, RunSlots.UNLOCKED_KEY: unlocked, RunSlots.NEXT_PRICE_KEY: price}
	)


func _keep_entry(skill_id: String) -> Dictionary:
	return DownedKeepRow.skill_entry(skill_id)


func _payer(skill_id: String) -> Dictionary:
	return DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, skill_id)


func _width(text: String, font_size: int) -> float:
	return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x


func _touch_controls() -> TouchControls:
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = VIEW
	controls.player = _player
	return controls


func _tap(at: Vector2) -> void:
	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.position = at
	touch.pressed = true
	get_viewport().push_input(touch)
	touch.pressed = false
	get_viewport().push_input(touch)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
