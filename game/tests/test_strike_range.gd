extends GdUnitTestSuite

# B1 found that two 24x24 bodies depenetrate to roughly 47.7px apart, so an
# origin-to-origin reach of 48 meant a strike only landed while pressed against
# the target. Reach is 64 now and every gate measures from the attacker's edge,
# so a number in the verb table reads as reach *beyond touching*.

## The gap `move_and_slide()` leaves between two touching 24x24 squares.
const DEPENETRATION_DISTANCE_PX := 47.7

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_half_extent_reads_the_collision_shape() -> void:
	(
		assert_float(_player.half_extent())
		. override_failure_message("half_extent has to come off the body, not a literal")
		. is_equal_approx(12.0, 0.001)
	)
	assert_float(_enemy.half_extent()).is_equal_approx(12.0, 0.001)


func test_a_strike_60px_beyond_touching_hits() -> void:
	_place_enemy_at_edge_gap(60.0)
	var event: Dictionary = _player.verb_controller.resolve("strike", {"target": _enemy})
	(
		assert_str(event["outcome"])
		. override_failure_message("60px beyond touching sits inside the 64px reach")
		. is_equal("success")
	)
	assert_float(_enemy.hp).is_less(_enemy.hp_max)


func test_a_strike_70px_beyond_touching_misses() -> void:
	_place_enemy_at_edge_gap(70.0)
	var event: Dictionary = _player.verb_controller.resolve("strike", {"target": _enemy})
	(
		assert_str(event["outcome"])
		. override_failure_message("70px beyond touching sits outside the 64px reach")
		. is_equal("fail")
	)
	assert_float(_enemy.hp).is_equal_approx(_enemy.hp_max, 0.001)


func test_a_player_cannot_strike_another_player_by_aim_or_explicit_target() -> void:
	var other_player: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other_player, true)
	other_player.global_position = Vector2(24.0, 0.0)
	_place_enemy_at_edge_gap(20.0)

	assert_object(_player.aimed_target_for_verb("strike")).is_same(_enemy)
	var hp_before: float = other_player.hp
	var event: Dictionary = _player.verb_controller.resolve(
		"strike", {"target": other_player, "shape": Attack.SHAPE_SWING}
	)

	assert_str(event["outcome"]).is_equal("fail")
	assert_float(other_player.hp).is_equal_approx(hp_before, 0.001)


func test_a_betraying_player_cannot_strike_a_player_outside_its_break_target() -> void:
	var other_player: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other_player, true)
	other_player.global_position = Vector2(24.0, 0.0)
	_player.will_break_state = SocialParams.BETRAY_STATE
	_player.will_break_until_ms = Arena.now_tick_of(_player) + 10000
	_player.attention_id = _enemy.actor_id
	var hp_before: float = other_player.hp

	var event: Dictionary = (
		_player
		. verb_controller
		. resolve(
			"strike",
			{
				"target": other_player,
				"shape": Attack.SHAPE_SWING,
			}
		)
	)

	assert_str(event["outcome"]).is_equal("fail")
	assert_float(other_player.hp).is_equal_approx(hp_before, 0.001)


func test_ctx_distance_is_edge_to_edge() -> void:
	_enemy.global_position = Vector2(DEPENETRATION_DISTANCE_PX, 0.0)
	var ctx: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})["ctx"]
	var expected := DEPENETRATION_DISTANCE_PX - _player.half_extent() - _enemy.half_extent()
	(
		assert_float(ctx["distance"])
		. override_failure_message(
			"two touching bodies report the gap between them, not their origin separation"
		)
		. is_equal_approx(expected, 0.001)
	)


func test_edge_distance_never_goes_negative_when_bodies_overlap() -> void:
	_enemy.global_position = Vector2(4.0, 0.0)
	(
		assert_float(_player.edge_distance_to(_enemy))
		. override_failure_message("overlapping bodies are touching, not a negative distance apart")
		. is_equal_approx(0.0, 0.001)
	)


## Positions the enemy so `edge_distance_to` reports exactly `gap_px`, computed
## from the real half-extents rather than a hardcoded coordinate — a change to
## the body's size then moves this test with the code instead of quietly
## invalidating what it claims to pin.
func _place_enemy_at_edge_gap(gap_px: float) -> void:
	var origin_gap := gap_px + _player.half_extent() + _enemy.half_extent()
	_enemy.global_position = Vector2(origin_gap, 0.0)
