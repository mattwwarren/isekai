extends GdUnitTestSuite

# `test_descent_and_warp.gd` drives both triggers through their public `touch()`
# on purpose, which means nothing over there ever asks whether a real
# `body_entered` still reaches them. Moving actors onto a collision layer of
# their own (#86) is exactly the change that can cut that signal while leaving
# every `touch()` assertion green, so these two cases walk a body onto each
# trigger and let the broadphase answer.
#
# The `Body` case is already covered incidentally by
# `test_death_and_decay.gd`'s corpse-recovery cycle, which drives the third
# `FloorTrigger` subclass through a real entered/exited pair.

## Physics/process frame pairs awaited after a scripted position change, so the
## broadphase has room to catch up with it. The same count and idiom
## `test_death_and_decay.gd` uses for its own real-overlap cases.
const _SETTLE_PHYSICS_TICKS := 5
## Off the floor entirely, so the body has somewhere to be that is not already
## inside a trigger.
const _PARKED := Vector2(-4000.0, -4000.0)

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	# The stairs tile sits in a room's boundary wall, so a body dropped exactly
	# on it is depenetrated back out before the area ever reports the overlap.
	# Freezing the body's own movement is what keeps a scripted position a
	# scripted position -- and what this suite is asking about is the mask, not
	# whether `move_and_slide` can walk the last tile.
	_player.movement_component.set_physics_process(false)
	_arena.floor_loader.load_floor(0)
	# The player spawns at the origin, which on floor 0 is already inside the
	# entry room's own trigger -- so both cases below would pass on the strength
	# of that arrival rather than on the walk-on they are written to assert.
	# Parking the body off the floor first, settling, and winding back what the
	# arrival recorded is what makes each `body_entered` this suite waits for a
	# real one.
	_player.global_position = _PARKED
	await _settle_physics()
	_arena.floor_state.last_checkpoint_key = ""


func after_test() -> void:
	EventSink.clear()


func test_a_player_still_triggers_a_checkpoint_after_the_actor_collision_layer_move() -> void:
	var checkpoint := _checkpoint()
	_player.global_position = checkpoint.global_position

	await _settle_physics()

	(
		assert_str(_arena.floor_state.last_checkpoint_key)
		. override_failure_message("walking onto a checkpoint no longer reaches its trigger")
		. is_equal(FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id))
	)


func test_a_player_still_triggers_stairs_after_the_actor_collision_layer_move() -> void:
	_clear_the_floor()
	_player.global_position = _stairs().global_position

	await _settle_physics()

	(
		assert_int(_arena.floor_index)
		. override_failure_message("walking onto cleared stairs no longer reaches their trigger")
		. is_equal(1)
	)
	# The floor left behind is retired with `queue_free`, so give the frame that
	# actually runs it -- otherwise it survives this suite as an orphan.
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
