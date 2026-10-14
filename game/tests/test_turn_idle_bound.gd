extends GdUnitTestSuite

# #635 (D-ORDER): an undecided front turn is bounded at 30 s of the authority's
# own physics frames. On expiry the body is protected: it leaves the queue
# without spending a turn, the tells prepared against it are cancelled, and it
# cannot be targeted, damaged or downed until its first input that acts in the
# world releases it and queues it at the back at that moment. Expiry is driven
# through `TestSupport.expire_idle_turn`, never by waiting out 1800 frames.

## Far enough from every fixture's hostile to stand in no fight at all.
const _FAR := Vector2(-6000.0, 0.0)

var _arena: Arena
var _a: PlayerActor
var _b: PlayerActor
var _net: NetLoopback = null


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_a = TestSupport.add_player_to_arena(self, _arena, "player:a")
	_b = TestSupport.add_player_to_arena(self, _arena, "player:b")
	# A local-only arena resolves every sender as peer 1: that is A.
	_b.owner_peer_id = 2


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	_arena.conversation_client.cancel_all()
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_deadline_is_thirty_seconds_counted_in_physics_frames() -> void:
	var budget := roundi(30000.0 / 1000.0 * float(Engine.physics_ticks_per_second))
	assert_int(TurnIdleBound.DEADLINE_MS).is_equal(30_000)
	assert_int(TurnIdleBound.budget()).is_equal(budget)
	var bound := TurnIdleBound.new()

	assert_object(bound.tick(_a, 1, false)).is_null()
	assert_int(bound._frames_left).is_equal(budget)
	for _frame: int in budget - 1:
		bound.tick(_a, 1, false)
	assert_int(bound._frames_left).is_equal(1)
	assert_object(bound.tick(_a, 1, false)).is_same(_a)


func test_the_bound_rearms_when_the_front_or_the_turn_index_changes() -> void:
	var budget := TurnIdleBound.budget()
	var bound := TurnIdleBound.new()
	bound.tick(_a, 1, false)
	bound.tick(_a, 1, false)
	assert_int(bound._frames_left).is_equal(budget - 1)

	bound.tick(_b, 1, false)
	assert_int(bound._frames_left).is_equal(budget)
	bound.tick(_b, 1, false)
	bound._frames_left = 1
	assert_object(bound.tick(_b, 2, false)).is_null()
	assert_int(bound._frames_left).is_equal(budget)

	var turns := _fight()
	turns._physics_process(0.0)
	turns._physics_process(0.0)
	assert_int(turns._idle_bound._frames_left).is_equal(budget - 1)
	_a.verb_controller.resolve("dodge", {})
	turns._physics_process(0.0)
	assert_object(turns._turn_player).is_same(_b)
	assert_int(turns._idle_bound._frames_left).is_equal(budget)


func test_the_bound_holds_while_the_front_owes_a_pick_and_rearms_full_once_spent() -> void:
	var turns := _fight()
	turns._physics_process(0.0)
	TestSupport.owe_level_up(_arena, _a)
	turns._idle_bound._frames_left = 1

	turns._physics_process(0.0)
	turns._physics_process(0.0)

	assert_bool(_a.turn_idle_protected).is_false()
	assert_object(turns._turn_player).is_same(_a)
	TestSupport.owe_level_up(_arena, _a, 0)
	turns._physics_process(0.0)
	assert_int(turns._idle_bound._frames_left).is_equal(TurnIdleBound.budget())
	assert_bool(_a.turn_idle_protected).is_false()


func test_a_downed_front_is_not_timed_and_never_flagged() -> void:
	var turns := _fight()
	TestSupport.down_player(self, _a, TestSupport.ROOMY_CEILING)

	TestSupport.expire_idle_turn(_arena)

	assert_bool(_a.turn_idle_protected).is_false()
	assert_bool(_b.turn_idle_protected).is_true()
	assert_bool(turns._turn_queue.has(_a)).is_false()


func test_a_front_that_despawns_rearms_the_next_front() -> void:
	var turns := _fight()
	turns._physics_process(0.0)
	turns._physics_process(0.0)
	_a.owner_peer_id = 7

	_arena.despawn_player(7)
	await get_tree().process_frame
	turns._physics_process(0.0)

	assert_object(turns._turn_player).is_same(_b)
	assert_int(turns._idle_bound._frames_left).is_equal(TurnIdleBound.budget())
	assert_bool(_b.turn_idle_protected).is_false()


func test_release_and_tick_tolerate_a_null_or_freed_body() -> void:
	var bound := TurnIdleBound.new()
	var gone: PlayerActor = TestSupport.make_player("player:gone")
	_arena.actors.add_child(gone, true)
	assert_bool(bound.protect(gone)).is_true()
	bound.release(gone, TurnIdleBound.REASON_DECISION)
	assert_bool(bound.protect(gone)).is_true()
	gone.free()

	assert_object(bound.tick(null, 1, false)).is_null()
	assert_bool(bound.release(null, TurnIdleBound.REASON_DECISION)).is_false()
	assert_bool(bound.release(gone, TurnIdleBound.REASON_DECISION)).is_false()
	assert_bool(bound.protect(null)).is_false()
	assert_array(bound.unjoined()).is_empty()
	# A live body that was never protected: nothing to release, nothing to join.
	assert_bool(bound.release(_a, TurnIdleBound.REASON_DECISION)).is_false()
	assert_array(bound.unjoined()).is_empty()


func test_an_undecided_front_turn_passes_after_the_window_and_the_party_continues() -> void:
	var turns := _fight()
	var turn := turns.turn_index
	var next_at := _a.next_at
	var tells := turns.pending_attack_count(_a)
	var enemy := _arena.actor_for_id("enemy:beat") as EnemySquare

	TestSupport.expire_idle_turn(_arena)

	assert_bool(_a.turn_idle_protected).is_true()
	assert_bool(turns._turn_queue.has(_a)).is_false()
	assert_object(turns._turn_player).is_same(_b)
	assert_int(turns.turn_index).is_equal(turn)
	assert_int(_a.next_at).is_equal(next_at)
	assert_int(turns.pending_attack_count(_b)).is_equal(tells)
	assert_object(enemy._telegraph_target).is_same(_b)


func test_the_protected_body_takes_no_damage_and_is_not_targeted() -> void:
	_protected_a()
	var hp := _a.hp
	var enemy := _arena.actor_for_id("enemy:beat") as EnemySquare

	_b.verb_controller.resolve("dodge", {})

	assert_float(_a.hp).is_equal(hp)
	assert_bool(_a.is_targetable()).is_false()
	# Even a tell aimed at it by hand cannot land.
	enemy.prepare_turn_attack(_a)
	assert_dict(enemy.resolve_turn_attack()).is_empty()
	assert_float(_a.hp).is_equal(hp)
	assert_object(_b.verb_controller._target_for("strike", {"target": _a})).is_null()


func test_a_solo_idle_player_is_protected_and_the_fight_ends_without_a_tell_landing() -> void:
	var hp := _a.hp
	var events := EventSink.events().size()

	var enemy := _solo_protected_a()

	var turns := _arena.turn_controller
	assert_bool(turns._battle_started).is_false()
	assert_array(turns._turn_queue).is_empty()
	assert_int(turns.turn_index).is_equal(0)
	assert_float(_a.hp).is_equal(hp)
	assert_bool(enemy.has_pending_turn_attack()).is_false()
	assert_int(EventSink.events().size()).is_equal(events)


func test_a_body_that_acts_inside_the_window_sees_no_change() -> void:
	var turns := _fight()
	turns._physics_process(0.0)

	assert_bool(turns._release_idle(_a, TurnIdleBound.REASON_DECISION)).is_false()
	_a.verb_controller.resolve("dodge", {})

	assert_bool(_a.turn_idle_protected).is_false()
	assert_bool(_b.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])
	assert_array(turns._idle_bound.unjoined()).is_empty()
	turns._physics_process(0.0)
	assert_array(turns._idle_bound.unjoined()).is_empty()


func test_a_protected_body_is_not_downed_or_dead_and_floor_clear_is_unaffected() -> void:
	_built_floor()
	var turns := _protected_a()
	var taken := _a.turns_taken
	var enemy := _arena.actor_for_id("enemy:beat") as EnemySquare

	_b.verb_controller.resolve("dodge", {})

	assert_bool(_a.is_downed).is_false()
	assert_bool(_a.is_dead).is_false()
	assert_int(_a.turns_taken).is_equal(taken)
	assert_bool(_arena.game_over._no_living_player_remains()).is_false()
	enemy.hp = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	assert_bool(turns._turn_queue.has(_a)).is_false()


func test_a_verb_releases_the_protection_and_queues_last_without_also_acting() -> void:
	var turns := _protected_a()
	var enemy := _arena.actor_for_id("enemy:beat") as EnemySquare
	var mana := _a.mana_component.current
	var enemy_hp := enemy.hp

	var event := _a.verb_controller.resolve("strike", {"target": enemy})

	assert_dict(event).is_empty()
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])
	assert_float(_a.mana_component.current).is_equal(mana)
	assert_float(enemy.hp).is_equal(enemy_hp)

	# Alone in the fight, the same verb is its decision.
	turns._end_battle()
	_b.global_position = _FAR
	turns._begin_or_join_battle(_a)
	TestSupport.expire_idle_turn(_arena)
	assert_bool(_a.turn_idle_protected).is_true()
	event = _a.verb_controller.resolve("strike", {"target": enemy})
	assert_dict(event).is_not_empty()
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_a])
	assert_int(turns.turn_index).is_equal(2)


## R6, the host pin.
func test_a_releasing_board_step_on_the_host_queues_last_and_does_not_move() -> void:
	var turns := _protected_a()
	var at := _a.global_position

	assert_bool(turns.request_player_move_step(_a, Vector2.LEFT)).is_false()

	assert_vector(_a.global_position).is_equal(at)
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])


## R6, the remote pin.
func test_a_releasing_remote_step_is_reverted_corrected_and_queued_last_like_the_hosts() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var turn := turns.turn_index
	var taken := server_remote.turns_taken

	await _net.displace(fight, NetLoopback.STEP)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	assert_bool(server_remote.turn_idle_protected).is_false()
	_net.assert_refused_at_the_anchor(self, fight, turn, taken)
	assert_array(turns._turn_queue).contains_exactly([fight["server_host"], server_remote])


func test_a_releasing_remote_step_seen_by_the_audit_before_its_rpc_is_held_then_refused() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var turn := turns.turn_index
	var taken := server_remote.turns_taken
	var tick := turns.current_tick

	await _net.hold_step(self, fight)
	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_int(server_remote.turns_taken).is_equal(taken)
	assert_int(turns.current_tick).is_equal(tick)

	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, turn, taken)
	assert_array(turns._turn_queue).contains_exactly([fight["server_host"], server_remote])


func test_a_solo_releasing_step_acts_on_the_host_and_the_remote() -> void:
	_solo_protected_a()
	var turns := _arena.turn_controller
	turns.request_player_move_step(_a, Vector2.LEFT)
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_a])
	assert_int(turns.turn_index).is_equal(2)

	var fight := await _solo_protected_remote()
	if fight.is_empty():
		return
	var server_turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	await _net.displace(fight, NetLoopback.STEP)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return server_remote.turns_taken > taken)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(server_turns._turn_queue).contains_exactly([server_remote])
	assert_int(server_remote.turns_taken).is_equal(taken + 1)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


func test_a_releasing_step_with_nothing_in_reach_is_an_ordinary_walk_on_both_paths() -> void:
	var turns := _protected_a()
	_a.global_position = _FAR
	var at := _a.global_position

	assert_bool(turns.request_player_move_step(_a, Vector2.LEFT)).is_true()

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b])
	assert_vector(_a.global_position).is_not_equal(at)

	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	_net.server_arena.actor_for_id("enemy:at-2000").free()
	await _net.displace(fight, NetLoopback.STEP)
	_net.request_move(server_remote)
	await _net.advance_frames(self, 3)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(_net.server_arena.turn_controller._turn_queue).contains_exactly(
		[fight["server_host"]]
	)
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT + NetLoopback.STEP)


func test_a_zero_vector_move_step_does_not_release_the_protection() -> void:
	var turns := _protected_a()

	assert_bool(turns.request_player_move_step(_a, Vector2.ZERO)).is_false()

	assert_bool(_a.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).contains_exactly([_b])


func test_a_pass_request_releases_and_queues_last_without_passing() -> void:
	_solo_protected_a()
	var turns := _arena.turn_controller
	turns.request_pass_player_turn(_a.actor_id)
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_a])
	assert_int(turns.turn_index).is_equal(2)

	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server_turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var turn := server_turns.turn_index
	_net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_remote.actor_id)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(server_turns._turn_queue).contains_exactly([fight["server_host"], server_remote])
	assert_int(server_turns.turn_index).is_equal(turn)


func test_a_verb_refused_by_a_held_step_still_releases_and_queues_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var turn := turns.turn_index
	var taken := server_remote.turns_taken
	await _net.hold_step(self, fight)

	(fight["client_remote"] as PlayerActor).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	_net.assert_refused_at_the_anchor(self, fight, turn, taken)
	assert_array(turns._turn_queue).contains_exactly([fight["server_host"], server_remote])


func test_a_released_step_past_the_leash_is_reverted_and_still_queued_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]

	(
		_net
		. client_arena
		. turn_controller
		. _remote_player_protocol
		. request_remote_player_move_step
		. rpc_id(1, server_remote.actor_id, NetLoopback.REMOTE_AT + NetLoopback.STEP * 2.0, 1)
	)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)

	assert_array(turns._turn_queue).contains_exactly([fight["server_host"], server_remote])
	_net.assert_at(self, fight, NetLoopback.REMOTE_AT)


func test_a_call_out_answer_releases_and_queues_a_remote_body_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]

	_net.client_arena.turn_controller.request_answer_call_out.rpc_id(
		1, server_remote.actor_id, server_host.actor_id
	)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)

	# Refused (the host is not downed), and still the input that ends protection.
	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([server_host, server_remote])
	assert_bool(server_host.is_downed).is_false()


func test_a_validated_conversation_queues_a_host_body_last_and_a_refused_one_does_not() -> void:
	var turns := _protected_a()
	var persona := TestSupport.make_persona("persona:idle:0", "Wren")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:idle:0", _FAR, persona)
	)
	_arena.conversation_client.configure("http://127.0.0.1:1", "world-1", "")

	assert_bool(_arena.conversation_flow.begin_conversation(_a, npc, "hello")).is_false()
	assert_bool(_a.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).contains_exactly([_b])

	npc.global_position = Vector2(-40.0, 0.0)
	_arena.conversation_flow.begin_conversation(_a, npc, "hello")

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])


func test_a_validated_conversation_releases_and_queues_a_remote_body_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server := _net.server_arena
	var server_remote: PlayerActor = fight["server_remote"]
	var persona := TestSupport.make_persona("persona:idle:1", "Wren")
	TestSupport.add_npc_to_arena(
		server, "npc:persona:idle:1", NetLoopback.REMOTE_AT + Vector2(0.0, 40.0), persona
	)
	server.conversation_client.configure("http://127.0.0.1:1", "world-1", "")

	_net.client_arena.conversation_flow.request_conversation.rpc_id(
		1, server_remote.actor_id, "npc:persona:idle:1", "hello", "req:idle"
	)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(server.turn_controller._turn_queue).contains_exactly(
		[fight["server_host"], server_remote]
	)
	server.conversation_client.cancel_all()


## R8: the answer heals and upgrades, so it is an input.
func test_an_accepted_run_event_answer_queues_a_host_body_last_a_refused_one_does_not() -> void:
	var turns := _protected_a()
	_arena.run_state.start_run(4242)
	var event := _shop_event("event:idle:host")
	assert_bool(_arena.activate_run_event(event, _a)).is_true()

	assert_bool(_arena.complete_run_event(event, "choice:unknown", _a)).is_false()
	assert_bool(_a.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).contains_exactly([_b])

	assert_bool(_arena.complete_run_event(event, "leave", _a)).is_true()
	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])


func test_an_accepted_run_event_answer_releases_and_queues_a_remote_body_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server := _net.server_arena
	var server_remote: PlayerActor = fight["server_remote"]
	server.run_state.start_run(4242)
	var event := _shop_event("event:idle:remote")
	assert_bool(server.activate_run_event(event, server_remote)).is_true()

	assert_bool(server.complete_run_event(event, "leave", server_remote)).is_true()

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(server.turn_controller._turn_queue).contains_exactly(
		[fight["server_host"], server_remote]
	)


## R9c: released before the walk is billed, so it is billed once as a walk.
func test_a_remote_walked_whole_step_out_of_reach_releases_and_is_billed_once() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server := _net.server_arena
	var server_remote: PlayerActor = fight["server_remote"]
	server.actor_for_id("enemy:at-2000").free()
	await _net.advance_frames(self, 1)
	var arena_turn := server.turn_index

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_int(server.turn_index).is_equal(arena_turn + 1)
	assert_array(server.turn_controller._turn_queue).contains_exactly([fight["server_host"]])
	await _net.advance_frames(self, 1)
	assert_array(server.turn_controller._idle_bound.unjoined()).is_empty()


func test_a_protected_remote_step_in_reach_is_held_and_does_not_release_until_its_rpc() -> void:
	var fight := await _solo_protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var tick := turns.current_tick

	await _net.hold_step(self, fight)

	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_int(turns.current_tick).is_equal(tick)


## O1: the step judged as it would be unprotected leaves no credit behind.
func test_a_solo_sync_first_step_leaves_no_credit_for_a_second_free_step() -> void:
	var fight := await _solo_protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	var taken := server_remote.turns_taken
	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)
	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return server_remote.turns_taken > taken)
	assert_bool(server_remote.turn_idle_protected).is_false()

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_true()
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)


func test_a_one_px_displacement_leaves_a_protected_body_protected() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	_net.server_arena.actor_for_id("enemy:at-2000").free()
	await _net.advance_frames(self, 1)

	await _net.displace(fight, Vector2(1.0, 0.0))
	await _net.advance_frames(self, 1)
	assert_bool(server_remote.turn_idle_protected).is_true()
	await _net.displace(fight, Vector2(30.0, 0.0))
	await _net.advance_frames(self, 1)
	assert_bool(server_remote.turn_idle_protected).is_true()

	await _net.displace(fight, Vector2(2.0, 0.0))
	await _net.advance_frames(self, 1)
	assert_bool(server_remote.turn_idle_protected).is_false()


func test_a_step_past_the_leash_is_reverted_and_one_past_the_warp_window_rebased_free() -> void:
	var fight := await _solo_protected_remote()
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]

	await _net.displace(fight, Vector2(64.0, 0.0))
	await _net.settled_at(fight, NetLoopback.REMOTE_AT)
	assert_bool(server_remote.turn_idle_protected).is_true()

	_net.server_arena.actor_for_id("enemy:at-2000").free()
	await _net.advance_frames(self, 1)
	var far := NetLoopback.REMOTE_AT + Vector2(70.0, 0.0)
	await _net.displace(fight, Vector2(70.0, 0.0))
	await _net.advance_frames(self, 3)

	_net.assert_at(self, fight, far)
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(far, NetLoopback.NEAR)
	assert_bool(server_remote.turn_idle_protected).is_true()


## R10: a pick answer is an input.
func test_a_pick_answer_releases_and_queues_a_host_body_last() -> void:
	var turns := _protected_a()
	_arena.run_state.start_run(12345)
	var screen := TestSupport.open_level_up(_arena, _a)

	assert_bool(screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b, _a])


func test_a_pick_answer_releases_and_queues_a_remote_body_last() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server := _net.server_arena
	var server_remote: PlayerActor = fight["server_remote"]
	server.run_state.start_run(4242)
	TestSupport.owe_level_up(server, server_remote)
	var choice := String(server.run_level_up.level_up_choices()[0]["id"])

	_net.client_arena.run_level_up._request_level_up_choice.rpc_id(
		1, server_remote.actor_id, choice
	)
	await _net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)

	assert_int(server.run_level_up.pending_for(server_remote.actor_id)).is_equal(0)
	assert_array(server.turn_controller._turn_queue).contains_exactly(
		[fight["server_host"], server_remote]
	)


func test_an_oracle_offer_choice_releases_and_the_body_joins_on_the_frame_its_pick_clears() -> void:
	var turns := _protected_a()
	_arena.run_state.start_run(12345)
	TestSupport.owe_level_up(_arena, _a)
	var level_up := _arena.run_level_up
	level_up._offer_state[_a.actor_id] = {"presented_offer_id": "offer:idle"}

	level_up._request_oracle_offer_choice(_a.actor_id, "offer:idle", "skill:idle")

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_b])
	turns._physics_process(0.0)
	assert_array(turns._turn_queue).contains_exactly([_b])
	assert_array(turns._idle_bound.unjoined()).contains_exactly([_a])
	TestSupport.owe_level_up(_arena, _a, 0)
	turns._physics_process(0.0)
	assert_array(turns._turn_queue).contains_exactly([_b, _a])
	assert_array(turns._idle_bound.unjoined()).is_empty()


## R10's other half: the authority's own spend of an unanswered pick is not one.
func test_an_auto_spent_pick_does_not_release_the_protection() -> void:
	var turns := _protected_a()
	_arena.run_state.start_run(12345)
	TestSupport.owe_level_up(_arena, _a)
	_a.hp = 10.0

	TestSupport.back_date_pick_window(_arena, _a.actor_id)
	_arena.run_level_up._poll_pick_windows()

	assert_int(_arena.run_level_up.pending_for(_a.actor_id)).is_equal(0)
	assert_float(_a.hp).is_equal(_a.hp_max)
	assert_bool(_a.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).contains_exactly([_b])


func test_a_refused_pick_answer_does_not_release() -> void:
	var turns := _protected_a()
	_arena.run_state.start_run(12345)
	var screen := TestSupport.open_level_up(_arena, _a)

	assert_bool(screen.choose("upgrade:not-on-offer")).is_false()
	_arena.run_level_up._request_level_up_choice(_a.actor_id, TestSupport.canned_ids(_arena)[0])

	assert_bool(_a.turn_idle_protected).is_true()
	assert_int(_arena.run_level_up.pending_for(_a.actor_id)).is_equal(1)
	assert_array(turns._turn_queue).contains_exactly([_b])


func test_non_acting_rpcs_leave_the_protection() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server := _net.server_arena
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]

	client_remote.verb_controller.release_block.rpc_id(1)
	client_remote.verb_controller.release_stance.rpc_id(1, "sprint")
	_net.client_arena.run_bottom._request_bottom_answer.rpc_id(
		1, server_remote.actor_id, RunBottom.GO_BACK
	)
	_net.client_arena.run_account._request_account_dismiss.rpc_id(1, server_remote.actor_id)
	_net.client_arena.turn_controller.request_downed_action.rpc_id(
		1, server_remote.actor_id, DownedResolver.STRUGGLE
	)
	await _net.advance_frames(self, 5)

	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_array(server.turn_controller._turn_queue).contains_exactly([fight["server_host"]])


func test_a_protected_body_may_act_on_the_authority_and_on_the_remote_reading() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]
	var turns := _net.server_arena.turn_controller
	var client_turns := _net.client_arena.turn_controller
	await _net.pump_until(func() -> bool: return client_remote.turn_idle_protected)

	assert_bool(turns.is_player_turn(server_remote)).is_true()
	assert_bool(turns.can_player_act(server_remote)).is_true()
	assert_bool(client_remote.turn_queue_member).is_false()
	assert_bool(client_turns.is_player_turn(client_remote)).is_true()
	assert_bool(client_turns.can_player_act(client_remote)).is_true()


func test_a_protected_body_drops_out_of_peers_and_nearest_peer_searches() -> void:
	_fight()
	var not_hostile := func(other: Actor) -> bool: return other is EnemySquare
	assert_bool(_b.peers().has(_a)).is_true()
	assert_object(_b.nearest_peer_in_range(INF, not_hostile)).is_same(_a)

	TestSupport.expire_idle_turn(_arena)

	assert_bool(_b.peers().has(_a)).is_false()
	assert_object(_b.nearest_peer_in_range(INF, not_hostile)).is_null()


func test_a_protected_bodys_first_verb_pays_mana_under_combat_rules_and_no_verb_is_free() -> void:
	var enemy := _solo_protected_a()
	assert_bool(_a.verb_controller.is_in_combat()).is_false()
	var mana := _a.mana_component.current
	var cost := _a.verb_controller.modified_spec(VerbParams.STRIKE).cost

	var event := _a.verb_controller.resolve(VerbParams.STRIKE, {"target": enemy})

	assert_dict(event).is_not_empty()
	assert_bool(_a.verb_controller.is_in_combat()).is_true()
	assert_float(_a.mana_component.current).is_equal_approx(mana - cost, 0.001)


func test_a_hostile_near_only_a_protected_body_reads_as_out_of_combat_until_release() -> void:
	var enemy := _solo_protected_a()
	assert_bool(enemy.verb_controller.is_in_combat()).is_false()

	_a.verb_controller.resolve("dodge", {})

	assert_bool(_a.turn_idle_protected).is_false()
	assert_bool(enemy.verb_controller.is_in_combat()).is_true()


## R7: a mouse-only player can rejoin from the panel; the click is the only
## resolution, never also the InputMap poll under it.
func test_the_panel_is_open_for_a_protected_body_on_a_hostile_floor_and_one_click_acts() -> void:
	_solo_protected_a()
	var menu := _a.screens.battle_action_menu()
	menu._process(0.0)
	assert_bool(menu.is_open()).is_true()
	assert_str(menu._status.text).contains("AWAY — act to rejoin")
	var strikes := _strikes_by(_a)

	Input.action_press("strike")
	await TestSupport.advance_one_physics_frame(self)
	menu._choose(VerbParams.STRIKE)
	Input.action_release("strike")
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_a.turn_idle_protected).is_false()
	assert_int(_strikes_by(_a)).is_equal(strikes + 1)


## O2: off a hostile floor, or under another screen, the panel stays hidden.
func test_the_panel_stays_hidden_on_neutral_ground_and_over_another_screen() -> void:
	_built_floor()
	var enemy := _solo_protected_a()
	var menu := _a.screens.battle_action_menu()
	menu._process(0.0)
	assert_bool(menu.is_open()).is_true()

	var event := _shop_event("event:idle:screen")
	_a.screens.run_event_screen().open_event(event, _arena.run_state.event_choices(event), _a)
	menu._process(0.0)
	assert_bool(menu.is_open()).is_false()
	_a.screens.run_event_screen().close()
	menu._process(0.0)
	assert_bool(menu.is_open()).is_true()

	enemy.hp = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	menu._process(0.0)
	assert_bool(menu.is_open()).is_false()
	assert_bool(_a.turn_idle_protected).is_true()


func test_touch_controls_read_out_of_fight_while_protected() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _a
	_fight()
	assert_bool(controls._is_turn_based_combat()).is_true()

	TestSupport.expire_idle_turn(_arena)

	assert_bool(controls._is_turn_based_combat()).is_false()
	controls.reset_inputs()


func test_no_held_stance_drain_or_out_of_fight_clock_advance_until_release() -> void:
	_solo_protected_a()
	var turns := _arena.turn_controller
	_a.blocking = true
	var mana := _a.mana_component.current
	_a.verb_controller._physics_process(0.5)
	assert_float(_a.mana_component.current).is_equal(mana)

	_a.verb_controller.resolve("dodge", {})
	assert_bool(_a.turn_idle_protected).is_false()

	var tick := turns.current_tick
	turns.advance_out_of_fight(_a)
	assert_int(turns.current_tick).is_equal(tick)
	_a.blocking = true
	mana = _a.mana_component.current
	_a.verb_controller._physics_process(0.5)
	assert_float(_a.mana_component.current).is_less(mana)
	_a.blocking = false


func test_the_flag_clears_on_death_downed_game_over_and_return_with_one_release_line_each() -> void:
	var turns := _arena.turn_controller
	for leave: String in ["is_dead", "is_downed", "is_game_over"]:
		assert_bool(turns._idle_bound.protect(_a)).is_true()
		_a.set(leave, true)
		turns._physics_process(0.0)
		assert_bool(_a.turn_idle_protected).is_false()
		assert_bool(turns._idle_bound.release(_a, TurnIdleBound.REASON_DECISION)).is_false()
		_a.set(leave, false)
	assert_bool(turns._idle_bound.protect(_a)).is_true()
	_arena.run_state.bottom_answers[_a.actor_id] = {"state": RunBottom.RETURNED}

	turns._physics_process(0.0)

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._idle_bound.unjoined()).is_empty()
	_arena.run_state.bottom_answers.erase(_a.actor_id)


## R9i: a body pulled out of the arena has no arena to ask about its run.
func test_the_lifecycle_prune_tolerates_a_detached_body() -> void:
	var turns := _arena.turn_controller
	turns._idle_bound.protect(_a)
	_arena.actors.remove_child(_a)

	turns._physics_process(0.0)

	assert_bool(_a.turn_idle_protected).is_false()
	assert_array(turns._idle_bound.unjoined()).is_empty()
	_arena.actors.add_child(_a, true)


## R9a: a placement is not an input.
func test_protection_persists_across_a_floor_rebuild_and_placements_until_input() -> void:
	var turns := _arena.turn_controller
	turns._idle_bound.protect(_a)

	_arena.floor_loader.load_floor(0)
	turns._physics_process(0.0)
	assert_bool(_a.turn_idle_protected).is_true()
	var checkpoint := _arena.find_child("Checkpoint", true, false) as Checkpoint
	var stairs := _arena.find_child("Stairs", true, false) as Stairs
	assert_object(checkpoint).is_not_null()
	assert_object(stairs).is_not_null()
	if checkpoint == null or stairs == null:
		return
	var key := FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)

	assert_bool(_arena.floor_transitions.place_at_checkpoint(_a, key)).is_true()
	assert_bool(_a.turn_idle_protected).is_true()
	assert_bool(_arena.floor_transitions._place_at_stairs_down(_a)).is_true()
	turns._physics_process(0.0)
	assert_bool(_a.turn_idle_protected).is_true()


## R9f: the run cannot wipe around an idle client.
func test_a_protected_body_counts_as_living_so_the_run_cannot_wipe_around_it() -> void:
	_protected_a()

	_b.is_dead = true

	assert_bool(_arena.game_over._no_living_player_remains()).is_false()
	_b.is_dead = false


func test_the_flag_replicates_to_a_remote_peer_and_clears() -> void:
	var fight := await _protected_remote()
	if fight.is_empty():
		return
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]
	await _net.pump_until(func() -> bool: return client_remote.turn_idle_protected)
	assert_bool(client_remote.turn_idle_protected).is_true()

	_net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_remote.actor_id)
	await _net.pump_until(func() -> bool: return not client_remote.turn_idle_protected)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_bool(client_remote.turn_idle_protected).is_false()


func test_the_protected_body_draws_dimmed_and_the_exhaustion_tell_keeps_the_alpha() -> void:
	assert_float(_a.body_color().a).is_equal(1.0)
	_arena.turn_controller._idle_bound.protect(_a)

	_a._update_body_visual()

	assert_object(_a.body_color()).is_equal(PlayerActor.COLOR_PLAYER_AWAY)
	assert_float(PlayerActor.COLOR_PLAYER_AWAY.a).is_equal_approx(0.45, 0.001)
	assert_float(_a._body.color.a).is_equal_approx(0.45, 0.001)
	var tell := _a.exhaustion_component.tell_color(PlayerActor.COLOR_PLAYER_AWAY)
	assert_float(tell.a).is_equal_approx(0.45, 0.001)


## The `_audit_remote_step` opener with no battle running: it accepts the step
## but cannot release the body, so only the paired RPC acts.
func test_a_protected_solo_step_into_reach_is_opened_unreleased_and_its_rpc_acts() -> void:
	var fight := await _solo_protected_remote()
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_remote: PlayerActor = fight["server_remote"]
	_net.server_arena.actor_for_id("enemy:at-2000").free()
	await _net.advance_frames(self, 1)
	_net.add_hostile_beside_reach(self, fight)
	var taken := server_remote.turns_taken

	await _net.displace(fight, NetLoopback.STEP)
	await _net.advance_frames(self, 1)

	assert_bool(turns._step_audit.is_held(server_remote.actor_id)).is_false()
	assert_vector(_net.anchor_of(server_remote)).is_equal_approx(
		NetLoopback.REMOTE_AT + NetLoopback.STEP, NetLoopback.NEAR
	)
	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).is_empty()
	assert_array(turns._idle_bound.unjoined()).is_empty()
	assert_int(server_remote.turns_taken).is_equal(taken)

	_net.request_move(server_remote)
	await _net.pump_until(func() -> bool: return server_remote.turns_taken > taken)

	assert_bool(server_remote.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([server_remote])
	assert_int(server_remote.turns_taken).is_equal(taken + 1)


## A at the front, B queued behind, both beside one inert hostile.
func _fight() -> TurnBasedCombat:
	return TestSupport.two_body_fight(self, _arena, _a, _b)


## `_fight()` with A's turn expired: B is the front of a queue of one.
func _protected_a() -> TurnBasedCombat:
	var turns := _fight()
	TestSupport.expire_idle_turn(_arena)
	assert_bool(_a.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).contains_exactly([_b])
	return turns


## A alone beside its own hostile, B far off, then A's turn expired: the queue
## empties and the battle ends.
func _solo_protected_a() -> EnemySquare:
	var turns := _arena.turn_controller
	turns.enabled = true
	_b.global_position = _FAR
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(
			_arena, "enemy:solo", _a.global_position + Vector2(40.0, 0.0)
		)
	)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns._begin_or_join_battle(_a)
	assert_array(turns._turn_queue).contains_exactly([_a])
	TestSupport.expire_idle_turn(_arena)
	assert_bool(_a.turn_idle_protected).is_true()
	assert_bool(turns._battle_started).is_false()
	return enemy


## The loopback party fight with the remote's turn open, then expired: the
## remote is protected beside its own hostile and the host is the front of a
## queue of one.
func _protected_remote() -> Dictionary:
	_net = NetLoopback.new(get_tree())
	var fight := await _net.fight(self)
	if fight.is_empty():
		return fight
	_net.open_the_remotes_turn(self, fight)
	TestSupport.expire_idle_turn(_net.server_arena)
	assert_bool((fight["server_remote"] as PlayerActor).turn_idle_protected).is_true()
	assert_array(_net.server_arena.turn_controller._turn_queue).contains_exactly(
		[fight["server_host"]]
	)
	return fight


## The remote alone in a fight of its own (the host's hostile freed), then
## expired: protected beside its own hostile with no battle running.
func _solo_protected_remote() -> Dictionary:
	_net = NetLoopback.new(get_tree())
	var fight := await _net.fight(self)
	if fight.is_empty():
		return fight
	var turns := _net.server_arena.turn_controller
	turns._end_battle()
	_net.server_arena.actor_for_id("enemy:at-0").free()
	await _net.advance_frames(self, 1)
	var server_remote: PlayerActor = fight["server_remote"]
	turns._begin_or_join_battle(server_remote)
	assert_array(turns._turn_queue).contains_exactly([server_remote])
	TestSupport.expire_idle_turn(_net.server_arena)
	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_bool(turns._battle_started).is_false()
	return fight


## A built floor with nothing spawned on it, so floor clear is reachable.
func _built_floor() -> void:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["spawns"] = []
	doc["events"] = []
	_arena.build_floor(doc)
	# Out of every room, so no body stands in the hub's entry room.
	_a.global_position = Vector2(-5000.0, -5000.0)
	_b.global_position = Vector2(-5000.0, -4960.0)


func _shop_event(event_id: String) -> Dictionary:
	return {"id": event_id, "kind": "shop", "title": "A counter", "text": "Choose carefully."}


func _strikes_by(body: PlayerActor) -> int:
	var count := 0
	for event: Dictionary in EventSink.events():
		if event.get("verb") == VerbParams.STRIKE and event.get("actor") == body.actor_id:
			count += 1
	return count
