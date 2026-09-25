extends GdUnitTestSuite

## #346: `--bot=full-run` takes exactly one 32px step in turn-based mode, then
## permanently stalls, because `_drive_to()`'s only movement mechanism is a
## held `Input.action_press` — real-time-only. `PlayerActor._poll_turn_move()`
## is edge-latched: it fires once per rising edge and blocks until the
## direction returns to zero, which the bot's held key never does. The fix
## routes bot movement through `TurnBasedCombat.request_player_move_step()`,
## the same turn-gated call `TouchControls._press_turn_move()` already uses,
## whenever `_arena.turn_controller.enabled`.

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.collision_layer = 0
	_player.collision_mask = 0
	_bot = auto_free(FullRunBot.new())
	_bot.quit_on_finish = false
	_bot.actor = _player
	add_child(_bot)
	_bot._arena = _arena


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	TestSupport.assert_input_flag_clear(self)


func test_drive_to_steps_the_body_through_request_player_move_step_in_turn_based_mode() -> void:
	var before := _player.global_position

	_bot._drive_to(Vector2(500.0, 0.0))

	(
		assert_float(_player.global_position.x)
		. override_failure_message(
			"expected a single turn-gated board step, not real-time movement"
		)
		. is_equal_approx(before.x + PlayerActor.TURN_MOVE_STEP_PX, 0.001)
	)
	(
		assert_bool(Input.is_action_pressed(FullRunBot.MOVE_RIGHT_ACTION))
		. override_failure_message(
			"turn-based movement must route through request_player_move_step, not held Input"
		)
		. is_false()
	)


## The direct falsifier for the #346 bug: pre-fix, the held-`Input.action_press`
## path satisfies the edge-latched `_poll_turn_move()` exactly once and then
## stalls forever, so a loop of repeated bot frames would stop making progress
## after the first call.
func test_drive_to_keeps_progressing_across_repeated_bot_frames_in_turn_based_mode() -> void:
	for _bot_frame in 20:
		_bot._drive_to(Vector2(300.0, 0.0))

	(
		assert_float(_player.global_position.x)
		. override_failure_message(
			"the bot stalled after its first step instead of progressing across frames"
		)
		. is_greater(FullRunBot.TRIGGER_EPSILON_PX)
	)


func test_drive_to_still_uses_held_input_when_realtime() -> void:
	_arena.turn_controller.enabled = false
	var before := _player.global_position

	_bot._drive_to(Vector2(500.0, 0.0))

	(
		assert_bool(Input.is_action_pressed(FullRunBot.MOVE_RIGHT_ACTION))
		. override_failure_message("the real-time path must still hold the movement key")
		. is_true()
	)
	(
		assert_vector(_player.global_position)
		. override_failure_message(
			"a unit call to _drive_to() must not itself move the body in real-time mode"
		)
		. is_equal(before)
	)
