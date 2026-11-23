extends GdUnitTestSuite

# #1196: phone row polish. Three fixes on the #1192/#1194 phone layout, each pinned on real
# `TouchControls` through `StatusSupport.phone_rig`:
#   1. circle labels fit their circle (shrink the font down the type scale, then ellipsize);
#   2. at the 800x300 floor the pad drops onto the room under the band and clears it, and the
#      #1194 baseline invariant holds with that drop (0.0 at every other viewport);
#   3. the compact skill row's "Skills +N" caption is hidden when no room is left beside the chips.
# Literals are written from the plan's arithmetic (s = 44/108 at the floor, guard 84), never read
# back from the code under test. Desktop and non-row viewports are pinned to the no-op values.
# No test hits a model.

const GUARD := 84.0
const FLOOR_SCALE := 44.0 / 108.0
const LABEL_VIEWPORTS := [
	Vector2(844.0, 390.0),
	Vector2(667.0, 375.0),
	Vector2(576.0, 390.0),
	Vector2(800.0, 300.0),
]
const DROP_VIEWPORTS := [Vector2(844.0, 340.0), Vector2(844.0, 344.0)]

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


func after_test() -> void:
	if _controls != null and is_instance_valid(_controls):
		_controls.reset_inputs()
	for action: String in TouchControls.BUTTON_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _rig(viewport: Vector2, phone := true, skills := 3) -> void:
	_controls = await StatusSupport.phone_rig(self, _player, viewport, phone, "six", skills)
	_panel().refresh()


func _fight() -> void:
	var menu := await StatusSupport.touch_fight(self, _arena, _player)
	assert_object(menu).is_not_null()


## A label's drawn width at `size`, measured with the font `TouchControls._draw` uses.
func _text_width(text: String, size: int) -> float:
	return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size).x


## Every visible `Control` under `root`, recursively, so nested labels are reached too.
func _visible_controls(root: Node) -> Array[Control]:
	var out: Array[Control] = []
	for child: Node in root.get_children():
		if child is Control and (child as Control).is_visible_in_tree():
			out.append(child as Control)
		out.append_array(_visible_controls(child))
	return out


func _assert_fits(label: String, radius: float, controls: TouchControls) -> void:
	var font := ThemeDB.fallback_font
	var limit := TouchLabelFit.limit(controls, radius)
	var fit := TouchLabelFit.fitted(font, label, limit)
	var text := String(fit["text"])
	var size := int(fit["size"])
	assert_float(float(fit["width"])).is_less_equal(TouchLabelFit.inner_width(radius) + 0.01)
	assert_int(size).is_greater_equal(UITokens.FONT_CAPTION)
	assert_float(float(fit["width"])).is_equal_approx(_text_width(text, size), 0.01)
	(
		assert_bool(
			text == label or (text.ends_with("…") and label.begins_with(text.trim_suffix("…")))
		)
		. is_true()
	)


# --- 1. Labels fit their circles ----------------------------------------------------------------


func test_action_labels_fit_their_circles_at_844x390() -> void:
	await _assert_action_labels_fit(Vector2(844.0, 390.0))


func test_action_labels_fit_their_circles_at_667x375() -> void:
	await _assert_action_labels_fit(Vector2(667.0, 375.0))


func test_action_labels_fit_their_circles_at_576x390() -> void:
	await _assert_action_labels_fit(Vector2(576.0, 390.0))


func test_action_labels_fit_their_circles_at_the_800x300_floor() -> void:
	await _assert_action_labels_fit(Vector2(800.0, 300.0))


## Every action on every page of the phone action row fits its circle at `viewport`.
func _assert_action_labels_fit(viewport: Vector2) -> void:
	await _rig(viewport, true, 3)
	var controls := _controls
	var radius := TouchLayout.button_radius(controls)
	controls.row_pager.reset()
	for _page: int in controls.row_pager.count():
		for action: String in controls.visible_button_actions():
			_assert_fits(String(TouchControls.BUTTON_LABELS[action]), radius, controls)
		controls.row_pager.go(1)
	controls.row_pager.reset()


func test_social_labels_fit_at_the_floor_viewport() -> void:
	await _rig(Vector2(800.0, 300.0), true, 3)
	var controls := _controls
	controls._social_menu_open = true
	var radius := TouchLayout.button_radius(controls)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		_assert_fits(action.capitalize(), radius, controls)
	# "Intimidate" is wider than the floor circle at 16 px: the fit must have shrunk it.
	assert_float(_text_width("Intimidate", UITokens.FONT_LABEL)).is_greater(
		TouchLabelFit.inner_width(radius)
	)


func test_every_touch_label_fits_on_every_required_page_and_viewport() -> void:
	for viewport: Vector2 in LABEL_VIEWPORTS:
		await _assert_all_touch_labels_fit(viewport)


## Exercise the live action, social, downed, payer and keep pages. Each fixture is rebuilt so the
## page traversal observes the same state that `_draw` uses for that page.
func _assert_all_touch_labels_fit(viewport: Vector2) -> void:
	SkillLedger.clear()
	_player.is_downed = false
	_arena.turn_controller.enabled = false
	await _rig(viewport, true, 3)
	_assert_current_action_pages_fit()

	SkillLedger.clear()
	await _rig(viewport, true, 3)
	await _fight()
	_assert_current_action_pages_fit()
	_controls._social_menu_open = true
	var radius := TouchLayout.button_radius(_controls)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		_assert_fits(action.capitalize(), radius, _controls)

	SkillLedger.clear()
	await _rig(viewport, true, 12)
	StatusSupport.down_with_keep(self, _arena, _player)
	await StatusSupport.settle(self)
	_assert_current_action_pages_fit()
	_assert_payer_pages_fit()
	_assert_keep_pages_fit()


func _assert_current_action_pages_fit() -> void:
	var radius := TouchLayout.button_radius(_controls)
	_controls.row_pager.reset()
	for _page: int in _controls.row_pager.count():
		for action: String in _controls.visible_button_actions():
			_assert_fits(String(TouchControls.BUTTON_LABELS[action]), radius, _controls)
		_controls.row_pager.go(1)
	_controls.row_pager.reset()


func _assert_payer_pages_fit() -> void:
	var radius := TouchLayout.button_radius(_controls)
	var entries := _controls._downed_source_actions()
	_controls.visible_button_actions()
	_controls.row_pager.reset()
	for _page: int in _controls.row_pager.count():
		for entry: Dictionary in entries:
			if _controls.row_pager.slot(TouchPager.KIND_PAYER, entries.find(entry)) >= 0:
				_assert_fits(_controls._downed_source_label(entry), radius, _controls)
		_controls.row_pager.go(1)
	_controls.row_pager.reset()


func _assert_keep_pages_fit() -> void:
	# #1197: the keep circles are pages of the one row, drawn at the row's circle radius.
	var radius := TouchLayout.button_radius(_controls)
	var seen := 0
	_controls.visible_button_actions()
	_controls.row_pager.reset()
	for _page: int in _controls.row_pager.count():
		_controls.visible_button_actions()
		for entry: Dictionary in _controls.downed_keep_actions():
			_assert_fits(TouchKeepLayout.label(entry, _controls._keep), radius, _controls)
			seen += 1
		_controls.row_pager.go(1)
	_controls.row_pager.reset()
	assert_int(seen).is_equal(_controls._keep.entries().size())


func test_limit_is_unbounded_outside_row_mode() -> void:
	await _rig(StatusSupport.WIDE, false, 3)
	var controls := _controls
	assert_float(TouchLabelFit.limit(controls, TouchLayout.button_radius(controls))).is_equal(INF)
	var font := ThemeDB.fallback_font
	var fit := TouchLabelFit.fitted(font, "Intimidate", INF)
	assert_str(String(fit["text"])).is_equal("Intimidate")
	assert_int(int(fit["size"])).is_equal(UITokens.FONT_LABEL)


func test_draw_wiring_is_pinned_in_source() -> void:
	var source := FileAccess.get_file_as_string("res://ui/touch_controls.gd")
	assert_bool(source.contains("TouchLabelFit.limit(")).is_true()
	assert_bool(source.contains("TouchVerbMarks.draw_button(")).is_true()
	var label_source := FileAccess.get_file_as_string("res://ui/touch_controls.gd")
	assert_bool(label_source.contains("TouchLabelFit.draw(")).is_true()


# --- 2. Pad clears the band at the floor, with the #1194 invariant ------------------------------


func test_pad_drop_is_the_room_under_the_band_only_at_the_floor() -> void:
	var floor_drop := TouchBottomRow.pad_drop(
		Vector2(800.0, 300.0), Vector4(0.0, 0.0, 0.0, GUARD), GUARD
	)
	# The band needs 10 px, but the gesture guard leaves 28 * 44/108 - 4 = 7.407 px.
	assert_float(floor_drop).is_equal_approx(28.0 * FLOOR_SCALE - 4.0, 0.01)
	for viewport: Vector2 in DROP_VIEWPORTS:
		(
			assert_float(TouchBottomRow.pad_drop(viewport, Vector4(0.0, 0.0, 0.0, GUARD), GUARD))
			. is_equal(0.0)
		)
	(
		assert_float(
			TouchBottomRow.pad_drop(Vector2(800.0, 300.0), Vector4(0.0, 0.0, 0.0, 0.0), 0.0)
		)
		. is_equal(0.0)
	)


func test_floor_pad_stays_above_the_guard_when_band_and_guard_compete() -> void:
	# 600x280 remains in row mode, but the guard room is smaller than the band-clearing distance.
	var viewport := Vector2(600.0, 280.0)
	var insets := Vector4.ZERO
	var stick := TouchBottomRow.stick_center(viewport, insets, GUARD)
	var radius := TouchCluster.PAD_DRAWN_RADIUS_PX * FLOOR_SCALE
	var guard := Rect2(0.0, viewport.y - GUARD, viewport.x, GUARD)
	assert_float(TouchBottomRow.pad_drop(viewport, insets, GUARD)).is_equal_approx(
		28.0 * FLOOR_SCALE - 4.0, 0.01
	)
	assert_bool(StatusSupport.circle_misses_rect(stick, radius, guard)).is_true()


func test_pad_clears_the_band_and_the_guard_at_800x300() -> void:
	await _assert_pad_clearance(Vector2(800.0, 300.0))


func test_pad_clears_the_band_and_the_guard_at_844x340() -> void:
	await _assert_pad_clearance(Vector2(844.0, 340.0))


func test_pad_clears_the_band_and_the_guard_at_844x344() -> void:
	await _assert_pad_clearance(Vector2(844.0, 344.0))


func _assert_pad_clearance(viewport: Vector2) -> void:
	await _rig(viewport, true, 3)
	var controls := _controls
	var vp := controls.size
	var insets := controls.safe_insets()
	assert_float(controls.safe_bottom_margin()).is_equal(GUARD)
	var stick := controls.stick_center()
	var pad_r := TouchLayout.pad_radius(controls)
	var band := TouchTopRow.band_rect(vp, insets)
	assert_bool(StatusSupport.circle_misses_rect(stick, pad_r, band)).is_true()
	(
		assert_bool(
			StatusSupport.circle_misses_rect(stick, pad_r, StatusSupport.top_row_rect(_panel()))
		)
		. is_true()
	)
	var guard := Rect2(0.0, vp.y - GUARD, vp.x, GUARD)
	assert_bool(StatusSupport.circle_misses_rect(stick, pad_r, guard)).is_true()
	(
		assert_bool(
			StatusSupport.circle_misses_rect(
				stick, pad_r, TouchBottomRow.pager_rect(vp, insets, GUARD)
			)
		)
		. is_true()
	)
	(
		assert_bool(
			StatusSupport.circle_misses_rect(
				stick, pad_r, TouchBottomRow.row_rect(vp, insets, GUARD)
			)
		)
		. is_true()
	)
	for action: String in controls.visible_button_actions():
		(
			assert_bool(
				StatusSupport.circle_misses_rect(
					controls.button_center(action), TouchLayout.button_radius(controls), band
				)
			)
			. is_true()
		)
	for action: String in controls.turn_move_actions():
		(
			assert_bool(
				StatusSupport.circle_misses_rect(
					controls.turn_move_button_center(action),
					TouchLayout.dpad_button_radius(controls),
					band
				)
			)
			. is_true()
		)
	var dpad_bottom := (
		controls.turn_move_button_center("move_down").y + TouchLayout.dpad_button_radius(controls)
	)
	var baseline := vp.y - GUARD - 40.0 * FLOOR_SCALE
	var drop := TouchBottomRow.pad_drop(vp, insets, GUARD)
	assert_float(dpad_bottom).is_equal_approx(baseline + drop, 0.01)
	if viewport.y >= 340.0:
		assert_float(drop).is_equal(0.0)


func test_keep_first_centre_is_the_row_slot_zero_at_the_floor() -> void:
	# #1197: the keep circles are pages of the one bottom row, so the first keep circle sits where
	# the first action circle does: on the row's y (`vy - guard - 100 s`), not on the pad drop.
	await _rig(Vector2(800.0, 300.0), true, 12)
	StatusSupport.down_with_keep(self, _arena, _player)
	await StatusSupport.settle(self)
	var controls := _controls
	controls.visible_button_actions()
	var first_action := controls.button_center(DownedResolver.OPTIONS[0])
	var walk := StatusSupport.row_pages(controls)
	var keep_page: int = (walk["kinds"] as Array).find(TouchPager.KIND_KEEP)
	assert_int(keep_page).is_greater_equal(0)
	controls.row_pager.go(keep_page - controls.row_pager.page())
	controls.visible_button_actions()
	var actions := controls.downed_keep_actions()
	assert_int(actions.size()).is_greater(0)
	assert_float(controls.safe_bottom_margin()).is_equal(GUARD)
	var first := controls.downed_keep_button_center(actions[0])
	assert_float(first.y).is_equal_approx(300.0 - GUARD - 100.0 * FLOOR_SCALE, 0.05)
	assert_vector(first).is_equal_approx(first_action, Vector2.ONE * 0.05)


# --- 3. The compact skill row drops its caption instead of cutting a chip ----------------------


func test_compact_caption_hidden_when_no_room_beside_chips_at_844x390() -> void:
	await _assert_caption_hidden(Vector2(844.0, 390.0), 3)


func test_compact_caption_hidden_when_no_room_beside_chips_at_667x375() -> void:
	await _assert_caption_hidden(Vector2(667.0, 375.0), 3)


func test_compact_caption_hidden_when_no_room_beside_chips_at_576x390() -> void:
	await _assert_caption_hidden(Vector2(576.0, 390.0), 2)


## Twelve skills, "Skills +8", and the caption hidden: no room is left beside the chips and the
## Armed entry. `chips` is the count that fit, from the drawn 70 px line (35 sigil + 4 gap + 31
## cost chip) and the 64 px Armed entry: 300 px holds 3, the 256 px group at 576 wide holds 2.
func _assert_caption_hidden(viewport: Vector2, chips: int) -> void:
	await _rig(viewport, true, 12)
	await StatusSupport.settle(self)
	var panel := _panel()
	var row := panel.skill_row()
	assert_str(row._caption.text).is_equal("Skills +8")
	assert_bool(row._caption.visible).is_false()
	var top := StatusSupport.top_row_rect(panel)
	for control: Control in _visible_controls(panel.get_node("TopRow")):
		assert_float(StatusSupport.scaled_rect(control).end.x).is_less_equal(top.end.x + 0.01)
	assert_int(StatusSupport.skill_chip_rects(panel).size()).is_equal(chips)


func test_top_row_stays_inside_its_edge_downed_at_844x390() -> void:
	await _assert_top_row_inside(Vector2(844.0, 390.0))


func test_top_row_stays_inside_its_edge_downed_at_667x375() -> void:
	await _assert_top_row_inside(Vector2(667.0, 375.0))


func test_top_row_stays_inside_its_edge_downed_at_576x390() -> void:
	await _assert_top_row_inside(Vector2(576.0, 390.0))


func test_top_row_stays_inside_its_edge_downed_at_the_800x300_floor() -> void:
	await _assert_top_row_inside(Vector2(800.0, 300.0))


## Acceptance 3 (#1196): downed, twelve skills, two held slots, every visible control under
## `TopRow` (the chips, the Armed entry, the caption when shown) ends inside the row's right edge.
## The walk must find the Armed entry and at least one chip, so it cannot pass on a short list.
func _assert_top_row_inside(viewport: Vector2) -> void:
	await _rig(viewport, true, 12)
	StatusSupport.down_with_keep(self, _arena, _player)
	await StatusSupport.settle(self)
	var panel := _panel()
	panel.refresh()
	var row := panel.skill_row()
	var top := StatusSupport.top_row_rect(panel)
	var walked := _visible_controls(panel.get_node("TopRow"))
	assert_bool(walked.has(row._armed_label)).is_true()
	assert_int(StatusSupport.skill_chip_rects(panel).size()).is_greater(0)
	for control: Control in walked:
		var rect := StatusSupport.scaled_rect(control)
		assert_float(rect.end.x).is_less_equal(top.end.x + 0.01)
	# The Armed entry reaches the row's right end, where `_armed_zone` takes the tap.
	var armed := StatusSupport.scaled_rect(row._armed_label)
	assert_float(armed.end.x).is_equal_approx(StatusSupport.scaled_rect(row).end.x, 0.01)


## A tap on a drawn chip lands on that chip: the hit test reads the drawn widths, not the token.
func test_a_tap_on_each_drawn_chip_hits_that_chip_at_844x390() -> void:
	await _rig(Vector2(844.0, 390.0), true, 12)
	await StatusSupport.settle(self)
	var row := _panel().skill_row()
	var chips := StatusSupport.skill_chip_rects(_panel())
	assert_int(chips.size()).is_equal(3)
	var row_x := StatusSupport.scaled_rect(row).position.x
	for index: int in range(chips.size()):
		var centre := chips[index].get_center().x - row_x
		assert_int(row._cell_index_at(Vector2(centre, 12.0))).is_equal(index)


func test_compact_caption_shown_when_it_fits() -> void:
	await _rig(StatusSupport.WIDE, true, 5)
	var row := _panel().skill_row()
	row.set_compact(true)
	row.size = Vector2(400.0, row.size.y)
	row._layout_compact()
	assert_str(row._caption.text).is_equal("Skills +1")
	assert_bool(row._caption.visible).is_true()


func test_column_form_keeps_its_caption() -> void:
	await _rig(StatusSupport.WIDE, false, 6)
	var row := _panel().skill_row()
	row.set_compact(true)
	row.set_compact(false)
	await StatusSupport.settle(self)
	assert_bool(row._caption.visible).is_true()
	assert_float(row._stack.size.y).is_equal_approx(SkillRow.design_height(), 0.01)
	assert_float(row._cells_box.size.y).is_greater(0.0)
