extends GdUnitTestSuite
# The body pool over the real ENet loopback (RFC 0015 B1, D-AUTH, C3): a verb's
# body spend replicates to the client, the body maximum follows the refresh
# frame and a skill's `resource.body.max` modifier, and mana does not ride along.
# A new file rather than growth in `test_networking_authority.gd` (near the cap).

const EPSILON := 0.001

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


func test_a_costed_verb_replicates_body_and_not_mana_to_the_client() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	# A verb is spent only in combat (D-MANA), so the fight has to be stood up first.
	var opponent: Actor = TestSupport.make_combat_arena(_net.server_arena, server_actor)["enemy"]
	auto_free(opponent)

	server_actor.verb_controller.request_verb("dodge", {})
	var expected := server_actor.body_component.current
	(
		assert_float(expected)
		. override_failure_message("dodge should have spent body on the server")
		. is_less(server_actor.body_component.body_params.max_body)
	)
	await _net.pump_until(
		func() -> bool: return is_equal_approx(client_actor.body_component.current, expected)
	)
	assert_float(client_actor.body_component.current).is_equal_approx(expected, EPSILON)
	assert_float(client_actor.mana_component.current).is_equal_approx(
		client_actor.mana_component.mana_params.max_mana, EPSILON
	)


func test_a_body_bonus_in_the_refresh_frame_reaches_the_client_maximum() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]

	server_actor.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 12.0))

	await _net.pump_until(
		func() -> bool:
			return is_equal_approx(client_actor.body_component.body_params.max_body, 162.0)
	)
	assert_float(client_actor.body_component.body_params.max_body).is_equal_approx(162.0, EPSILON)


## R2: a skill that targets `resource.body.max` applies on the server and the
## client's body maximum converges, as the other three maximums do.
func test_a_body_max_skill_modifier_reaches_the_client() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var effect := {
		"target": StatModifiers.BODY_MAX_TARGET,
		"op": "add",
		"value": -20.0,
		"when": null,
		"duration": {"turns": 3},
	}
	var prepared := StatModifiers.prepare("skill:net", 0, effect, 1.0, {}, {})

	StatModifiers.apply(server_actor, [prepared])

	await _net.pump_until(
		func() -> bool:
			return is_equal_approx(client_actor.body_component.body_params.max_body, 130.0)
	)
	assert_float(client_actor.body_component.body_params.max_body).is_equal_approx(130.0, EPSILON)
	assert_float(server_actor.body_component.body_params.max_body).is_equal_approx(130.0, EPSILON)


func test_a_late_joiner_reads_a_boss_body_maximum_modifier() -> void:
	var floor_doc := TestSupport.make_floor_doc(
		"%s/fixtures/floor/valid/02_deeper_floor.json" % ContractLoader.contract_dir()
	)
	var peer_id := await _net.late_join(
		func() -> void:
			_net.server_arena.build_floor(floor_doc)
			var boss := _net.server_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID)
			var effect := {
				"target": StatModifiers.BODY_MAX_TARGET,
				"op": "add",
				"value": -20.0,
				"when": null,
				"duration": {"turns": 3},
			}
			var prepared := StatModifiers.prepare("skill:boss-net", 0, effect, 1.0, {}, {})
			StatModifiers.apply(boss, [prepared])
	)
	assert_int(peer_id).override_failure_message("NetLoopback failed to connect peers").is_greater(
		0
	)
	var client_boss := await _net.client_actor_when(
		FloorSpawner.BOSS_ACTOR_ID,
		func(actor: Actor) -> bool:
			return is_equal_approx(actor.body_component.body_params.max_body, 130.0)
	)
	assert_object(client_boss).is_not_null()
	if client_boss == null:
		return
	assert_float(client_boss.body_component.body_params.max_body).is_equal_approx(130.0, EPSILON)
