extends GdUnitTestSuite

## The wanderer roster over a real ENet loopback (RFC 0019 B2, acceptance 3 /
## D-AUTH, D-JOIN). The authority registers, steps and spawns; a client takes the
## roster only as one reliable snapshot, sent with the floor document on every
## floor build, at a late join, on a reconnect with a kept arena and whenever the
## cleansed set changes. The offline half is `test_wanderer_roster.gd`.

const WANDERER := "persona:w:0"
const WANDERER_BODY := "npc:persona:w:0"
const HOME := 2
## A state no server here ever holds, so a client that shows it was handed it by
## something other than the server's snapshot.
const POISON := {"wanderers": [["persona:poison:0", 9]], "cleansed": [9]}

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	# A second build queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_fixture_document_is_valid_for_a_client() -> void:
	assert_array(ContractLoader.validate("floor", _doc(HOME))).is_empty()


func test_two_peers_agree_on_every_wanderers_floor_after_a_transition() -> void:
	if not await _connected_on(_doc(0)):
		return

	await _walk_cleansed([1, HOME])
	_net.server_arena.build_floor(_doc(3))
	await _net.pump_until(_net.wanderers_synced)

	assert_bool(_net.wanderers_synced()).is_true()
	var snapshot := _server().snapshot()
	assert_array(snapshot["cleansed"]).is_equal([0, 1, HOME])
	assert_int((snapshot["wanderers"] as Array).size()).is_equal(1)
	assert_dict(_client().snapshot()).is_equal(snapshot)


func test_the_client_holds_exactly_one_body_per_standing_wanderer_with_its_persona_id() -> void:
	if not await _connected_on(_doc(0)):
		return
	await _walk_cleansed([1, HOME])

	var body := await _net.client_actor_when(
		WANDERER_BODY, func(actor: Actor) -> bool: return actor.persona_id == WANDERER
	)

	assert_object(body).is_not_null()
	assert_int(_bodies_on(_net.server_arena)).is_equal(1)
	assert_int(_bodies_on(_net.client_arena)).is_equal(1)


func test_a_late_joiner_receives_wanderer_floors_and_cleansed_state() -> void:
	var build := func() -> void:
		for floor in [0, 1, HOME]:
			_net.server_arena.build_floor(_doc(floor))
			FloorFixtures.cleanse(_net.server_arena)

	var peer_id := await _net.late_join(build)
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	await _net.pump_until(_net.wanderers_synced)

	assert_bool(_net.wanderers_synced()).is_true()
	assert_array(_client().snapshot()["cleansed"]).is_equal([0, 1, HOME])
	assert_int((_client().snapshot()["wanderers"] as Array).size()).is_equal(1)
	assert_dict(_client().snapshot()).is_equal(_server().snapshot())


func test_a_reconnect_with_a_kept_arena_replaces_a_stale_mirror() -> void:
	if not await _connected_on(_doc(0)):
		return
	await _walk_cleansed([1, HOME])
	assert_bool(_client().apply_snapshot(POISON)).is_true()
	assert_bool(_net.wanderers_synced()).is_false()

	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.wanderers_synced)

	assert_bool(_net.wanderers_synced()).is_true()
	assert_dict(_client().snapshot()).is_equal(_server().snapshot())


## The #499 check. `_close_client_peer` leaves a kept arena's bodies standing and
## the floor document unchanged, so the replay's document is skipped. This pins
## what the wanderer's own replay does there: it sends the snapshot, and no second
## body for the wanderer appears on either side. #499 itself (stale bodies, ghost
## roster for every replicated NPC) is a standing design issue, not B2's to fix.
func test_a_reconnect_does_not_duplicate_a_wanderer_body() -> void:
	if not await _connected_on(_doc(0)):
		return
	await _walk_cleansed([1, HOME])
	await _net.client_actor_when(WANDERER_BODY, func(_actor: Actor) -> bool: return true)

	_net.server_arena.sync_floor_to_peer(_net.client_api.get_unique_id())
	await _net.pump_until(_net.wanderers_synced)
	await _net.advance_frames(self, 3)

	assert_int(_bodies_on(_net.server_arena)).is_equal(1)
	assert_int(_bodies_on(_net.client_arena)).is_equal(1)
	assert_bool(_net.wanderers_synced()).is_true()


func test_a_cleansing_syncs_the_client_without_a_transition() -> void:
	if not await _connected_on(_doc(HOME)):
		return
	assert_bool(_client().is_cleansed(HOME)).is_false()

	assert_bool(FloorFixtures.cleanse(_net.server_arena)).is_true()
	await _net.pump_until(func() -> bool: return _client().is_cleansed(HOME))

	assert_bool(_client().is_cleansed(HOME)).is_true()
	assert_int(_net.server_arena.floor_index).is_equal(HOME)
	assert_bool(_net.wanderers_synced()).is_true()


func test_end_run_empties_the_clients_mirror() -> void:
	if not await _connected_on(_doc(0)):
		return
	await _walk_cleansed([1, HOME])
	assert_array(_client().snapshot()["cleansed"]).is_not_empty()
	assert_array(_client().snapshot()["wanderers"]).is_not_empty()

	_net.server_arena.floor_state.end_run()
	_server().end_run()
	await _net.pump_until(
		func() -> bool: return _client().snapshot() == {"wanderers": [], "cleansed": []}
	)

	assert_dict(_server().snapshot()).is_equal({"wanderers": [], "cleansed": []})
	assert_dict(_client().snapshot()).is_equal({"wanderers": [], "cleansed": []})


## A client forging the authority-mode snapshot RPC at the server is refused by
## the engine's mode check before the handler runs; the owner's sentinel is what
## proves the forged packet has been and gone. The direct calls prove the
## handler's own guard and `apply_snapshot` refuse on the authority too.
func test_a_forged_snapshot_from_a_client_changes_nothing_on_the_server() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var before := _server().snapshot()

	_client()._receive_snapshot.rpc_id(1, 1, POISON)
	await _net.sentinel(self, fight)

	assert_dict(_server().snapshot()).is_equal(before)
	assert_bool(_server().apply_snapshot(POISON)).is_false()
	_server()._receive_snapshot(1, POISON)
	assert_dict(_server().snapshot()).is_equal(before)


## A client builds every floor it is sent itself, from `_receive_floor_document`;
## that build reaches the roster and must neither register, step nor spawn.
func test_a_client_build_neither_registers_nor_steps() -> void:
	if not await _connected_on(_doc(0)):
		return
	await _walk_cleansed([1, HOME])
	var stale := {"wanderers": [[WANDERER, 1]], "cleansed": [0, 1]}
	assert_bool(_client().apply_snapshot(stale)).is_true()

	_net.client_arena.build_floor(_doc(3))
	_net.client_arena.build_floor(_doc(HOME))

	assert_dict(_client().snapshot()).is_equal(stale)
	assert_array(_client().wanderer_ids()).is_empty()
	assert_int(_client()._transitions).is_equal(0)


## Floor `floor`'s document: the wanderer's home carries the wanderer.
func _doc(floor: int) -> Dictionary:
	var wanderers := [FloorFixtures.wanderer_persona(WANDERER)] if floor == HOME else []
	return FloorFixtures.make_wanderer_floor_doc(floor, wanderers)


## Connects, has the server build `doc`, and waits for the client's roster to
## match. False, already failed, when the loopback never connected or the
## snapshot never arrived.
func _connected_on(doc: Dictionary) -> bool:
	var connected := await _net.build_after_connect(doc)
	assert_bool(connected).override_failure_message("loopback never connected").is_true()
	if not connected:
		return false
	await _net.pump_until(_net.wanderers_synced)
	var synced := _net.wanderers_synced()
	assert_bool(synced).override_failure_message("the roster never reached the client").is_true()
	return synced


## Cleanses the floor the server stands on, then builds and cleanses each of
## `floors` in turn, and waits for the client to agree.
func _walk_cleansed(floors: Array) -> void:
	FloorFixtures.cleanse(_net.server_arena)
	for floor: int in floors:
		_net.server_arena.build_floor(_doc(floor))
		FloorFixtures.cleanse(_net.server_arena)
	await _net.pump_until(_net.wanderers_synced)


func _bodies_on(arena: Arena) -> int:
	var count := 0
	for child in arena.actors.get_children():
		if child is Actor and (child as Actor).actor_id == WANDERER_BODY:
			count += 1
	return count


func _server() -> WandererRoster:
	return _net.server_arena.wanderer_roster


func _client() -> WandererRoster:
	return _net.client_arena.wanderer_roster
