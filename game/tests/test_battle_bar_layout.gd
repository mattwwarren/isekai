extends GdUnitTestSuite

# #1169: the battle bar's line packer, as pure statics. No node and no live text: each case
# builds item dictionaries and reads the rects back.

const GAP_X := 8.0
const GAP_Y := 8.0
const FLOW_Y := 4.0
const TRAIL_GAP := 12.0


func _spec(avail: float) -> Dictionary:
	return {
		"avail": avail,
		"gap_x": GAP_X,
		"gap_y": GAP_Y,
		"flow_y": FLOW_Y,
		"trail_gap": TRAIL_GAP,
	}


func _button(w: float, extra := {}) -> Dictionary:
	var item := {"w": w, "h": 38.0}
	item.merge(extra)
	return item


func _trail(w: float, floor_w: float, extra := {}) -> Dictionary:
	var item := {"w": w, "h": 24.0, "trail": true, "floor": floor_w}
	item.merge(extra)
	return item


func test_natural_width_and_flow_lines() -> void:
	assert_float(BattleBarLayout.natural_width([], GAP_X)).is_equal(0.0)
	assert_float(BattleBarLayout.natural_width([100.0, 50.0], GAP_X)).is_equal(158.0)
	assert_int(BattleBarLayout.flow_lines([], GAP_X, 100.0)).is_equal(1)
	assert_int(BattleBarLayout.flow_lines([50.0, 50.0], GAP_X, 108.0)).is_equal(1)
	assert_int(BattleBarLayout.flow_lines([50.0, 50.0], GAP_X, 107.0)).is_equal(2)
	assert_int(BattleBarLayout.flow_lines([60.0, 60.0, 60.0], GAP_X, 130.0)).is_equal(2)
	assert_int(BattleBarLayout.flow_lines([60.0, 60.0, 60.0], GAP_X, 60.0)).is_equal(3)


func test_single_line_width_counts_buttons_gaps_and_floors_only() -> void:
	var items := [_button(100.0), _button(50.0), _trail(71.0, 80.0), _trail(300.0, 472.0)]
	var spec := _spec(2000.0)
	# buttons 158, then preview gap 12 + floor 80, then status gap 12 + floor 472.
	assert_float(BattleBarLayout.single_line_width(items, spec)).is_equal(
		158.0 + 12.0 + 80.0 + 12.0 + 472.0
	)


func test_a_hidden_preview_contributes_nothing() -> void:
	var items := [_button(100.0), _trail(71.0, 80.0, {"hidden": true}), _trail(0.0, 472.0)]
	var spec := _spec(2000.0)
	assert_float(BattleBarLayout.single_line_width(items, spec)).is_equal(100.0 + 12.0 + 472.0)


func test_no_visible_button_means_the_first_trail_has_no_leading_gap() -> void:
	var items := [_trail(71.0, 80.0), _trail(0.0, 472.0)]
	assert_float(BattleBarLayout.single_line_width(items, _spec(2000.0))).is_equal(
		80.0 + 12.0 + 472.0
	)


func test_flip_is_exact_at_the_single_line_width() -> void:
	var items := [_button(100.0), _trail(71.0, 80.0), _trail(0.0, 472.0)]
	var width := BattleBarLayout.single_line_width(items, _spec(0.0))
	var at_width := BattleBarLayout.pack(items, _spec(width))
	assert_bool(at_width["single_line"]).is_true()
	var below := BattleBarLayout.pack(items, _spec(width - 0.5))
	assert_bool(below["single_line"]).is_false()


func test_single_line_puts_trail_items_after_the_last_button() -> void:
	var items := [_button(100.0), _button(50.0), _trail(71.0, 80.0), _trail(0.0, 472.0)]
	var out := BattleBarLayout.pack(items, _spec(2000.0))
	var rects: Array = out["rects"]
	assert_bool(out["single_line"]).is_true()
	assert_float((rects[1] as Rect2).end.x).is_equal(158.0)
	assert_float((rects[2] as Rect2).position.x).is_equal(170.0)
	assert_float((rects[3] as Rect2).position.x).is_equal(170.0 + 71.0 + 12.0)


func test_status_width_is_never_an_input() -> void:
	var sizes: Array[Vector2] = []
	var singles: Array[bool] = []
	var button_rects: Array[Rect2] = []
	for status_w in [0.0, 100.0, 5000.0]:
		var items := [_button(100.0), _button(50.0), _trail(71.0, 80.0), _trail(status_w, 472.0)]
		var out := BattleBarLayout.pack(items, _spec(900.0))
		sizes.append(out["size"])
		singles.append(out["single_line"])
		button_rects.append((out["rects"] as Array)[1])
	assert_bool(singles[0] == singles[1] and singles[1] == singles[2]).is_true()
	assert_bool(sizes[0].is_equal_approx(sizes[1]) and sizes[1].is_equal_approx(sizes[2])).is_true()
	assert_bool(button_rects[0] == button_rects[1] and button_rects[1] == button_rects[2]).is_true()


func test_a_long_preview_shrinks_the_status_slot_and_never_moves_a_button() -> void:
	var short := BattleBarLayout.pack(
		[_button(100.0), _button(100.0), _trail(71.0, 80.0), _trail(0.0, 200.0)], _spec(600.0)
	)
	var long := BattleBarLayout.pack(
		[_button(100.0), _button(100.0), _trail(400.0, 80.0), _trail(0.0, 200.0)], _spec(600.0)
	)
	assert_bool(short["single_line"] == long["single_line"]).is_true()
	assert_float((long["rects"] as Array)[1].position.x).is_equal(
		(short["rects"] as Array)[1].position.x
	)
	var status_slot: Rect2 = (long["rects"] as Array)[3]
	assert_float(status_slot.size.x).is_equal(maxf(600.0 - status_slot.position.x, 0.0))


func test_trail_slot_at_the_line_end_is_empty_but_keeps_its_height() -> void:
	var items := [_button(100.0), _trail(900.0, 80.0), _trail(0.0, 0.0)]
	var out := BattleBarLayout.pack(items, _spec(300.0))
	var status: Rect2 = (out["rects"] as Array)[2]
	assert_bool(out["single_line"]).is_true()
	assert_float(status.size.x).is_equal(0.0)
	assert_float(status.position.x).is_equal(300.0)
	assert_float(status.size.y).is_equal(24.0)


func test_two_line_arrangement_seals_hold_and_text_on_line_one() -> void:
	var items := [
		_button(100.0),
		_button(110.0, {"lead": true}),
		_button(200.0),
		_trail(71.0, 80.0),
		_trail(0.0, 472.0),
	]
	var out := BattleBarLayout.pack(items, _spec(400.0))
	var rects: Array = out["rects"]
	assert_bool(out["single_line"]).is_false()
	# Hold leads line 1 at x 0; the preview and status follow on it.
	assert_float((rects[1] as Rect2).position.x).is_equal(0.0)
	assert_float((rects[3] as Rect2).position.x).is_equal(110.0 + 12.0)
	assert_float((rects[3] as Rect2).position.y).is_equal((rects[1] as Rect2).position.y + 7.0)
	# The verbs take line 2 from the left edge, and the infused button joins them if it fits.
	assert_float((rects[0] as Rect2).position.x).is_equal(0.0)
	assert_float((rects[0] as Rect2).position.y).is_greater((rects[1] as Rect2).position.y)
	assert_float((rects[2] as Rect2).position.y).is_equal((rects[0] as Rect2).position.y)


func test_an_oversize_button_is_clamped_alone_and_wraps_internally() -> void:
	var widths := [60.0, 60.0, 60.0]
	var items := [_button(500.0, {"widths": widths})]
	var out := BattleBarLayout.pack(items, _spec(130.0))
	var rect: Rect2 = (out["rects"] as Array)[0]
	var lines := BattleBarLayout.flow_lines(widths, GAP_X, 130.0)
	assert_bool((out["clamped"] as Array)[0]).is_true()
	assert_int((out["lines"] as Array)[0]).is_equal(lines)
	assert_float(rect.size.x).is_equal(130.0)
	assert_float(rect.size.y).is_equal(float(lines) * 38.0 + float(lines - 1) * FLOW_Y)


func test_trail_items_report_one_line_and_never_clamp() -> void:
	var items := [_button(100.0), _trail(900.0, 80.0), _trail(0.0, 300.0)]
	var out := BattleBarLayout.pack(items, _spec(300.0))
	assert_int((out["lines"] as Array)[1]).is_equal(1)
	assert_bool((out["clamped"] as Array)[1]).is_false()
	assert_int((out["lines"] as Array)[2]).is_equal(1)
	assert_bool((out["clamped"] as Array)[2]).is_false()


func test_hidden_items_take_no_rect_no_lines_and_no_gap() -> void:
	var items := [_button(100.0), _button(200.0, {"hidden": true}), _button(50.0)]
	var out := BattleBarLayout.pack(items, _spec(2000.0))
	var rects: Array = out["rects"]
	assert_bool((rects[1] as Rect2) == Rect2()).is_true()
	assert_int((out["lines"] as Array)[1]).is_equal(0)
	assert_float((rects[2] as Rect2).position.x).is_equal(108.0)


func test_next_fit_starts_a_new_line_when_an_item_does_not_fit() -> void:
	var items := [_button(100.0), _button(100.0), _button(100.0)]
	var out := BattleBarLayout.pack(items, _spec(210.0))
	var rects: Array = out["rects"]
	assert_bool(out["single_line"]).is_false()
	assert_float((rects[1] as Rect2).position.y).is_equal(0.0)
	assert_float((rects[2] as Rect2).position.y).is_equal(38.0 + GAP_Y)
	assert_float((rects[2] as Rect2).position.x).is_equal(0.0)


func test_no_visible_lead_puts_trail_items_alone_on_line_one() -> void:
	var items := [_trail(71.0, 80.0), _trail(0.0, 472.0), _button(100.0)]
	var out := BattleBarLayout.pack(items, _spec(200.0))
	var rects: Array = out["rects"]
	assert_bool(out["single_line"]).is_false()
	assert_float((rects[0] as Rect2).position.x).is_equal(0.0)
	assert_float((rects[2] as Rect2).position.y).is_greater(0.0)


func test_empty_items_give_an_empty_bar() -> void:
	var out := BattleBarLayout.pack([], _spec(300.0))
	assert_vector(out["size"]).is_equal(Vector2.ZERO)
	assert_int((out["rects"] as Array).size()).is_equal(0)
