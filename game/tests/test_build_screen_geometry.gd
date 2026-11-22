extends GdUnitTestSuite

## Where the build screen puts things (RFC 0017 B2, #1067), point-sampled on real
## nodes at 1152x648, 844x390 and 2640x1080, in the style of #1082's pool panel
## geometry. Every check is written on its own, not by reading back the constants the
## layout used. A finger reaches a button only on a touch PRESS, through
## `TouchControls._touch_target`, and the touch layer consumes every drag while the
## screen is up (`touch_controls.gd`, the modal branch of `_input`), so nothing
## inside the scroll area is reachable by finger: every Place button must sit outside it.

const SEED := 20261115
const VIEWPORTS: Array[Vector2] = [
	Vector2(1152.0, 648.0), Vector2(844.0, 390.0), Vector2(2640.0, 1080.0)
]
const DEFAULT_PANEL := Vector2(780.0, 374.0)
const INSET := 2.0

var _arena: Arena
var _player: PlayerActor
var _touch: TouchControls
var _peer: LinkSupport.StubPeer


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_touch = auto_free(TouchControls.new())
	add_child(_touch)
	_touch.player = _player


func after_test() -> void:
	# With the screen up the touch layer takes every event, so the teardown's inert
	# event would leave the viewport's handled flag set.
	_player.screens.build_screen().visible = false
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_oracle_link_idle(self)
	TestSupport.assert_input_flag_clear(self)


## The screen opened and fitted to `viewport`, with two frames flushed.
func _fitted(viewport: Vector2) -> BuildScreen:
	var screen := _player.screens.build_screen()
	_touch.size = viewport
	screen.open()
	screen._fit_to(viewport)
	await get_tree().process_frame
	await get_tree().process_frame
	return screen


func _places(screen: BuildScreen) -> Array[Button]:
	var found: Array[Button] = []
	for key: String in AttributeReadout.keys():
		found.append(screen.attribute_section().button_for(key))
	return found


func _panel_of(screen: BuildScreen) -> Control:
	return screen.get_node("Panel") as Control


func _bar_controls(screen: BuildScreen) -> Array[Control]:
	var panel := _panel_of(screen)
	return [
		panel.get_node("Status") as Control,
		panel.get_node("Hint") as Control,
		panel.get_node("CloseButton") as Control,
	]


func _enclosed(inner: Rect2, viewport: Vector2) -> bool:
	return Rect2(Vector2.ZERO, viewport).encloses(inner)


func test_every_control_is_fully_on_screen() -> void:
	for viewport in VIEWPORTS:
		var screen := await _fitted(viewport)
		var controls: Array[Control] = [_panel_of(screen)]
		controls.append_array(_places(screen))
		controls.append_array(_bar_controls(screen))
		for control in controls:
			(
				assert_bool(_enclosed(control.get_global_rect(), viewport))
				. override_failure_message(
					"%s leaves %s: %s" % [control.name, viewport, control.get_global_rect()]
				)
				. is_true()
			)


func test_a_place_button_is_finger_sized_and_nothing_overlaps() -> void:
	for viewport in VIEWPORTS:
		var screen := await _fitted(viewport)
		var places := _places(screen)
		var others: Array[Control] = [screen.skill_scroll()]
		others.append_array(_bar_controls(screen))
		for index in places.size():
			var rect := places[index].get_global_rect()
			assert_float(rect.size.y).is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH)
			assert_float(rect.size.x).is_greater_equal(UITokens.BUTTON_MIN_WIDTH)
			for other in range(index + 1, places.size()):
				assert_bool(rect.intersects(places[other].get_global_rect())).is_false()
			for control in others:
				(
					assert_bool(rect.intersects(control.get_global_rect()))
					. override_failure_message(
						(
							"%s overlaps %s at %s"
							% [places[index].get_parent().name, control.name, viewport]
						)
					)
					. is_false()
				)


func test_no_place_button_is_inside_the_scroll_area() -> void:
	# Drags are consumed while the screen is up, so a button inside the scroll is
	# unreachable by finger.
	var screen := await _fitted(Vector2(844.0, 390.0))

	for button in _places(screen):
		assert_bool(screen.skill_scroll().is_ancestor_of(button)).is_false()
	assert_float(screen.skill_scroll().size.y).is_greater_equal(240.0)


func test_a_tap_at_a_place_buttons_centre_and_corners_reaches_that_button() -> void:
	for viewport in VIEWPORTS:
		var screen := await _fitted(viewport)
		for button in _places(screen):
			var rect := button.get_global_rect()
			var points := [
				rect.get_center(),
				rect.position + Vector2(INSET, INSET),
				rect.position + Vector2(rect.size.x - INSET, INSET),
				rect.position + Vector2(INSET, rect.size.y - INSET),
				rect.end - Vector2(INSET, INSET),
			]
			for point: Vector2 in points:
				assert_object(_touch._touch_target(screen, point)).is_same(button)


func test_the_modal_touch_presses_an_enabled_button_once_and_a_disabled_one_never() -> void:
	LedgerSupport.award_and_store_baseline(_arena, _player.actor_id)
	LinkSupport.connect_oracle_link()
	var screen := await _fitted(Vector2(844.0, 390.0))
	var button := screen.attribute_section().button_for("str")
	var presses := [0]
	button.pressed.connect(func() -> void: presses[0] += 1)

	assert_bool(_touch._handle_modal_touch(screen, button.get_global_rect().get_center())).is_true()
	assert_int(presses[0]).is_equal(1)

	button.disabled = true
	(
		assert_bool(_touch._handle_modal_touch(screen, button.get_global_rect().get_center()))
		. is_false()
	)
	assert_int(presses[0]).is_equal(1)


func test_a_real_touch_press_at_a_place_button_requests_the_placement() -> void:
	LedgerSupport.award_and_store_baseline(_arena, _player.actor_id)
	LinkSupport.connect_oracle_link()
	for viewport in VIEWPORTS:
		var screen := await _fitted(viewport)
		var button := screen.attribute_section().button_for("wis")
		var before := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT).size()
		# Reset the section's hold from the previous viewport's press.
		_arena.run_placement.forget(_player.actor_id, AttributePoints.REASON_LEFT)
		LedgerSupport.award_and_store_baseline(_arena, _player.actor_id, 0)
		screen.refresh()

		var event := InputEventScreenTouch.new()
		event.index = 0
		event.position = button.get_global_rect().get_center()
		event.pressed = true
		get_viewport().push_input(event)
		OracleLink.poll(TestSupport.LINK_TICK)

		(
			assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT).size())
			. is_equal(before + 1)
		)
		var release := InputEventScreenTouch.new()
		release.index = 0
		release.position = event.position
		get_viewport().push_input(release)
		# Everything acked, so the next viewport's press is not held behind this one.
		LinkSupport.cover_run_start(_peer)
		_arena.run_placement.forget(_player.actor_id, AttributePoints.REASON_LEFT)


func test_every_place_button_is_above_the_gesture_guard_and_close_is_reachable() -> void:
	for viewport in VIEWPORTS:
		var screen := await _fitted(viewport)
		for button in _places(screen):
			(
				assert_float(button.get_global_rect().get_center().y)
				. override_failure_message("%s: %s" % [viewport, button.get_global_rect()])
				. is_less(viewport.y - TouchControls.GESTURE_GUARD_PX)
			)
		var close := _panel_of(screen).get_node("CloseButton") as Button
		assert_object(_touch._touch_target(screen, close.get_global_rect().get_center())).is_same(
			close
		)


func test_the_panel_size_is_clamped_by_height_and_floored() -> void:
	assert_vector(BuildScreen.panel_size_for(Vector2(64.0, 64.0))).is_equal(DEFAULT_PANEL)
	assert_vector(BuildScreen.panel_size_for(Vector2(844.0, 390.0))).is_equal(DEFAULT_PANEL)
	assert_vector(BuildScreen.panel_size_for(Vector2(1152.0, 648.0))).is_equal(
		Vector2(780.0, 470.0)
	)
	assert_vector(BuildScreen.panel_size_for(Vector2(2640.0, 1080.0))).is_equal(
		Vector2(780.0, 470.0)
	)
	assert_vector(BuildScreen.panel_size_for(Vector2(1000.0, 400.0))).is_equal(
		Vector2(780.0, 384.0)
	)


func test_with_no_fit_at_all_the_panel_is_the_default_size() -> void:
	var screen := _player.screens.build_screen()
	screen.open()
	await get_tree().process_frame

	assert_vector(_panel_of(screen).size).is_equal(DEFAULT_PANEL)


func test_a_pinned_tiny_viewport_keeps_the_default_780_layout() -> void:
	var screen := await _fitted(Vector2(844.0, 390.0))
	var reference := _local_layout(screen)
	assert_vector(_panel_of(screen).size).is_equal(Vector2(572.0, 374.0))

	screen._fit_to(Vector2(64.0, 64.0))
	await get_tree().process_frame

	assert_vector(_panel_of(screen).size).is_equal(DEFAULT_PANEL)
	var tiny := _local_layout(screen)
	# Beside the pool panel the 844x390 panel is 572 wide (#1166), so it differs from the
	# pinned tiny viewport's default 780: the scroll, the attribute column and the bar move.
	assert_vector(Vector2(reference["Scroll"].size)).is_equal(Vector2(200.0, 300.0))
	assert_vector(Vector2(tiny["Scroll"].size)).is_equal(Vector2(408.0, 300.0))
	# Inside the panel, in panel-local space, with none overlapping.
	var inside := Rect2(Vector2.ZERO, DEFAULT_PANEL)
	var names := tiny.keys()
	for name: String in names:
		assert_bool(inside.encloses(tiny[name])).override_failure_message(name).is_true()
	for first in names.size():
		for second in range(first + 1, names.size()):
			(
				assert_bool((tiny[names[first]] as Rect2).intersects(tiny[names[second]]))
				. override_failure_message("%s overlaps %s" % [names[first], names[second]])
				. is_false()
			)


func test_with_thirty_four_skills_the_scroll_bar_still_overflows_at_that_size() -> void:
	LedgerSupport.grant_many(self, _player.actor_id, 34)
	var screen := await _fitted(Vector2(64.0, 64.0))

	var bar := screen.skill_scroll().get_v_scroll_bar()

	assert_float(bar.max_value).is_greater(bar.page)


## Each node's rect in panel-local space, so a change of viewport cannot move it.
func _local_layout(screen: BuildScreen) -> Dictionary:
	var panel := _panel_of(screen)
	var layout := {"Scroll": Rect2(screen.skill_scroll().position, screen.skill_scroll().size)}
	var section := screen.attribute_section()
	for index in AttributeReadout.keys().size():
		var button := section.button_for(AttributeReadout.keys()[index])
		layout["Place_%d" % index] = Rect2(
			section.position + button.get_parent().position + button.position, button.size
		)
	for control in _bar_controls(screen):
		layout[control.name] = Rect2(control.position, control.size)
	assert_object(panel).is_not_null()
	return layout


# --- The panel beside the pool panel (#1165, R2) -----------------------------------


func _pool() -> PoolPanel:
	return _player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


## The build screen opened at `viewport` with the pool panel fitted to it first, the way a
## real window fits both (a headless viewport is 64x64, which would fit the pool panel tiny).
func _beside_pool(viewport: Vector2) -> BuildScreen:
	_pool()._fit_to(viewport)
	var screen := await _fitted(viewport)
	await StatusSupport.settle(self)
	return screen


func test_panel_left_shifts_right_only_where_it_fits() -> void:
	var cases := [
		[Vector2(1152.0, 648.0), 780.0, 256.0, 256.0],
		[Vector2(1152.0, 648.0), 780.0, 100.0, 186.0],
		[Vector2(844.0, 390.0), 780.0, 256.0, 32.0],
		[Vector2(64.0, 64.0), 780.0, 69.3, -358.0],
		[Vector2(2640.0, 1080.0), 780.0, 496.0, 930.0],
		[Vector2(1036.0, 648.0), 780.0, 256.0, 256.0],
		[Vector2(1035.0, 648.0), 780.0, 256.0, 127.5],
		[Vector2(1152.0, 648.0), 780.0, 0.0, 186.0],
	]
	for row: Array in cases:
		(
			assert_float(BuildScreen.panel_left_for(row[0], row[1], row[2]))
			. override_failure_message("%s, width %s, clear %s" % [row[0], row[1], row[2]])
			. is_equal_approx(row[3], 0.001)
		)


func test_at_1152x648_the_panel_sits_right_of_the_pool_panel() -> void:
	var screen := await _beside_pool(Vector2(1152.0, 648.0))
	var panel := _panel_of(screen)
	var pool_rect := _pool().panel_rect()

	assert_float(panel.position.x).is_equal_approx(256.0, 0.5)
	assert_float(panel.position.x).is_greater_equal(pool_rect.end.x + UITokens.SPACE_4 - 0.5)
	assert_vector(panel.size).is_equal(Vector2(780.0, 470.0))
	assert_bool(panel.get_global_rect().intersects(pool_rect)).is_false()
	assert_bool(_enclosed(panel.get_global_rect(), Vector2(1152.0, 648.0))).is_true()
	var numbers := StatusSupport.number_label_rects(_pool())
	assert_int(numbers.size()).is_equal(PoolReadout.POOLS.size())
	for rect: Rect2 in numbers:
		assert_float(rect.size.x).is_greater(0.0)
		(
			assert_bool(rect.intersects(panel.get_global_rect()))
			. override_failure_message(
				"a pool number %s is under the build panel %s" % [rect, panel.get_global_rect()]
			)
			. is_false()
		)


func test_at_844x390_the_panel_is_right_of_the_pool_panel_and_a_pinned_tiny_viewport_is_centred(
) -> void:
	var screen := await _beside_pool(Vector2(844.0, 390.0))
	assert_float(_panel_of(screen).position.x).is_equal_approx(256.0, 0.001)
	assert_vector(_panel_of(screen).size).is_equal(Vector2(572.0, 374.0))
	assert_bool(_panel_of(screen).get_global_rect().intersects(_pool().panel_rect())).is_false()

	screen._fit_to(Vector2(64.0, 64.0))
	await get_tree().process_frame
	assert_float(_panel_of(screen).position.x).is_equal_approx(-358.0, 0.001)
	assert_vector(_panel_of(screen).size).is_equal(DEFAULT_PANEL)


func test_with_no_pool_panel_the_panel_stays_centred() -> void:
	var layer := _player.get_node(PlayerLocalSurfaces.POOL_PANEL_LAYER)
	layer.free()
	var screen := await _fitted(Vector2(1152.0, 648.0))

	assert_float(_panel_of(screen).position.x).is_equal_approx(186.0, 0.001)


func test_at_2640x1080_the_panel_stays_centred_and_clear_of_the_pool_panel() -> void:
	var screen := await _beside_pool(Vector2(2640.0, 1080.0))
	var panel := _panel_of(screen)

	assert_float(panel.position.x).is_equal_approx(930.0, 0.5)
	assert_bool(panel.get_global_rect().intersects(_pool().panel_rect())).is_false()


func test_the_panel_is_either_right_of_the_pool_panel_or_centred_at_every_viewport() -> void:
	for viewport: Vector2 in [
		Vector2(1152.0, 648.0),
		StatusSupport.TALL,
		Vector2(2640.0, 1080.0),
		Vector2(844.0, 390.0),
		Vector2(1000.0, 600.0),
	]:
		var screen := await _beside_pool(viewport)
		var left := _panel_of(screen).position.x
		var centred := (viewport.x - 780.0) * 0.5
		var clear := _pool().panel_rect().end.x + UITokens.SPACE_4
		(
			assert_bool(left >= clear - 0.5 or is_equal_approx(left, centred))
			. override_failure_message(
				"%s: left %s, clear %s, centred %s" % [viewport, left, clear, centred]
			)
			. is_true()
		)


## The touch layer attaches after the build screen, so its safe-area inset can change what
## the pool panel's right edge is by the time the screen is shown again.
func test_toggle_and_open_recompute_the_shift_from_the_live_touch_inset() -> void:
	var viewport := Vector2(1152.0, 648.0)
	var rig := StatusSupport.touch_rig(_player, _pool(), viewport)
	var screen := await _fitted(viewport)
	assert_float(_panel_of(screen).position.x).is_equal_approx(256.0, 0.5)

	screen.toggle()
	assert_bool(screen.visible).is_false()
	rig._safe_insets = Vector4(40.0, 0.0, 0.0, 0.0)
	screen.toggle()
	assert_bool(screen.visible).is_true()
	assert_float(_panel_of(screen).position.x).is_equal_approx(296.0, 0.5)

	screen.toggle()
	rig._safe_insets = Vector4(60.0, 0.0, 0.0, 0.0)
	screen.open()
	assert_float(_panel_of(screen).position.x).is_equal_approx(316.0, 0.5)


func test_a_bare_screen_with_no_player_stays_centred() -> void:
	var bare: BuildScreen = auto_free(BuildScreen.new())
	add_child(bare)
	bare._fit_to(Vector2(1152.0, 648.0))

	assert_object(bare.player).is_null()
	assert_float(_panel_of(bare).position.x).is_equal_approx(186.0, 0.001)


# --- The panel narrows to clear the pool panel (#1166) ----------------------------------


func test_the_panel_width_narrows_only_where_780_does_not_fit_beside_the_pool_panel() -> void:
	var cases := [
		[1152.0, 256.0, 780.0],
		[2640.0, 496.0, 780.0],
		[1036.0, 256.0, 780.0],
		[1035.0, 256.0, 763.0],
		[844.0, 256.0, 572.0],
		[64.0, 69.3, 780.0],
		[700.0, 256.0, 780.0],
		[844.0, 0.0, 780.0],
	]
	for row: Array in cases:
		(
			assert_float(BuildScreen.panel_width_for(row[0], row[1]))
			. override_failure_message("viewport %s, clear %s" % [row[0], row[1]])
			. is_equal_approx(row[2], 0.001)
		)


func test_at_844x390_nothing_on_the_pool_panel_is_under_the_build_panel() -> void:
	var viewport := Vector2(844.0, 390.0)
	var screen := await _beside_pool(viewport)
	var panel := _panel_of(screen)
	var rect := panel.get_global_rect()
	assert_vector(rect.size).is_equal(Vector2(572.0, 374.0))
	assert_bool(_enclosed(rect, viewport)).is_true()
	assert_bool(rect.intersects(_pool().panel_rect())).is_false()
	var numbers := StatusSupport.number_label_rects(_pool())
	assert_int(numbers.size()).is_equal(PoolReadout.POOLS.size())
	for number: Rect2 in numbers:
		assert_float(number.size.x).is_greater(0.0)
		(
			assert_bool(number.intersects(rect))
			. override_failure_message(
				"a pool number %s is under the build panel %s" % [number, rect]
			)
			. is_false()
		)
	var section := screen.attribute_section()
	var inside := Rect2(Vector2.ZERO, panel.size)
	assert_bool(inside.encloses(Rect2(section.position, section.size))).is_true()
	for button in _places(screen):
		assert_bool(rect.encloses(button.get_global_rect())).is_true()
	for control in _bar_controls(screen):
		(
			assert_bool(rect.encloses(control.get_global_rect()))
			. override_failure_message(control.name)
			. is_true()
		)
	assert_float(screen.skill_scroll().size.x).is_equal_approx(200.0, 0.001)
	var scroll_end := screen.skill_scroll().position.x + screen.skill_scroll().size.x
	assert_float(section.position.x - scroll_end).is_greater_equal(16.0)


## A 40 character name and a mana cost, granted before the screen opens (rows are built on open).
func _grant_long_costed_skill() -> void:
	var skill := (
		TestSupport
		. make_skill(
			{
				"id": "skill:long",
				"name": "The Tidewalker Who Steps Between Waves",
				"trigger": "dodge_then_strike",
			}
		)
	)
	skill["costs"] = {"mana": 12}
	SkillLedger.apply_grant(_player.actor_id, skill)


func test_the_rows_wrap_a_long_name_instead_of_clipping_it_when_narrow() -> void:
	_grant_long_costed_skill()
	var screen := await _beside_pool(Vector2(844.0, 390.0))
	var scroll := screen.skill_scroll()
	var usable := scroll.size.x - scroll.get_v_scroll_bar().get_combined_minimum_size().x
	var rows := screen.skill_rows()
	assert_int(rows.size()).is_equal(1)
	for row: Control in rows:
		(
			assert_float(row.get_combined_minimum_size().x)
			. override_failure_message(
				"a row needs %s of %s" % [row.get_combined_minimum_size().x, usable]
			)
			. is_less_equal(usable)
		)
	var name_label := rows[0].get_node("Head/Name") as Label
	assert_int(name_label.autowrap_mode).is_equal(TextServer.AUTOWRAP_WORD_SMART)
	assert_bool(name_label.clip_text).is_false()
	assert_str(name_label.text).is_equal("The Tidewalker Who Steps Between Waves")
	assert_object(rows[0].get_node_or_null("Head/Proficiency")).is_not_null()
	assert_object(rows[0].get_node_or_null("Effects")).is_not_null()
	var cost := rows[0].get_node("Cost") as Label
	assert_str(cost.text).is_equal("12 mana")
	assert_bool(cost.visible).is_true()
	assert_object(rows[0].get_node_or_null("Head/Cost")).is_null()
	assert_int(cost.get_index()).is_equal(1)


func test_a_costless_row_hides_its_cost_line_when_narrow() -> void:
	LedgerSupport.grant_many(self, _player.actor_id, 1)
	var screen := await _beside_pool(Vector2(844.0, 390.0))
	var cost := screen.skill_rows()[0].get_node("Cost") as Label
	assert_str(cost.text).is_empty()
	assert_bool(cost.visible).is_false()


func test_thirty_four_skills_still_overflow_the_narrow_scroll_bar() -> void:
	LedgerSupport.grant_many(self, _player.actor_id, 34)
	var screen := await _beside_pool(Vector2(844.0, 390.0))
	var bar := screen.skill_scroll().get_v_scroll_bar()
	assert_float(bar.max_value).is_greater(bar.page)


func test_a_refit_from_narrow_to_wide_rebuilds_the_rows_as_they_were() -> void:
	_grant_long_costed_skill()
	var screen := await _beside_pool(Vector2(844.0, 390.0))
	assert_object(screen.skill_rows()[0].get_node_or_null("Cost")).is_not_null()
	_pool()._fit_to(Vector2(1152.0, 648.0))
	screen._fit_to(Vector2(1152.0, 648.0))
	await get_tree().process_frame
	await get_tree().process_frame
	var head := screen.skill_rows()[0].get_node("Head") as HBoxContainer
	var order: Array[String] = []
	for child: Node in head.get_children():
		order.append(child.name)
	assert_array(order).is_equal(["Sigil", "Name", "Cost", "Proficiency"])
	assert_object(screen.skill_rows()[0].get_node_or_null("Cost")).is_null()
	assert_bool((head.get_node("Name") as Label).autowrap_mode == TextServer.AUTOWRAP_OFF).is_true()
	# And back to narrow.
	_pool()._fit_to(Vector2(844.0, 390.0))
	screen._fit_to(Vector2(844.0, 390.0))
	await get_tree().process_frame
	assert_object(screen.skill_rows()[0].get_node_or_null("Cost")).is_not_null()


func test_wide_rows_are_node_for_node_as_they_were() -> void:
	_grant_long_costed_skill()
	for viewport: Vector2 in [Vector2(1152.0, 648.0), Vector2(2640.0, 1080.0)]:
		var screen := await _beside_pool(viewport)
		var head := screen.skill_rows()[0].get_node("Head") as HBoxContainer
		var order: Array[String] = []
		for child: Node in head.get_children():
			order.append(child.name)
		assert_array(order).is_equal(["Sigil", "Name", "Cost", "Proficiency"])
		assert_vector(_panel_of(screen).size.floor()).is_equal(
			Vector2(780.0, _panel_of(screen).size.y)
		)


## The build screen keeps its column placement in the phone top row (#1192): it overlaps the right
## of the row while open, and the touch cluster is not drawn under it. Pinned so a later change is
## a visible diff.
func test_at_844x390_with_touch_controls_the_build_panel_keeps_its_column_placement() -> void:
	var viewport := Vector2(844.0, 390.0)
	StatusSupport.touch_rig(_player, _pool(), viewport, true)
	var screen := await _fitted(viewport)
	assert_bool(screen.visible).is_true()
	var panel := _panel_of(screen)
	assert_float(panel.position.x).is_equal_approx(256.0, 0.5)
	assert_float(panel.size.x).is_equal_approx(572.0, 0.5)
	assert_float(panel.size.y).is_equal_approx(374.0, 0.5)
	assert_bool(_pool().get_node("TopRow").visible).is_true()
	assert_float(_pool().panel_rect().size.x).is_equal_approx(828.0, 0.5)
