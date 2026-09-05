extends GdUnitTestSuite

# A real ENet loopback, not a mock: two independent SceneMultiplayer instances
# on disjoint roots of one SceneTree, so CI exercises the same replication path
# a second Godot instance would (D-AUTH). The port is whatever the OS hands
# back, never a literal, so a parallel run cannot collide with the game's 7777.

const MAX_POLL_FRAMES := 600
const POSITION_EPSILON := 0.5

var _server_root: Node
var _client_root: Node
var _server_peer: ENetMultiplayerPeer
var _client_peer: ENetMultiplayerPeer
var _server_api: SceneMultiplayer
var _client_api: SceneMultiplayer
var _server_arena: Arena
var _client_arena: Arena


func before_test() -> void:
	EventSink.clear()
	_server_root = Node.new()
	_server_root.name = "NetServerRoot"
	get_tree().root.add_child(_server_root)
	_client_root = Node.new()
	_client_root.name = "NetClientRoot"
	get_tree().root.add_child(_client_root)

	_server_arena = TestSupport.make_arena()
	_server_root.add_child(_server_arena)
	_client_arena = TestSupport.make_arena()
	_client_root.add_child(_client_arena)

	_server_api = SceneMultiplayer.new()
	get_tree().set_multiplayer(_server_api, _server_root.get_path())
	_client_api = SceneMultiplayer.new()
	get_tree().set_multiplayer(_client_api, _client_root.get_path())


## Order matters: the replicated actors have to leave the tree while their
## multiplayer API is still attached, or the interface tries to build despawn
## packets for nodes that are already gone.
func after_test() -> void:
	_server_arena.free()
	_client_arena.free()
	_server_api.multiplayer_peer = null
	_client_api.multiplayer_peer = null
	if _server_peer != null:
		_server_peer.close()
	if _client_peer != null:
		_client_peer.close()
	get_tree().set_multiplayer(null, _server_root.get_path())
	get_tree().set_multiplayer(null, _client_root.get_path())
	_server_root.free()
	_client_root.free()
	EventSink.clear()


func test_a_client_connects_over_enet_loopback() -> void:
	var port := await _connect()
	(
		assert_int(port)
		. override_failure_message("the server should have bound an ephemeral port")
		. is_greater(0)
	)
	(
		assert_int(_client_api.get_unique_id())
		. override_failure_message("the client never received a peer id")
		. is_greater(1)
	)


func test_the_server_spawns_an_actor_the_client_can_see() -> void:
	await _connect()
	var peer_id := _client_api.get_unique_id()
	_server_arena.spawn_player(peer_id)
	await _pump_until(func() -> bool: return _client_arena.actor_for_peer(peer_id) != null)
	(
		assert_object(_client_arena.actor_for_peer(peer_id))
		. override_failure_message("the spawn never replicated to the client")
		. is_not_null()
	)


## D-AUTH gives a player's own body's position authority to the owning peer,
## not the server (see the split-authority test below) — so the authoritative
## write for a player's position now originates on the client, not the
## server, and this asserts the replication direction that actually matches.
func test_an_authoritative_move_replicates_from_the_owning_peer() -> void:
	await _connect()
	var peer_id := _client_api.get_unique_id()
	_server_arena.spawn_player(peer_id)
	await _pump_until(func() -> bool: return _client_arena.actor_for_peer(peer_id) != null)

	var client_actor: Actor = _client_arena.actor_for_peer(peer_id)
	var moved := Vector2(128.0, -64.0)
	client_actor.position = moved
	await _pump_until(
		func() -> bool:
			var mirror: Actor = _server_arena.actor_for_peer(peer_id)
			return mirror != null and mirror.position.distance_to(moved) < POSITION_EPSILON
	)

	var server_actor: Actor = _server_arena.actor_for_peer(peer_id)
	assert_object(server_actor).is_not_null()
	(
		assert_float(server_actor.position.distance_to(client_actor.position))
		. override_failure_message(
			(
				"server sees %s, client holds %s"
				% [str(server_actor.position), str(client_actor.position)]
			)
		)
		. is_less(POSITION_EPSILON)
	)


## D-AUTH splits one Godot flag two ways: movement/stamina authority belongs
## to the owning peer, verb resolution stays the server's. The position-write
## test above bypasses the input/authority path entirely, so it cannot catch
## a regression here — this one drives movement through the real mechanism a
## second peer actually uses: its own local `MovementComponent` ticking under
## its own multiplayer authority.
func test_a_non_host_peers_own_body_is_its_own_movement_authority() -> void:
	await _connect()
	var peer_id := _client_api.get_unique_id()
	_server_arena.spawn_player(peer_id)
	await _pump_until(func() -> bool: return _client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _server_arena.actor_for_peer(peer_id)
	(
		assert_int(server_actor.get_multiplayer_authority())
		. override_failure_message("movement/stamina authority must belong to the owning peer")
		. is_equal(peer_id)
	)
	(
		assert_int(server_actor.verb_controller.get_multiplayer_authority())
		. override_failure_message(
			"verb resolution must stay server-authoritative regardless of who owns movement"
		)
		. is_equal(1)
	)

	var client_actor: Actor = _client_arena.actor_for_peer(peer_id)
	await _pump_until(func() -> bool: return client_actor.is_multiplayer_authority())
	(
		assert_bool(client_actor.is_multiplayer_authority())
		. override_failure_message(
			"a real second peer's own copy of its body must be its own movement authority"
		)
		. is_true()
	)

	var start := client_actor.position
	client_actor.movement_component.input_direction = Vector2.RIGHT
	client_actor.movement_component._physics_process(1.0 / 60.0)
	(
		assert_vector(client_actor.position)
		. override_failure_message("a real second peer's own player square must be able to move")
		. is_not_equal(start)
	)


## The mirror image of the movement test above: hp, will, disposition and
## height_layer are only ever written on the authority, so they have to travel
## server -> client. Nothing else in this suite asserts that direction — the
## position case flows the other way — which is exactly how a split-authority
## change once silently stopped all four from replicating at all.
func test_server_owned_state_replicates_to_the_client() -> void:
	await _connect()
	var peer_id := _client_api.get_unique_id()
	_server_arena.spawn_player(peer_id)
	await _pump_until(func() -> bool: return _client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _server_arena.actor_for_peer(peer_id)
	# Through the real authoritative path, not a property poke: `crouch`
	# resolves on the server's VerbController and that is what moves the layer.
	server_actor.verb_controller.request_verb("crouch", {})
	server_actor.take_damage(25.0)
	var expected_hp := server_actor.hp

	var client_actor: Actor = _client_arena.actor_for_peer(peer_id)
	await _pump_until(
		func() -> bool:
			return (
				client_actor.height_layer == HeightLayer.CROUCHED
				and is_equal_approx(client_actor.hp, expected_hp)
			)
	)
	(
		assert_int(client_actor.height_layer)
		. override_failure_message("a server-side crouch never reached the client")
		. is_equal(HeightLayer.CROUCHED)
	)
	(
		assert_float(client_actor.hp)
		. override_failure_message(
			"server holds hp %f, client still reads %f" % [expected_hp, client_actor.hp]
		)
		. is_equal_approx(expected_hp, 0.001)
	)


## The regression this cycle's fix closes: `StaminaComponent:current` still
## sat on the client-owned synchronizer after the authority split, so a
## server-side spend never replicated — this drives a costed verb through the
## real authoritative path (VerbController.request_verb on the server actor,
## same as the crouch/hp case above) and asserts the client's mirror
## converges downward to match.
func test_a_costed_verb_replicates_stamina_to_the_client() -> void:
	await _connect()
	var peer_id := _client_api.get_unique_id()
	_server_arena.spawn_player(peer_id)
	await _pump_until(func() -> bool: return _client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _server_arena.actor_for_peer(peer_id)
	var before := server_actor.stamina_component.current
	server_actor.verb_controller.request_verb("dodge", {})
	var expected := server_actor.stamina_component.current
	(
		assert_float(expected)
		. override_failure_message("dodge should have spent stamina on the server")
		. is_less(before)
	)

	var client_actor: Actor = _client_arena.actor_for_peer(peer_id)
	await _pump_until(
		func() -> bool: return is_equal_approx(client_actor.stamina_component.current, expected)
	)
	(
		assert_float(client_actor.stamina_component.current)
		. override_failure_message(
			(
				"server holds stamina %f, client still reads %f"
				% [expected, client_actor.stamina_component.current]
			)
		)
		. is_equal_approx(expected, 0.001)
	)


func _connect() -> int:
	_server_peer = ENetMultiplayerPeer.new()
	assert_int(_server_peer.create_server(0, 4)).is_equal(OK)
	var port := _server_peer.host.get_local_port()
	_server_api.multiplayer_peer = _server_peer

	_client_peer = ENetMultiplayerPeer.new()
	assert_int(_client_peer.create_client("127.0.0.1", port)).is_equal(OK)
	_client_api.multiplayer_peer = _client_peer

	await _pump_until(
		func() -> bool:
			return _client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	return port


func _pump_until(predicate: Callable) -> void:
	for _frame in MAX_POLL_FRAMES:
		if predicate.call():
			return
		await get_tree().process_frame
