extends GdUnitTestSuite

# A camera baked into `player_actor.tscn` would ride every replicated copy,
# including the ones for other peers — so whose screen the view follows would
# depend on spawn order. It is attached at runtime instead, and only on the
# body this peer actually owns, which is what the two-peer loopback below can
# actually tell apart.

var _net: TestSupport.NetLoopback


func before_test() -> void:
	EventSink.clear()
	_clear_movement_input()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_clear_movement_input()
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_camera_is_a_child_of_the_locally_controlled_player_only() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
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
	(
		assert_bool(client_actor.get_node("Camera2D").is_current())
		. override_failure_message("the local player camera must own the viewport")
		. is_true()
	)


func test_camera_follows_without_smoothing_and_zoom_fills_the_room() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var camera: Camera2D = client_actor.get_node("Camera2D")
	(
		assert_bool(camera.position_smoothing_enabled)
		. override_failure_message("the turn-based camera must not ease between board steps")
		. is_false()
	)
	assert_bool(camera.limit_smoothed).is_false()
	# Read off the live viewport rather than the project's 1152x648 default, so
	# the assertion tracks what the engine actually reports.
	var viewport_width := camera.get_viewport().get_visible_rect().size.x
	var arena := Arena.containing(client_actor)
	var room_width := arena.current_room_half_extents_px().x * 2.0
	var expected := PlayerCameraRig.camera_zoom_for_room_width(room_width, viewport_width)
	(
		assert_vector(camera.zoom)
		. override_failure_message("the camera should use the bounded live room framing rule")
		. is_equal_approx(Vector2.ONE * expected, Vector2.ONE * 0.001)
	)
	_assert_camera_limits_released(camera)


func test_camera_room_rect_has_placeholder_and_corridor_outcomes() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var arena := _net.client_arena
	var placeholder: Rect2 = arena.current_room_rect_px(Vector2.ZERO)
	assert_vector(placeholder.position).is_equal_approx(
		Vector2(-480.0, -256.0), Vector2.ONE * 0.001
	)
	assert_vector(placeholder.size).is_equal_approx(Vector2(960.0, 512.0), Vector2.ONE * 0.001)

	var doc := _camera_floor_doc(40, 24)
	await _build_camera_floor(doc, true)
	var room_rect: Rect2 = arena.floor_state.room_rects["room:0"]
	var live: Rect2 = arena.current_room_rect_px(room_rect.get_center())
	assert_vector(live.position).is_equal_approx(room_rect.position, Vector2.ONE * 0.001)
	assert_vector(live.size).is_equal_approx(room_rect.size, Vector2.ONE * 0.001)
	var corridor: Rect2 = arena.current_room_rect_px(Vector2(10000.0, 10000.0))
	assert_bool(corridor == Rect2()).is_true()


func test_camera_zoom_changes_when_descent_enters_a_wider_room() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var camera: Camera2D = client_actor.get_node("Camera2D")
	var viewport_width := camera.get_viewport().get_visible_rect().size.x

	await _build_camera_floor(_camera_floor_doc(1, 1), true)
	await _settle_camera()
	var entry_zoom := camera.zoom.x

	var wide_doc := _camera_floor_doc(40, 24)
	await _build_camera_floor(wide_doc, true)
	await _settle_camera()
	var wide_zoom := camera.zoom.x

	assert_float(entry_zoom).is_equal_approx(
		PlayerCameraRig.camera_zoom_for_room_width(1.0 * Arena.TILE_PX, viewport_width), 0.001
	)
	assert_float(wide_zoom).is_equal_approx(
		PlayerCameraRig.camera_zoom_for_room_width(40.0 * Arena.TILE_PX, viewport_width), 0.001
	)
	assert_float(wide_zoom).is_less(entry_zoom)


func test_camera_limits_clamp_the_live_rooms_right_wall() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	await _build_camera_floor(_camera_floor_doc(40, 24), true)
	var room_rect: Rect2 = _net.client_arena.floor_state.room_rects["room:0"]
	var wall_position := Vector2(room_rect.end.x - 64.0, room_rect.get_center().y)
	var server_player: PlayerActor = (
		_net.server_arena.actor_for_peer(client_player.owner_peer_id) as PlayerActor
	)
	server_player.movement_component.set_physics_process(false)
	client_player.movement_component.set_physics_process(false)
	server_player.global_position = wall_position
	server_player.velocity = Vector2.RIGHT * server_player.movement_component.max_speed()
	client_player.global_position = wall_position
	client_player.velocity = Vector2.RIGHT * client_player.movement_component.max_speed()
	await _settle_camera(60)

	var viewport := camera.get_viewport().get_visible_rect().size
	var right_screen_edge := (
		camera.get_screen_center_position().x + viewport.x * 0.5 / camera.zoom.x
	)
	var margin := PlayerCameraRig.CAMERA_ROOM_LIMIT_MARGIN_PX
	assert_int(camera.limit_left).is_equal(int(room_rect.position.x - margin))
	assert_int(camera.limit_right).is_equal(int(room_rect.end.x + margin))
	assert_int(camera.limit_top).is_equal(int(room_rect.position.y - margin))
	assert_int(camera.limit_bottom).is_equal(int(room_rect.end.y + margin))
	assert_float(right_screen_edge).is_less_equal(room_rect.end.x)


func test_camera_releases_limits_and_keeps_zoom_in_a_corridor() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	await _build_camera_floor(_camera_floor_doc(40, 24), true)
	var room_rect: Rect2 = _net.client_arena.floor_state.room_rects["room:0"]
	client_player.global_position = room_rect.get_center()
	await _settle_camera()
	var room_zoom := camera.zoom

	client_player.global_position = room_rect.end + Vector2(100.0, 100.0)
	await _settle_camera()

	_assert_camera_limits_released(camera)
	assert_vector(camera.zoom).is_equal_approx(room_zoom, Vector2.ONE * 0.001)


func test_camera_starts_centered_on_the_local_player() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	await get_tree().physics_frame
	await get_tree().process_frame

	(
		assert_vector(camera.get_screen_center_position())
		. override_failure_message(
			"the first visible frame should be centred on the player"
		)
		. is_equal_approx(client_player.global_position, Vector2.ONE * 0.001)
	)


func test_camera_resets_when_the_first_floor_replaces_the_placeholder() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	assert_bool(_net.client_arena.is_floor_loaded()).is_false()
	client_player.movement_component.set_physics_process(false)
	client_player.velocity = Vector2.ZERO
	client_player.global_position = Vector2.ZERO

	# A large room keeps the camera limits wider than the viewport, isolating the
	# startup handoff from the separate small-entry-room framing rule.
	await _build_camera_floor(_camera_floor_doc(80, 80), true)
	await get_tree().physics_frame
	await get_tree().process_frame

	(
		assert_vector(camera.get_screen_center_position())
		. override_failure_message(
			"the first live floor frame should centre on the player"
		)
		. is_equal_approx(client_player.global_position, Vector2.ONE * 0.001)
	)


func test_local_player_waits_for_the_first_floor_before_moving() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	assert_bool(_net.client_arena.is_floor_loaded()).is_false()

	Input.action_press("move_left")
	await get_tree().physics_frame
	Input.action_release("move_left")
	await get_tree().process_frame

	(
		assert_vector(client_player.global_position)
		. override_failure_message("a player must not move across the floorless placeholder")
		. is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)
	)
	assert_vector(client_player.velocity).is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)


func test_camera_keeps_a_moving_player_on_screen_through_rooms() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	var server_player := (
		_net.server_arena.actor_for_peer(client_player.owner_peer_id) as PlayerActor
	)
	# NetLoopback puts both simulated worlds in one physics space; keep the
	# server mirror from physically pushing the client mirror during this camera
	# regression. Real host/client processes do not share a physics server.
	server_player.collision_layer = 0
	server_player.collision_mask = 0
	client_player.collision_layer = 0
	client_player.collision_mask = 0
	# This assertion follows the local movement/camera pair. Do not let the
	# loopback's second copy feed a position correction into the body while the
	# camera is being measured; the separate-process authority path has its own
	# networking regression below.
	client_player.get_node("PredictedStateSynchronizer").process_mode = Node.PROCESS_MODE_DISABLED
	server_player.get_node("PredictedStateSynchronizer").process_mode = Node.PROCESS_MODE_DISABLED
	await _build_camera_floor(_camera_floor_doc(6, 6), true)
	client_player.facing_direction = Vector2.RIGHT
	Input.action_press("move_right")
	var viewport := camera.get_viewport().get_visible_rect().size
	var body_half_extent := client_player.half_extent()
	for _step in 120:
		await get_tree().physics_frame
		await get_tree().process_frame
		var half_view := viewport * 0.5 / camera.zoom
		var offset := client_player.global_position - camera.get_screen_center_position()
		(
			assert_float(absf(offset.x))
			. override_failure_message(
				(
					"continuous movement must not carry the player off-screen body=%s camera=%s offset=%s half=%s"
					% [
						client_player.global_position,
						camera.get_screen_center_position(),
						offset,
						half_view,
					]
				)
			)
			. is_less_equal(half_view.x - body_half_extent)
		)
		(
			assert_float(absf(offset.y))
			. override_failure_message(
				(
					"continuous movement must not carry the player off-screen body=%s camera=%s offset=%s half=%s"
					% [
						client_player.global_position,
						camera.get_screen_center_position(),
						offset,
						half_view,
					]
				)
			)
			. is_less_equal(half_view.y - body_half_extent)
		)
	Input.action_release("move_right")


func test_turn_based_steps_keep_the_host_player_on_screen_at_a_doorway() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var host_player := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	_assert_spawned(host_player)
	var camera: Camera2D = host_player.get_node("Camera2D")
	var doc := _camera_floor_doc(6, 6)
	await _build_camera_floor(doc, true)
	var enemy := _net.server_arena.floor_spawner.spawn_enemy(
		host_player.global_position + Vector2(200.0, 0.0)
	)
	enemy.collision_layer = 0
	enemy.collision_mask = 0
	_net.server_arena.turn_controller.enabled = true
	_net.server_arena.turn_controller.begin_battle(host_player)
	var viewport := camera.get_viewport().get_visible_rect().size
	var body_half_extent := host_player.half_extent()

	for _step in 4:
		Input.action_press("move_right")
		await get_tree().physics_frame
		await get_tree().process_frame
		Input.action_release("move_right")
		await get_tree().physics_frame
		await get_tree().process_frame
		var half_view := viewport * 0.5 / camera.zoom
		var offset := host_player.global_position - camera.get_screen_center_position()
		assert_float(absf(offset.x)).is_less_equal(half_view.x - body_half_extent)
		assert_float(absf(offset.y)).is_less_equal(half_view.y - body_half_extent)


func _clear_movement_input() -> void:
	Input.action_release("move_left")
	Input.action_release("move_right")
	Input.action_release("move_up")
	Input.action_release("move_down")


## The rule is "the current room fills the view", so a wider room has to be seen
## through a *wider* lens — a smaller zoom, since Godot 4's `Camera2D.zoom`
## magnifies. A rule that zoomed in on a bigger room would show less of it, which
## is the failure this case exists to catch.
func test_zoom_for_room_width_scales_with_room_size() -> void:
	var viewport_width := 1152.0
	var fill := PlayerCameraRig.ROOM_FILL_FRACTION
	var default_room := PlayerCameraRig.zoom_for_room_width(960.0, viewport_width)
	var large_room := PlayerCameraRig.zoom_for_room_width(1600.0, viewport_width)

	(
		assert_float(960.0 * default_room)
		. override_failure_message("B1's floor should cover its share of the viewport width")
		. is_equal_approx(fill * viewport_width, 0.001)
	)
	(
		assert_float(1600.0 * large_room)
		. override_failure_message("a B3-shaped room should cover the same share of the viewport")
		. is_equal_approx(fill * viewport_width, 0.001)
	)
	(
		assert_float(large_room)
		. override_failure_message("a larger room has to zoom out, not in")
		. is_less(default_room)
	)


func test_bounded_zoom_keeps_small_rooms_from_hiding_the_approach() -> void:
	var viewport_width := 1152.0
	var entry_room := PlayerCameraRig.bounded_zoom_for_room_width(192.0, viewport_width)
	var oversized_room := PlayerCameraRig.bounded_zoom_for_room_width(4000.0, viewport_width)

	(
		assert_float(entry_room)
		. override_failure_message("a small entry room must not magnify away its approach")
		. is_equal_approx(PlayerCameraRig.CAMERA_MAX_ZOOM, 0.001)
	)
	(
		assert_float(oversized_room)
		. override_failure_message("an oversized room must respect the minimum exploration zoom")
		. is_equal_approx(PlayerCameraRig.CAMERA_MIN_ZOOM, 0.001)
	)


func test_small_room_limits_expand_to_fit_a_large_viewport() -> void:
	var room := Rect2(Vector2.ZERO, Vector2(6.0, 6.0) * Arena.TILE_PX)
	var viewport := Vector2(1152.0, 648.0)
	var limits := PlayerCameraRig.camera_limit_rect(room, viewport, Vector2.ONE)

	assert_float(limits.size.x).is_greater_equal(viewport.x)
	assert_float(limits.size.y).is_greater_equal(viewport.y)
	var margin := PlayerCameraRig.CAMERA_ROOM_LIMIT_MARGIN_PX
	var half_view := viewport * 0.5
	(
		assert_vector(limits.position)
		. is_equal_approx(
			room.position - Vector2.ONE * margin - half_view,
			Vector2.ONE * 0.001,
		)
	)
	(
		assert_vector(limits.get_center())
		. is_equal_approx(
			room.get_center(),
			Vector2.ONE * 0.001,
		)
	)


func test_camera_zoom_multiplier_is_two_for_the_playtest() -> void:
	assert_float(PlayerCameraRig.CAMERA_ZOOM_MULTIPLIER).is_equal_approx(2.0, 0.001)


## A strike aim flips `facing_direction` instantly; that must never move a
## camera which is centred on the turn-based player's body.
func test_facing_flip_does_not_move_the_camera() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")

	for _step in 2:
		await get_tree().physics_frame
	var before := camera.position

	client_player.facing_direction = Vector2.UP
	await get_tree().physics_frame

	(
		assert_vector(camera.position)
		. override_failure_message("a facing flip must not move the centred camera")
		. is_equal_approx(before, Vector2.ONE * 0.001)
	)


func test_velocity_does_not_add_a_camera_offset() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	var camera: Camera2D = client_player.get_node("Camera2D")
	client_player.velocity = Vector2.RIGHT * 240.0
	for _step in 3:
		await get_tree().physics_frame
	(
		assert_vector(camera.position)
		. override_failure_message("velocity must not create a camera look-ahead offset")
		. is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)
		)


## facing_direction is only ever written on the owning peer's own copy, inside
## its `is_local_player()` branch — so unless it replicates, every other
## peer's mirror of that player keeps the `Vector2.DOWN` default forever,
## regardless of which way that player is actually facing.
func test_facing_direction_replicates_to_a_remote_peers_mirror() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	_assert_spawned(client_actor)
	var client_player: PlayerActor = client_actor as PlayerActor
	client_player.facing_direction = Vector2.RIGHT

	var server_actor: Actor = _net.server_arena.actor_for_peer(client_player.owner_peer_id)
	var server_player: PlayerActor = server_actor as PlayerActor
	await _net.pump_until(
		func() -> bool: return server_player.facing_direction.is_equal_approx(Vector2.RIGHT)
	)
	(
		assert_vector(server_player.facing_direction)
		. override_failure_message(
			"a remote peer's mirror never received the updated facing_direction"
		)
		. is_equal_approx(Vector2.RIGHT, Vector2(0.001, 0.001))
	)


## `NetLoopback` cannot assert for itself — the assertion methods live on
## `GdUnitTestSuite` — so a null spawn is reported here rather than crashing on
## the first dereference below.
func _assert_spawned(client_actor: Actor) -> void:
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)


func _assert_camera_limits_released(camera: Camera2D) -> void:
	var defaults := Camera2D.new()
	assert_int(camera.limit_left).is_equal(defaults.limit_left)
	assert_int(camera.limit_right).is_equal(defaults.limit_right)
	assert_int(camera.limit_top).is_equal(defaults.limit_top)
	assert_int(camera.limit_bottom).is_equal(defaults.limit_bottom)
	defaults.free()


func _camera_floor_doc(room_width: int, room_height: int) -> Dictionary:
	var path := "%s/fixtures/floor/valid/01_basic.json" % ContractLoader.contract_dir()
	var doc := TestSupport.make_floor_doc(path)
	assert_bool(doc.is_empty()).override_failure_message("cannot read %s" % path).is_false()
	doc["rooms"] = [
		{"id": "room:0", "kind": "entry", "depth": 0, "w": room_width, "h": room_height},
		{"id": "room:1", "kind": "boss", "depth": 1, "w": 1, "h": 1},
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


## A floor must be loaded before this holds: PlayerActor's own placeholder
## gate hard-stops velocity every physics tick while no floor is loaded
## (guarding a listen-server's pre-FloorLoader window), which would fight a
## directly-assigned velocity the same way it would fight real input.
func _give_client_player_gate_bypassed_velocity(client_player: PlayerActor) -> void:
	await _build_camera_floor(_camera_floor_doc(6, 6), true)
	client_player.movement_component.set_physics_process(false)
	client_player.velocity = Vector2.RIGHT * client_player.movement_component.max_speed()


func _settle_camera(frames: int = 8) -> void:
	for _step in frames:
		await get_tree().physics_frame
		await get_tree().process_frame
