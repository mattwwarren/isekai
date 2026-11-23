extends GdUnitTestSuite

# #1166 and #1184: the touch cluster and the status strip at the full-size layout, and the
# strip's free span at 844x390 in the top-row layout (#1192). Real `TouchControls`; the literals
# are written out from the design's arithmetic, not read back from the layout code. Wide
# viewports are pinned node for node. The phone top row's own geometry is in `test_touch_top_row`.
# No test hits a model (D-LLM).

const DESKTOP := StatusSupport.DESKTOP
const WIDE := StatusSupport.WIDE
const PHONE := StatusSupport.PHONE
## The top row's band at 844x390 (#1192): y 8 + 40 + 4, 34 tall; x from the state slot's right
## edge (232) plus the 4 px band gap, to the row's right edge (836).
const BAND_TOP := 52.0
const BAND_LEFT := 236.0
const BAND_RIGHT := 836.0
const GUARD := 84.0
## The legacy strip's top inset (the column layout, #1184).
const STRIP_TOP := 18.0
const STRIP_HEIGHT := 34.0
const STRIP_PAD := 16.0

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


func _quiet() -> void:
	StatusSupport.quiet(_player, _panel())


## A mana red line up, every measurement settled.
## The fight the way a touch build runs it: the docked bar hidden, as `_attach_touch_controls` does.
func _fight() -> void:
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu.touch_controls_active = true
	menu._process(0.0)
	_quiet()
	await StatusSupport.settle(self)
	_quiet()


## Every control circle misses the panel's box, its pool rows, its skill row and every strip row,
## each tested as a circle; stays on screen and above the gesture guard line; and touches no
## other circle. Checked twice over: through `StatusSupport.discs_touching` and again with the
## design's own radii (148 and 60 times the scale), so the two cannot share one mistake.
# --- The scale, as a table -------------------------------------------------------

## Where the height binds (below 366 px at 844 wide with the guard), the static column must
## see the guard too, or it would disagree with the buttons it places.
# --- 844x390 as literals ---------------------------------------------------------


func test_the_cluster_at_1152x648_is_node_for_node_as_it_was() -> void:
	await _rig(DESKTOP, false)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 448.0))
	assert_vector(_controls.button_center("strike")).is_equal(Vector2(600.0, 548.0))
	assert_vector(_controls.button_center("observe")).is_equal(Vector2(744.0, 548.0))
	assert_float(TouchLayout.button_radius(_controls)).is_equal(60.0)
	assert_float(TouchLayout.dpad_button_radius(_controls)).is_equal(54.0)
	assert_float(TouchLayout.stick_radius(_controls)).is_equal(144.0)
	assert_float(TouchLayout.pad_radius(_controls)).is_equal(148.0)
	assert_float(TouchLayout.dpad_offset(_controls)).is_equal(82.0)


func test_the_cluster_at_2640x1080_is_node_for_node_as_it_was() -> void:
	await _rig(WIDE, false)
	assert_float(TouchLayout.scale_of(_controls)).is_equal(1.0)
	assert_vector(_controls.stick_center()).is_equal(Vector2(200.0, 880.0))
	assert_float(_controls.stick_center().y - TouchLayout.pad_radius(_controls)).is_equal(732.0)


# --- Clear of the panel ----------------------------------------------------------

# --- Sizes -----------------------------------------------------------------------

# --- Input at the compact scale --------------------------------------------------

# --- #1184: the status strip clears the pool panel and the discs -----------------


func _no_discs() -> Array[Dictionary]:
	var none: Array[Dictionary] = []
	return none


func _line_width(text: String) -> float:
	return (
		ThemeDB
		. fallback_font
		. get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, TouchControls.LABEL_FONT_SIZE)
		. x
	)


func test_the_strip_at_844x390_with_no_discs_centres_in_the_band() -> void:
	# The natural rect (x 200.5) starts left of the panel's 256 clear line, so the strip takes
	# the free span [256, 828] and centres its 443 px rect in it: 256 + (572 - 443) / 2.
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 411.0, _no_discs())
	assert_vector(rect.position).is_equal(Vector2(314.5, BAND_TOP))
	assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_the_strip_at_1152x648_and_2640x1080_keeps_its_natural_rect() -> void:
	for viewport: Vector2 in [DESKTOP, WIDE]:
		var rect := TouchLayout.status_rect_for(viewport, Vector4.ZERO, 411.0, _no_discs())
		var natural_x := viewport.x * 0.5 - 411.0 * 0.5 - STRIP_PAD
		assert_vector(rect.position).is_equal(Vector2(natural_x, STRIP_TOP))
		assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_a_wide_text_takes_the_whole_band_span_at_844x390() -> void:
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 900.0, _no_discs())
	assert_vector(rect.position).is_equal(Vector2(BAND_LEFT, BAND_TOP))
	assert_vector(rect.size).is_equal(Vector2(BAND_RIGHT - BAND_LEFT, STRIP_HEIGHT))


func test_a_notch_moves_the_strip_down_and_off_the_pad() -> void:
	var insets := Vector4(47.0, 47.0, 47.0, 0.0)
	var scale := TouchLayout.scale_for(PHONE, insets, GUARD)
	var pad := {
		"center": TouchLayout.stick_center(PHONE, insets, GUARD),
		"radius": TouchCluster.PAD_DRAWN_RADIUS_PX * scale,
	}
	var discs: Array[Dictionary] = [pad]
	var rect := TouchLayout.status_rect_for(PHONE, insets, 411.0, discs)
	assert_float(rect.position.y).is_equal(47.0 + 8.0 + 40.0 + 4.0)
	(
		assert_bool(StatusSupport.circle_misses_rect(pad["center"], float(pad["radius"]), rect))
		. is_true()
	)


func test_a_span_under_the_minimum_keeps_the_natural_rect() -> void:
	# One disc of radius 300 centred in the strip band blocks every span: none is left.
	var blocker := {"center": Vector2(540.0, 35.0), "radius": 300.0}
	var discs: Array[Dictionary] = [blocker]
	var rect := TouchLayout.status_rect_for(PHONE, Vector4.ZERO, 411.0, discs)
	assert_vector(rect.position).is_equal(Vector2(536.0 - 205.5 - STRIP_PAD, BAND_TOP))
	assert_vector(rect.size).is_equal(Vector2(443.0, STRIP_HEIGHT))


func test_status_text_returns_an_unclipped_line_unchanged() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	assert_str(TouchLayout.status_text("short", 1000.0, measure)).is_equal("short")
	assert_str(TouchLayout.status_text("", 0.0, measure)).is_equal("")


func test_status_text_clips_to_the_longest_prefix_that_fits_with_an_ellipsis() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	var text := "INCOMING STRIKE ×1  •  answer the tell  •  fires: none"
	var clipped := TouchLayout.status_text(text, 200.0, measure)
	# 200 px at 8 px a character is 25 characters: 24 of the line and the ellipsis.
	assert_str(clipped).is_equal(text.left(24).rstrip(" ") + TouchLayout.STATUS_ELLIPSIS)
	assert_float(float(clipped.length()) * 8.0).is_less_equal(200.0)


func test_a_two_digit_pending_count_with_feedback_is_clear_at_844x390() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._set_turn_feedback("PAY WITH A SKILL")
	var line := _controls.turn_status_text()
	assert_bool(line.contains("ROUND")).is_false()
	var width := _line_width(line)
	var rect := TouchLayout.status_rect(_controls, width)
	assert_bool(_panel().panel_rect().intersects(rect)).is_false()
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()


func test_the_strip_with_the_social_menu_open_misses_the_social_discs() -> void:
	await _rig(PHONE, true)
	await _fight()
	_controls._social_menu_open = true
	var rect := TouchLayout.status_rect(_controls, _line_width(_controls.turn_status_text()), true)
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls.social_button_center(action)
		(
			assert_bool(
				StatusSupport.circle_misses_rect(centre, TouchLayout.button_radius(_controls), rect)
			)
			. override_failure_message("social %s under the strip %s" % [action, rect])
			. is_true()
		)
	assert_bool(_panel().panel_rect().intersects(rect)).is_false()
	assert_array(StatusSupport.discs_touching(_controls, rect)).is_empty()
	assert_bool(rect.end.x <= BAND_RIGHT + 0.5).is_true()


## #1190: the room the strip's text gets is the widest strip's, less its padding, and never more
## than the band's free part in the top row, nor than the viewport elsewhere (a span under the
## minimum keeps the natural rect, which a huge text would make huge).
func test_the_status_room_is_the_widest_strip_less_its_padding() -> void:
	assert_float(TouchLayout.status_avail_for(PHONE, Vector4.ZERO, _no_discs())).is_equal(
		(BAND_RIGHT - BAND_LEFT) - 2.0 * STRIP_PAD
	)
	for viewport: Vector2 in [PHONE, DESKTOP, WIDE]:
		var widest := TouchLayout.status_rect_for(viewport, Vector4.ZERO, 1.0e6, _no_discs())
		assert_float(TouchLayout.status_avail_for(viewport, Vector4.ZERO, _no_discs())).is_equal(
			widest.size.x - 2.0 * STRIP_PAD
		)
	var blocker := {"center": Vector2(540.0, 35.0), "radius": 300.0}
	var discs: Array[Dictionary] = [blocker]
	# The top row clips the natural rect to the band's free part, so it cannot reach the state slot.
	assert_float(TouchLayout.status_avail_for(PHONE, Vector4.ZERO, discs)).is_equal(
		(BAND_RIGHT - BAND_LEFT) - 2.0 * STRIP_PAD
	)


## #1190: at 844x390 the strip keeps the INCOMING intent and the first short reason whole: the
## line is fitted to the strip's room before the strip clips it.
func test_the_phone_strip_keeps_the_intent_and_the_short_reason_whole() -> void:
	await _rig(PHONE, true)
	await _fight()
	if _line_width("W") <= 0.0:
		push_warning("no font metrics headless; the fit ladder's table cases carry the logic")
		return
	var measure := func(s: String) -> float: return _line_width(s)
	var pending := _arena.turn_controller.pending_attack_count(_player)
	assert_int(pending).is_equal(1)
	var rows := FirePreview.why(_player, false)
	assert_array(rows).is_not_empty()
	var short := FirePreview.short_text(rows[0])

	var clipped := TouchLayout.status_text(
		_controls.turn_status_text(), TouchLayout.status_avail(_controls), measure
	)

	assert_str(clipped).starts_with(TurnStatus.INTENT_INCOMING % 1)
	assert_str(clipped).contains(short)
	# Negative control: the old, unfitted line clipped to the same room loses the reason.
	var old := TurnStatus.touch_text(_player, true, "", _controls._infusion)
	var old_clipped := TouchLayout.status_text(old, TouchLayout.status_avail(_controls), measure)
	assert_str(old_clipped).not_contains(str(rows[0]["text"]))


## One rig per test: a second `phone_rig` in the same test trips the ledger's grant guard.
func _assert_strip_is_the_old_rect(viewport: Vector2) -> void:
	await _rig(viewport, true)
	await _fight()
	# The line without the fire-preview suffix (a null selector adds none): this case is about the
	# natural rect of a line that fits. With the rig's three held skills the suffix now carries
	# the first reason (#1172), a line wide enough to run under the pool panel at 1152x648, which
	# `status_rect_for` rightly relocates; the table cases above pin that path.
	var width := _line_width(TurnStatus.touch_text(_player, true, "", null))
	var rect := TouchLayout.status_rect(_controls, width)
	var expected_x := viewport.x * 0.5 - width * 0.5 - STRIP_PAD
	assert_vector(rect.position).is_equal(
		Vector2(expected_x, STRIP_TOP + _controls.safe_insets().y)
	)
	assert_vector(rect.size).is_equal(Vector2(width + STRIP_PAD * 2.0, STRIP_HEIGHT))


func test_the_strip_at_1152x648_in_a_fight_is_the_old_rect() -> void:
	await _assert_strip_is_the_old_rect(DESKTOP)


func test_the_strip_at_2640x1080_in_a_fight_is_the_old_rect() -> void:
	await _assert_strip_is_the_old_rect(WIDE)


func test_a_disc_in_the_band_over_the_natural_rect_moves_the_strip_even_when_x_is_clear() -> void:
	# At 1152x648 the natural rect (x 354.5..797.5) clears the panel and the right edge, so only
	# the disc decides. A 40 px disc centred on it blocks [528, 624]; the strip moves right.
	var blocker := {"center": Vector2(576.0, 35.0), "radius": 40.0}
	var discs: Array[Dictionary] = [blocker]
	var rect := TouchLayout.status_rect_for(DESKTOP, Vector4.ZERO, 411.0, discs)
	assert_float(rect.position.x).is_equal(624.0 + (512.0 - 443.0) * 0.5)
	(
		assert_bool(
			StatusSupport.circle_misses_rect(blocker["center"], float(blocker["radius"]), rect)
		)
		. is_true()
	)
