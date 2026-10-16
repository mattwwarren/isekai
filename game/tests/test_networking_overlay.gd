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


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	# A second build queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_live_client_reaches_the_servers_baseline() -> void:
	if not await _connected_on(_doc_with(HEAT)):
		return

	assert_int(_net.client_arena.floor_index).is_equal(_net.server_arena.floor_index)
	assert_that(_client().terrain_at(Vector2.ZERO)).is_equal("heat")
	assert_int(_client().intensity_at(Vector2.ZERO)).is_equal(40)


func test_a_late_joiner_receives_the_cells_written_before_it_arrived() -> void:
	var doc := _doc_with(HEAT)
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
	assert_that(_client().terrain_at(_inside(CELL))).is_equal("chill")


## The snapshot is sent even when empty, so the floor a client leaves takes its
## cells with it.
func test_a_floor_change_clears_the_clients_stale_cells() -> void:
	if not await _connected_on(_doc_with(HEAT)):
		return
	_server().write_cells([CELL], "chill", 25, FloorOverlay.NO_EXPIRY)
	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.overlay_synced)
	assert_int(_client().stored_count()).is_equal(1)

	var next := _doc_with(null)
	next["floor"] = 1
	_net.server_arena.build_floor(next)
	await _net.pump_until(_net.overlay_synced)

	assert_int(_net.client_arena.floor_index).is_equal(1)
	assert_int(_client().stored_count()).is_equal(0)
	assert_dict(_client().cell_at(_inside(CELL))).is_empty()
	assert_dict(_client().cell_at(Vector2.ZERO)).is_empty()


## D-AUTH: a replica's overlay takes writes, seeds and clears from nobody but
## the server's snapshot.
func test_a_client_write_seed_or_clear_changes_nothing() -> void:
	if not await _connected_on(_doc_with(HEAT)):
		return
	var server_before := _server().snapshot()
	var client_before := _client().snapshot()

	assert_int(_client().write_cells([CELL], "dark", 50, FloorOverlay.NO_EXPIRY)).is_equal(0)
	_client().seed_from_floor(
		_doc_with({FloorOverlay.TYPE_KEY: "light", FloorOverlay.INTENSITY_KEY: 70})
	)
	_client().clear()

	assert_int(_client().stored_count()).is_equal(0)
	assert_dict(_client().snapshot()).is_equal(client_before)
	assert_dict(_server().snapshot()).is_equal(server_before)
	assert_int(_server().stored_count()).is_equal(0)


## A client builds every floor it is sent itself, from `_receive_floor_document`;
## that build reaches the overlay and must neither seed nor clear it.
func test_a_client_build_neither_seeds_nor_clears() -> void:
	if not await _connected_on(_doc_with(HEAT)):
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
		_doc_with({FloorOverlay.TYPE_KEY: "light", FloorOverlay.INTENSITY_KEY: 70})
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
	if not await _connected_on(_doc_with(HEAT)):
		return
	var floor_root := _net.client_arena.floor_state.floor_root
	assert_bool(_client().apply_snapshot(_net.client_arena.floor_index, POISON)).is_true()
	_server().write_cells([CELL], "chill", 15, FloorOverlay.NO_EXPIRY)

	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.overlay_synced)

	assert_dict(_client().snapshot()).is_equal(_server().snapshot())
	assert_that(_client().terrain_at(_inside(CELL))).is_equal("chill")
	assert_object(_net.client_arena.floor_state.floor_root).is_same(floor_root)


## A snapshot stamped with a floor the client is not on is dropped. The floor's
## clear marker, sent after it on the same ordered channel, is what proves it
## has arrived.
func test_a_snapshot_for_another_floor_is_ignored() -> void:
	if not await _connected_on(_doc_with(HEAT)):
		return
	var peer_id := _net.client_api.get_unique_id()
	var floor := _net.server_arena.floor_index
	var before := _client().snapshot()

	_server()._receive_snapshot.rpc_id(peer_id, peer_id, floor + 5, POISON)
	_net.server_arena._receive_floor_clear.rpc_id(peer_id, peer_id, floor)
	await _net.pump_until(_client_marked_clear)

	assert_bool(_client_marked_clear()).override_failure_message("marker never landed").is_true()
	assert_dict(_client().snapshot()).is_equal(before)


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


## Floor 0's document with `ambient` set to `ambient`, or with none at all for
## null.
func _doc_with(ambient: Variant) -> Dictionary:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	if ambient != null:
		doc["ambient"] = ambient
	return doc


## A point well inside `cell`, clear of its edges.
func _inside(cell: Vector2i) -> Vector2:
	return (Vector2(cell) + Vector2(0.5, 0.5)) * Arena.TILE_PX
