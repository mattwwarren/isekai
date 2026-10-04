extends GdUnitTestSuite

# `hp_max` and `will_max` on a hostile are written by the server after its spawn
# returns (the floor document's boss, miniboss and per-spawn toughness), so they
# reach a remote client only if `EnemySquare`'s replication config lists them
# (D-AUTH, D-VITALS). Kept apart from `test_networking_authority.gd`, which is at
# gdlint's file-length ceiling. The loopback is the same `TestSupport.NetLoopback`.

const VITALS_EPSILON := 0.001
# `Actor.hp_max` / `Actor.will_max` default: what a client reads for a maximum the
# server never replicated, so no expected value in these tests may equal it.
const ACTOR_DEFAULT_POOL := 100.0

var _net: TestSupport.NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_remote_client_reads_a_spawned_boss_hp_max_and_will_max() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := _fixture_floor_doc("02_deeper_floor.json")
	assert_bool(floor_doc.is_empty()).is_false()
	var expected_hp_max := float(floor_doc["boss"]["hp_max"])
	var expected_will_max := float(floor_doc["boss"]["will_max"])
	assert_float(expected_hp_max).is_not_equal(ACTOR_DEFAULT_POOL)
	assert_float(expected_will_max).is_not_equal(ACTOR_DEFAULT_POOL)
	_net.server_arena.build_floor(floor_doc)

	var server_boss := _net.server_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID)
	assert_object(server_boss).is_not_null()
	var client_boss := await _client_actor_when(
		FloorSpawner.BOSS_ACTOR_ID,
		func(actor: Actor) -> bool:
			return (
				is_equal_approx(actor.hp_max, expected_hp_max)
				and is_equal_approx(actor.will_max, expected_will_max)
			)
	)
	assert_object(client_boss).is_not_null()
	if client_boss == null:
		return
	assert_float(client_boss.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)
	assert_float(client_boss.will_max).is_equal_approx(expected_will_max, VITALS_EPSILON)


func test_a_remote_client_reads_a_named_miniboss_will_max_and_hp_max() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	# The document's `events` stay: they are what places the miniboss.
	var floor_doc := _fixture_floor_doc("05_miniboss_bravest.json")
	assert_bool(floor_doc.is_empty()).is_false()
	var event: Dictionary = floor_doc["events"][0]
	var miniboss_id := FloorSpawner.miniboss_actor_id(String(event["id"]))
	_net.server_arena.build_floor(floor_doc)

	var server_miniboss := _net.server_arena.actor_for_id(miniboss_id)
	assert_object(server_miniboss).is_not_null()
	if server_miniboss == null:
		return
	var expected_hp_max := server_miniboss.hp_max
	var expected_will_max := float(event["will_max"])
	assert_float(expected_hp_max).is_not_equal(ACTOR_DEFAULT_POOL)
	assert_float(expected_will_max).is_not_equal(ACTOR_DEFAULT_POOL)
	var client_miniboss := await _client_actor_when(
		miniboss_id,
		func(actor: Actor) -> bool:
			return (
				is_equal_approx(actor.hp_max, expected_hp_max)
				and is_equal_approx(actor.will_max, expected_will_max)
			)
	)
	assert_object(client_miniboss).is_not_null()
	if client_miniboss == null:
		return
	assert_float(client_miniboss.will_max).is_equal_approx(expected_will_max, VITALS_EPSILON)
	assert_float(client_miniboss.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)


func test_a_remote_client_reads_an_ordinary_hostiles_hp_max() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["events"] = []
	var hostile_id := TestSupport.ROOM_ONE_HOSTILE_ID
	var expected_hp_max := float(floor_doc["spawns"][0]["hp_max"])
	assert_float(expected_hp_max).is_not_equal(ACTOR_DEFAULT_POOL)
	_net.server_arena.build_floor(floor_doc)

	assert_object(_net.server_arena.actor_for_id(hostile_id)).is_not_null()
	var client_hostile := await _client_actor_when(
		hostile_id,
		func(actor: Actor) -> bool: return is_equal_approx(actor.hp_max, expected_hp_max)
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_float(client_hostile.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)


func test_a_late_joining_client_reads_the_boss_maxima() -> void:
	# D-JOIN: the boss exists on the server before the remote peer connects, so
	# its maxima reach the client on the late-join path, not the live-spawn one.
	_net.server_peer = ENetMultiplayerPeer.new()
	assert_int(_net.server_peer.create_server(0, 4)).is_equal(OK)
	var port := _net.server_peer.host.get_local_port()
	_net.server_api.multiplayer_peer = _net.server_peer

	var floor_doc := _fixture_floor_doc("02_deeper_floor.json")
	assert_bool(floor_doc.is_empty()).is_false()
	var expected_hp_max := float(floor_doc["boss"]["hp_max"])
	var expected_will_max := float(floor_doc["boss"]["will_max"])
	assert_float(expected_hp_max).is_not_equal(ACTOR_DEFAULT_POOL)
	assert_float(expected_will_max).is_not_equal(ACTOR_DEFAULT_POOL)
	_net.server_arena.build_floor(floor_doc)
	assert_object(_net.server_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID)).is_not_null()

	_net.client_peer = ENetMultiplayerPeer.new()
	assert_int(_net.client_peer.create_client("127.0.0.1", port)).is_equal(OK)
	_net.client_api.multiplayer_peer = _net.client_peer
	await _net.pump_until(
		func() -> bool:
			return _net.client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	_net.server_arena.sync_floor_to_peer(peer_id)

	var client_boss := await _client_actor_when(
		FloorSpawner.BOSS_ACTOR_ID,
		func(actor: Actor) -> bool:
			return (
				is_equal_approx(actor.hp_max, expected_hp_max)
				and is_equal_approx(actor.will_max, expected_will_max)
			)
	)
	assert_object(client_boss).is_not_null()
	if client_boss == null:
		return
	assert_float(client_boss.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)
	assert_float(client_boss.will_max).is_equal_approx(expected_will_max, VITALS_EPSILON)


func _fixture_floor_doc(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(
		"%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]
	)


## Waits for `actor_id` to reach the client, then for `done` to hold of the
## client's copy. Returns that copy (null if it never arrived).
func _client_actor_when(actor_id: String, done: Callable) -> Actor:
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_id(actor_id) != null)
	await _net.pump_until(
		func() -> bool:
			var actor := _net.client_arena.actor_for_id(actor_id)
			return actor != null and done.call(actor)
	)
	return _net.client_arena.actor_for_id(actor_id)
