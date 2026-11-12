extends GdUnitTestSuite
# RFC 0015 B3 over the real ENet loopback (D-AUTH, D-TYPE): a client names an infusion in
# its request, and the authority honours it only when the acting body's own ledger holds
# the type. The client's choice rides in `aim`, so the `request_verb` RPC signature is
# unchanged. A new file, following `test_networking_body_pool.gd`.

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


## Connects, spawns the peer's player on the server and waits for its mirror on the
## client. Returns [server_actor, client_actor].
func _join() -> Array:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	return [server_actor, client_actor]


## The strikes the authority has resolved so far, in order.
func _strike_events() -> Array:
	var strikes: Array = []
	for event: Dictionary in EventSink.events():
		if str(event.get("verb", "")) == "strike":
			strikes.append(event)
	return strikes


func test_a_client_named_held_infusion_is_honoured_on_the_server() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var opponent: Actor = TestSupport.make_combat_arena(_net.server_arena, server_actor)["enemy"]
	auto_free(opponent)
	TestSupport.grant_to(server_actor, [TestSupport.make_shape_effect()])

	client_actor.verb_controller.request_verb.rpc_id(1, "strike", {"infusion": "heat"}, 0)

	await _net.pump_until(func() -> bool: return not _strike_events().is_empty())
	var event: Dictionary = _strike_events()[0]
	assert_str(str(event["ctx"]["infused_type"])).is_equal("heat")
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_client_sent_unheld_type_is_ignored_and_resolves_plain() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var opponent: Actor = TestSupport.make_combat_arena(_net.server_arena, server_actor)["enemy"]
	auto_free(opponent)
	TestSupport.grant_to(server_actor, [TestSupport.make_shape_effect({"damage_type": "chill"})])

	client_actor.verb_controller.request_verb.rpc_id(1, "strike", {"infusion": "heat"}, 0)

	await _net.pump_until(func() -> bool: return not _strike_events().is_empty())
	var event: Dictionary = _strike_events()[0]
	assert_bool(event["ctx"].has("infused_type")).is_false()
