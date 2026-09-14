extends GdUnitTestSuite

## Actors use their own collision layer, so the real Area2D path must still
## reach checkpoints and stairs; public `touch()` tests alone would not catch a
## trigger left listening only to the old wall bit.

const _SETTLE_PHYSICS_TICKS := 5
const _PARKED := Vector2(-4000.0, -4000.0)

var _arena: Arena
var _player: PlayerActor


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


func _settle_physics() -> void:
	for _tick in _SETTLE_PHYSICS_TICKS:
		await get_tree().physics_frame
		await get_tree().process_frame


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	_arena.evaluate_floor_clear()


func _stairs() -> Stairs:
	return _arena.find_child("Stairs", true, false) as Stairs


func _checkpoint() -> Checkpoint:
	return _arena.find_child("Checkpoint", true, false) as Checkpoint
