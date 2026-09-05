extends GdUnitTestSuite

# The floor is a placeholder until B3 wires real ones (D-FLOOR), but the spawn
# points are not: an enemy parked outside the drawn ground, or on top of the
# player, is a broken opening either way.

const SPAWN_TILES := 8.0


func test_enemy_spawns_eight_tiles_from_the_player() -> void:
	(
		assert_float(GameBootstrap.ENEMY_START.length())
		. override_failure_message("the opening distance is measured in tiles, not round numbers")
		. is_equal_approx(SPAWN_TILES * Arena.TILE_PX, 0.001)
	)


func test_player_and_enemy_spawn_inside_the_floor() -> void:
	for spawn in [Vector2.ZERO, GameBootstrap.ENEMY_START]:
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
