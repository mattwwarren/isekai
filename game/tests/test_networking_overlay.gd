extends GdUnitTestSuite

## The floor overlay over a real ENet loopback (RFC 0012 B8 / D-OVERLAY
## (proposal)). The authority seeds and writes it; a client takes it only as one
## reliable snapshot, sent right after the floor document on the same ordered
## channel and stamped with the floor it describes (D-AUTH, D-JOIN). Floor
## build, late join and a reconnect with a kept arena share that one path. The
## offline half is `test_floor_overlay.gd`.

const HEAT := {FloorOverlay.TYPE_KEY: "heat", FloorOverlay.INTENSITY_KEY: 40}
const CELL := Vector2i(2, 3)
## A state no server here ever holds, so a client that shows it was handed it by
## something other than the server's snapshot.
const POISON := {
	FloorOverlay.BASELINE_KEY:
	{
		FloorOverlay.TYPE_KEY: "dark",
		FloorOverlay.INTENSITY_KEY: 100,
	},
	FloorOverlay.CELLS_KEY: [[9, 9, "dark", 100, -1]],
}
const CLEAR_SUBTITLE := "STEP HERE TO DESCEND"

var _net: NetLoopback
## Every `world_shaped` frame the sink accepted, for the live-cast cases.
var _frames: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_frames = []
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	if EventSink.world_shaped_submitted.is_connected(_on_world_shaped):
		EventSink.world_shaped_submitted.disconnect(_on_world_shaped)
	_net.teardown()
	# A second build queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_live_client_reaches_the_servers_baseline() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return

	assert_int(_net.client_arena.floor_index).is_equal(_net.server_arena.floor_index)
	assert_that(_client().terrain_at(Vector2.ZERO)).is_equal("heat")
	assert_int(_client().intensity_at(Vector2.ZERO)).is_equal(40)


func test_a_late_joiner_receives_the_cells_written_before_it_arrived() -> void:
	var doc := TestSupport.overlay_floor_doc(HEAT)
	var build := func() -> void:
		_net.server_arena.build_floor(doc)
		_server().write_cells([CELL, CELL + Vector2i.RIGHT], "chill", 25, FloorOverlay.NO_EXPIRY)

	var peer_id := await _net.late_join(build)
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	await _net.pump_until(_net.overlay_synced)

	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_int(_client().stored_count()).is_equal(2)
	assert_that(_client().terrain_at(TestSupport.cell_center(CELL))).is_equal("chill")


## The snapshot is sent even when empty, so the floor a client leaves takes its
## cells with it.
func test_a_floor_change_clears_the_clients_stale_cells() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	_server().write_cells([CELL], "chill", 25, FloorOverlay.NO_EXPIRY)
	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.overlay_synced)
	assert_int(_client().stored_count()).is_equal(1)

	var next := TestSupport.overlay_floor_doc(null)
	next["floor"] = 1
	_net.server_arena.build_floor(next)
	await _net.pump_until(_net.overlay_synced)

	assert_int(_net.client_arena.floor_index).is_equal(1)
	assert_int(_client().stored_count()).is_equal(0)
	assert_dict(_client().cell_at(TestSupport.cell_center(CELL))).is_empty()
	assert_dict(_client().cell_at(Vector2.ZERO)).is_empty()


## D-AUTH: a replica's overlay takes writes, seeds, floor switches and run ends
## from nobody but the server's snapshot.
func test_a_client_write_seed_or_clear_changes_nothing() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var server_before := _server().snapshot()
	var client_before := _client().snapshot()

	assert_int(_client().write_cells([CELL], "dark", 50, FloorOverlay.NO_EXPIRY)).is_equal(0)
	_client().seed_from_floor(
		TestSupport.overlay_floor_doc(
			{FloorOverlay.TYPE_KEY: "light", FloorOverlay.INTENSITY_KEY: 70}
		)
	)
	_client().switch_floor(0, 1, true, TestSupport.overlay_floor_doc(null))
	_client().end_run()

	assert_int(_client().stored_count()).is_equal(0)
	assert_dict(_client().snapshot()).is_equal(client_before)
	assert_dict(_server().snapshot()).is_equal(server_before)
	assert_int(_server().stored_count()).is_equal(0)


## A floor the party left keeps its cells on the server (RFC 0012 B11); coming
## back sends the client that floor's surviving cells as the snapshot of the
## floor it enters (D-JOIN). The kept floors themselves never cross the wire.
func test_returning_to_a_floor_sends_the_client_that_floors_surviving_cells() -> void:
	var doc := TestSupport.overlay_floor_doc(HEAT)
	if not await _connected_on(doc):
		return
	_server().write_cells([CELL], "chill", 25, FloorOverlay.NO_EXPIRY)
	var away := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 1)
	_net.server_arena.build_floor(away)
	await _net.pump_until(_net.overlay_synced)
	assert_int(_client().stored_count()).is_equal(0)

	_net.server_arena.build_floor(doc)
	await _net.pump_until(_net.overlay_synced)

	assert_int(_net.client_arena.floor_index).is_equal(0)
	assert_int(_server().stored_count()).is_equal(1)
	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_that(_client().terrain_at(TestSupport.cell_center(CELL))).is_equal("chill")
	assert_dict(_client()._kept).is_empty()


## The run's end empties the overlay on the server, and the same snapshot path
## that carries a write carries the empty overlay to a connected client.
func test_a_run_end_empties_the_clients_cells() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	_server().write_cells([CELL], "chill", 25, FloorOverlay.NO_EXPIRY)
	_server().sync_to_all_peers()
	await _net.pump_until(_net.overlay_synced)
	assert_int(_client().stored_count()).is_equal(1)

	_server().end_run()
	await _net.pump_until(_net.overlay_synced)

	assert_int(_server().stored_count()).is_equal(0)
	assert_int(_client().stored_count()).is_equal(0)
	assert_that(_client().terrain_at(Vector2.ZERO)).is_equal("heat")


## A client builds every floor it is sent itself, from `_receive_floor_document`;
## that build reaches the overlay and must neither seed nor clear it.
func test_a_client_build_neither_seeds_nor_clears() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var stale := {
		FloorOverlay.BASELINE_KEY:
		{
			FloorOverlay.TYPE_KEY: "chill",
			FloorOverlay.INTENSITY_KEY: 10,
		},
		FloorOverlay.CELLS_KEY: [[CELL.x, CELL.y, "shock", 5, -1]],
	}
	assert_bool(_client().apply_snapshot(_net.client_arena.floor_index, stale)).is_true()

	_net.client_arena.build_floor(
		TestSupport.overlay_floor_doc(
			{FloorOverlay.TYPE_KEY: "light", FloorOverlay.INTENSITY_KEY: 70}
		)
	)

	assert_dict(_client().snapshot()).is_equal(stale)


## A client forging the authority-mode snapshot RPC at the server is refused by
## the engine's mode check before the handler runs; the owner's sentinel is what
## proves the forged packet has been and gone. The direct calls prove the
## handler's own guard and `apply_snapshot` refuse on the authority too.
func test_a_forged_snapshot_from_a_client_changes_nothing_on_the_server() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var floor := _net.server_arena.floor_index
	_server().write_cells([CELL], "heat", 30, FloorOverlay.NO_EXPIRY)
	var before := _server().snapshot()

	_client()._receive_snapshot.rpc_id(1, 1, floor, POISON)
	await _net.sentinel(self, fight)

	assert_dict(_server().snapshot()).is_equal(before)
	assert_bool(_server().apply_snapshot(floor, POISON)).is_false()
	_server()._receive_snapshot(1, floor, POISON)
	assert_dict(_server().snapshot()).is_equal(before)


## A reconnect keeps the client's arena, and `_receive_floor_document` skips an
## identical document without rebuilding, so only the snapshot sent beside it
## can overwrite what the client held.
func test_a_reconnect_with_a_kept_arena_converges_without_a_rebuild() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var floor_root := _net.client_arena.floor_state.floor_root
	assert_bool(_client().apply_snapshot(_net.client_arena.floor_index, POISON)).is_true()
	_server().write_cells([CELL], "chill", 15, FloorOverlay.NO_EXPIRY)

	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.overlay_synced)

	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_that(_client().terrain_at(TestSupport.cell_center(CELL))).is_equal("chill")
	assert_object(_net.client_arena.floor_state.floor_root).is_same(floor_root)


## A snapshot stamped with a floor the client is not on is dropped. The floor's
## clear marker, sent after it on the same ordered channel, is what proves it
## has arrived.
func test_a_snapshot_for_another_floor_is_ignored() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var peer_id := _net.client_api.get_unique_id()
	var floor := _net.server_arena.floor_index
	var before := _client().snapshot()

	_server()._receive_snapshot.rpc_id(peer_id, peer_id, floor + 5, POISON)
	_net.server_arena._receive_floor_clear.rpc_id(peer_id, peer_id, floor)
	await _net.pump_until(_client_marked_clear)

	assert_bool(_client_marked_clear()).override_failure_message("marker never landed").is_true()
	assert_dict(_client().snapshot()).is_equal(before)


## A live cast (RFC 0012 B9, an RFC 0012 proposal) reaches a connected client by
## the one full snapshot `ShapeCast.after_resolution` sends once it has written,
## never by `ShapeCast.write` alone. `cell_count` is the server's write count.
func test_a_live_cast_reaches_a_connected_client_by_snapshot() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var body := _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	var before := _server().stored_count()
	EventSink.world_shaped_submitted.connect(_on_world_shaped)

	ShapeCast.after_resolution(
		body, [TestSupport.make_shape_effect()], {"outcome": "success"}, true
	)
	await _net.pump_until(_net.overlay_synced)

	assert_array(_frames).has_size(1)
	var written := int(_frames[0]["cell_count"])
	assert_int(written).is_greater(0)
	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_int(_server().stored_count()).is_equal(before + written)
	assert_int(_client().stored_count()).is_equal(before + written)


## Two shapes in one resolution converge on the client, the later one holding the
## overlap. Convergence only: the single send is pinned in `test_shape_cast.gd`,
## because equal state cannot tell one snapshot from two.
func test_two_shapes_in_one_resolution_reach_the_client_together() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(HEAT)):
		return
	var body := _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	var center := FloorOverlay.cell_of(body.global_position)
	var shapes := [
		TestSupport.make_shape_effect(),
		TestSupport.make_shape_effect({"damage_type": "chill", "radius": 2}),
	]

	ShapeCast.after_resolution(body, shapes, {"outcome": "success"}, true)
	await _net.pump_until(_net.overlay_synced)

	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_that(_client().terrain_at(TestSupport.cell_center(center))).is_equal("chill")
	var outer := TestSupport.cell_center(center + Vector2i(2, 0))
	assert_that(_client().terrain_at(outer)).is_equal("heat")
	assert_that(_server().terrain_at(TestSupport.cell_center(center))).is_equal("chill")


## RFC 0012 B10 (an RFC 0012 proposal): a peer reads the same `terrain` from the
## replicated overlay that the authority reads, and nothing beside the cell.
func test_a_client_reads_the_same_terrain_as_the_server() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(null)):
		return
	var peer_id := _net.client_api.get_unique_id()
	var server_body := _net.server_arena.actor_for_peer(peer_id)
	var client_body := _net.client_arena.actor_for_peer(peer_id)
	var cell := FloorOverlay.cell_of(server_body.global_position)
	_server().write_cells([cell], "heat", 30, FloorOverlay.NO_EXPIRY)
	_net.server_arena.sync_floor_to_peer(peer_id)
	await _net.pump_until(_net.overlay_synced)

	client_body.global_position = TestSupport.cell_center(cell)
	assert_dict(WorldReader.read(server_body)).is_equal({"terrain": "heat"})
	assert_dict(WorldReader.read(client_body)).is_equal(WorldReader.read(server_body))
	client_body.global_position = TestSupport.cell_center(cell + Vector2i(3, 0))
	assert_dict(WorldReader.read(client_body)).is_empty()


## Expiry is read against the replicated run clock, so once the server's tick
## passes the cell's expiry and reaches the client, the client reads no terrain.
func test_a_client_reads_no_terrain_once_the_replicated_clock_passes_expiry() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(null)):
		return
	var peer_id := _net.client_api.get_unique_id()
	var client_body := _net.client_arena.actor_for_peer(peer_id)
	var cell := FloorOverlay.cell_of(client_body.global_position)
	var expires := _net.server_arena.now_tick() + 5
	_server().write_cells([cell], "heat", 30, expires)
	_net.server_arena.sync_floor_to_peer(peer_id)
	await _net.pump_until(_net.overlay_synced)
	assert_dict(WorldReader.read(client_body)).is_equal({"terrain": "heat"})

	TestSupport.set_tick(_net.server_arena, expires)
	await _net.pump_until(func() -> bool: return _net.client_arena.now_tick() >= expires)

	assert_int(_net.client_arena.now_tick()).is_greater_equal(expires)
	assert_dict(WorldReader.read(client_body)).is_empty()


## D-AUTH: a hazard is the authority's to apply; a replica's tick changes no hp.
func test_a_hazard_tick_on_a_client_arena_changes_nothing() -> void:
	if not await _connected_on(TestSupport.overlay_floor_doc(null)):
		return
	var peer_id := _net.client_api.get_unique_id()
	var server_body := _net.server_arena.actor_for_peer(peer_id)
	var client_body := _net.client_arena.actor_for_peer(peer_id)
	var cell := FloorOverlay.cell_of(server_body.global_position)
	_server().write_cells([cell], "heat", 100, FloorOverlay.NO_EXPIRY)
	_net.server_arena.sync_floor_to_peer(peer_id)
	await _net.pump_until(_net.overlay_synced)
	client_body.global_position = TestSupport.cell_center(cell)
	var before := [server_body.hp, client_body.hp]

	HazardTick.after_beat(_net.client_arena)

	assert_array([server_body.hp, client_body.hp]).is_equal(before)
	assert_array(server_body.stat_modifiers).is_empty()
	assert_array(client_body.stat_modifiers).is_empty()


func _on_world_shaped(payload: Dictionary) -> void:
	_frames.append(payload)


## Connects, has the server build `doc`, and waits for the client's overlay to
## match. False, already failed, when the loopback never connected or the
## snapshot never arrived.
func _connected_on(doc: Dictionary) -> bool:
	var connected := await _net.build_after_connect(doc)
	assert_bool(connected).override_failure_message("loopback never connected").is_true()
	if not connected:
		return false
	await _net.pump_until(_net.overlay_synced)
	var synced := _net.overlay_synced()
	assert_bool(synced).override_failure_message("the overlay never reached the client").is_true()
	return synced


func _client_marked_clear() -> bool:
	var floor_root := _net.client_arena.floor_state.floor_root
	if floor_root == null:
		return false
	var subtitle := floor_root.get_node_or_null("Stairs/%s" % FloorTrigger.SUBTITLE_NAME) as Label
	return subtitle != null and subtitle.text == CLEAR_SUBTITLE


func _server() -> FloorOverlay:
	return _net.server_arena.floor_overlay


func _client() -> FloorOverlay:
	return _net.client_arena.floor_overlay
