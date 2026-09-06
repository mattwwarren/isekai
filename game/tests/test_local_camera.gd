extends GdUnitTestSuite

# A camera baked into `player_actor.tscn` would ride every replicated copy,
# including the ones for other peers — so whose screen the view follows would
# depend on spawn order. It is attached at runtime instead, and only on the
# body this peer actually owns, which is what the two-peer loopback below can
# actually tell apart.

var _net: TestSupport.NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()


func test_camera_is_a_child_of_the_locally_controlled_player_only() -> void:
	var client_actor := await _spawn_client_owned_player()
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	(
		assert_object(client_actor.get_node_or_null("Camera2D"))
		. override_failure_message("the owning peer's own body should carry the camera")
		. is_not_null()
	)
	(
		assert_object(server_actor.get_node_or_null("Camera2D"))
		. override_failure_message("a remote peer's mirror must not carry a camera")
		. is_null()
	)


func test_camera_smoothing_and_zoom_match_spec() -> void:
	var client_actor := await _spawn_client_owned_player()
	var camera: Camera2D = client_actor.get_node("Camera2D")
	(
		assert_bool(camera.position_smoothing_enabled)
		. override_failure_message("an unsmoothed camera snaps on every frame of input")
		. is_true()
	)
	(
		assert_float(camera.position_smoothing_speed)
		. is_equal_approx(PlayerActor.CAMERA_SMOOTHING_SPEED, 0.001)
	)
	assert_vector(camera.zoom).is_equal(Vector2.ONE)


## facing_direction is only ever written on the owning peer's own copy, inside
## its `is_local_player()` branch — so unless it replicates, every other
## peer's mirror of that player keeps the `Vector2.DOWN` default forever,
## regardless of which way that player is actually facing.
func test_facing_direction_replicates_to_a_remote_peers_mirror() -> void:
	var client_actor := await _spawn_client_owned_player()
	var client_player: PlayerActor = client_actor as PlayerActor
	client_player.facing_direction = Vector2.RIGHT

	var server_actor: Actor = _net.server_arena.actor_for_peer(client_player.owner_peer_id)
	var server_player: PlayerActor = server_actor as PlayerActor
	await _net.pump_until(
		func() -> bool: return server_player.facing_direction.is_equal_approx(Vector2.RIGHT)
	)
	(
		assert_vector(server_player.facing_direction)
		. override_failure_message("a remote peer's mirror never received the updated facing_direction")
		. is_equal_approx(Vector2.RIGHT, Vector2(0.001, 0.001))
	)


## The client's own copy of its own body, once the spawn has replicated.
func _spawn_client_owned_player() -> Actor:
	var port := await _net.connect_peers()
	(
		assert_int(port)
		. override_failure_message("NetLoopback failed to connect peers")
		. is_greater(0)
	)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	return _net.client_arena.actor_for_peer(peer_id)
