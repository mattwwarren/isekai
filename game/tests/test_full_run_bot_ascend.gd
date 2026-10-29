extends GdUnitTestSuite

## D-ASCENT end to end, through the bot rather than through a trigger call:
## `FullRunBot` walks to floor one's stairs up, rides them to floor zero, and
## takes floor zero's stairs back down to floor one. The mechanics-integration
## gate (D-SIM) is the point -- a real `StairsUp` overlap, the real load path,
## and the real landing position, driven by a policy that only knows how to
## walk.
##
## Both floors' hostile rosters are recorded dead before the run starts, so this
## suite pays for the walking and not for the fighting: combat coverage of the
## same descent path is `test_full_run_bot_bossless_descent.gd`'s. The bundled
## floors one and zero are bossless and eventless, so a dead roster is the whole
## of what a clear needs here.
##
## `FullRunBot._finish()` calls `get_tree().quit()` unless `quit_on_finish` is
## false, which would otherwise kill this whole suite's process rather than only
## this test; `floors_to_clear` is set well above what this run reaches as a
## second, independent guard.
##
## The outer budget is denominated in physics ticks (the `physics_frame`+
## `process_frame` await pair), not `process_frame` alone (#307) — see
## `test_full_run_bot_bossless_descent.gd`'s class doc for why a `process_frame`
## budget alone false-fails under CPU contention.

const _MAX_PHYSICS_TICKS := 6000
const _START_FLOOR := 1
## The stall that stages a physics catch-up burst (after `test_dodge_trail.gd`): the
## engine pays a stalled frame back as up to `max_physics_steps_per_frame` (8) ticks
## at once, so one loop iteration can see the bot cross a whole floor.
const _BURST_STALL_MS := 120

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot
var _floors_seen: Array[int] = []


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", 1)
	# Off the loader's signal rather than sampled off `floor_index` once per
	# iteration, so a catch-up burst cannot hide a floor the bot entered and left.
	_floors_seen = FloorFixtures.record_floor_loads(_arena)

	# Recorded before the first build, so floor one is clear the moment it is
	# stood up and floor zero is clear the moment the ascent lands on it.
	FloorFixtures.record_roster_dead(_arena, 0)
	FloorFixtures.record_roster_dead(_arena, _START_FLOOR)
	_arena.floor_loader.load_floor(_START_FLOOR)
	assert_int(_arena.floor_index).is_equal(_START_FLOOR)

	_player = auto_free(TestSupport.make_player("player:ascending"))
	_arena.actors.add_child(_player, true)
	_player.global_position = _arena.floor_state.entry_room_center()

	_bot = auto_free(FullRunBot.new())
	_bot.actor = _player
	_bot.seed_value = 1
	_bot.ascend_on_floor = _START_FLOOR
	_bot.floors_to_clear = 5  # see class doc: defense-in-depth against _finish()
	_bot.quit_on_finish = false  # ditto -- a failure must fail this test, not the process
	add_child(_bot)


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_full_run_bot_ascends_once_and_descends_again() -> void:
	await _assert_the_ascent(false)


func test_the_full_run_bot_ascends_once_and_descends_again_under_catch_up_bursts() -> void:
	await _assert_the_ascent(true)


func _assert_the_ascent(stall: bool) -> void:
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	(
		assert_object(stairs_up)
		. override_failure_message("floor %d was built without stairs up" % _START_FLOOR)
		. is_not_null()
	)

	for _tick in _MAX_PHYSICS_TICKS:
		if stall:
			OS.delay_msec(_BURST_STALL_MS)
		await get_tree().physics_frame
		await get_tree().process_frame
		if _floors_seen.size() >= 3:
			break
		if _bot._finished:
			break

	(
		assert_array(_floors_seen)
		. override_failure_message(
			(
				"the bot never rode the stairs up and back down (floors seen: %s, bot: %s)"
				% [str(_floors_seen), "finished" if _bot._finished else "still running"]
			)
		)
		. is_equal([_START_FLOOR, _START_FLOOR - 1, _START_FLOOR])
	)
	(
		assert_bool(_bot._finished)
		. override_failure_message("the bot gave up before the ascent was over")
		. is_false()
	)
	assert_int(_bot._ascents).is_equal(1)
