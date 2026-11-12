extends GdUnitTestSuite
# RFC 0015 B4 over the real ENet loopback (D-AUTH, proposal D-MOMENTUM): the streak
# lives on the authority. A client can neither name one in its request nor move
# another body's run, and its own mirror of the component is never written.

const STREAK := ContractConditionChecks.EVENT_CTX_STREAK_FIELD
const STRIKE_COST := 15.0

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _joined() -> Array:
	var joined: Array = await MomentumSupport.join(_net)
	assert_object(joined[0]).override_failure_message("NetLoopback failed to join").is_not_null()
	assert_object(joined[1]).is_not_null()
	return joined


func _opponent_beside(server_actor: Actor) -> EnemySquare:
	var opponent: EnemySquare = (
		TestSupport.make_combat_arena(_net.server_arena, server_actor)["enemy"]
	)
	auto_free(opponent)
	MomentumSupport.toughen(opponent)
	return opponent


func test_a_client_named_streak_is_ignored_and_the_authority_counts_its_own() -> void:
	var joined := await _joined()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var opponent := _opponent_beside(server_actor)
	var aim := {"target_path": server_actor.get_path_to(opponent), STREAK: 9}
	var body_start := server_actor.body_component.current

	client_actor.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, aim, 0)
	await _net.pump_until(func() -> bool: return MomentumSupport.strike_events().size() >= 1)
	var body_after_first := server_actor.body_component.current
	client_actor.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, aim, 0)
	await _net.pump_until(func() -> bool: return MomentumSupport.strike_events().size() >= 2)

	var strikes := MomentumSupport.strike_events()
	assert_str(str(strikes[0]["outcome"])).is_equal("success")
	assert_int(int(strikes[0]["ctx"][STREAK])).is_equal(0)
	assert_int(int(strikes[1]["ctx"][STREAK])).is_equal(1)
	assert_float(body_start - body_after_first).is_equal_approx(STRIKE_COST, 0.001)
	assert_float(body_after_first - server_actor.body_component.current).is_equal_approx(
		STRIKE_COST * 0.9, 0.001
	)
	assert_int(client_actor.verb_momentum_component.streak_for(VerbParams.STRIKE)).is_equal(0)
	assert_int(client_actor.verb_momentum_component._run).is_equal(0)


func test_a_request_on_another_peers_body_is_refused_and_leaves_its_run() -> void:
	var joined := await _joined()
	var host_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(1) != null)
	var client_host_mirror: Actor = _net.client_arena.actor_for_peer(1)
	var opponent := _opponent_beside(host_actor)
	host_actor.verb_controller.resolve(VerbParams.STRIKE, {"target": opponent})
	assert_int(host_actor.verb_momentum_component.streak_for(VerbParams.STRIKE)).is_equal(1)
	var events_before := EventSink.events().size()

	var aim := {"target_path": host_actor.get_path_to(opponent)}
	client_host_mirror.verb_controller.request_verb.rpc_id(1, VerbParams.DODGE, aim, 0)
	await _net.advance_frames(self, 10)

	assert_object(joined[0]).is_not_null()
	assert_int(EventSink.events().size()).is_equal(events_before)
	assert_int(host_actor.verb_momentum_component.streak_for(VerbParams.STRIKE)).is_equal(1)
