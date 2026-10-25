extends GdUnitTestSuite

## #346: `--bot=full-run` takes exactly one 32px step in turn-based mode, then
## permanently stalls, because `_drive_to()`'s only movement mechanism is a
## held `Input.action_press` — real-time-only. `PlayerActor._poll_turn_move()`
## is edge-latched: it fires once per rising edge and blocks until the
## direction returns to zero, which the bot's held key never does. The fix
## routes bot movement through `TurnBasedCombat.request_player_move_step()`,
## the same turn-gated call `TouchControls._press_turn_move()` already uses.
## Since RFC 0009 B5 deleted the real-time launch flag, that is the bot's only
## movement path.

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


## #772: the stairs up stand 72px from the entry room's centre on both axes, which
## a 32px step from an arbitrary start cannot land on. Closing a 12px offset by a
## whole step overshoots to 20px the other side and back, so the bot has to count
## anything within half a step as lined up, or it oscillates beside the trigger
## for the rest of the run.
func test_driving_to_an_off_grid_destination_converges_instead_of_oscillating() -> void:
	var destination := Vector2(-72.0, -72.0)
	_player.global_position = Vector2(-51.82588, 0.0)

	for _frame in 12:
		_bot._drive_to(destination, FullRunBot.STEP_ALIGN_PX)

	(
		assert_float(_player.global_position.distance_to(destination))
		. override_failure_message("the bot is still %s from the stairs" % _player.global_position)
		. is_less_equal(FullRunBot.TRIGGER_EPSILON_PX)
	)


## #459: a room of odd tile height has its centre on a half tile, 16px off the
## 32px grid the body stands on. With the default lined-up margin under half a
## step, the step that closes the 16px overshoots to 16px the other side, and the
## body oscillates across the row with x frozen (seed 1, `room:4`, h=9).
func test_driving_to_a_half_tile_room_centre_converges() -> void:
	var destination := Vector2(384.0, 592.0)
	_player.global_position = Vector2(0.0, 544.0)

	for _frame in 20:
		_bot._drive_to(destination)

	(
		assert_float(_player.global_position.x)
		. override_failure_message("x never advanced: %s" % _player.global_position)
		. is_greater(0.0)
	)
	(
		assert_float(_player.global_position.distance_to(destination))
		. override_failure_message(
			"the bot is still %s from the room centre" % _player.global_position
		)
		. is_less_equal(FullRunBot.ROOM_EPSILON_PX)
	)


## #459: a persona that never moves stood in floor 2's row, and the bot pushed
## into it until the stall guard failed the run. A body in the way is stepped
## round: a sidestep, a few steps on the old heading, then the route again.
func test_a_body_in_the_way_is_walked_around() -> void:
	var destination := Vector2(704.0, 0.0)
	_player.collision_mask = PhysicsLayers.ACTOR_AND_WALL
	auto_free(TestSupport.add_static_blocker(_arena, Vector2(276.0, 0.0)))
	await TestSupport.advance_one_physics_frame(self)

	for _frame in 30:
		_bot._drive_to(destination)

	(
		assert_float(_player.global_position.distance_to(destination))
		. override_failure_message("the body stopped at %s" % _player.global_position)
		. is_less_equal(FullRunBot.TRIGGER_EPSILON_PX)
	)


## A step that slides a few pixels into a body still reports `moved`
## (`MovementComponent.turn_step` counts anything over 0.001px), and
## depenetration drift keeps it doing so. Blocked is what the body did not
## cover, so the second decision against a body 8px ahead is a sidestep.
func test_a_partial_slide_against_a_body_counts_as_blocked() -> void:
	_player.collision_mask = PhysicsLayers.ACTOR_AND_WALL
	auto_free(TestSupport.add_static_blocker(_arena, Vector2(32.0, 0.0)))
	await TestSupport.advance_one_physics_frame(self)

	for _frame in 2:
		_bot._drive_to(Vector2(704.0, 0.0))

	(
		assert_float(absf(_player.global_position.y))
		. override_failure_message(
			"the body kept pushing at the blocker: %s" % _player.global_position
		)
		. is_equal_approx(PlayerActor.TURN_MOVE_STEP_PX, 0.5)
	)


## The detour is bounded: boxed in on all four sides, the bot sidesteps up to
## its cap and stops, and the room-arrival stall guard fails the run loud under
## its ordinary reason rather than the bot sidestepping for ever.
func test_a_detour_with_no_way_round_gives_up_and_the_stall_guard_fails_loud() -> void:
	var target_room := "room:far"
	_arena.floor_state.room_centers = {target_room: Vector2(704.0, 0.0)}
	_player.collision_mask = PhysicsLayers.ACTOR_AND_WALL
	for at: Vector2 in [Vector2(26, 0), Vector2(-26, 0), Vector2(0, 26), Vector2(0, -26)]:
		auto_free(TestSupport.add_static_blocker(_arena, at))
	await TestSupport.advance_one_physics_frame(self)

	for _frame in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES + 2:
		_bot._advance_to_room_or_stall(target_room, FullRunBot.STUCK_NAVIGATING)
		if _bot._finished:
			break

	(
		assert_str(String(_bot.last_result.get("reason", "")))
		. override_failure_message("the bot never failed loud: %s" % _bot.last_result)
		. is_equal("%s:%s" % [FullRunBot.STUCK_NAVIGATING, target_room])
	)
	(
		assert_int(_bot._detour_sidesteps)
		. override_failure_message("the detour was not bounded")
		. is_equal(FullRunBot.DETOUR_SIDESTEPS_MAX)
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
