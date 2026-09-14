extends GdUnitTestSuite

# The floor is a placeholder until B3 wires real ones (D-FLOOR), but the spawn
# points are not: an enemy parked outside the drawn ground, or on top of the
# player, is a broken opening either way.

const SPAWN_TILES := 8.0


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_enemy_spawns_eight_tiles_from_the_player() -> void:
	(
		assert_float(TestSupport.ENEMY_START_OFFSET.length())
		. override_failure_message("the opening distance is measured in tiles, not round numbers")
		. is_equal_approx(SPAWN_TILES * Arena.TILE_PX, 0.001)
	)


func test_player_and_enemy_spawn_inside_the_floor() -> void:
	for spawn in [Vector2.ZERO, TestSupport.ENEMY_START_OFFSET]:
		var point: Vector2 = spawn
		(
			assert_bool(
				(
					absf(point.x) < Arena.FLOOR_HALF_WIDTH_PX
					and absf(point.y) < Arena.FLOOR_HALF_HEIGHT_PX
				)
			)
			. override_failure_message("%s spawns off the drawn floor" % str(point))
			. is_true()
		)


## `arena.tscn`'s `FloorFill`/`FloorBorder` offsets are hand-copied from these
## constants rather than computed, so nothing catches the two drifting apart
## except a test that reads both.
func test_floor_rects_match_arena_constants() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	var fill: ColorRect = arena.get_node("FloorFill")
	var border: ColorRect = arena.get_node("FloorBorder")
	assert_float(fill.offset_left).is_equal_approx(-Arena.FLOOR_HALF_WIDTH_PX, 0.001)
	assert_float(fill.offset_top).is_equal_approx(-Arena.FLOOR_HALF_HEIGHT_PX, 0.001)
	assert_float(fill.offset_right).is_equal_approx(Arena.FLOOR_HALF_WIDTH_PX, 0.001)
	assert_float(fill.offset_bottom).is_equal_approx(Arena.FLOOR_HALF_HEIGHT_PX, 0.001)
	assert_float(border.offset_left).is_equal_approx(
		-Arena.FLOOR_HALF_WIDTH_PX - Arena.TILE_PX, 0.001
	)
	assert_float(border.offset_top).is_equal_approx(
		-Arena.FLOOR_HALF_HEIGHT_PX - Arena.TILE_PX, 0.001
	)
	assert_float(border.offset_right).is_equal_approx(
		Arena.FLOOR_HALF_WIDTH_PX + Arena.TILE_PX, 0.001
	)
	assert_float(border.offset_bottom).is_equal_approx(
		Arena.FLOOR_HALF_HEIGHT_PX + Arena.TILE_PX, 0.001
	)
