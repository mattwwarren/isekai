extends GdUnitTestSuite

## The meditation walk (#337), through the bot rather than through a trigger
## call: once `meditate_on_floor` is clear, `FullRunBot` walks to that floor's
## `Checkpoint` and lets the real `body_entered` overlap meditate, then goes on to
## the stairs. D-MEDITATE's restore half (the ceiling the downed panel spent) is
## the point -- a scripted run could spend the ceiling but never reached the
## checkpoint to get it back, so the capture of that half had to be played by hand.
##
## Floor two, not floor zero: floor zero is the hub (`FloorTransitions.is_in_the_hub`),
## where meditation is allowed without a clear, so it could not tell a walk that
## waited for the clear from one that did not. Not floor one either: its stairs room
## was out of the bot's reach when this suite was written (#459,
## `stuck-navigating:room:5`). The suite stays on floor two because its rooms all
## sit on axis-aligned corridors and its checkpoint (room:2) is a leaf off the
## entry room, so no route to the stairs crosses it by accident.
##
## `FullRunBot._finish()` calls `get_tree().quit()` unless `quit_on_finish` is
## false, which would otherwise kill this whole suite's process rather than only
## this test; `floors_to_clear` is set above what a case reaches wherever the case
## is not about the final clear, as a second, independent guard.
##
## The outer budget is denominated in physics ticks (the `physics_frame`+
## `process_frame` await pair), not `process_frame` alone (#307) -- see
## `test_full_run_bot_bossless_descent.gd`'s class doc for why.

const _MAX_PHYSICS_TICKS := 6000
const _FLOOR := 2
const _CEILING := 100.0
const _HURT_HP := 40.0
## The stall that stages a physics catch-up burst (after `test_dodge_trail.gd`),
## applied only while the body is near the checkpoint, so the case stays short.
const _BURST_STALL_MS := 120
const _BURST_WINDOW_PX := 160.0

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot
var _meditations: Array[Dictionary] = []
## What the body and the arena looked like the instant each meditation landed.
var _floors_at_meditation: Array[int] = []
var _hp_max_at_meditation: Array[float] = []
var _hp_at_meditation: Array[float] = []
var _saw_clear_of_checkpoint := false


func before_test() -> void:
	EventSink.clear()
	_meditations = []
	_floors_at_meditation = []
	_hp_max_at_meditation = []
	_hp_at_meditation = []
	_saw_clear_of_checkpoint = false
	# A plain method rather than a lambda, so `after_test` disconnects exactly
	# what this connected: `EventSink` is an autoload and outlives the suite.
	EventSink.meditate_submitted.connect(_record_meditate)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", 1)


func after_test() -> void:
	EventSink.meditate_submitted.disconnect(_record_meditate)
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_bot_meditates_at_the_checkpoint_after_the_floor_clears_then_takes_the_stairs() -> void:
	_stand_on_floor(true)
	_spend_a_struggle()
	_start_bot(_FLOOR, 5)

	await _run_until(func() -> bool: return _arena.floor_index != _FLOOR)

	(
		assert_int(_meditations.size())
		. override_failure_message(
			(
				"expected exactly one meditation (bot: %s, floor: %d)"
				% ["finished" if _bot._finished else "running", _arena.floor_index]
			)
		)
		. is_equal(1)
	)
	assert_str(String(_meditations[0]["actor"])).is_equal(_player.actor_id)
	assert_int(int(_meditations[0]["floor"])).is_equal(_FLOOR)
	assert_array(_floors_at_meditation).is_equal([_FLOOR])
	(
		assert_float(_hp_max_at_meditation[0])
		. override_failure_message("the meditation did not hand the spent ceiling back")
		. is_equal(_CEILING)
	)
	assert_float(_hp_at_meditation[0]).is_equal(_hp_max_at_meditation[0])
	(
		assert_int(_arena.floor_index)
		. override_failure_message("the bot never took the stairs after meditating")
		. is_equal(_FLOOR + 1)
	)


## Pins the ordering catch: when the meditate floor is also the last floor the run
## has to clear, the clear bumps the bot's floors-cleared count on the same frame,
## so a branch placed inside the `is_floor_cleared()` block (after the
## `floors_to_clear` one) is never reached.
func test_meditation_still_precedes_the_stairs_when_it_is_the_last_floor_to_clear() -> void:
	_stand_on_floor(true)
	_spend_a_struggle()
	_start_bot(_FLOOR, 1)

	await _run_until(func() -> bool: return false)

	(
		assert_int(_meditations.size())
		. override_failure_message("the bot walked to the stairs without meditating")
		. is_equal(1)
	)
	assert_array(_floors_at_meditation).is_equal([_FLOOR])
	assert_str(String(_bot.last_result.get("status", ""))).is_equal("passed")
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal("floors-cleared")
	assert_int(int(_bot.last_result.get("floors", 0))).is_equal(1)


## `Checkpoint` records a touch only on a `body_entered` edge, and `Stairs` is the
## trigger that polls the overlap -- so a body that is already on the checkpoint
## when the floor clears has to leave and come back before anything happens.
func test_a_body_already_standing_on_the_checkpoint_steps_off_and_back() -> void:
	await _assert_a_body_on_the_checkpoint_steps_off_and_back(false)


func test_a_body_already_standing_on_the_checkpoint_steps_off_and_back_under_catch_up_bursts(
) -> void:
	await _assert_a_body_on_the_checkpoint_steps_off_and_back(true)


func _assert_a_body_on_the_checkpoint_steps_off_and_back(stall_near_checkpoint: bool) -> void:
	_stand_on_floor(false)
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(checkpoint).is_not_null()
	_player.global_position = checkpoint.global_position
	for _tick in 4:
		await TestSupport.advance_one_physics_frame(self)
	# The touch fired and was refused: the floor is not clear yet.
	assert_array(_meditations).is_empty()
	assert_bool(checkpoint.overlaps_body(_player)).is_true()
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	_start_bot(_FLOOR, 5)

	await _run_until(func() -> bool: return not _meditations.is_empty(), stall_near_checkpoint)

	assert_int(_meditations.size()).is_equal(1)
	(
		assert_bool(_saw_clear_of_checkpoint)
		. override_failure_message("the body never left the checkpoint before it meditated")
		. is_true()
	)


func test_default_never_meditates() -> void:
	_stand_on_floor(true)
	_spend_a_struggle()
	_start_bot(-1, 5)

	await _run_until(func() -> bool: return _arena.floor_index != _FLOOR)

	assert_int(_arena.floor_index).is_equal(_FLOOR + 1)
	assert_array(_meditations).is_empty()
	assert_float(_player.hp_max).is_less(_CEILING)


func test_a_floor_with_no_checkpoint_trigger_fails_loud() -> void:
	_stand_on_floor(true)
	FloorFixtures.find_checkpoint(_arena).free()
	_start_bot(_FLOOR, 5)

	await _run_until(func() -> bool: return false)

	assert_bool(_bot._finished).is_true()
	assert_str(String(_bot.last_result.get("status", ""))).is_equal("failed")
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal(
		"%s:%d" % [FullRunBot.STUCK_NO_CHECKPOINT, _FLOOR]
	)
	assert_array(_meditations).is_empty()


## The gate refuses a body in combat, and a refused touch is silent (it still
## records the checkpoint). A hostile that stands in reach of the checkpoint after
## the clear flag latched is the cheapest honest way to get that refusal; the bot
## has to say so rather than loop forever or let the run look successful.
func test_meditation_that_never_fires_fails_loud() -> void:
	_stand_on_floor(true)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_arena.is_floor_cleared()).is_true()
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	var checkpoint_room := checkpoint.room_id
	var blocker: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(
			_arena, "enemy:blocker", checkpoint.global_position + Vector2(40.0, 0.0)
		)
	)
	blocker.process_mode = Node.PROCESS_MODE_DISABLED
	_start_bot(_FLOOR, 5)

	await _run_until(func() -> bool: return false)

	assert_array(_meditations).is_empty()
	assert_str(String(_bot.last_result.get("status", ""))).is_equal("failed")
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal(
		"%s:%s" % [FullRunBot.STUCK_MEDITATING, checkpoint_room]
	)


func _record_meditate(payload: Dictionary) -> void:
	_meditations.append(payload)
	_floors_at_meditation.append(_arena.floor_index)
	_hp_max_at_meditation.append(_player.hp_max)
	_hp_at_meditation.append(_player.hp)


## The floor under test stood up with a body in its entry room. A dead roster is
## recorded before the build so the floor is clear the moment it exists and this
## suite pays for the walking and not for the fighting.
func _stand_on_floor(roster_dead: bool) -> void:
	if roster_dead:
		FloorFixtures.record_roster_dead(_arena, _FLOOR)
	_arena.floor_loader.load_floor(_FLOOR)
	assert_int(_arena.floor_index).is_equal(_FLOOR)
	_remove_the_personas()
	_player = auto_free(TestSupport.make_player("player:meditating"))
	_arena.actors.add_child(_player, true)
	_player.global_position = _arena.floor_state.entry_room_center()


## A persona stands on a room's centre, a body in the bot's way. The bot detours
## round a lone body only up to a bound (`FullRunBot.DETOUR_SIDESTEPS_MAX`), and
## this suite is about the walk to the checkpoint, not about navigating around the
## people of the floor, so they are still taken out; the hostiles are the cases'
## own business.
func _remove_the_personas() -> void:
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			_arena.actors.remove_child(child)
			child.free()


## One struggle that is sure to land, so the downed panel spends `struggle_cost`
## off `hp_max` and the refill is observable after meditation.
func _spend_a_struggle() -> void:
	_player.downed_panel_params.struggle_chance = 1.0
	TestSupport.down_player(self, _player, _CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	assert_bool(_player.is_downed).is_false()
	assert_float(_player.hp_max).is_less(_CEILING)
	_player.hp = _HURT_HP


func _start_bot(meditate_floor: int, floors_to_clear: int) -> void:
	_bot = auto_free(FullRunBot.new())
	_bot.actor = _player
	_bot.seed_value = 1
	_bot.meditate_on_floor = meditate_floor
	_bot.floors_to_clear = floors_to_clear
	_bot.quit_on_finish = false  # a failure must fail this test, not the process
	add_child(_bot)


## Ticks until `done` or the bot gives up. Whether the body stood clear of the
## checkpoint is read on every physics tick, off `physics_frame`, not once per
## iteration: the step-off window is a handful of ticks, and an iteration can
## carry a catch-up burst of up to `max_physics_steps_per_frame` (8) of them.
func _run_until(done: Callable, stall_near_checkpoint := false) -> void:
	get_tree().physics_frame.connect(_note_clear_of_checkpoint)
	for _tick in _MAX_PHYSICS_TICKS:
		if stall_near_checkpoint:
			var near := FloorFixtures.find_checkpoint(_arena)
			if (
				near != null
				and _player.global_position.distance_to(near.global_position) <= _BURST_WINDOW_PX
			):
				OS.delay_msec(_BURST_STALL_MS)
		await get_tree().physics_frame
		await get_tree().process_frame
		if done.call() or _bot._finished:
			break
	get_tree().physics_frame.disconnect(_note_clear_of_checkpoint)


func _note_clear_of_checkpoint() -> void:
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	if checkpoint != null and not checkpoint.overlaps_body(_player):
		_saw_clear_of_checkpoint = true
