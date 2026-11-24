extends GdUnitTestSuite

## Actors use their own collision layer, so the real Area2D path must still
## reach checkpoints and stairs; public `touch()` tests alone would not catch a
## trigger left listening only to the old wall bit.

const _SETTLE_PHYSICS_TICKS := 5
const _PARKED := Vector2(-4000.0, -4000.0)

var _arena: Arena
var _player: PlayerActor
var _capture


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.movement_component.set_physics_process(false)
	_arena.floor_loader.load_floor(0)
	_player.global_position = _PARKED
	await _settle_physics()
	_arena.floor_state.last_checkpoint_key = ""


func after_test() -> void:
	if _capture != null:
		TestSupport.stop_log_capture(_capture)
		_capture = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_player_still_triggers_a_checkpoint() -> void:
	var checkpoint := _checkpoint()
	_player.global_position = checkpoint.global_position

	await _settle_physics()

	assert_str(_arena.floor_state.last_checkpoint_key).is_equal(
		FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)
	)


func test_a_player_still_triggers_stairs_after_clear() -> void:
	_clear_the_floor()
	_player.global_position = _stairs().global_position

	await _settle_physics()

	assert_int(_arena.floor_index).is_equal(1)
	await get_tree().process_frame


## G1-G4: the body is on the trigger when `body_entered` queues the deferred touch,
## then it leaves (or the floor changes) before that call runs. Calling the
## handler directly queues exactly the deferred call the real overlap would, with
## no physics step in between, so the only thing that moves the body is the test.
func _queue_touch_then_leave(trigger: FloorTrigger, leave: Callable) -> void:
	_player.global_position = trigger.global_position
	trigger._on_body_entered(_player)
	leave.call()
	await get_tree().process_frame
	await get_tree().process_frame


func test_a_deferred_stairs_up_touch_does_nothing_once_the_body_has_left_the_trigger() -> void:
	_arena.floor_loader.load_floor(2)
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	_capture = TestSupport.start_log_capture()

	await _queue_touch_then_leave(stairs_up, func() -> void: _player.global_position = _PARKED)

	assert_array(_capture.matching("floors: ascent stage=")).is_empty()
	assert_int(_arena.floor_index).is_equal(2)


func test_a_deferred_checkpoint_touch_does_nothing_once_the_body_has_left_the_trigger() -> void:
	var checkpoint := _checkpoint()

	await _queue_touch_then_leave(checkpoint, func() -> void: _player.global_position = _PARKED)

	assert_str(_arena.floor_state.last_checkpoint_key).is_equal("")


## Regression pin, passes on an unguarded tree too: a detached trigger already
## returns false through `Arena.containing`. Kept so a stale touch after a floor
## change stays a no-op whatever the guard does.
func test_a_deferred_stairs_up_touch_queued_before_a_floor_change_does_nothing() -> void:
	_arena.floor_loader.load_floor(2)
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	_capture = TestSupport.start_log_capture()

	await _queue_touch_then_leave(stairs_up, func() -> void: _arena.floor_loader.load_floor(1))

	assert_array(_capture.matching("floors: ascent stage=")).is_empty()
	assert_int(_arena.floor_index).is_equal(1)


## Regression pin, passes on an unguarded tree too (see the StairsUp variant above).
func test_a_deferred_checkpoint_touch_queued_before_a_floor_change_does_nothing() -> void:
	var checkpoint := _checkpoint()

	await _queue_touch_then_leave(checkpoint, func() -> void: _arena.floor_loader.load_floor(1))

	assert_str(_arena.floor_state.last_checkpoint_key).is_equal("")


## Over-drop guard: a body only corner-overlapping the trigger still touches it.
## Trigger half 16 plus body half 12 is 28 per axis, so 27 overlaps.
func test_a_body_that_only_just_overlaps_a_trigger_corner_still_touches_it() -> void:
	var checkpoint := _checkpoint()
	_player.global_position = checkpoint.global_position + Vector2(27.0, 27.0)

	await _settle_physics()

	assert_str(_arena.floor_state.last_checkpoint_key).is_equal(
		FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)
	)


func _settle_physics() -> void:
	for _tick in _SETTLE_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	_arena.evaluate_floor_clear()


func _stairs() -> Stairs:
	return _arena.find_child("Stairs", true, false) as Stairs


func _checkpoint() -> Checkpoint:
	return _arena.find_child("Checkpoint", true, false) as Checkpoint
