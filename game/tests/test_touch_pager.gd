extends GdUnitTestSuite

# #1194: the paging state and the swipe-or-tap gesture holder behind a phone's bottom row
# (`TouchPager`). Pure: no node, no `Input`, no `TouchControls`. The page tables are written from
# the
# arithmetic (a list chunked by four, a payer list after it), not read back from the code.

const A := TouchPager.KIND_ACTION
const P := TouchPager.KIND_PAYER
const K := TouchPager.KIND_KEEP
const START := Vector2(100.0, 200.0)


func _page(kind: String, first: int, count: int) -> Dictionary:
	return {"kind": kind, "first": first, "count": count}


func _pager(action_count := 12, payer_count := 0, key := "explore") -> TouchPager:
	var pager := TouchPager.new()
	pager.sync(TouchPager.pages(action_count, payer_count), key)
	return pager


func _tap_hit() -> Dictionary:
	return TouchPager.make_hit(A, "strike", TouchPager.ROW_ACTION)


# --- The tables ------------------------------------------------------------------


func test_the_page_size_is_the_grid_s_column_count() -> void:
	assert_int(TouchPager.PAGE_SIZE).is_equal(TouchControls.BUTTON_COLUMNS)
	assert_int(TouchPager.PAGE_SIZE).is_equal(4)


func test_exploring_twelve_actions_are_three_pages() -> void:
	assert_array(TouchPager.pages(12, 0)).is_equal([_page(A, 0, 4), _page(A, 4, 4), _page(A, 8, 4)])


func test_a_fight_s_six_actions_are_a_page_of_four_and_a_page_of_two() -> void:
	assert_array(TouchPager.pages(6, 0)).is_equal([_page(A, 0, 4), _page(A, 4, 2)])


func test_eight_actions_are_two_full_pages() -> void:
	assert_array(TouchPager.pages(8, 0)).is_equal([_page(A, 0, 4), _page(A, 4, 4)])


func test_a_synthetic_nine_actions_are_three_pages() -> void:
	assert_array(TouchPager.pages(9, 0)).is_equal([_page(A, 0, 4), _page(A, 4, 4), _page(A, 8, 1)])


func test_downed_options_then_payers_make_the_trailing_pages() -> void:
	assert_array(TouchPager.pages(5, 3)).is_equal([_page(A, 0, 4), _page(A, 4, 1), _page(P, 0, 3)])
	assert_array(TouchPager.pages(5, 6)).is_equal(
		[_page(A, 0, 4), _page(A, 4, 1), _page(P, 0, 4), _page(P, 4, 2)]
	)


func test_downed_options_then_keep_then_payers_make_the_trailing_pages() -> void:
	assert_array(TouchPager.pages(5, 3, 4)).is_equal(
		[_page(A, 0, 4), _page(A, 4, 1), _page(K, 0, 4), _page(P, 0, 3)]
	)
	(
		assert_array(TouchPager.pages(5, 14, 12))
		. is_equal(
			[
				_page(A, 0, 4),
				_page(A, 4, 1),
				_page(K, 0, 4),
				_page(K, 4, 4),
				_page(K, 8, 4),
				_page(P, 0, 4),
				_page(P, 4, 4),
				_page(P, 8, 4),
				_page(P, 12, 2),
			]
		)
	)
	assert_array(TouchPager.pages(5, 3)).is_equal([_page(A, 0, 4), _page(A, 4, 1), _page(P, 0, 3)])
	assert_array(TouchPager.pages(12, 0)).is_equal([_page(A, 0, 4), _page(A, 4, 4), _page(A, 8, 4)])
	assert_array(TouchPager.pages(6, 0, 0)).is_equal(TouchPager.pages(6, 0))


func test_entries_shown_returns_only_the_current_keep_pages_slice() -> void:
	var entries: Array[Dictionary] = []
	for index: int in 6:
		entries.append({"kind": "skill", "skill_id": "skill:%d" % index})
	var pager := TouchPager.new()
	pager.sync(TouchPager.pages(5, 3, 6), "downed")
	assert_int(pager.count()).is_equal(5)
	assert_array(pager.entries_shown(K, entries)).is_empty()
	pager.go(1)
	assert_array(pager.entries_shown(K, entries)).is_empty()
	pager.go(1)
	assert_array(pager.entries_shown(K, entries)).is_equal(entries.slice(0, 4))
	assert_int(pager.slot(K, 3)).is_equal(3)
	assert_int(pager.slot(K, 4)).is_equal(-1)
	pager.go(1)
	assert_array(pager.entries_shown(K, entries)).is_equal(entries.slice(4, 6))
	assert_int(pager.slot(K, 5)).is_equal(1)
	assert_int(pager.slot(K, 0)).is_equal(-1)
	assert_int(pager.slot(P, 0)).is_equal(-1)
	pager.go(1)
	assert_array(pager.entries_shown(K, entries)).is_empty()
	pager.go(-1)
	pager.sync(TouchPager.pages(5, 3, 6), "downed", true)
	assert_array(pager.entries_shown(K, entries)).is_empty()
	assert_int(pager.slot(K, 5)).is_equal(-1)


func test_chunks_edges() -> void:
	assert_array(TouchPager.chunks(A, 0, 4)).is_empty()
	assert_array(TouchPager.chunks(A, -3, 4)).is_empty()
	assert_array(TouchPager.chunks(A, 3, 0)).is_equal(
		[_page(A, 0, 1), _page(A, 1, 1), _page(A, 2, 1)]
	)
	assert_array(TouchPager.chunks(TouchPager.KIND_KEEP, 5, 2)).is_equal(
		[
			_page(TouchPager.KIND_KEEP, 0, 2),
			_page(TouchPager.KIND_KEEP, 2, 2),
			_page(TouchPager.KIND_KEEP, 4, 1)
		]
	)


func test_make_hit_carries_a_row_only_when_given() -> void:
	assert_dict(TouchPager.make_hit(A, "strike")).is_equal({"kind": "action", "value": "strike"})
	assert_dict(TouchPager.make_hit(A, "strike", TouchPager.ROW_ACTION)).is_equal(
		{"kind": "action", "value": "strike", "row": "action"}
	)
	assert_dict(TouchPager.make_hit(TouchPager.KIND_PAGER)).is_equal(
		{"kind": "pager", "value": null}
	)


# --- sync, shown, slot, go ---------------------------------------------------------


func test_sync_clamps_the_page_and_resets_on_a_new_state_key() -> void:
	var pager := _pager(12, 0)
	pager.go(1)
	pager.go(1)
	assert_int(pager.page()).is_equal(2)
	pager.sync(TouchPager.pages(6, 0), "explore")
	assert_int(pager.page()).is_equal(1)
	pager.sync(TouchPager.pages(6, 0), "fight")
	assert_int(pager.page()).is_equal(0)


func test_count_is_at_least_one_and_the_overlay_is_stored() -> void:
	var pager := TouchPager.new()
	assert_int(pager.count()).is_equal(1)
	assert_bool(pager.visible()).is_false()
	pager.sync([], "explore", true)
	assert_bool(pager.overlay()).is_true()
	assert_bool(pager.visible()).is_true()
	assert_int(pager.count()).is_equal(1)
	pager.sync(TouchPager.pages(12, 0), "explore")
	assert_int(pager.count()).is_equal(3)
	assert_bool(pager.overlay()).is_false()
	assert_bool(pager.visible()).is_true()
	pager.sync(TouchPager.pages(3, 0), "explore")
	assert_bool(pager.visible()).is_false()


func test_shown_slices_the_current_action_page() -> void:
	var pager := _pager(6, 0, "fight")
	var actions: Array[String] = ["a", "b", "c", "d", "e", "f"]
	assert_array(pager.shown(actions)).is_equal(["a", "b", "c", "d"])
	pager.go(1)
	assert_array(pager.shown(actions)).is_equal(["e", "f"])
	assert_dict(pager.current()).is_equal(_page(A, 4, 2))


func test_shown_is_empty_on_a_payer_page_and_under_the_overlay() -> void:
	var pager := _pager(5, 3, "downed")
	var actions: Array[String] = ["a", "b", "c", "d", "e"]
	pager.go(1)
	pager.go(1)
	assert_array(pager.shown(actions)).is_empty()
	pager.sync(TouchPager.pages(5, 3), "downed", true)
	pager.go(-1, true)
	assert_array(pager.shown(actions)).is_empty()


func test_slot_maps_an_in_page_index_and_rejects_the_rest() -> void:
	var pager := _pager(5, 6, "downed")
	assert_int(pager.slot(A, 2)).is_equal(2)
	assert_int(pager.slot(A, 4)).is_equal(-1)
	assert_int(pager.slot(P, 0)).is_equal(-1)
	pager.go(1)
	assert_int(pager.slot(A, 4)).is_equal(0)
	pager.go(1)
	pager.go(1)
	assert_int(pager.slot(P, 5)).is_equal(1)
	assert_int(pager.slot(P, 3)).is_equal(-1)
	assert_int(pager.slot(A, 0)).is_equal(-1)
	pager.sync(TouchPager.pages(5, 6), "downed", true)
	assert_int(pager.slot(P, 5)).is_equal(-1)


func test_go_clamps_wraps_and_is_a_no_op_under_the_overlay() -> void:
	var pager := _pager(12, 0)
	pager.go(-1)
	assert_int(pager.page()).is_equal(0)
	pager.go(5)
	assert_int(pager.page()).is_equal(2)
	pager.go(1, true)
	assert_int(pager.page()).is_equal(0)
	pager.go(-1, true)
	assert_int(pager.page()).is_equal(2)
	pager.sync(TouchPager.pages(12, 0), "explore", true)
	pager.go(-1)
	pager.go(1, true)
	assert_int(pager.page()).is_equal(2)


# --- The gesture machine --------------------------------------------------------


func test_a_short_tap_returns_the_hit_with_its_start_and_registers_a_replay() -> void:
	var pager := _pager()
	pager.begin(3, START, _tap_hit())
	assert_bool(pager.owns(3)).is_true()
	assert_bool(pager.drag(3, START + Vector2(7.0, 0.0))).is_true()
	var tap := pager.end(3)
	assert_str(tap["kind"]).is_equal(A)
	assert_str(tap["value"]).is_equal("strike")
	assert_vector(tap["at"]).is_equal(START)
	assert_int(tap["replay"]).is_equal(TouchPager.REPLAY_BASE - 3)
	assert_int(tap["replay"]).is_equal(-5)
	assert_bool(pager.owns(3)).is_false()
	assert_int(pager.page()).is_equal(0)


func test_a_horizontal_drag_of_a_swipe_pages_and_is_not_a_tap() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	assert_bool(pager.drag(1, START + Vector2(-24.0, 2.0))).is_true()
	assert_int(pager.page()).is_equal(1)
	assert_dict(pager.end(1)).is_empty()
	assert_array(pager.step()).is_empty()


func test_a_drag_just_under_the_swipe_distance_pages_nothing() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(-23.0, 0.0))
	assert_int(pager.page()).is_equal(0)
	assert_dict(pager.end(1)).is_empty()


func test_a_vertical_dominant_drag_is_dead_and_does_not_page() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	assert_bool(pager.drag(1, START + Vector2(10.0, 40.0))).is_true()
	assert_int(pager.page()).is_equal(0)
	assert_dict(pager.end(1)).is_empty()


func test_a_drag_past_the_swipe_distance_that_is_more_vertical_than_horizontal_is_no_swipe(
) -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(-30.0, 60.0))
	assert_int(pager.page()).is_equal(0)
	assert_dict(pager.end(1)).is_empty()


func test_left_is_next_right_is_previous_clamped_and_one_page_per_gesture() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(-30.0, 0.0))
	pager.drag(1, START + Vector2(-90.0, 0.0))
	pager.drag(1, START + Vector2(-200.0, 0.0))
	assert_int(pager.page()).is_equal(1)
	pager.end(1)
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(40.0, 0.0))
	assert_int(pager.page()).is_equal(0)
	pager.end(1)
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(40.0, 0.0))
	assert_int(pager.page()).is_equal(0)
	pager.end(1)
	for _gesture: int in 4:
		pager.begin(1, START, _tap_hit())
		pager.drag(1, START + Vector2(-40.0, 0.0))
		pager.end(1)
	assert_int(pager.page()).is_equal(2)


func test_a_swipe_under_the_overlay_pages_nothing() -> void:
	var pager := TouchPager.new()
	pager.sync(TouchPager.pages(12, 0), "explore", true)
	pager.begin(1, START, _tap_hit())
	assert_bool(pager.drag(1, START + Vector2(-60.0, 0.0))).is_true()
	assert_int(pager.page()).is_equal(0)
	assert_dict(pager.end(1)).is_empty()


func test_a_drag_of_an_unowned_touch_is_not_consumed() -> void:
	var pager := _pager()
	assert_bool(pager.drag(9, START)).is_false()
	assert_dict(pager.end(9)).is_empty()


func test_a_pager_tap_carries_no_replay() -> void:
	var pager := _pager()
	pager.begin(2, START, TouchPager.make_hit(TouchPager.KIND_PAGER, null, TouchPager.ROW_ACTION))
	var tap := pager.end(2)
	assert_str(tap["kind"]).is_equal(TouchPager.KIND_PAGER)
	assert_bool(tap.has("replay")).is_false()
	assert_array(pager.step()).is_empty()


func test_a_release_on_no_circle_returns_nothing() -> void:
	var pager := _pager()
	pager.begin(2, START, TouchPager.make_hit(TouchPager.KIND_NONE, null, TouchPager.ROW_ACTION))
	assert_dict(pager.end(2)).is_empty()


func test_two_touches_are_independent() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.begin(2, START + Vector2(300.0, 0.0), _tap_hit())
	pager.drag(1, START + Vector2(-40.0, 0.0))
	assert_dict(pager.end(1)).is_empty()
	var tap := pager.end(2)
	assert_vector(tap["at"]).is_equal(START + Vector2(300.0, 0.0))


func test_begin_over_a_stale_hold_overwrites_it() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.drag(1, START + Vector2(-40.0, 0.0))
	pager.begin(1, START + Vector2(5.0, 5.0), _tap_hit())
	var tap := pager.end(1)
	assert_vector(tap["at"]).is_equal(START + Vector2(5.0, 5.0))


func test_cancel_and_reset_clear_the_holds() -> void:
	var pager := _pager()
	pager.begin(1, START, _tap_hit())
	pager.begin(2, START, _tap_hit())
	pager.cancel(1)
	assert_bool(pager.owns(1)).is_false()
	assert_bool(pager.owns(2)).is_true()
	pager.go(1)
	pager.reset()
	assert_bool(pager.owns(2)).is_false()
	assert_int(pager.page()).is_equal(0)


func test_step_releases_the_replayed_touch_on_the_second_call_only() -> void:
	var pager := _pager()
	pager.begin(4, START, _tap_hit())
	var tap := pager.end(4)
	var synthetic: int = tap["replay"]
	assert_array(pager.step()).is_empty()
	assert_array(pager.step()).is_equal([synthetic])
	assert_array(pager.step()).is_empty()
	assert_array(pager.step()).is_empty()


func test_reset_forgets_a_pending_replay() -> void:
	var pager := _pager()
	pager.begin(4, START, _tap_hit())
	pager.end(4)
	pager.reset()
	assert_array(pager.step()).is_empty()
	assert_array(pager.step()).is_empty()
