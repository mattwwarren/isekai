extends GdUnitTestSuite

## The false bottom end to end, through the bot rather than a trigger call
## (D-BOTTOM, RFC 0008 B3): `FullRunBot` stands on floor ten, the boss floor the
## offline mirror generates, sees it cleared, is asked by the real screen, goes on
## through it, and rides floor ten's stairs to floor eleven. The mechanics-
## integration gate (D-SIM) is the point — a real `Stairs` overlap, the real
## gate, the real load path.
##
## The floor's roster and its boss are recorded dead before it is built
## (`TestSupport.record_roster_dead`), so this suite pays for the walking and the
## question, not for the fighting: `test_full_run_bot_bossless_descent.gd` owns
## combat on the same descent path.
##
## `quit_on_finish` is false so `FullRunBot._finish()` ends this test rather than
## the process — `test_full_run_bot_ascend.gd`'s reason. The budget is in physics
## ticks (#307).

const _MAX_PHYSICS_TICKS := 9000
## The layout this suite walks. Seed 1's floor ten (and floor eleven) leave the
## bot `stuck-navigating` between two rooms with no false bottom involved — floor
## eleven asks nobody — so the walk is a bot-navigation limit of its own, not this
## suite's subject. Seed 2's floor ten is one the bot walks end to end.
const _LOCAL_SEED := 2

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", _LOCAL_SEED)
	TestSupport.record_roster_dead(_arena, RunBottom.BOTTOM_FLOOR)
	_arena.floor_loader.load_floor(RunBottom.BOTTOM_FLOOR)
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_bool(_arena.floor_state.floor_doc.has("boss")).is_true()

	_player = auto_free(TestSupport.make_player("player:false-bottom"))
	_arena.actors.add_child(_player, true)
	_player.global_position = _arena.floor_state.entry_room_center()

	_bot = auto_free(FullRunBot.new())
	_bot.actor = _player
	_bot.seed_value = 1
	_bot.floors_to_clear = 1
	_bot.quit_on_finish = false
	add_child(_bot)


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_bot_answers_the_bottom_screen_and_goes_on_to_floor_eleven() -> void:
	var screen_seen := await _run_until_finished()

	(
		assert_bool(screen_seen)
		. override_failure_message("the bot was never shown the bottom screen")
		. is_true()
	)
	_assert_went_on()


## A scripted body (`--skip-intro`, a tool capture) has nobody at the keys: the
## authority answers "go on" for it at the ask, and no screen ever opens.
func test_an_auto_answered_body_passes_floor_ten_without_a_screen() -> void:
	_arena.run_bottom.auto_answer = true

	var screen_seen := await _run_until_finished()

	(
		assert_bool(screen_seen)
		. override_failure_message("an auto-answered body was shown the screen")
		. is_false()
	)
	_assert_went_on()


## Ticks until the bot finishes or the budget runs out. True if the bottom screen
## was ever open along the way — watched on its own visibility edge, since the
## screen opens and the bot answers it inside one frame.
func _run_until_finished() -> bool:
	var screen := _player.screens.bottom_screen()
	assert_object(screen).is_not_null()
	var seen := [false]
	var watch := func() -> void: seen[0] = seen[0] or screen.visible
	screen.visibility_changed.connect(watch)
	for _tick in _MAX_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)
		if _bot._finished:
			break
	screen.visibility_changed.disconnect(watch)
	return bool(seen[0])


func _assert_went_on() -> void:
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			(
				"the bot never finished (floor %d, bottom %s)"
				% [_arena.floor_index, _arena.run_bottom.state_for(_player)]
			)
		)
		. is_true()
	)
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal("floors-cleared")
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR + 1)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)
