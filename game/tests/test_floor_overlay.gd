extends GdUnitTestSuite

## The floor overlay at visit reach (RFC 0012 B8 / D-OVERLAY (proposal)): one
## sparse, authority-owned layer of `(type, intensity, expires_at_tick)` cells
## over a floor, with the floor's `ambient` as a baseline under every cell. This
## suite is the offline half: an arena with no peer, so it is its own authority.
## Expiry is read lazily against the run clock (D-CLOCK), so the cases here move
## `current_tick` by hand rather than wait. The replicated half is
## `test_networking_overlay.gd`.

const HEAT := {"damage_type": "heat", "intensity": 40}
const OVERLAY_SOURCE := "res://floors/floor_overlay.gd"
## What the overlay must never touch: it emits no Event, draws from no seeded
## stream and reads no wall clock, so a floor built with or without one replays
## the same (D-WALL).
const FORBIDDEN := ["EventSink", "rng_for", "RandomNumberGenerator", "randi", "randf", "Time."]
## A cell well clear of the floor's origin, so a case can tell it from the
## baseline beside it.
const CELL := Vector2i(2, 3)

var _arena: Arena
var _overlay: FloorOverlay


func before_test() -> void:
	EventSink.clear()
	_arena = _make_arena()
	_overlay = _arena.floor_overlay


func after_test() -> void:
	# Every rebuild queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_floor_with_ambient_seeds_the_baseline_everywhere() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))

	for at: Vector2 in [Vector2.ZERO, Vector2(5000.0, -3000.0), Vector2(-17.0, 900.0)]:
		assert_that(_overlay.terrain_at(at)).is_equal("heat")
		assert_int(_overlay.intensity_at(at)).is_equal(40)
		assert_dict(_overlay.cell_at(at)).is_equal(HEAT)
	assert_int(_overlay.stored_count()).is_equal(0)


func test_an_absent_empty_or_malformed_ambient_is_inert() -> void:
	var malformed: Array = [
		null,
		{},
		"heat",
		{"damage_type": "heat"},
		{"intensity": 40},
		{"damage_type": "", "intensity": 40},
		{"damage_type": "heat", "intensity": 0},
		{"damage_type": 7, "intensity": 40},
		{"damage_type": "heat", "intensity": "40"},
	]
	for ambient: Variant in malformed:
		_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
		_arena.build_floor(TestSupport.overlay_floor_doc(ambient))
		var case := "ambient %s" % str(ambient)
		assert_dict(_overlay.cell_at(Vector2.ZERO)).override_failure_message(case).is_empty()
		assert_that(_overlay.terrain_at(Vector2.ZERO)).override_failure_message(case).is_null()
		assert_int(_overlay.intensity_at(Vector2.ZERO)).override_failure_message(case).is_equal(0)


func test_a_stored_cell_overrides_the_baseline_and_an_expired_one_falls_back() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	var inside := TestSupport.cell_center(CELL)

	assert_int(_overlay.write_cells([CELL], "chill", 10, 5)).is_equal(1)

	assert_dict(_overlay.cell_at(inside)).is_equal({"damage_type": "chill", "intensity": 10})
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL + Vector2i.RIGHT))).is_equal(
		"heat"
	)
	TestSupport.set_tick(_arena, 5)
	assert_dict(_overlay.cell_at(inside)).is_equal(HEAT)


func test_expiry_is_read_lazily_against_the_run_clock() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc({}))
	var lasting := CELL + Vector2i.DOWN
	_overlay.write_cells([CELL], "shock", 20, 10)
	_overlay.write_cells([lasting], "chill", 30, FloorOverlay.NO_EXPIRY)

	TestSupport.set_tick(_arena, 9)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("shock")
	# Physics frames with the tick held change nothing: there is no sweep.
	await _advance_frames(3)
	assert_int(_arena.turn_controller.current_tick).is_equal(9)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("shock")

	# `now >= expires_at_tick` is expired, as `FloorState.is_respawn_due` reads it.
	TestSupport.set_tick(_arena, 10)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_null()
	assert_int(_overlay.intensity_at(TestSupport.cell_center(CELL))).is_equal(0)
	TestSupport.set_tick(_arena, 1_000_000)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(lasting))).is_equal("chill")
	# Expiry itself stores nothing; the next write is what prunes.
	assert_int(_overlay.stored_count()).is_equal(2)
	_overlay.write_cells([lasting], "chill", 30, FloorOverlay.NO_EXPIRY)
	assert_int(_overlay.stored_count()).is_equal(1)


func test_write_cells_counts_distinct_cells_and_the_last_write_wins() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc({}))
	var other := CELL + Vector2i.ONE

	assert_int(_overlay.write_cells([CELL, CELL, other], "heat", 10, -1)).is_equal(2)
	assert_int(_overlay.write_cells([CELL], "chill", 20, -1)).is_equal(1)

	assert_dict(_overlay.cell_at(TestSupport.cell_center(CELL))).is_equal(
		{"damage_type": "chill", "intensity": 20}
	)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(other))).is_equal("heat")
	assert_int(_overlay.stored_count()).is_equal(2)


func test_an_empty_type_a_zero_intensity_or_a_born_expired_cell_writes_nothing() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc({}))
	TestSupport.set_tick(_arena, 5)

	assert_int(_overlay.write_cells([CELL], "", 10, -1)).is_equal(0)
	assert_int(_overlay.write_cells([CELL], "heat", 0, -1)).is_equal(0)
	assert_int(_overlay.write_cells([CELL], "heat", 10, 5)).is_equal(0)
	assert_int(_overlay.write_cells([CELL], "heat", 10, 3)).is_equal(0)
	assert_int(_overlay.write_cells([], "heat", 10, -1)).is_equal(0)

	assert_int(_overlay.stored_count()).is_equal(0)
	assert_dict(_overlay.cell_at(TestSupport.cell_center(CELL))).is_empty()


func test_the_cell_cap_caps_rather_than_refuses() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc({}))

	assert_int(_overlay.write_cells(_cells(2100), "heat", 10, -1)).is_equal(FloorOverlay.MAX_CELLS)
	assert_int(_overlay.stored_count()).is_equal(FloorOverlay.MAX_CELLS)
	assert_int(_overlay.write_cells([Vector2i(-1, -1)], "heat", 10, -1)).is_equal(0)
	# An overwrite of a cell already stored is accepted at the cap.
	assert_int(_overlay.write_cells([Vector2i(0, 0)], "chill", 30, -1)).is_equal(1)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(Vector2i(0, 0)))).is_equal("chill")


func test_expired_cells_are_pruned_before_the_cap_is_counted() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc({}))
	_overlay.write_cells(_cells(FloorOverlay.MAX_CELLS), "heat", 10, 10)
	assert_int(_overlay.write_cells([Vector2i(-1, -1)], "heat", 10, -1)).is_equal(0)

	TestSupport.set_tick(_arena, 10)

	assert_int(_overlay.write_cells([Vector2i(-1, -1)], "heat", 10, -1)).is_equal(1)
	assert_int(_overlay.stored_count()).is_equal(1)


func test_dark_and_light_are_stored_verbatim() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))

	_overlay.write_cells([CELL], "dark", 50, -1)
	_overlay.write_cells([CELL + Vector2i.RIGHT], "light", 60, -1)

	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("dark")
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL + Vector2i.RIGHT))).is_equal(
		"light"
	)
	assert_int(_overlay.intensity_at(TestSupport.cell_center(CELL + Vector2i.RIGHT))).is_equal(60)


func test_cell_of_floors_to_the_tile_lattice() -> void:
	assert_that(FloorOverlay.cell_of(Vector2(-0.1, -0.1))).is_equal(Vector2i(-1, -1))
	assert_that(FloorOverlay.cell_of(Vector2(31.99, 32.0))).is_equal(Vector2i(0, 1))
	assert_that(FloorOverlay.cell_of(Vector2.ZERO)).is_equal(Vector2i.ZERO)


func test_clear_wipes_the_baseline_and_every_cell() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	_overlay.write_cells([CELL], "chill", 10, -1)

	_overlay.clear()

	assert_int(_overlay.stored_count()).is_equal(0)
	assert_dict(_overlay.cell_at(TestSupport.cell_center(CELL))).is_empty()
	assert_dict(_overlay.cell_at(Vector2.ZERO)).is_empty()
	assert_dict(_overlay.snapshot()).is_equal({"baseline": {}, "cells": []})


func test_every_build_clears_and_reseeds_and_a_refresh_does_not() -> void:
	var doc := TestSupport.overlay_floor_doc(HEAT)
	_arena.build_floor(doc)
	_overlay.write_cells([CELL], "chill", 10, -1)

	_arena.apply_refresh(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("chill")
	assert_that(_overlay.terrain_at(Vector2.ZERO)).is_equal("heat")

	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	assert_int(_overlay.stored_count()).is_equal(0)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("heat")

	_overlay.write_cells([CELL], "chill", 10, -1)
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 1))
	assert_int(_overlay.stored_count()).is_equal(0)
	assert_dict(_overlay.cell_at(TestSupport.cell_center(CELL))).is_empty()
	assert_dict(_overlay.cell_at(Vector2.ZERO)).is_empty()


## D-FLOOR: the overlay reads the document and never edits it, and the baseline
## is its own copy rather than a reference into the document.
func test_the_floor_document_is_untouched_and_the_baseline_is_a_copy() -> void:
	var doc := TestSupport.overlay_floor_doc(HEAT.duplicate())
	var before := doc.duplicate(true)

	_arena.build_floor(doc)
	_overlay.write_cells([CELL], "chill", 10, -1)

	assert_dict(_arena.floor_state.floor_doc).is_equal(before)
	var ambient: Dictionary = doc["ambient"]
	ambient["damage_type"] = "shock"
	ambient["intensity"] = 99
	assert_that(_overlay.terrain_at(Vector2.ZERO)).is_equal("heat")
	assert_int(_overlay.intensity_at(Vector2.ZERO)).is_equal(40)


func test_snapshot_lists_live_cells_sorted_by_x_then_y() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	_overlay.write_cells([Vector2i(3, 1)], "heat", 10, -1)
	_overlay.write_cells([Vector2i(1, 5), Vector2i(1, 2)], "chill", 20, 50)
	_overlay.write_cells([Vector2i(0, 0)], "shock", 30, 4)
	TestSupport.set_tick(_arena, 4)

	(
		assert_dict(_overlay.snapshot())
		. is_equal(
			{
				"baseline": HEAT,
				"cells": [[1, 2, "chill", 20, 50], [1, 5, "chill", 20, 50], [3, 1, "heat", 10, -1]],
			}
		)
	)


func test_apply_snapshot_replaces_wholesale_and_drops_malformed_rows() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	_overlay.write_cells([CELL], "chill", 10, -1)
	var payload := {
		"baseline": {"damage_type": "light", "intensity": 7},
		"cells": [[4, 4, "dark", 9, -1], [5, 5, "", 9, -1], [6], "row", [7, 7, "heat", 0, -1]],
	}

	assert_bool(_overlay.apply_snapshot(0, payload)).is_true()

	assert_dict(_overlay.snapshot()).is_equal(
		{"baseline": {"damage_type": "light", "intensity": 7}, "cells": [[4, 4, "dark", 9, -1]]}
	)
	assert_that(_overlay.terrain_at(TestSupport.cell_center(CELL))).is_equal("light")


func test_a_snapshot_for_another_floor_changes_nothing() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	_overlay.write_cells([CELL], "chill", 10, -1)
	var before := _overlay.snapshot()

	var applied := _overlay.apply_snapshot(
		3, {"baseline": {"damage_type": "dark", "intensity": 1}, "cells": []}
	)

	assert_bool(applied).is_false()
	assert_dict(_overlay.snapshot()).is_equal(before)


## The broadcast a live cast sends once per resolution (RFC 0012 B9, an RFC 0012
## proposal) needs a real peer: offline it sends nothing and changes nothing.
func test_sync_to_all_peers_offline_is_a_no_op() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(HEAT))
	_overlay.write_cells([CELL], "chill", 10, -1)
	var before := _overlay.snapshot()

	_overlay.sync_to_all_peers()

	assert_dict(_overlay.snapshot()).is_equal(before)
	assert_int(_overlay.stored_count()).is_equal(1)


## R7: building the same floor with no `ambient`, and on an arena with no
## overlay node at all, leaves the same Events on the same tick. The Event id
## embeds the wall clock and is not replay-stable, so it is dropped before the
## comparison; everything else must match. A heat `ambient` is a hazard since
## RFC 0012 B10 and wears the player's `ctx.hp_pct` down, so it is no longer an
## equal replay; `test_hazard_tick.gd` compares it instead.
func test_the_overlay_does_not_change_what_a_floor_replays() -> void:
	var plain := _replay(TestSupport.overlay_floor_doc(null), false)
	var bare := _replay(TestSupport.overlay_floor_doc(null), true)

	assert_array(plain["events"]).is_not_empty()
	assert_int(int(plain["tick"])).is_greater(0)
	assert_array(bare["events"]).is_equal(plain["events"])
	assert_int(int(bare["tick"])).is_equal(int(plain["tick"]))


## The structural half of R7: `rng_for` is stateless, so the only proof it is
## never drawn from here is that the source never names it.
func test_the_overlay_source_names_no_event_stream_or_clock() -> void:
	var text := FileAccess.get_file_as_string(OVERLAY_SOURCE)
	assert_str(text).is_not_empty()
	for token: String in FORBIDDEN:
		assert_bool(text.contains(token)).override_failure_message(token).is_false()


## An arena of its own for the replay comparison, a player in it, the floor built,
## and three observes spent against the floor's first hostile.
func _replay(doc: Dictionary, without_overlay: bool) -> Dictionary:
	EventSink.clear()
	var arena := _make_arena()
	if without_overlay:
		arena.get_node("FloorOverlay").free()
	TestSupport.add_player_to_arena(self, arena, "player:replay")
	arena.build_floor(doc)
	TestSupport.resolve_turn_consuming_decisions(arena, _first_hostile(arena), 3)
	var events: Array = []
	for event: Dictionary in EventSink.events():
		var stable := event.duplicate(true)
		stable.erase(ContractVocabulary.EVENT_ID_FIELD)
		events.append(stable)
	EventSink.clear()
	return {"events": events, "tick": arena.turn_controller.current_tick}


func _first_hostile(arena: Arena) -> Actor:
	for child in arena.actors.get_children():
		if child is EnemySquare:
			return child as Actor
	return null


func _make_arena() -> Arena:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	return arena


## `count` distinct cells, a row at a time.
func _cells(count: int) -> Array:
	var cells: Array = []
	for index: int in count:
		cells.append(Vector2i(index % 64, floori(index / 64.0)))
	return cells


func _advance_frames(count: int) -> void:
	for _frame: int in count:
		await TestSupport.advance_one_physics_frame(self)
