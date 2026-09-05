extends GdUnitTestSuite

# A camera baked into `player_actor.tscn` would ride every replicated copy,
# including the ones for other peers — so whose screen the view follows would
# depend on spawn order. It is attached at runtime instead, and only on the
# body this peer actually owns, which is what the two-peer loopback below can
# actually tell apart.

const SMOOTHING_SPEED := 8.0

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
	assert_float(camera.position_smoothing_speed).is_equal_approx(SMOOTHING_SPEED, 0.001)
	assert_vector(camera.zoom).is_equal(Vector2.ONE)


## The client's own copy of its own body, once the spawn has replicated.
func _spawn_client_owned_player() -> Actor:
	await _net.connect_peers()
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	return _net.client_arena.actor_for_peer(peer_id)
