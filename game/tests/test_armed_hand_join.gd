extends GdUnitTestSuite

## Armed hands through the real spawn and join paths (RFC 0016 B1, proposal
## D-ARMED, not yet in ARCHITECTURE.md; D-JOIN). `FloorSpawner.spawn_player`
## routes through `MultiplayerSpawner.spawn()`, so these cases run on the
## two-peer `NetLoopback` rather than a bare arena.

const SEED := 20261113
const LEANING := "leaning:swift"
const RITE := "skill:loan:borrowed-step"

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


func _actor_id(peer_id: int) -> String:
	return FloorSpawner.PLAYER_ACTOR_PREFIX + str(peer_id)


func _ids(entries: Array) -> Array:
	var ids: Array = []
	for entry: Dictionary in entries:
		ids.append(str(entry["id"]))
	return ids


func _connect() -> int:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	return _net.client_api.get_unique_id()


## R3: a body spawned holding carried skills arms the first cap of them in
## ledger order and holds the rest unarmed.
func test_carried_skills_arm_the_first_cap_in_ledger_order() -> void:
	await _connect()
	_net.server_arena.run_state.start_run(SEED)
	var granted := _ids(LedgerSupport.grant_many(self, _actor_id(1), 3))

	_net.server_arena.floor_spawner.spawn_player(1)

	var hands := _net.server_arena.run_state.armed_hands
	assert_array(ArmedHand.ids_for(hands, _actor_id(1))).is_equal(granted.slice(0, 2))
	assert_bool(ArmedHand.is_armed(hands, _actor_id(1), str(granted[2]))).is_false()


## The spawn path never leaves a player body without a hand, so it never fires
## every held skill by accident.
func test_a_body_spawned_holding_nothing_gets_an_empty_hand() -> void:
	await _connect()
	_net.server_arena.run_state.start_run(SEED)

	_net.server_arena.floor_spawner.spawn_player(1)

	var hands := _net.server_arena.run_state.armed_hands
	assert_bool(ArmedHand.has_hand(hands, _actor_id(1))).is_true()
	assert_array(ArmedHand.ids_for(hands, _actor_id(1))).is_empty()


func test_the_loan_taken_at_spawn_is_the_first_armed_skill() -> void:
	await _connect()
	_net.server_arena.run_state.start_run(SEED, true)
	var host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor

	assert_bool(_net.server_arena.run_state.choose_origin(host, LEANING, RITE)).is_true()

	var hands := _net.server_arena.run_state.armed_hands
	assert_array(ArmedHand.ids_for(hands, _actor_id(1))).is_equal([RITE])


## A joiner receives every hand in the run snapshot; its own starts empty, and
## the host's is untouched by the join.
func test_a_joiner_receives_every_hand() -> void:
	var peer_id: int = await _connect()
	_net.server_arena.run_state.start_run(SEED)
	_net.server_arena.floor_spawner.spawn_player(1)
	var host_hand := _ids(LedgerSupport.grant_many(self, _actor_id(1), 2))
	var server_hands := _net.server_arena.run_state.armed_hands
	assert_array(ArmedHand.ids_for(server_hands, _actor_id(1))).is_equal(host_hand)

	_net.server_arena.floor_spawner.spawn_player(peer_id)
	var client_state := _net.client_arena.run_state
	await _net.pump_until(
		func() -> bool: return ArmedHand.has_hand(client_state.armed_hands, _actor_id(peer_id))
	)

	assert_array(ArmedHand.ids_for(server_hands, _actor_id(1))).is_equal(host_hand)
	assert_array(ArmedHand.ids_for(client_state.armed_hands, _actor_id(1))).is_equal(host_hand)
	assert_bool(ArmedHand.has_hand(client_state.armed_hands, _actor_id(peer_id))).is_true()
	assert_array(ArmedHand.ids_for(client_state.armed_hands, _actor_id(peer_id))).is_empty()


## A grant with no completion sync of its own (an oracle late grant) still
## reaches the owner, through the deferred hand sync alone.
func test_a_grant_on_the_server_reaches_the_owners_client() -> void:
	var peer_id: int = await _connect()
	_net.server_arena.run_state.start_run(SEED)
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	var client_state := _net.client_arena.run_state
	await _net.pump_until(
		func() -> bool: return ArmedHand.has_hand(client_state.armed_hands, _actor_id(peer_id))
	)

	LedgerSupport.grant_skill(self, _actor_id(peer_id), "skill:late", 0.0)
	await _net.pump_until(
		func() -> bool:
			return ArmedHand.is_armed(client_state.armed_hands, _actor_id(peer_id), "skill:late")
	)

	assert_array(ArmedHand.ids_for(client_state.armed_hands, _actor_id(peer_id))).is_equal(
		["skill:late"]
	)


## Only the authority writes a hand. A loopback process hands the server's grant
## signal to the client arena too, and a client's own seed call is refused.
func test_a_client_arena_never_writes_a_hand() -> void:
	var peer_id: int = await _connect()
	_net.server_arena.run_state.start_run(SEED)
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	var client_player := (
		(await _net.client_actor_when(_actor_id(peer_id), func(_a: Actor) -> bool: return true))
		as PlayerActor
	)
	var client_state := _net.client_arena.run_state
	await _net.pump_until(
		func() -> bool: return ArmedHand.has_hand(client_state.armed_hands, _actor_id(peer_id))
	)
	ArmedHand.forget(client_state.armed_hands, _actor_id(peer_id))
	client_state.armed_hands["player:ghost"] = []

	assert_bool(client_state._seed_armed_for(client_player)).is_false()
	LedgerSupport.grant_skill(self, "player:ghost", "skill:ghost", 0.0)
	await _net.advance_frames(self, 2)

	assert_bool(ArmedHand.has_hand(client_state.armed_hands, _actor_id(peer_id))).is_false()
	assert_array(ArmedHand.ids_for(client_state.armed_hands, "player:ghost")).is_empty()


## A despawn forgets the hand; the next spawn re-seeds it from the ledger, in
## ledger order (Adopted Assumption 9).
func test_a_despawn_forgets_the_hand_and_a_respawn_reseeds_it() -> void:
	var peer_id: int = await _connect()
	_net.server_arena.run_state.start_run(SEED)
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	var granted := _ids(LedgerSupport.grant_many(self, _actor_id(peer_id), 3))
	var hands := _net.server_arena.run_state.armed_hands
	hands[_actor_id(peer_id)] = [granted[1], granted[0]]

	_net.server_arena.despawn_player(peer_id)

	assert_bool(ArmedHand.has_hand(hands, _actor_id(peer_id))).is_false()
	await _net.pump_until(func() -> bool: return _net.server_arena.actor_for_peer(peer_id) == null)
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	assert_array(ArmedHand.ids_for(hands, _actor_id(peer_id))).is_equal(granted.slice(0, 2))
