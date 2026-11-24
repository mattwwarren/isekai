extends GdUnitTestSuite

## A remote player's cross-floor landing lands it beside its destination on both
## peers (#1202). The server places a body at the stairs down (an ascent) or at a
## checkpoint (a cross-floor respawn), but the owning client's own entry-room
## placement stays unless the arena sends it a correction after the floor builds.
## The same holds for the placements that stay on one floor (#1203): a same-floor
## checkpoint warp, and the game-over flow's entry fallback. The offline placement
## cases live in `test_descent_and_warp.gd`; this file is the loopback half, over a
## real ENet pair.

var _net: NetLoopback
var _capture


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	TestSupport.stop_log_capture(_capture)
	_capture = null
	_net.teardown()
	# A second build queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_remote_clients_ascent_lands_it_beside_the_stairs_down_on_both_peers() -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	assert_int(_net.server_arena.floor_index).is_equal(2)

	_capture = TestSupport.start_log_capture()
	assert_bool(FloorFixtures.find_stairs_up(_net.server_arena).touch(server_remote)).is_true()
	await _settle_on_floor(spawned, 1)
	await _net.advance_frames(self, 40)

	_assert_landed_beside(
		spawned,
		FloorFixtures.find_stairs(_net.client_arena),
		FloorFixtures.find_stairs(_net.server_arena),
		true
	)
	assert_int(_net.server_arena.floor_index).is_equal(1)
	(
		assert_array(
			_capture.matching("floors: ascent stage=%s" % FloorTransitions.ASCENT_STAGE_ASCEND)
		)
		. has_size(1)
	)


func test_an_ascent_after_walking_onto_the_stairs_up_does_not_chain() -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var stairs_up := FloorFixtures.find_stairs_up(_net.server_arena)
	assert_int(_net.server_arena.floor_index).is_equal(2)

	_capture = TestSupport.start_log_capture()
	# No explicit touch: the stream carries the body onto StairsUp, and the trigger's
	# deferred touch ascends it on the server's next physics frame.
	client_remote.position = stairs_up.global_position
	await _settle_on_floor(spawned, 1)
	await _net.advance_frames(self, 40)

	_assert_landed_beside(
		spawned,
		FloorFixtures.find_stairs(_net.client_arena),
		FloorFixtures.find_stairs(_net.server_arena),
		true
	)
	assert_int(_net.server_arena.floor_index).is_equal(1)
	assert_int(_net.client_arena.floor_index).is_equal(1)
	var ascents: Array = _capture.matching(
		"floors: ascent stage=%s" % FloorTransitions.ASCENT_STAGE_ASCEND
	)
	assert_array(ascents).has_size(1)
	if ascents.size() == 1:
		assert_bool(String(ascents[0]).ends_with("body=%s" % server_remote.actor_id)).is_true()


func test_a_remote_clients_cross_floor_checkpoint_respawn_lands_on_the_checkpoint_on_both_peers(
) -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var floor_one_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 1)
	var key := FloorState.checkpoint_key(1, String(floor_one_doc["checkpoint"]))
	_net.server_arena.floor_state.visited_checkpoints[key] = true

	assert_bool(_net.server_arena.warp_to(key, server_remote)).is_true()
	await _settle_on_floor(spawned, 1)
	await _net.advance_frames(self, 40)

	_assert_landed_beside(
		spawned,
		FloorFixtures.find_checkpoint(_net.client_arena),
		FloorFixtures.find_checkpoint(_net.server_arena),
		false
	)


func test_the_first_step_after_a_landing_is_not_reverted_by_the_audit() -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	assert_bool(FloorFixtures.find_stairs_up(_net.server_arena).touch(server_remote)).is_true()
	await _settle_on_floor(spawned, 1)
	await _net.advance_frames(self, 40)

	# West is away from the stairs, whose trigger sits two tiles east.
	await _assert_first_step_holds(spawned)


func test_a_remote_clients_same_floor_checkpoint_warp_lands_on_the_checkpoint_on_both_peers(
) -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var checkpoint := FloorFixtures.find_checkpoint(_net.client_arena)
	# Not already there, so a red result is not vacuous.
	assert_float(client_remote.global_position.distance_to(checkpoint.global_position)).is_greater(
		64.0
	)
	_visit_checkpoint(2)

	assert_bool(_net.server_arena.warp_to(_checkpoint_key(2), server_remote)).is_true()
	assert_int(_net.server_arena.floor_index).is_equal(2)
	await _net.advance_frames(self, 40)

	_assert_landed_beside(
		spawned, checkpoint, FloorFixtures.find_checkpoint(_net.server_arena), false
	)


func test_the_first_step_after_a_same_floor_warp_is_not_reverted_by_the_audit() -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	_visit_checkpoint(2)

	assert_bool(_net.server_arena.warp_to(_checkpoint_key(2), server_remote)).is_true()
	await _net.advance_frames(self, 40)

	await _assert_first_step_holds(spawned)


func test_a_remote_clients_game_over_entry_fallback_lands_it_in_the_entry_room_on_both_peers(
) -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	await _park_in_a_side_room(spawned)

	_net.server_arena.game_over._respawn_player_after_death(server_remote)
	await _net.advance_frames(self, 40)

	_assert_landed_in_entry_room(spawned)


func test_the_first_step_after_a_game_over_entry_fallback_is_not_reverted_by_the_audit() -> void:
	var spawned := await _remote_on_floor_two()
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	await _park_in_a_side_room(spawned)

	_net.server_arena.game_over._respawn_player_after_death(server_remote)
	await _net.advance_frames(self, 40)

	# West is clear of the entry room's StairsUp, which sits at the north-west corner.
	await _assert_first_step_holds(spawned)


## Two joined peers with the server on floor 2, the turn clock live so the step
## audit runs, and floors 1 and 2 cleared of roster hostiles so no combat pulls the
## audit into a fight. Returns the remote body on each peer, keyed as `NetLoopback`
## expects.
func _remote_on_floor_two() -> Dictionary:
	var pair: Array = await _net.joined(self)
	# Both copies share one physics space. The client's copy would otherwise collide
	# with the server's copy of the same body and get pushed about by it, so the
	# client copy leaves physics (the server copy keeps its layer for StairsUp).
	pair[1].collision_layer = 0
	pair[1].collision_mask = 0
	_net.server_arena.turn_controller.enabled = true
	FloorFixtures.record_roster_dead(_net.server_arena, 1)
	FloorFixtures.record_roster_dead(_net.server_arena, 2)
	_net.server_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 2))
	await _net.pump_until(
		func() -> bool:
			return _net.client_arena.floor_index == 2 and _net.client_arena.is_floor_loaded()
	)
	await _settle_bodies_agree(pair)
	return {
		NetLoopback.CLIENT_REMOTE_KEY: pair[1],
		NetLoopback.SERVER_REMOTE_KEY: pair[0],
	}


## One `STEP` west from where the remote stands settles on both peers, and the audit
## keeps it. Call after the landing has settled.
func _assert_first_step_holds(spawned: Dictionary) -> void:
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var landed := client_remote.global_position

	await _net.displace(spawned, -NetLoopback.STEP)
	await _net.advance_frames(self, 5)

	_net.assert_at(self, spawned, landed - NetLoopback.STEP)
	assert_bool(_close(_net.anchor_of(server_remote), landed - NetLoopback.STEP)).is_true()


func _checkpoint_key(floor: int) -> String:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % floor)
	return FloorState.checkpoint_key(floor, String(doc["checkpoint"]))


func _visit_checkpoint(floor: int) -> void:
	_net.server_arena.floor_state.visited_checkpoints[_checkpoint_key(floor)] = true


## Moves the remote's body to the centre of `room:1`, which has neither the entry,
## the checkpoint nor the stairs, so no trigger fires and `last_checkpoint_key`
## stays empty. A respawn then takes the entry fallback.
func _park_in_a_side_room(spawned: Dictionary) -> void:
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var floor_state := _net.server_arena.floor_state
	var centre: Vector2 = floor_state.room_centers["room:1"]
	await _net.displace(spawned, centre - client_remote.global_position)
	await _net.advance_frames(self, 5)
	assert_bool(floor_state.last_checkpoint_key.is_empty()).is_true()
	var entry_id := _net.client_arena.floor_spawner._entry_room_id(floor_state.floor_doc)
	var entry_rect: Rect2 = floor_state.room_rects[entry_id]
	assert_bool(entry_rect.has_point(client_remote.global_position)).is_false()
	(
		assert_float(client_remote.global_position.distance_to(floor_state.entry_room_center()))
		. is_greater(64.0)
	)


## The client's body lands at the entry room's first slot, and the server's copy
## matches it.
func _assert_landed_in_entry_room(spawned: Dictionary) -> void:
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var floor_state := _net.client_arena.floor_state
	var entry_id := _net.client_arena.floor_spawner._entry_room_id(floor_state.floor_doc)
	var entry_rect: Rect2 = floor_state.room_rects[entry_id]
	var landed := client_remote.global_position

	assert_bool(entry_rect.has_point(landed)).is_true()
	# A lone body takes slot 0.
	var slot := floor_state.entry_room_center() + FloorState.ENTRY_PLAYER_OFFSETS[0]
	assert_bool(_close(landed, slot)).is_true()
	assert_bool(_close(server_remote.global_position, landed)).is_true()


## Waits until both peers stand on `floor`, the client's floor is loaded, and the two
## body copies agree. Then the caller settles past the audit's warp window.
func _settle_on_floor(spawned: Dictionary, floor: int) -> void:
	await _net.pump_until(
		func() -> bool:
			return (
				_net.server_arena.floor_index == floor
				and _net.client_arena.floor_index == floor
				and _net.client_arena.is_floor_loaded()
				and _bodies_agree(spawned)
			)
	)


func _settle_bodies_agree(spawned: Array) -> void:
	await _net.pump_until(
		func() -> bool: return _close(spawned[0].global_position, spawned[1].global_position)
	)


## The client's body lands within the standoff plus the spill of its destination,
## outside the entry room, and the server's copy matches it.
func _assert_landed_beside(
	spawned: Dictionary, client_anchor: Node2D, server_anchor: Node2D, with_standoff: bool
) -> void:
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	var bound := _landing_bound(with_standoff)
	var landed := client_remote.global_position

	assert_float(landed.distance_to(client_anchor.global_position)).is_less_equal(bound)
	var arena := _net.client_arena
	var entry_id := arena.floor_spawner._entry_room_id(arena.floor_state.floor_doc)
	var entry_rect: Rect2 = arena.floor_state.room_rects[entry_id]
	assert_bool(entry_rect.has_point(landed)).is_false()

	assert_bool(_close(server_remote.global_position, landed)).is_true()
	(
		assert_float(server_remote.global_position.distance_to(server_anchor.global_position))
		. is_less_equal(bound)
	)


## The largest entry-spawn spill, plus the trigger standoff when the destination is
## the stairs down. Computed from the constants, not hardcoded.
func _landing_bound(with_standoff: bool) -> float:
	var spill := 0.0
	for offset: Vector2 in FloorSpawner.ENTRY_SPAWN_OFFSETS:
		spill = maxf(spill, offset.length())
	if with_standoff:
		spill += FloorTransitions.TRIGGER_STANDOFF_PX.length()
	return spill


func _bodies_agree(spawned: Dictionary) -> bool:
	var client_remote: PlayerActor = spawned[NetLoopback.CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[NetLoopback.SERVER_REMOTE_KEY]
	return _close(client_remote.global_position, server_remote.global_position)


func _close(a: Vector2, b: Vector2) -> bool:
	var d := (a - b).abs()
	return d.x <= NetLoopback.NEAR.x and d.y <= NetLoopback.NEAR.y
