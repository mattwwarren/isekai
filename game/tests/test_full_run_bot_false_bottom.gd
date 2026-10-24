extends GdUnitTestSuite

## The false bottom end to end, through the bot rather than a trigger call
## (D-BOTTOM, RFC 0008 B3): `FullRunBot` stands on floor ten, the boss floor the
## offline mirror generates, sees it cleared, and is asked by the real screen.
## Online (`_go_online`, an address nothing answers, with `_serve_pending_floor`
## playing the oracle) it goes on through it and rides floor ten's stairs to
## floor eleven. Offline the descent ends at ten (RFC 0010 B4): the bot answers
## "go back" and stops there. The mechanics-integration gate (D-SIM) is the
## point — a real `Stairs` overlap, the real gate, the real load path.
##
## The floor's roster and its boss are recorded dead before it is built
## (`FloorFixtures.record_roster_dead`), so this suite pays for the walking and the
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
const _WORLD := "world-1"
## A local port nothing listens on (`test_floor_loader.gd`'s trick).
const UNREACHABLE_ORACLE := "http://127.0.0.1:1"

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", _WORLD, "", _LOCAL_SEED)
	FloorFixtures.record_roster_dead(_arena, RunBottom.BOTTOM_FLOOR)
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
	_go_online()

	var run := await _run_until_finished(true)

	(
		assert_bool(run["seen"])
		. override_failure_message("the bot was never shown the bottom screen")
		. is_true()
	)
	assert_array(run["answers"]).is_equal([RunBottom.GO_BACK, RunBottom.GO_ON])
	_assert_went_on()


## A scripted body (`--skip-intro`, a tool capture) has nobody at the keys: online
## the authority answers "go on" for it at the ask, and no screen ever opens.
func test_an_auto_answered_body_passes_floor_ten_without_a_screen() -> void:
	_arena.run_bottom.auto_answer = true
	_go_online()

	var run := await _run_until_finished(true)

	(
		assert_bool(run["seen"])
		. override_failure_message("an auto-answered body was shown the screen")
		. is_false()
	)
	_assert_went_on()


## Offline, with more floors to clear than the mirror has: the bot is shown the
## screen with only "go back" (its card suppressed, as `GameBootstrap` does for
## `--bot`), answers it, and stops at floor ten reporting it — `passed`, with
## fewer floors than it was asked for, by design.
func test_offline_the_bot_answers_go_back_and_stops_at_floor_ten() -> void:
	_arena.run_taunt.card_suppressed = true
	_bot.floors_to_clear = 11

	var run := await _run_until_finished()

	(
		assert_bool(run["seen"])
		. override_failure_message("the bot was never shown the bottom screen")
		. is_true()
	)
	assert_array(run["answers"]).is_equal([RunBottom.GO_BACK])
	_assert_went_back()
	assert_int(int(_bot.last_result.get("floors", -1))).is_equal(1)
	assert_int(int(_bot.last_result.get("target_floors", -1))).is_equal(11)


## Offline a scripted body is answered "go back" at the ask: no screen, and the
## bot stops there all the same.
func test_offline_an_auto_answered_body_goes_back_without_a_screen() -> void:
	_arena.run_bottom.auto_answer = true

	var run := await _run_until_finished()

	(
		assert_bool(run["seen"])
		. override_failure_message("an auto-answered body was shown the screen")
		. is_false()
	)
	_assert_went_back()


## Ticks until the bot finishes or the budget runs out, serving each floor the
## online loader asks for when `serve` is set. `seen` is whether the bottom
## screen was ever open — watched on its own visibility edge, since the screen
## opens and the bot answers it inside one frame — and `answers` what the body
## could answer at that edge.
func _run_until_finished(serve := false) -> Dictionary:
	var screen := _player.screens.bottom_screen()
	assert_object(screen).is_not_null()
	var run := {"seen": false, "answers": []}
	var watch := func() -> void:
		if screen.visible and not run["seen"]:
			run["seen"] = true
			run["answers"] = _arena.run_bottom.available_answers(_player)
	screen.visibility_changed.connect(watch)
	for _tick in _MAX_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)
		if serve:
			_serve_pending_floor()
		if _bot._finished:
			break
	screen.visibility_changed.disconnect(watch)
	return run


## Puts the loader online at `UNREACHABLE_ORACLE`, keeping the suite's world and
## seed. Called before the run, so the clear's ask records `offline: false`.
## While online, every `Arena.build_floor` fires `FloorLoader.notify_entered`'s
## real POST at the unreachable address, which fails later with a harmless
## `push_warning`.
func _go_online() -> void:
	_arena.floor_loader.configure(UNREACHABLE_ORACLE, _WORLD, "", _LOCAL_SEED)


## Plays the oracle for the floor the online loader is waiting on: the
## generator's floor, emitted as the oracle's reply would be. False if nothing
## is pending. Resets the loader's private `_pending_floor` so the real request's
## later failure is a no-op (`_retry_or_fail` ignores a floor below zero). The
## emit builds the floor, which fires `notify_entered`'s POST (see `_go_online`).
func _serve_pending_floor() -> bool:
	var loader := _arena.floor_loader
	var floor := loader._pending_floor
	if floor < 0:
		return false
	loader._pending_floor = -1
	loader.floor_loaded.emit(LocalFloorGenerator.build(_WORLD, floor, _LOCAL_SEED))
	return true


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
	assert_str(String(_bot.last_result.get("bottom_answer", ""))).is_equal("go_on")
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR + 1)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)


func _assert_went_back() -> void:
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
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal("bottom-go-back")
	assert_str(String(_bot.last_result.get("status", ""))).is_equal("passed")
	assert_str(String(_bot.last_result.get("bottom_answer", ""))).is_equal("go_back")
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)
