extends GdUnitTestSuite

# #497 (D-AUTH, D-TURN, D-ORDER): a remote body's position is its owning peer's
# prediction, and the server accepts it only as a legal step. An off-turn step
# is reverted and the owner corrected, a step in or into a fight is held until
# its move RPC pairs it, a held step is reverted before any other turn-spending
# decision resolves, and out of a fight the server measures the walk itself.
# Every case drives a real ENet loopback. Most client steps are direct position
# writes because NetLoopback shares one physics space between its two worlds.

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## Ticket test 1. Also Deferred Premise 3: nothing but the server's own physics
## tick runs here, so the revert proves the per-tick audit runs on the loopback.
func test_an_off_turn_step_is_reverted_with_no_rpc_at_all() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var hp := server_remote.hp

	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(turns.turn_index).is_equal(1)
	assert_object(turns._turn_player).is_same(fight["server_host"])
	assert_float(server_remote.hp).is_equal(hp)
	assert_bool(turns._turn_queue.has(server_remote)).is_true()
	assert_bool(turns.is_combat_for(server_remote)).is_true()


func test_an_off_turn_step_with_its_rpc_is_reverted_in_either_order() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]

	(fight["client_remote"] as PlayerActor).position = NetLoopback.REMOTE_AT + NetLoopback.STEP
	_net.request_move(server_remote)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	await _net.advance_frames(self, 3)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(turns.turn_index).is_equal(1)

	_net.request_move(server_remote)
	await _net.advance_frames(self, 3)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	await _net.advance_frames(self, 3)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(turns.turn_index).is_equal(1)
	assert_object(turns._turn_player).is_same(fight["server_host"])


## Regression pin and Deferred Premise 1: the move RPC lands before its step,
## and the step it leaves credit for is kept.
func test_a_legal_step_whose_rpc_arrives_first_is_kept_for_one_turn() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	_net.open_the_remotes_turn(self, fight)

	_net.request_move(fight["server_remote"])
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 5)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	assert_int(turns.turn_index).is_equal(3)


## Regression pin and Deferred Premise 1: the step lands first, is held, and
## its RPC pairs it for exactly one turn.
func test_a_legal_step_that_arrives_before_its_rpc_is_kept_for_one_turn() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	_net.open_the_remotes_turn(self, fight)

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)
	_net.request_move(fight["server_remote"])
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	await _net.advance_frames(self, 5)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	assert_int(turns.turn_index).is_equal(3)


func test_a_remote_step_is_paired_to_its_destination_before_another_can_be_predicted() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	_net.open_the_remotes_turn(self, fight)
	var client_remote: PlayerActor = fight["client_remote"]
	var client_turns := _net.client_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var target := NetLoopback.REMOTE_AT + Vector2.DOWN * PlayerActor.TURN_MOVE_STEP_PX

	# The loopback's host and client share one physics space, so mirror the
	# owner's predicted destination directly as the network replicator does.
	client_remote.global_position = target
	client_turns.player_move_resolved(client_remote)
	assert_bool(client_remote._remote_move_pending).is_true()
	var predicted := client_remote.global_position
	(
		assert_bool(client_turns.request_player_move_step(client_remote, Vector2.RIGHT))
		. override_failure_message("a second combat step predicted before the first was paired")
		. is_false()
	)
	assert_vector(client_remote.global_position).is_equal_approx(predicted, NetLoopback.NEAR)

	await _net.pump_until(
		func() -> bool:
			return (
				not client_remote._remote_move_pending
				and server_remote.global_position.distance_to(target) < TestSupport.POSITION_EPSILON
			)
	)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(target, NetLoopback.NEAR)
	assert_bool(client_remote._remote_move_pending).is_false()
	assert_int(_net.server_arena.turn_controller.turn_index).is_equal(3)


func test_the_audit_pairs_a_step_predicted_from_an_npc_overlap() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]
	var client_turns := _net.client_arena.turn_controller
	client_remote.movement_component.set_physics_process(false)
	var npc := _net.server_arena.floor_spawner._spawn_npc(NetLoopback.REMOTE_AT, {}, "npc:overlap")
	# Leave the client's real collision shapes live in the shared test world.
	server_remote.collision_layer = 0
	npc.collision_layer = 0
	npc.movement_component.set_physics_process(false)
	var client_npc := await _net.client_actor_when(
		"npc:overlap", func(_actor: Actor) -> bool: return true
	)
	assert_object(client_npc).is_not_null()
	if client_npc == null:
		return
	_net.open_the_remotes_turn(self, fight)
	await _net.pump_until(func() -> bool: return client_remote.turn_input_allowed)
	await TestSupport.advance_one_physics_frame(self)
	assert_vector(client_remote.global_position).is_equal_approx(
		client_npc.global_position, NetLoopback.NEAR
	)

	assert_bool(client_turns.request_player_move_step(client_remote, Vector2.DOWN)).is_true()
	var target := NetLoopback.REMOTE_AT + Vector2.DOWN * PlayerActor.TURN_MOVE_STEP_PX
	assert_vector(client_remote.global_position).is_equal_approx(target, NetLoopback.NEAR)
	await _net.pump_until(func() -> bool: return not client_remote._remote_move_pending)

	_net.assert_at(self, fight, target)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(target, NetLoopback.NEAR)
	assert_int(_net.server_arena.turn_controller.turn_index).is_equal(3)


func test_an_rpc_first_step_past_the_leash_is_reverted_after_the_rpc_spends_the_turn() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	_net.open_the_remotes_turn(self, fight)

	_net.request_move(fight["server_remote"])
	(fight["client_remote"] as PlayerActor).position = (
		NetLoopback.REMOTE_AT + NetLoopback.STEP * 2.0
	)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(turns.turn_index).is_equal(3)
	assert_object(turns._turn_player).is_same(fight["server_host"])


## The ticket's "never notifies": out of a fight the server measures the walk.
func test_a_walk_out_of_a_fight_is_charged_from_the_measured_distance() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var tick := turns.current_tick
	var taken := server_remote.turns_taken

	for _step: int in 3:
		await _net.displace(fight, NetLoopback.STEP)
		await _net.advance_frames(self, 1)

	assert_int(turns.current_tick).is_equal(tick + 3 * TimelineClock.interval(server_remote))
	assert_int(server_remote.turns_taken).is_equal(taken + 3)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP * 3.0)


func test_a_remote_out_of_combat_move_is_acked_and_recharges_mana() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	await _without_battle()
	var turns := _net.server_arena.turn_controller
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	server_remote.mana_component.current = 0.0
	var tick := turns.current_tick
	var target := NetLoopback.REMOTE_AT + Vector2.DOWN * PlayerActor.TURN_MOVE_STEP_PX

	client_remote.global_position = target
	_net.client_arena.turn_controller.player_move_resolved(client_remote)
	await _net.pump_until(
		func() -> bool:
			return (
				not client_remote._remote_move_pending
				and server_remote.global_position.distance_to(target) < TestSupport.POSITION_EPSILON
			)
	)

	assert_int(turns.current_tick).is_equal(tick + TimelineClock.interval(server_remote))
	assert_float(server_remote.mana_component.current).is_equal_approx(12.6, 0.001)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(target, NetLoopback.NEAR)


## Ticket test 2: the notify RPC is gone, and a spam of move RPCs with no step
## spends nothing and leaves no credit that outlives its window.
func test_a_spam_of_move_rpcs_spends_nothing_and_its_credit_expires() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	assert_bool(turns.has_method("notify_remote_move_step")).is_false()
	var tick := turns.current_tick
	var taken := server_remote.turns_taken

	for _spam: int in 5:
		_net.request_move(server_remote)
	await _net.advance_frames(self, RemoteStepAudit.WITNESS_WINDOW_TICKS + 2)

	assert_int(turns.current_tick).is_equal(tick)
	assert_int(turns.turn_index).is_equal(1)
	assert_int(server_remote.turns_taken).is_equal(taken)
	_net.add_hostile_beside_reach(self, fight)
	await _net.hold_step(self, fight)


## R15: with no battle running a spam leaves no credit, and the step into reach
## that follows is paired by the audit as the opener, not taken free.
func test_a_spam_with_no_battle_running_leaves_no_credit_for_a_step_into_reach() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	await _without_battle()
	_net.add_hostile_beside_reach(self, fight)
	var tick := turns.current_tick
	var taken := server_remote.turns_taken

	for _spam: int in 5:
		_net.request_move(server_remote)
	await _net.advance_frames(self, 3)
	assert_bool(turns._battle_started).is_false()
	assert_int(turns.current_tick).is_equal(tick)
	assert_int(server_remote.turns_taken).is_equal(taken)

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	_assert_paired_as_opener(fight, taken)


func test_a_spam_of_steps_is_charged_only_for_what_was_measured() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken

	for delta: Vector2 in [
		NetLoopback.STEP, -NetLoopback.STEP, NetLoopback.STEP, -NetLoopback.STEP
	]:
		await _net.displace(fight, delta)
		await _net.advance_frames(self, 1)
	assert_int(server_remote.turns_taken).is_equal(taken + 4)

	var far := NetLoopback.REMOTE_AT + Vector2(200.0, 0.0)
	await _net.displace(fight, far - NetLoopback.REMOTE_AT)
	await _net.advance_frames(self, 3)
	_net.assert_at(self, fight, far)
	assert_int(server_remote.turns_taken).is_equal(taken + 4)


## Regression pin: a floor join or relocation arrives as a big client-authored
## jump out of any fight, and is neither reverted nor charged.
func test_a_big_jump_out_of_a_fight_is_not_reverted_or_charged() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	var far := NetLoopback.REMOTE_AT + Vector2(1000.0, 500.0)

	await _net.displace(fight, far - NetLoopback.REMOTE_AT)
	await _net.advance_frames(self, 3)

	_net.assert_at(self, fight, far)
	assert_int(server_remote.turns_taken).is_equal(taken)


## R6: a step held for its move RPC never resolves a verb at the displaced spot.
func test_a_held_step_is_reverted_before_a_verb_resolves() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var hostile := _net.server_arena.actor_for_id("enemy:at-2000")
	_net.open_the_remotes_turn(self, fight)
	await _net.hold_step(self, fight)
	var events := EventSink.events().size()
	var hp := hostile.hp
	var taken := server_remote.turns_taken

	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, 2, taken)
	assert_int(EventSink.events().size()).is_equal(events)
	assert_float(hostile.hp).is_equal(hp)
	assert_object(turns._turn_player).is_same(server_remote)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	assert_int(turns.turn_index).is_equal(3)


func test_a_held_step_is_reverted_before_a_pass_resolves() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	_net.open_the_remotes_turn(self, fight)
	await _net.hold_step(self, fight)
	var taken := server_remote.turns_taken

	_net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_remote.actor_id)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, 2, taken)
	assert_array(_net.server_arena.turn_controller._turn_queue).contains_exactly(
		[server_remote, fight["server_host"]]
	)


func test_a_held_step_is_reverted_before_a_call_out_answer_resolves() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	TestSupport.down_player(self, server_host, TestSupport.ROOMY_CEILING)
	turns.request_downed_action(server_host.actor_id, DownedResolver.CALL_OUT)
	assert_bool(server_host.awaiting_call_out).is_true()
	await _net.pump_until(func() -> bool: return turns._turn_player == server_remote)
	var turn := turns.turn_index
	await _net.hold_step(self, fight)
	var taken := server_remote.turns_taken

	_net.client_arena.turn_controller.request_answer_call_out.rpc_id(
		1, server_remote.actor_id, server_host.actor_id
	)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, turn, taken)
	assert_bool(server_host.is_downed).is_true()


## R7(f): a bump's credit is spent or gone before the body's next turn.
func test_a_bumps_credit_does_not_carry_into_a_later_off_turn_step() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	_net.open_the_remotes_turn(self, fight)

	_net.request_move(fight["server_remote"])
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	await _net.advance_frames(self, RemoteStepAudit.WITNESS_WINDOW_TICKS + 2)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(turns.turn_index).is_equal(3)


## R15: with no battle running a bump spends nothing and leaves no credit, so
## the step into reach after it is the opener's decision, not a free rebase.
func test_a_bump_with_no_battle_running_leaves_the_next_step_to_open_the_fight() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	await _without_battle()
	_net.add_hostile_beside_reach(self, fight)
	var taken := server_remote.turns_taken

	_net.request_move(server_remote)
	await _net.advance_frames(self, 3)
	assert_bool(turns._battle_started).is_false()
	assert_int(server_remote.turns_taken).is_equal(taken)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	_assert_paired_as_opener(fight, taken)


## Deferred Premise 4: the move RPC settles its step before the verb behind it
## on the same reliable channel, so the verb is refused off turn, not reverted.
func test_a_paired_step_followed_at_once_by_a_verb_is_kept() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	_net.open_the_remotes_turn(self, fight)
	var taken := server_remote.turns_taken
	var to := NetLoopback.REMOTE_AT + NetLoopback.STEP

	# No audit tick until the step has arrived; the RPC handlers run regardless.
	_net.hold_audit(true)
	client_remote.position = to
	_net.request_move(server_remote)
	client_remote.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, {})
	await _net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(to) < TestSupport.POSITION_EPSILON
	)
	_net.hold_audit(false)
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	await _net.advance_frames(self, 5)

	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)
	assert_int(turns.turn_index).is_equal(3)
	assert_int(server_remote.turns_taken).is_equal(taken + 1)


## The R6 gate keys on the verb that will resolve: a stance press a backlash
## turns into Strike reverts a held step; a Strike it turns into a stance does not.
func test_a_backlashed_verb_is_gated_by_what_it_resolves_as() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	var hostile := _net.server_arena.actor_for_id("enemy:at-2000")
	_net.open_the_remotes_turn(self, fight)
	_substitute(server_remote, VerbParams.SPRINT, VerbParams.STRIKE)
	await _net.hold_step(self, fight)
	var events := EventSink.events().size()
	var hp := hostile.hp
	var taken := server_remote.turns_taken

	client_remote.verb_controller.request_verb.rpc_id(1, VerbParams.SPRINT, {})
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, 2, taken)
	assert_int(EventSink.events().size()).is_equal(events)
	assert_float(hostile.hp).is_equal(hp)

	_substitute(server_remote, VerbParams.STRIKE, VerbParams.SPRINT)
	await _net.hold_step(self, fight)
	client_remote.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, {})
	await _net.advance_frames(self, 3)

	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_true()
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	assert_int(turns.turn_index).is_equal(2)


## R9: a step into reach is held like a step in a fight, so a verb cannot ride
## a free reposition.
func test_a_step_into_reach_is_reverted_before_a_verb_resolves() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var hostile := _net.add_hostile_beside_reach(self, fight)
	await _net.hold_step(self, fight)
	var hp := hostile.hp
	var events := EventSink.events().size()
	var taken := server_remote.turns_taken

	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, 1, taken)
	assert_bool(turns._turn_queue.has(server_remote)).is_false()
	assert_int(EventSink.events().size()).is_equal(events)
	assert_float(hostile.hp).is_equal(hp)


## R15: with no battle running the audit pairs the step into reach as the
## opener on its own tick, so the verb after it is a second decision that pays.
func test_a_step_into_reach_with_no_battle_opens_the_fight_before_a_verb() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	await _without_battle()
	_net.add_hostile_beside_reach(self, fight)
	var taken := server_remote.turns_taken

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)
	_assert_paired_as_opener(fight, taken)

	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.pump_until(func() -> bool: return turns.turn_index == 3)
	assert_int(turns.turn_index).is_equal(3)
	assert_int(server_remote.turns_taken).is_equal(taken + 2)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


func test_a_step_into_reach_is_reverted_before_a_pass_resolves() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	_net.add_hostile_beside_reach(self, fight)
	await _net.hold_step(self, fight)
	var taken := server_remote.turns_taken

	_net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_remote.actor_id)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, 1, taken)
	assert_bool(_net.server_arena.turn_controller._turn_queue.has(server_remote)).is_false()


## R9: the one step by which a body joins a running fight spends nobody's turn,
## and once queued it waits like anyone else.
func test_a_step_into_a_running_fight_joins_it_without_spending_anyones_turn() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	_net.add_hostile_beside_reach(self, fight)
	var host_taken := server_host.turns_taken
	var host_tells := turns.pending_attack_count(server_host)
	await _net.hold_step(self, fight)

	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return turns._turn_queue.has(server_remote))

	assert_object(turns._turn_player).is_same(server_host)
	assert_int(turns.turn_index).is_equal(1)
	assert_int(server_host.turns_taken).is_equal(host_taken)
	assert_int(turns.pending_attack_count(server_host)).is_equal(host_tells)
	assert_array(turns._turn_queue).contains_exactly([server_host, server_remote])
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)
	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_false()

	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


## Deferred Premise 1 for a step into a running fight, position first: the RPC
## pairs the held step and queues the body, and its off-turn verb after that is
## refused, not reverted, because no stale hold is left.
func test_a_step_into_a_running_fight_then_its_rpc_is_paired() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	_net.add_hostile_beside_reach(self, fight)

	await _net.hold_step(self, fight)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return turns._turn_queue.has(server_remote))
	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.advance_frames(self, 3)

	_assert_joined_off_turn(fight)


## Deferred Premise 1, RPC first: the join leaves credit for the step behind it,
## and the body enters the queue at its next decision, the verb.
func test_a_step_into_a_running_fight_after_its_rpc_is_kept() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	_net.add_hostile_beside_reach(self, fight)

	# Held until `displace` releases: the credit must outlast the wait for the RPC.
	_net.hold_audit(true)
	_net.request_move(server_remote)
	await _net.advance_frames(self, 2)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)
	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_false()
	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.pump_until(func() -> bool: return turns._turn_queue.has(server_remote))
	await _net.advance_frames(self, 3)

	_assert_joined_off_turn(fight)


func _assert_joined_off_turn(fight: Dictionary) -> void:
	var turns := _net.server_arena.turn_controller
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)
	assert_array(turns._turn_queue).contains_exactly([fight["server_host"], fight["server_remote"]])
	assert_object(turns._turn_player).is_same(fight["server_host"])
	assert_int(turns.turn_index).is_equal(1)


## R15, RPC-first with no battle running: the RPC is a no-op and the audit pairs
## the step that follows as the opener.
func test_a_step_into_reach_after_its_rpc_with_no_battle_is_paired_by_the_audit() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	await _without_battle()
	_net.add_hostile_beside_reach(self, fight)
	var taken := server_remote.turns_taken

	_net.request_move(server_remote)
	await _net.advance_frames(self, 2)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	_assert_paired_as_opener(fight, taken)


## Deferred Premise 5: a normal client step queues its RPC the moment the body
## moves, so with no battle running the server never judges the sample before
## the RPC, and the opener's turn is spent once, never twice.
func test_a_normal_client_step_into_reach_with_no_battle_is_charged_once() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	await _without_battle()
	_net.add_hostile_beside_reach(self, fight)
	var taken := server_remote.turns_taken

	# What `request_player_move_step` does on the owning peer: move, then ask.
	client_remote.position = NetLoopback.REMOTE_AT + NetLoopback.STEP
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return turns.turn_index >= 2)
	await _net.advance_frames(self, RemoteStepAudit.WITNESS_WINDOW_TICKS)

	_assert_paired_as_opener(fight, taken)
	assert_bool(turns._step_audit._credit_ticks.has(server_remote.actor_id)).is_false()


## R10: a downed body is held still by its own client, so any displacement of
## it, even a jump that would be a free warp, is reverted, never charged.
func test_a_downed_remote_body_is_reverted_not_rebased() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	TestSupport.down_player(self, server_remote, TestSupport.ROOMY_CEILING)
	var tick := turns.current_tick
	var taken := server_remote.turns_taken
	var turn := turns.turn_index

	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	await _net.displace(fight, Vector2(200.0, 0.0))
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	assert_int(turns.current_tick).is_equal(tick)
	assert_int(server_remote.turns_taken).is_equal(taken)
	assert_int(turns.turn_index).is_equal(turn)
	server_remote.is_downed = false
	await _net.hold_step(self, fight)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return turns._turn_queue.has(server_remote))
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)


func test_a_level_up_paused_remote_body_is_reverted_instead_of_walked() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	TestSupport.owe_level_up(_net.server_arena, server_remote)

	await _net.displace(fight, NetLoopback.STEP)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	assert_int(server_remote.turns_taken).is_equal(taken)

	TestSupport.owe_level_up(_net.server_arena, server_remote, 0)
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)
	assert_int(server_remote.turns_taken).is_equal(taken + 1)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


## #610: a pick is owed per body, so the host's own pick freezes no other body.
func test_another_bodys_pending_level_up_does_not_freeze_the_remote() -> void:
	var fight := await _net.fight(self, false)
	if fight.is_empty():
		return
	var protocol := _net.server_arena.turn_controller._remote_player_protocol
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	TestSupport.owe_level_up(_net.server_arena, fight["server_host"])
	assert_bool(protocol._audit_context(server_remote)[RemoteStepAudit.CTX_FROZEN]).is_false()

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	assert_int(server_remote.turns_taken).is_equal(taken + 1)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


## R10: a dead body is rebased free, and its respawn jump inside the warp window
## after it stands up is too; after the window a step is judged again.
func test_a_dead_remote_body_is_rebased_free_through_its_respawn() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	var corpse_at := NetLoopback.REMOTE_AT + Vector2(0.0, 400.0)
	server_remote.is_dead = true

	await _net.displace(fight, corpse_at - NetLoopback.REMOTE_AT)
	await _net.advance_frames(self, 3)
	_net.assert_at(self, fight, corpse_at)
	server_remote.is_dead = false
	await _net.advance_frames(self, 1)
	await _net.displace(fight, NetLoopback.REMOTE_AT - corpse_at)
	await _net.advance_frames(self, 3)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)
	assert_int(server_remote.turns_taken).is_equal(taken)

	await _net.advance_frames(self, RemoteStepAudit.WITNESS_WINDOW_TICKS + 2)
	await _net.displace(fight, Vector2(0.0, 40.0))
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)


## Deferred Premise 2 (R14): a floor rebuilt under a downed remote body rebases
## the audit to the server's placement, and the owner's stale sample from the
## old floor is reverted once, to that placement, never charged.
func test_a_floor_rebuilt_under_a_downed_remote_corrects_it_to_the_placement() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	TestSupport.down_player(self, fight["server_remote"], TestSupport.ROOMY_CEILING)
	await _assert_relocated_once_to_the_placement(fight)


func test_a_floor_rebuilt_under_a_level_up_paused_remote_corrects_it_to_the_placement() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	TestSupport.owe_level_up(_net.server_arena, fight["server_remote"])
	await _assert_relocated_once_to_the_placement(fight)


func _assert_relocated_once_to_the_placement(fight: Dictionary) -> void:
	var turns := _net.server_arena.turn_controller
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	# One shared physics space: the client's body must not be pushed off the
	# server's bodies once its own floor loads.
	client_remote.collision_mask = 0
	var stale := client_remote.position
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["spawns"] = []
	doc.erase("point_total")
	doc["events"] = []

	_net.server_arena.build_floor(doc)
	var placed := server_remote.global_position
	assert_float(placed.distance_to(stale)).is_greater(TestSupport.POSITION_EPSILON)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(placed, NetLoopback.NEAR)
	await _net.pump_until(func() -> bool: return _net.client_arena.is_floor_loaded())
	# A tick after the build: the host's own body walks off its placement once.
	await TestSupport.advance_one_physics_frame(self)
	var tick := turns.current_tick
	var taken := server_remote.turns_taken
	var turn := turns.turn_index
	client_remote.position = stale

	await _net.settled_at(fight, placed)
	_net.assert_at(self, fight, placed)
	for _frame: int in RemoteStepAudit.CORRECTION_COOLDOWN_TICKS + 2:
		await TestSupport.advance_one_physics_frame(self)
		_net.assert_at(self, fight, placed)
	assert_int(turns.current_tick).is_equal(tick)
	assert_int(server_remote.turns_taken).is_equal(taken)
	assert_int(turns.turn_index).is_equal(turn)


## R15's setup: no fight running anywhere. The battle ends first so no tell
## still names a hostile that is about to be freed.
func _without_battle() -> void:
	var turns := _net.server_arena.turn_controller
	turns._end_battle()
	for child in _net.server_arena.actors.get_children():
		if child is EnemySquare:
			child.free()
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(turns._battle_started).is_false()
	assert_bool(turns._turn_queue.is_empty()).is_true()


func _assert_paired_as_opener(fight: Dictionary, taken: int) -> void:
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	assert_bool(turns._battle_started).is_true()
	assert_array(turns._turn_queue).contains_exactly([server_remote])
	assert_int(turns.turn_index).is_equal(2)
	assert_int(server_remote.turns_taken).is_equal(taken + 1)
	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_false()
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


func _substitute(body: PlayerActor, from: String, to: String) -> void:
	var backlash := {
		"id": "backlash:test",
		"op": ContractBacklashChecks.OP_VERB_SUBSTITUTE,
		"from": from,
		"to": to,
		"duration_turns": 3,
	}
	BacklashRemap.apply(body, backlash, RandomNumberGenerator.new())
