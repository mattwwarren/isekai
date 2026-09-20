extends GdUnitTestSuite

var _net: TestSupport.NetLoopback


func before_test() -> void:
	_clear_movement_input()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_clear_movement_input()
	_net.teardown()
	TestSupport.assert_input_flag_clear(self)


func test_room_wall_contact_does_not_release_the_camera_into_the_void() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var server_player := (
		_net.server_arena.actor_for_peer(client_player.owner_peer_id) as PlayerActor
	)
	# NetLoopback shares one physics space between its two simulated worlds.
	# Leave the local client's wall collision live, but remove only the mirror
	# body so it cannot become a second obstacle in this movement assertion.
	server_player.collision_layer = 0
	server_player.collision_mask = 0
	server_player.get_node("PredictedStateSynchronizer").process_mode = Node.PROCESS_MODE_DISABLED
	await _build_camera_floor(_camera_floor_doc(6, 6), true)
	var room: Rect2 = _net.client_arena.floor_state.room_rects["room:0"]
	var camera: Camera2D = client_player.get_node("Camera2D")

	client_player.movement_component.turn_step(Vector2.LEFT, 1000.0)
	client_player.movement_component.turn_step(Vector2.UP, 1000.0)
	await _settle_camera()

	(
		assert_bool(client_player.camera_rig._room_rect_px().size.x > 0.0)
		. override_failure_message(
			(
				"a body stopped at a room wall must remain room-framed, got %s at %s"
				% [client_player.camera_rig._room_rect_px(), client_player.global_position]
			)
		)
		. is_true()
	)
	assert_float(client_player.global_position.x).is_greater_equal(room.position.x - Arena.TILE_PX)
	assert_float(client_player.global_position.y).is_greater_equal(room.position.y - Arena.TILE_PX)
	var half_view := camera.get_viewport().get_visible_rect().size * 0.5 / camera.zoom
	var offset := client_player.global_position - camera.get_screen_center_position()
	assert_float(absf(offset.x)).is_less_equal(half_view.x - client_player.half_extent())
	assert_float(absf(offset.y)).is_less_equal(half_view.y - client_player.half_extent())
	(
		assert_float(camera.get_screen_center_position().distance_to(room.get_center()))
		. override_failure_message(
			(
				"a small room must let the camera follow wall contact; a fixed room-center view "
				+ "makes the player appear to leave through the corner"
			)
		)
		. is_greater(50.0)
	)


func test_small_entry_room_at_a_large_floor_edge_keeps_the_body_visible() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	var server_player := (
		_net.server_arena.actor_for_peer(client_player.owner_peer_id) as PlayerActor
	)
	server_player.collision_layer = 0
	server_player.collision_mask = 0
	server_player.get_node("PredictedStateSynchronizer").process_mode = Node.PROCESS_MODE_DISABLED
	await _build_camera_floor(_camera_floor_doc(6, 6, 40, 40), true)
	await _settle_camera()

	var entry := client_player.global_position
	var entry_room: Rect2 = _net.client_arena.floor_state.room_rects["room:0"]
	var floor_rect := _net.client_arena.floor_state.floor_rect
	(
		assert_bool(is_equal_approx(entry_room.position.x, floor_rect.position.x))
		. override_failure_message(
			(
				"the fixture must put the entry room at the generated floor's left edge: room=%s floor=%s"
				% [entry_room, floor_rect]
			)
		)
		. is_true()
	)
	var half_view := camera.get_viewport().get_visible_rect().size * 0.5 / camera.zoom
	var safe_half_view := half_view - Vector2.ONE * client_player.half_extent()
	for _step in 60:
		await get_tree().physics_frame
		await get_tree().process_frame
		var offset := client_player.global_position - camera.get_screen_center_position()
		(
			assert_vector(client_player.global_position)
			. override_failure_message("the no-input entry body must not drift")
			. is_equal_approx(entry, Vector2.ONE * 0.001)
		)
		(
			assert_vector(client_player.velocity)
			. override_failure_message("the no-input entry body must not acquire velocity")
			. is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)
		)
		(
			assert_vector(client_player.movement_component.input_direction)
			. override_failure_message("the camera regression must not depend on movement input")
			. is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)
		)
		for action: String in ["move_left", "move_right", "move_up", "move_down"]:
			(
				assert_bool(not Input.is_action_pressed(action))
				. override_failure_message("the camera regression must run without movement keys")
				. is_true()
			)
		(
			assert_bool(absf(offset.x) <= safe_half_view.x and absf(offset.y) <= safe_half_view.y)
			. override_failure_message(
				(
					"a small entry room at a large floor edge must keep its body visible "
					+ (
						"body=%s camera=%s offset=%s limits=(%d,%d,%d,%d)"
						% [
							client_player.global_position,
							camera.get_screen_center_position(),
							offset,
							camera.limit_left,
							camera.limit_right,
							camera.limit_top,
							camera.limit_bottom,
						]
					)
				)
			)
			. is_true()
		)


func _clear_movement_input() -> void:
	Input.action_release("move_left")
	Input.action_release("move_right")
	Input.action_release("move_up")
	Input.action_release("move_down")


func _assert_spawned(actor: Actor) -> void:
	(
		assert_object(actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)


func _camera_floor_doc(
	room_width: int, room_height: int, companion_width: int = 1, companion_height: int = 1
) -> Dictionary:
	var path := "%s/fixtures/floor/valid/01_basic.json" % ContractLoader.contract_dir()
	var doc := TestSupport.make_floor_doc(path)
	assert_bool(doc.is_empty()).override_failure_message("cannot read %s" % path).is_false()
	doc["rooms"] = [
		{"id": "room:0", "kind": "entry", "depth": 0, "w": room_width, "h": room_height},
		{
			"id": "room:1",
			"kind": "boss",
			"depth": 1,
			"w": companion_width,
			"h": companion_height,
		},
	]
	doc["edges"] = [["room:0", "room:1"]]
	doc["spawns"] = []
	doc["boss"] = {
		"room": "room:1",
		"archetype": "the-warden",
		"telegraph_tier": 1,
		"hp_max": 120,
		"will_max": 100,
	}
	doc["checkpoint"] = "room:0"
	# The fixture's own `stairs_room` names a room this override deleted, and the
	# stairs would otherwise be placed at the origin, on top of the entry.
	doc["stairs_room"] = "room:1"
	doc["events"] = []
	return doc


func _build_camera_floor(doc: Dictionary, suppress_boss := false) -> void:
	if suppress_boss:
		_net.server_arena.floor_state.record_dead_spawn(
			int(doc["floor"]), FloorSpawner.BOSS_ACTOR_ID
		)
		_net.client_arena.floor_state.record_dead_spawn(
			int(doc["floor"]), FloorSpawner.BOSS_ACTOR_ID
		)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	_net.server_arena.build_floor(doc.duplicate(true))
	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.is_floor_loaded()
				and (
					String(_net.client_arena.floor_state.floor_doc.get("id", ""))
					== String(doc.get("id", ""))
				)
			)
	)


func _settle_camera(frames: int = 8) -> void:
	for _step in frames:
		await get_tree().physics_frame
		await get_tree().process_frame
