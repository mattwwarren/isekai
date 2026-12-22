extends GdUnitTestSuite

# D-SOCIAL as RFC 0007 B5 rewords it (#324): a player body's will breaks exactly
# as any body's does, and for the break's duration the authority drives it
# through the break state the verb chose, ignoring the player's input until the
# break ends. `test_break_states.gd` covers which verb picks which state; this
# suite covers what a *player* body then does with it, one board step at a time
# (D-TURN), and across a real loopback (D-AUTH).

const _DT := 1.0 / 60.0
const _MOVEMENT_ACTIONS: Array[String] = ["move_left", "move_right", "move_up", "move_down"]
const _POSITION_EPSILON := 1.0
## A long break in ticks, so nothing in a case expires unless the case expires it.
const _LONG_BREAK_MS := 60000
## Well past observe's reach, so a body there is never in anybody's fight.
const _OUT_OF_REACH := Vector2(2000.0, 0.0)
## Below the first player, inside observe's reach of `_enemy` and outside strike's,
## so a second player shares the fight without drawing a tell of its own.
const _SECOND_PLAYER_AT := Vector2(0.0, 120.0)
## Where the loopback's remote body stands, one fight's width from the host.
const _REMOTE_AT := Vector2(2000.0, 0.0)
## Inside strike reach of a body standing at its fight's origin.
const _ENEMY_OFFSET := Vector2(60.0, 0.0)

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	# A bare test arena never runs FloorLoader, and the player's own physics tick
	# holds every body still until a floor is loaded — the same direct-field
	# convention `test_turn_order_multiplayer.gd` uses to drive that tick.
	_arena._floor_loaded = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = _add_enemy("enemy:test", _ENEMY_OFFSET)


func after_test() -> void:
	for action: String in _MOVEMENT_ACTIONS:
		Input.action_release(action)
	Input.action_release("strike")
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_player_broken_by_intimidate_flees_the_breaker() -> void:
	_prime_break(_player, 0.0)
	_enemy.verb_controller.resolve("intimidate", {"target": _player})
	assert_str(_player.will_break_state).is_equal(SocialParams.FLEE_STATE)
	var start := _player.global_position

	# Held straight at the breaker: the break, not the key, decides where it goes.
	Input.action_press("move_right")
	await _run_physics_frames(20)

	(
		assert_float(_player.global_position.x)
		. override_failure_message("a fleeing player walked where the key pointed, not away")
		. is_less(start.x - _POSITION_EPSILON)
	)


func test_player_broken_by_intimidate_ignores_verb_input() -> void:
	_prime_break(_player, 0.0)
	_enemy.verb_controller.resolve("intimidate", {"target": _player})
	assert_str(_player.will_break_state).is_equal(SocialParams.FLEE_STATE)
	EventSink.clear()

	Input.action_press("strike")
	_tick(_player, 1)

	(
		assert_array(_events_by(_player.actor_id, "strike"))
		. override_failure_message("a broken player's strike press still reached the resolver")
		. is_empty()
	)


## A following body takes its board step toward the body it follows (D-TURN).
func test_player_broken_into_follow_steps_toward_the_breaker() -> void:
	var leader := _add_enemy("enemy:leader", Vector2(0.0, 300.0))
	_seed_break(_player, SocialParams.FOLLOW_STATE, leader)
	var start := _player.global_position

	_tick(_player, 1)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a following player did not step toward the body it follows")
		. is_equal_approx(
			start + Vector2.DOWN * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)


## Inside its follow distance a following body holds rather than stepping into
## the body it follows.
func test_player_broken_into_follow_holds_inside_its_follow_distance() -> void:
	var follow := _player.verb_controller.social_params.follow_distance_px
	var leader := _add_enemy("enemy:leader", Vector2(0.0, follow * 0.5))
	assert_float(_player.edge_distance_to(leader)).is_less_equal(follow)
	_seed_break(_player, SocialParams.FOLLOW_STATE, leader)
	var start := _player.global_position

	_tick(_player, 5)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a following player walked into the body it follows")
		. is_equal_approx(start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)


func test_player_broken_into_betray_attacks_the_nearest_ally() -> void:
	var ally := _add_player("player:b", Vector2(-200.0, 0.0))
	_prime_break(_player, 0.0)

	_enemy.verb_controller.resolve("deceive", {"target": _player})

	assert_str(_player.will_break_state).is_equal(SocialParams.BETRAY_STATE)
	(
		assert_str(_player.attention_id)
		. override_failure_message("a betrayed player turns on its own side, not on a monster")
		. is_equal(ally.actor_id)
	)
	EventSink.clear()
	var start := _player.global_position

	_tick(_player, 1)

	(
		assert_vector(_player.global_position)
		. override_failure_message(
			"a betrayed player did not step toward the ally it was turned on"
		)
		. is_equal_approx(
			start + Vector2.LEFT * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)
	ally.global_position = _player.global_position - _ENEMY_OFFSET

	_tick(_player, 1)

	(
		assert_array(_events_by(_player.actor_id, "strike", ally.actor_id))
		. override_failure_message("a betrayed player never struck the ally it was turned on")
		. is_not_empty()
	)


func test_a_players_break_ends_and_input_is_honoured_again() -> void:
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	_expire_break(_player)

	_player.verb_controller._physics_process(_DT)

	assert_str(_player.will_break_state).is_empty()
	(
		assert_str(_player.attention_id)
		. override_failure_message("the break's target outlived the break")
		. is_empty()
	)
	var start := _player.global_position
	Input.action_press("move_down")
	await _run_physics_frames(10)
	(
		assert_float(_player.global_position.y)
		. override_failure_message("a player whose break ended still ignored its movement key")
		. is_greater(start.y + _POSITION_EPSILON)
	)


func test_a_downed_player_never_runs_break_movement() -> void:
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	_player.is_downed = true
	var start := _player.global_position

	Input.action_press("move_down")
	_tick(_player, 10)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a downed body ran its stale break (D-DOWNED)")
		. is_equal_approx(start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)


## D-AUTH: the owning client drives the broken body, the authority owns the
## break, and every peer ends up agreeing on where the body went.
func test_remote_client_sees_the_same_broken_player_movement() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	# The remote body's position is its own client's to predict (D-AUTH); both
	# copies agree on it before the break, or the first replicated position would
	# read as the break's own movement.
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
	)
	var enemy := net.server_arena.floor_spawner.spawn_enemy(
		_REMOTE_AT + _ENEMY_OFFSET, 0, "enemy:breaker"
	)
	enemy.set_physics_process(false)
	await net.pump_until(
		func() -> bool: return net.client_arena.actor_for_id("enemy:breaker") != null
	)
	var start_gap := server_remote.global_position.distance_to(enemy.global_position)

	_seed_break(server_remote, SocialParams.FLEE_STATE, enemy)
	await net.pump_until(
		func() -> bool:
			return (
				server_remote.global_position.distance_to(enemy.global_position) > start_gap + 24.0
			)
	)

	(
		assert_float(server_remote.global_position.distance_to(enemy.global_position))
		. override_failure_message("the authority never saw the broken body flee")
		. is_greater(start_gap + 24.0)
	)
	_expire_break(server_remote)
	await net.pump_until(
		func() -> bool:
			return (
				client_remote.will_break_state.is_empty()
				and client_remote.velocity.is_zero_approx()
				and (
					server_remote.global_position.distance_to(client_remote.global_position)
					< _POSITION_EPSILON
				)
			)
	)
	assert_str(client_remote.will_break_state).is_empty()
	assert_vector(client_remote.global_position).is_equal_approx(
		server_remote.global_position, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)

	net.teardown()


## A2: with nobody on its own side to turn on, a betrayed player holds still,
## exactly as a betrayed square with no target does.
func test_a_players_deceived_betray_target_falls_back_to_no_ally() -> void:
	_prime_break(_player, 0.0)

	_enemy.verb_controller.resolve("deceive", {"target": _player})

	assert_str(_player.will_break_state).is_equal(SocialParams.BETRAY_STATE)
	assert_str(_player.attention_id).is_empty()
	assert_object(_player._attention_target()).is_null()
	EventSink.clear()
	var start := _player.global_position
	Input.action_press("move_down")
	_tick(_player, 10)
	(
		assert_vector(_player.global_position)
		. override_failure_message("a betrayed player with no ally moved")
		. is_equal_approx(start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)
	assert_array(_events_by(_player.actor_id, "strike")).is_empty()


func test_player_broken_into_yield_ignores_held_movement_input() -> void:
	_seed_break(_player, SocialParams.YIELD_STATE, null)
	var start := _player.global_position

	Input.action_press("move_down")
	_tick(_player, 10)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a yielded player walked where the key pointed")
		. is_equal_approx(start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)


## D-TURN: the broken body's movement is one board step, taken on its own turn
## and nobody else's, and that step spends the turn.
func test_player_break_movement_advances_only_on_its_own_turn() -> void:
	var turns := _arena.turn_controller
	turns.enabled = true
	var other := _add_player("player:b", _SECOND_PLAYER_AT)
	turns._begin_or_join_battle(_player)
	turns._begin_or_join_battle(other)
	assert_bool(turns.is_player_turn(_player)).is_true()
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(turns.is_player_turn(other)).is_true()
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	var start := _player.global_position

	_tick(_player, 5)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a broken player moved on somebody else's turn")
		. is_equal_approx(start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)
	other.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(turns.is_player_turn(_player)).is_true()
	var away := (start - _enemy.global_position).normalized()

	_tick(_player, 1)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a broken player's turn was not one board step away")
		. is_equal_approx(
			start + away * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)
	(
		assert_bool(turns.is_player_turn(other))
		. override_failure_message("the broken player's step did not spend its turn")
		. is_true()
	)


## The authority owns the deadline, so the authority ends the break — even for a
## body that has run out of the fight `VerbController`'s combat gate asks about.
func test_a_fled_players_break_still_expires_out_of_combat() -> void:
	_arena.turn_controller.enabled = true
	_enemy.global_position = _OUT_OF_REACH
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	_expire_break(_player)

	_player.verb_controller._physics_process(_DT)

	(
		assert_str(_player.will_break_state)
		. override_failure_message("a break out of combat never expired")
		. is_empty()
	)


## A yielded body has nowhere to go, so its turn is passed rather than held open:
## a held turn would stall the one shared queue (D-ORDER).
func test_a_yielded_player_in_turn_based_mode_passes_its_turns_until_the_break_ends() -> void:
	var turns := _arena.turn_controller
	turns.enabled = true
	turns._begin_or_join_battle(_player)
	assert_bool(turns.is_player_turn(_player)).is_true()
	var turn := turns.turn_index
	_seed_break(_player, SocialParams.YIELD_STATE, null)
	var start := _player.global_position

	_tick(_player, 1)

	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)
	assert_str(_player.will_break_state).is_equal(SocialParams.YIELD_STATE)
	(
		assert_int(turns.turn_index)
		. override_failure_message("a yielded player's turn stalled the queue instead of passing")
		. is_equal(turn + 1)
	)
	assert_int(turns.phase).is_equal(TurnBasedCombat.Phase.PLAYER)

	_expire_break(_player)
	_player.verb_controller._physics_process(_DT)
	assert_str(_player.will_break_state).is_empty()
	assert_bool(turns.is_player_turn(_player)).is_true()
	Input.action_press("move_down")
	_tick(_player, 1)

	(
		assert_vector(_player.global_position)
		. override_failure_message("a player whose yield ended could not take its own step")
		. is_equal_approx(
			start + Vector2.DOWN * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)


## The broken body's tick runs on its owning client, which is not the authority
## for a remote player — so passing its turn has to travel to the server.
func test_a_remote_players_zero_direction_break_reaches_the_server_via_rpc() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	var server_host := net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(1) != null)
	assert_object(server_remote).is_not_null()
	if server_remote == null:
		net.teardown()
		return
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	var turns := net.server_arena.turn_controller
	turns.enabled = true
	net.client_arena.turn_controller.enabled = true
	server_host.global_position = Vector2.ZERO
	# One shared physics space: the client's body must not be pushed off the
	# server's copy of itself, or the authority refuses its pass as a held step.
	client_remote.collision_mask = 0
	# The remote body's position is its own client's to predict (D-AUTH).
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
	)
	# The audit takes the jump as a warp before any hostile is near it.
	await TestSupport.advance_one_physics_frame(net.server_arena)
	(
		assert_vector(net.anchor_of(server_remote))
		. override_failure_message("the audit never took the jump as a warp before the spawns")
		. is_equal_approx(_REMOTE_AT, Vector2.ONE * _POSITION_EPSILON)
	)
	for at: Vector2 in [Vector2.ZERO, _REMOTE_AT]:
		var enemy := net.server_arena.floor_spawner.spawn_enemy(
			at + _ENEMY_OFFSET, 0, "enemy:at-%d" % int(at.x)
		)
		# Disabled whole, so no child pushes it off the client's copy and out of reach.
		enemy.process_mode = Node.PROCESS_MODE_DISABLED
	await net.pump_until(
		func() -> bool:
			return net.client_arena.actor_for_id("enemy:at-%d" % int(_REMOTE_AT.x)) != null
	)
	turns._begin_or_join_battle(server_host)
	turns._begin_or_join_battle(server_remote)
	assert_bool(turns.is_player_turn(server_host)).is_true()
	_seed_break(server_remote, SocialParams.YIELD_STATE, null)
	await net.pump_until(
		func() -> bool: return client_remote.will_break_state == SocialParams.YIELD_STATE
	)
	var turn := turns.turn_index

	turns.request_player_move(server_host.actor_id)
	assert_bool(turns.is_player_turn(server_remote)).is_true()
	await net.pump_until(func() -> bool: return turns.turn_index == turn + 2)

	(
		assert_int(turns.turn_index)
		. override_failure_message("the remote broken player's turn never reached the authority")
		. is_equal(turn + 2)
	)
	assert_bool(turns.is_player_turn(server_host)).is_true()
	assert_str(server_remote.will_break_state).is_equal(SocialParams.YIELD_STATE)

	net.teardown()


## Out of combat `is_player_turn` is a constant `true` (there is no phase to
## cycle it), so the break step's own edge latch is the only thing standing
## between a broken player and a step every physics frame instead of one.
func test_a_players_turn_based_break_out_of_combat_moves_at_most_one_step() -> void:
	_arena.turn_controller.enabled = true
	_enemy.global_position = _OUT_OF_REACH
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	var start := _player.global_position
	var away := (start - _enemy.global_position).normalized()

	_tick(_player, 5)

	(
		assert_vector(_player.global_position)
		. override_failure_message("an out-of-combat break took more than one turn-based step")
		. is_equal_approx(
			start + away * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)


## A flee target sitting exactly where the player stands normalizes to a zero
## direction. `request_player_move_step` quietly refuses a zero direction and
## nothing else notices, so without an explicit check the queue never advances.
func test_a_players_break_step_with_zero_direction_passes_instead_of_stalling() -> void:
	var turns := _arena.turn_controller
	turns.enabled = true
	var other := _add_player("player:b", _SECOND_PLAYER_AT)
	turns._begin_or_join_battle(_player)
	turns._begin_or_join_battle(other)
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(turns.is_player_turn(other)).is_true()
	_seed_break(_player, SocialParams.FLEE_STATE, _enemy)
	_enemy.global_position = _player.global_position
	other.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(turns.is_player_turn(_player)).is_true()
	var turn := turns.turn_index
	var start := _player.global_position

	_tick(_player, 1)

	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)
	(
		assert_int(turns.turn_index)
		. override_failure_message("a zero-direction break step stalled the queue")
		. is_equal(turn + 1)
	)
	assert_bool(turns.is_player_turn(other)).is_true()


## The cooldown already stops a second hit from landing; without an edge check
## on it, a betraying player still spends a fresh strike request every physics
## frame it stays in reach, which off a real connection is a reliable RPC flood.
## Two turns of cooldown, since a cooldown counts the body's own decisions
## (D-COOLDOWN) and a one-turn strike is ready again on the very next one.
func test_a_betraying_players_strike_is_edge_triggered_on_cooldown() -> void:
	_player.verb_controller.verb_params.strike.cooldown_turns = 2
	_enemy.global_position = _player.global_position + _ENEMY_OFFSET
	_seed_break(_player, SocialParams.BETRAY_STATE, _enemy)

	_tick(_player, 5)

	(
		assert_int(_events_by(_player.actor_id, "strike", _enemy.actor_id).size())
		. override_failure_message(
			"a betraying player's strike fired more than once while on cooldown"
		)
		. is_equal(1)
	)


func test_a_players_break_flees_with_no_pursuer_holds_still() -> void:
	_player.movement_component.input_direction = Vector2.RIGHT
	_player.movement_component.speed_scale = 0.5
	var start := _player.global_position

	_player._flee_from(null)
	_player.movement_component._physics_process(_DT)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_float(_player.movement_component.speed_scale).is_equal_approx(1.0, 0.001)
	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)


## A pursuer standing exactly where the player stands normalizes to a zero
## `away` vector — the early return has to stop the movement itself too, or
## whatever direction was already in flight keeps carrying the body.
func test_a_players_break_flee_at_zero_separation_stops_stale_movement() -> void:
	_player.movement_component.input_direction = Vector2.RIGHT
	_player.movement_component.speed_scale = 0.5
	var start := _player.global_position
	_enemy.global_position = start

	_player._flee_from(_enemy)
	_player.movement_component._physics_process(_DT)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_float(_player.movement_component.speed_scale).is_equal_approx(1.0, 0.001)
	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)


## Same stale-movement gap, `_approach`'s own side of the shared hoist.
func test_a_players_break_approach_at_zero_separation_stops_stale_movement() -> void:
	_player.movement_component.input_direction = Vector2.LEFT
	_player.movement_component.speed_scale = 0.5
	var start := _player.global_position
	_enemy.global_position = start

	_player._approach(_enemy)
	_player.movement_component._physics_process(_DT)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_float(_player.movement_component.speed_scale).is_equal_approx(1.0, 0.001)
	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)


## A flee whose pursuer went down has nothing to run from — the fourth place a
## broken body's turn has no direction, and it still has to pass.
func test_a_fled_players_turn_passes_when_its_flee_target_dies_mid_break() -> void:
	var turns := _arena.turn_controller
	turns.enabled = true
	var other := _add_player("player:b", _SECOND_PLAYER_AT)
	# Keeps both players in the fight once `_enemy` is gone, outside strike reach
	# of either so it never draws a tell of its own.
	var keeper := _add_enemy("enemy:keeper", Vector2(0.0, -100.0))
	turns._begin_or_join_battle(_player)
	turns._begin_or_join_battle(other)
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(turns.is_player_turn(other)).is_true()
	_prime_break(_player, 0.0)
	_enemy.verb_controller.resolve("intimidate", {"target": _player})
	assert_str(_player.will_break_state).is_equal(SocialParams.FLEE_STATE)
	assert_str(_player.attention_id).is_equal(_enemy.actor_id)
	_enemy.hp = 0.0
	other.verb_controller.resolve("observe", {"target": keeper})
	assert_bool(turns.is_player_turn(_player)).is_true()
	var turn := turns.turn_index
	var start := _player.global_position

	_tick(_player, 1)

	assert_vector(_player.global_position).is_equal_approx(
		start, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)
	(
		assert_int(turns.turn_index)
		. override_failure_message("a flee with no pursuer left stalled the queue")
		. is_equal(turn + 1)
	)
	assert_bool(turns.is_player_turn(other)).is_true()


## D-AUTH: `_leave_break_state` and `_on_break_entered` run on the authority
## only, so a remote client's held-key latch has to be cleared by the break
## arriving through replication instead.
func test_a_remote_clients_held_turn_move_latch_clears_when_a_break_arrives_by_replication(
) -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	client_remote.set_physics_process(false)
	client_remote._turn_move_held = true

	# YIELD, not FLEE or FOLLOW: those re-set the latch in the same tick.
	_seed_break(server_remote, SocialParams.YIELD_STATE, null)
	await net.pump_until(
		func() -> bool: return client_remote.will_break_state == SocialParams.YIELD_STATE
	)
	client_remote._physics_process(_DT)

	(
		assert_bool(client_remote._turn_move_held)
		. override_failure_message("a break arriving by replication left the move latch held")
		. is_false()
	)
	net.teardown()


func test_a_remote_clients_first_post_break_step_is_not_eaten_by_a_stale_latch() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	client_remote.set_physics_process(false)
	# Both arenas share one physics world, so the server's copy of the body sits
	# on the client's and would push it back out of the step.
	_make_bodies_intangible([server_remote])
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
	)
	_seed_break(server_remote, SocialParams.YIELD_STATE, null)
	await net.pump_until(
		func() -> bool: return client_remote.will_break_state == SocialParams.YIELD_STATE
	)
	client_remote._physics_process(_DT)
	client_remote._turn_move_held = true
	_expire_break(server_remote)
	await net.pump_until(func() -> bool: return client_remote.will_break_state.is_empty())

	Input.action_press("move_right")
	var start := client_remote.global_position
	client_remote._physics_process(_DT)

	(
		assert_float(client_remote.global_position.x - start.x)
		. override_failure_message("a stale latch ate the first step after the break")
		. is_equal_approx(PlayerActor.TURN_MOVE_STEP_PX, _POSITION_EPSILON)
	)
	net.teardown()


## The authority rewrites the deadline on a re-break into the state already
## held, so the state string alone would never show the transition.
func test_a_re_break_into_the_same_state_resets_the_remote_latch() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	client_remote.set_physics_process(false)
	_seed_break(server_remote, SocialParams.YIELD_STATE, null)
	await net.pump_until(
		func() -> bool: return client_remote.will_break_state == SocialParams.YIELD_STATE
	)
	client_remote._physics_process(_DT)
	client_remote._turn_move_held = true

	server_remote.will_break_until_ms += 1000
	await net.pump_until(
		func() -> bool:
			return client_remote.will_break_until_ms == server_remote.will_break_until_ms
	)
	client_remote._physics_process(_DT)

	(
		assert_bool(client_remote._turn_move_held)
		. override_failure_message("a same-state re-break left the move latch held")
		. is_false()
	)
	net.teardown()


## D-AUTH keeps the server as the gate; this only saves the network. A remote
## client cannot read its own cooldown or the turn phase, so it asks once per
## beat (`beat_playback_started`) rather than once per physics frame. The server
## controller stays disabled: a refused swing is itself a spent decision, and an
## enabled one would fire a beat per refusal and measure round-trip cadence.
func test_a_remote_betrayer_in_reach_sends_at_most_one_strike_request_per_beat() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	var server_host := net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(1) != null)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	net.client_arena.turn_controller.enabled = true
	client_remote.set_physics_process(false)
	server_host.set_physics_process(false)
	_make_bodies_intangible(
		[server_remote, server_host, net.client_arena.actor_for_peer(1), client_remote]
	)
	server_host.global_position = _REMOTE_AT + _ENEMY_OFFSET
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return (
				server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
				and (
					net.client_arena.actor_for_peer(1).global_position.distance_to(
						server_host.global_position
					)
					< _POSITION_EPSILON
				)
			)
	)
	server_remote.cooldowns["strike"] = 1000
	_seed_break(server_remote, SocialParams.BETRAY_STATE, server_host)
	await net.pump_until(
		func() -> bool:
			return (
				client_remote.will_break_state == SocialParams.BETRAY_STATE
				and client_remote.attention_id == server_host.actor_id
			)
	)
	EventSink.clear()

	await _tick_client_with_pumps(net, client_remote, 30)
	var first := _events_by(server_remote.actor_id, "strike", server_host.actor_id)
	(
		assert_int(first.size())
		. override_failure_message("expected exactly one strike request before the first beat")
		. is_equal(1)
	)
	if not first.is_empty():
		assert_str(String(first[0]["outcome"])).is_equal("fail")

	net.server_arena.turn_controller._broadcast_beat_playback.rpc(0, 1)
	await net.pump_until(func() -> bool: return not client_remote._betray_request_latched)
	await _tick_client_with_pumps(net, client_remote, 30)

	(
		assert_int(_events_by(server_remote.actor_id, "strike", server_host.actor_id).size())
		. override_failure_message("expected exactly one more strike request after the beat")
		. is_equal(2)
	)
	net.teardown()


func test_a_beat_re_arms_the_remote_betrayal_latch() -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	net.client_arena.turn_controller.enabled = true
	client_remote.set_physics_process(false)
	client_remote._betray_request_latched = true
	# One tick connects the beat signal, the same way the game does.
	client_remote._physics_process(_DT)
	client_remote._betray_request_latched = true

	net.client_arena.turn_controller.beat_playback_started.emit(0, 1)

	(
		assert_bool(client_remote._betray_request_latched)
		. override_failure_message("a beat did not re-arm the betrayal request latch")
		. is_false()
	)
	net.teardown()


## R1: the latch is only for a controller that produces beats. A disabled one
## never emits `beat_playback_started`, so latching would silence the betrayer.
func test_a_remote_betrayer_with_the_turn_controller_disabled_keeps_the_local_cooldown_read(
) -> void:
	var net := NetLoopback.new(get_tree())
	var client_remote := (await net.spawn_client_owned_player()) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	var server_host := net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(1) != null)
	net.server_arena._floor_loaded = true
	net.client_arena._floor_loaded = true
	client_remote.set_physics_process(false)
	server_host.set_physics_process(false)
	_make_bodies_intangible(
		[server_remote, server_host, net.client_arena.actor_for_peer(1), client_remote]
	)
	server_host.global_position = _REMOTE_AT + _ENEMY_OFFSET
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return (
				server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
				and (
					net.client_arena.actor_for_peer(1).global_position.distance_to(
						server_host.global_position
					)
					< _POSITION_EPSILON
				)
			)
	)
	_seed_break(server_remote, SocialParams.BETRAY_STATE, server_host)
	await net.pump_until(
		func() -> bool:
			return (
				client_remote.will_break_state == SocialParams.BETRAY_STATE
				and client_remote.attention_id == server_host.actor_id
			)
	)

	client_remote._physics_process(_DT)

	(
		assert_bool(client_remote._betray_request_latched)
		. override_failure_message("a disabled turn controller took the beat latch")
		. is_false()
	)
	net.teardown()


## Both loopback arenas share one physics world, so a body's copy on the other
## side sits on it and depenetrates it. Only positions matter to these cases.
func _make_bodies_intangible(bodies: Array) -> void:
	for body: PlayerActor in bodies:
		body.collision_layer = 0
		body.collision_mask = 0


## `frames` client ticks with the loopback pumped between each, so a request the
## client sends has time to reach the server before the next tick.
func _tick_client_with_pumps(net: NetLoopback, client_body: PlayerActor, frames: int) -> void:
	for _frame: int in frames:
		client_body._physics_process(_DT)
		await get_tree().process_frame
	await net.pump_until(func() -> bool: return true)


## Real physics frames, for a case where a body has to actually walk:
## `move_and_slide` called outside one steps by the *process* delta, which a
## headless run keeps nowhere near the physics tick's fixed 1/60s.
func _run_physics_frames(frames: int) -> void:
	for _frame: int in frames:
		await get_tree().physics_frame
	await get_tree().process_frame


## Both halves of one physics frame for `body`, called directly, in the order the
## engine runs them: the actor's own tick decides the input, then its movement
## child applies it. Only for a case whose outcome does not depend on the frame's
## delta — a body held still, or a turn-based board step of a fixed length.
func _tick(body: PlayerActor, frames: int) -> void:
	for _frame: int in frames:
		body._physics_process(_DT)
		body.movement_component._physics_process(_DT)


## Every body is placed *before* it enters the tree. A kinematic body's first
## transform lands in the physics space at once, but a later move waits for the
## next physics step — so a body moved after `add_child` would leave a ghost of
## itself where it entered, for the direct `_tick` calls here to collide with.
func _add_player(actor_id: String, at: Vector2) -> PlayerActor:
	var body: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	body.owner_peer_id = 2
	body.position = at
	_arena.actors.add_child(body, true)
	return body


## Driven only by the direct calls a case makes: its own tick would spend its
## first-aggro intimidate on a player the moment a frame runs.
func _add_enemy(actor_id: String, at: Vector2) -> EnemySquare:
	var body: EnemySquare = auto_free(TestSupport.make_enemy(actor_id))
	body.position = at
	_arena.actors.add_child(body, true)
	body.set_physics_process(false)
	return body


## A break as `SocialResolution._break_will` leaves it, without the verb: the state, a long
## deadline on the clock (D-WALL), and whom the break points at.
func _seed_break(body: Actor, state: String, target: Actor) -> void:
	body.will_break_state = state
	body.will_break_until_ms = Arena.now_tick_of(body) + _LONG_BREAK_MS
	body.attention_id = "" if target == null else target.actor_id


## The clock has reached the break's deadline — pulled in to now rather than the
## clock pushed out, so nothing else keyed on the tick moves with it.
func _expire_break(body: Actor) -> void:
	body.will_break_until_ms = Arena.now_tick_of(body)


## Leaves `target` one point of will short of breaking under `_enemy`'s next social
## verb, with no wisdom to soften it. Local rather than shared: the three existing
## `_prime_break` copies differ in shape, and each primes an enemy, not a player.
func _prime_break(target: PlayerActor, disposition: float) -> void:
	_enemy.mana_component.reset()
	_enemy.cooldowns.clear()
	target.disposition = disposition
	target.wis = 0.0
	target.will = 1.0
	target.will_break_state = ""
	target.will_break_until_ms = 0
	target.dialogue_affordance_open = false


func _events_by(actor_id: String, verb: String, target_id: String = "") -> Array:
	var matches: Array = []
	for event: Dictionary in EventSink.events():
		if event["actor"] != actor_id or event["verb"] != verb:
			continue
		if not target_id.is_empty() and event["target"] != target_id:
			continue
		matches.append(event)
	return matches
