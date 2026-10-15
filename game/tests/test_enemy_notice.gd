extends GdUnitTestSuite

# D-VERBS: sneak scales the perception radius of enemies and NPCs, and crouch
# scales it again. The enemy's aggro radius is the reach it notices a body from,
# so a body that has gone quiet is noticed from a shorter way off. The check
# runs on the authority side only (D-AUTH); it reads no attribute and emits
# nothing of its own.

const STEP := 1.0 / 60.0
## One tick past the idle hold, so a single `tick()` runs the notice decision.
const IDLE_TICK_S := (EnemySquare.IDLE_MS + 1) / 1000.0
## Between the sneak-scaled (160px) and the unscaled (320px) aggro radius, and
## outside intimidate's 220px reach, so a `tick()` at this gap cannot emit an
## intimidate event as a side effect.
const BETWEEN_GAP_PX := 260.0
## Edge gaps the old and new searches are compared at, a tie and both sides of
## the 320px radius included.
const EQUIVALENCE_GAPS_PX: Array[float] = [0.0, 40.0, 100.0, 200.0, 319.0, 320.0, 321.0, 500.0]
## Inside strike range, so the schedule below reaches a telegraph and a strike.
const SCHEDULE_GAP_PX := 40.0
const SCHEDULE_FRAMES := 240

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_hostile_stays_idle_against_a_sneaking_body_between_the_scaled_and_unscaled_radius(
) -> void:
	var aggro := _enemy.enemy_params.aggro_range
	var sneak := _player.movement_component.movement_params.sneak_perception_multiplier
	assert_float(BETWEEN_GAP_PX).is_greater(aggro * sneak)
	assert_float(BETWEEN_GAP_PX).is_less(aggro)
	TestSupport.place_at_edge_gap(_player, _enemy, BETWEEN_GAP_PX)
	_player.movement_component.mode = MovementComponent.Mode.SNEAK

	_enemy.tick(IDLE_TICK_S)

	(
		assert_int(_enemy.state)
		. override_failure_message("a sneaking body outside the scaled radius should go unnoticed")
		. is_equal(EnemySquare.State.IDLE)
	)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_null()
	assert_array(_strike_events()).is_empty()


func test_a_hostile_aggros_a_standing_body_at_the_same_distance() -> void:
	TestSupport.place_at_edge_gap(_player, _enemy, BETWEEN_GAP_PX)
	_player.movement_component.mode = MovementComponent.Mode.WALK

	_enemy.tick(IDLE_TICK_S)

	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)
	assert_object(_enemy.attack_target).is_same(_player)


func test_a_chasing_hostile_returns_to_idle_when_the_target_starts_sneaking() -> void:
	TestSupport.place_at_edge_gap(_player, _enemy, BETWEEN_GAP_PX)
	_enemy.tick(IDLE_TICK_S)
	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)

	_player.movement_component.mode = MovementComponent.Mode.SNEAK
	_enemy.tick(STEP)

	(
		assert_int(_enemy.state)
		. override_failure_message("a chaser should lose a target that goes quiet")
		. is_equal(EnemySquare.State.IDLE)
	)
	assert_vector(_enemy.movement_component.input_direction).is_equal(Vector2.ZERO)


## Direct queries, never `tick()`: both probe gaps sit inside intimidate's 220px
## reach, so a tick would also run the first-aggro intimidate and emit an event.
func test_crouch_uses_its_own_multiplier() -> void:
	var aggro := _enemy.enemy_params.aggro_range
	var crouch := _player.movement_component.movement_params.crouch_perception_multiplier
	_player.height_layer = HeightLayer.CROUCHED
	_player.movement_component.mode = MovementComponent.Mode.WALK

	TestSupport.place_at_edge_gap(_player, _enemy, BETWEEN_GAP_PX)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_null()

	TestSupport.place_at_edge_gap(_player, _enemy, aggro * crouch - 1.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_same(_player)

	TestSupport.place_at_edge_gap(_player, _enemy, aggro * crouch + 1.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_null()


## Direct queries, never `tick()`: every probe gap here sits inside intimidate's
## 220px reach, so a tick would also emit an intimidate event.
func test_sneak_and_crouch_together_apply_the_folded_multiplier_exactly_once() -> void:
	var aggro := _enemy.enemy_params.aggro_range
	var params := _player.movement_component.movement_params
	var folded := params.sneak_perception_multiplier * params.crouch_perception_multiplier
	_player.height_layer = HeightLayer.CROUCHED
	_player.movement_component.mode = MovementComponent.Mode.SNEAK
	assert_float(_player.perception_multiplier()).is_equal_approx(folded, 0.0001)

	TestSupport.place_at_edge_gap(_player, _enemy, aggro * folded - 1.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_same(_player)

	TestSupport.place_at_edge_gap(_player, _enemy, aggro * folded + 1.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_null()

	var sneak_only_edge := aggro * params.sneak_perception_multiplier + 1.0
	TestSupport.place_at_edge_gap(_player, _enemy, sneak_only_edge)
	(
		assert_object(_enemy._nearest_opponent_in_aggro_range())
		. override_failure_message("sneak and crouch should fold once, not stack a third time")
		. is_null()
	)


func test_a_run_with_no_sneaking_body_resolves_the_same_target_as_the_unscaled_search() -> void:
	var aggro := _enemy.enemy_params.aggro_range
	var npc: NPCSquare = auto_free(TestSupport.make_npc())
	add_child(npc)
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	add_child(other)

	for gap in EQUIVALENCE_GAPS_PX:
		# `_player` and `npc` tie on opposite sides; `other` sits a little behind.
		TestSupport.place_at_edge_gap(_player, _enemy, gap)
		npc.global_position = -_player.global_position
		other.global_position = Vector2(0.0, _player.global_position.x + 7.0)
		var scaled := _enemy._nearest_opponent_in_aggro_range()
		var unscaled := _enemy._nearest_opponent_at(aggro)
		(
			assert_object(scaled)
			. override_failure_message("scaled and unscaled search disagree at gap %f" % gap)
			. is_same(unscaled)
		)
		if gap > aggro:
			assert_object(scaled).is_null()
		else:
			assert_object(scaled).is_not_null()

	# Regression guard, not an old-versus-new comparison: both runs execute the
	# new code. It catches nondeterminism or an event the new path adds. The
	# whole-run old-versus-new check is the cross-tree gameplay-test signature.
	var first := _run_standing_schedule()
	var second := _run_standing_schedule()
	assert_array(first).is_not_empty()
	assert_array(second).is_equal(first)


func test_an_overlapping_sneaker_is_still_noticed_at_zero_edge_gap() -> void:
	var params := _player.movement_component.movement_params.duplicate()
	params.sneak_perception_multiplier = 0.0
	_player.movement_component.movement_params = params
	_player.movement_component.mode = MovementComponent.Mode.SNEAK

	TestSupport.place_at_edge_gap(_player, _enemy, 0.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_same(_player)

	TestSupport.place_at_edge_gap(_player, _enemy, 1.0)
	assert_object(_enemy._nearest_opponent_in_aggro_range()).is_null()


## A fixed approach/telegraph/strike schedule against a standing body, on a pair
## of fresh bodies under their own parent so the suite's fixture bodies are not
## peers of them. Returns the reduced event record.
func _run_standing_schedule() -> Array:
	EventSink.clear()
	var arena_root := Node2D.new()
	add_child(arena_root)
	var player: PlayerActor = TestSupport.make_player("player:schedule")
	arena_root.add_child(player)
	var enemy: EnemySquare = TestSupport.make_enemy("enemy:schedule")
	arena_root.add_child(enemy)
	enemy.global_position = Vector2.ZERO
	TestSupport.place_at_edge_gap(player, enemy, SCHEDULE_GAP_PX)
	enemy.tick(IDLE_TICK_S)
	for _frame in SCHEDULE_FRAMES:
		enemy.tick(STEP)
	var record: Array = []
	for event in EventSink.events():
		record.append([event["verb"], event["actor"], event["outcome"], event["target"]])
	remove_child(arena_root)
	arena_root.free()
	EventSink.clear()
	return record


func _strike_events() -> Array:
	var strikes: Array = []
	for event in EventSink.events():
		if event["verb"] == "strike":
			strikes.append(event)
	return strikes
