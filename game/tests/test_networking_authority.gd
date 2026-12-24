extends GdUnitTestSuite

# The two-peer ENet loopback lives in `NetLoopback` — a real
# loopback, not a mock, so CI exercises the same replication path a second
# Godot instance would (D-AUTH).

const POSITION_EPSILON := 0.5
const VITALS_EPSILON := 0.001

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_client_connects_over_enet_loopback() -> void:
	var port := await _net.connect_peers()
	(
		assert_int(port)
		. override_failure_message("the server should have bound an ephemeral port")
		. is_greater(0)
	)
	(
		assert_int(_net.client_api.get_unique_id())
		. override_failure_message("the client never received a peer id")
		. is_greater(1)
	)


func test_a_joining_player_receives_and_answers_a_starting_skill_choice() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(4246, false, true)
	var server_player := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_player := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	await _net.pump_until(
		func() -> bool:
			var screen := client_player._origin_screen()
			return screen != null and screen.is_open()
	)
	var screen := client_player._origin_screen()
	assert_object(screen).is_not_null()
	if screen == null or server_player == null:
		return
	assert_bool(_net.server_arena.run_state._origin_pending_for(server_player)).is_true()
	assert_bool(screen.choose("leaning:swift")).is_true()
	assert_bool(screen.choose("skill:loan:borrowed-step")).is_true()
	await _net.pump_until(
		func() -> bool: return SkillLedger.skills_for(server_player.actor_id).size() == 1
	)
	assert_array(SkillLedger.skills_for(server_player.actor_id)).has_size(1)
	assert_bool(_net.server_arena.run_state._origin_pending_for(server_player)).is_false()
	await _net.pump_until(func() -> bool: return not screen.is_open())
	assert_bool(screen.is_open()).is_false()


func test_the_server_spawns_an_actor_the_client_can_see() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	(
		assert_object(_net.client_arena.actor_for_peer(peer_id))
		. override_failure_message("the spawn never replicated to the client")
		. is_not_null()
	)


func test_the_server_floor_hostile_replicates_to_a_remote_client() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

	var hostile_id := "enemy:room:1:0:0"
	await _net.pump_until(func() -> bool: return _net.server_arena.actor_for_id(hostile_id) != null)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_id(hostile_id) != null)
	var client_hostile := _net.client_arena.actor_for_id(hostile_id)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_bool(client_hostile is EnemySquare).is_true()
	assert_str(client_hostile.disposition_kind()).is_equal(Actor.DISPOSITION_HOSTILE)


func test_a_client_joining_after_startup_receives_the_existing_floor_roster() -> void:
	# This is the real launch order: the listen server has already built floor 0
	# and dispatched its roster before the remote peer connects. A normal
	# `connect_peers()` test builds the floor after both peers exist and therefore
	# cannot catch a late-join spawn snapshot regression.
	_net.server_peer = ENetMultiplayerPeer.new()
	assert_int(_net.server_peer.create_server(0, 4)).is_equal(OK)
	var port := _net.server_peer.host.get_local_port()
	_net.server_api.multiplayer_peer = _net.server_peer

	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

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

	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.actor_for_id("enemy:room:1:0:0") != null
				and _net.client_arena.actor_for_id("npc:room:0:3:0") != null
			)
	)
	assert_object(_net.client_arena.actor_for_id("enemy:room:1:0:0")).is_not_null()
	assert_object(_net.client_arena.actor_for_id("npc:room:0:3:0")).is_not_null()


func test_a_delayed_initial_floor_document_does_not_delete_a_preloaded_roster() -> void:
	# Simulate the packet ordering that can happen during a real late join:
	# MultiplayerSpawner's existing actors arrive before the floor RPC.
	_net.server_peer = ENetMultiplayerPeer.new()
	assert_int(_net.server_peer.create_server(0, 4)).is_equal(OK)
	var port := _net.server_peer.host.get_local_port()
	_net.server_api.multiplayer_peer = _net.server_peer

	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

	_net.client_peer = ENetMultiplayerPeer.new()
	assert_int(_net.client_peer.create_client("127.0.0.1", port)).is_equal(OK)
	_net.client_api.multiplayer_peer = _net.client_peer
	await _net.pump_until(
		func() -> bool:
			return _net.client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.actor_for_id("enemy:room:1:0:0") != null
				and _net.client_arena.actor_for_id("npc:room:0:3:0") != null
			)
	)

	# Deliver the document only after the roster is already in the client tree.
	_net.client_arena.build_floor(floor_doc)
	assert_object(_net.client_arena.actor_for_id("enemy:room:1:0:0")).is_not_null()
	assert_object(_net.client_arena.actor_for_id("npc:room:0:3:0")).is_not_null()


func test_the_server_floor_document_reaches_a_remote_client_before_play_starts() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["spawns"] = []
	floor_doc.erase("point_total")
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

	await _net.pump_until(func() -> bool: return _net.client_arena.is_floor_loaded())
	assert_bool(_net.client_arena.is_floor_loaded()).is_true()
	var client_floor_id := String(_net.client_arena.floor_state.floor_doc.get("id", ""))
	(
		assert_str(client_floor_id)
		. override_failure_message(
			(
				"the remote floor should retain the authoritative document, got %s"
				% [_net.client_arena.floor_state.floor_doc]
			)
		)
		. is_equal(String(floor_doc.get("id", "")))
	)

	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_player := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	assert_object(client_player).is_not_null()
	if client_player == null:
		return
	assert_bool(_net.client_arena.is_floor_loaded()).is_true()
	assert_vector(client_player.global_position).is_equal_approx(
		_net.client_arena.floor_state.entry_room_center(), Vector2.ONE * 0.001
	)


func test_floor_clear_state_reaches_a_remote_stairs_marker() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["spawns"] = []
	floor_doc.erase("point_total")
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

	await _net.pump_until(func() -> bool: return _net.server_arena.is_floor_cleared())
	await _net.pump_until(func() -> bool: return _net.client_arena.is_floor_loaded())
	await _net.pump_until(
		func() -> bool:
			var stairs := _net.client_arena.find_child("Stairs", true, false) as Stairs
			var subtitle := (
				stairs.get_node_or_null(FloorTrigger.SUBTITLE_NAME) as Label
				if stairs != null
				else null
			)
			return subtitle != null and subtitle.text == "STEP HERE TO DESCEND"
	)
	var client_stairs := _net.client_arena.find_child("Stairs", true, false) as Stairs
	assert_object(client_stairs).is_not_null()
	if client_stairs == null:
		return
	assert_str((client_stairs.get_node(FloorTrigger.SUBTITLE_NAME) as Label).text).is_equal(
		"STEP HERE TO DESCEND"
	)


## The checkpoint marker is built in `_ready`, and a client builds the same
## floor from the authority's document, so the landmark is on every peer with no
## replication of its own.
func test_a_remote_peer_builds_the_checkpoint_marker() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["spawns"] = []
	floor_doc.erase("point_total")
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)

	await _net.pump_until(func() -> bool: return _net.client_arena.is_floor_loaded())
	var client_checkpoint := FloorFixtures.find_checkpoint(_net.client_arena)
	assert_object(client_checkpoint).is_not_null()
	if client_checkpoint == null:
		return
	assert_object(client_checkpoint.get_node_or_null(Checkpoint.MARKER_NAME)).is_not_null()
	var title := client_checkpoint.get_node_or_null(FloorTrigger.TITLE_NAME) as Label
	assert_object(title).is_not_null()
	if title == null:
		return
	assert_str(title.text).is_equal(Checkpoint.TITLE_TEXT)


func test_a_remote_event_is_answered_by_the_owner_and_validated_on_the_server() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(4242)
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var event := {
		"id": "event:remote:shop",
		"kind": "shop",
		"title": "A remote counter",
		"text": "Choose carefully.",
	}
	assert_bool(_net.server_arena.activate_run_event(event, server_actor)).is_true()

	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	await _net.pump_until(
		func() -> bool:
			var screen := client_actor.screens.run_event_screen()
			return screen != null and screen.is_open()
	)
	var screen := client_actor.screens.run_event_screen()
	assert_bool(screen != null).is_true()
	if screen == null:
		return

	# The owner id is part of the request, but ownership is checked against the
	# actual sender on the server before any resource can be spent.
	_net.client_arena.run_state._request_run_event_choice.rpc_id(
		1, "player:someone-else", String(event["id"]), RunUpgrades.LEAVE_CHOICE_ID
	)
	await get_tree().process_frame
	assert_bool(_net.server_arena.run_state.is_event_claimed(String(event["id"]))).is_false()

	assert_bool(screen.choose(RunUpgrades.LEAVE_CHOICE_ID)).is_true()
	await _net.pump_until(
		func() -> bool: return _net.server_arena.run_state.is_event_claimed(String(event["id"]))
	)
	assert_bool(_net.server_arena.run_state.is_event_claimed(String(event["id"]))).is_true()
	await _net.pump_until(func() -> bool: return not screen.is_open())


func test_a_non_miniboss_event_waits_for_a_hostile_room_to_clear() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	_net.server_arena.run_state.start_run(4243)
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["events"] = [
		{
			"id": "event:test:network-safety",
			"room": "room:1",
			"kind": "shop",
			"title": "The Quiet Counter",
			"text": "A small counter waits in the chamber.",
		}
	]
	_net.server_arena.build_floor(doc)
	var server_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	var event: Dictionary = doc["events"][0]

	assert_bool(_net.server_arena.activate_run_event(event, server_actor)).is_false()


func test_a_remote_event_is_cancelled_when_the_server_rebuilds_the_floor() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(4244)
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var event := {
		"id": "event:remote:cancelled",
		"kind": "shop",
		"room": "room:missing",
		"title": "A remote counter",
		"text": "Choose carefully.",
	}
	assert_bool(_net.server_arena.activate_run_event(event, server_actor)).is_true()

	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	await _net.pump_until(
		func() -> bool:
			var screen := client_actor.screens.run_event_screen()
			return screen != null and screen.is_open()
	)
	var screen := client_actor.screens.run_event_screen()
	assert_bool(screen != null).is_true()
	if screen == null:
		return

	_net.server_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	await _net.pump_until(func() -> bool: return not screen.is_open())
	assert_bool(screen.is_open()).is_false()


func test_a_remote_event_request_after_server_cancellation_closes_the_screen() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(4245)
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var event := {
		"id": "event:remote:invalidated",
		"kind": "shop",
		"room": "room:missing",
		"title": "A remote counter",
		"text": "Choose carefully.",
	}
	assert_bool(_net.server_arena.activate_run_event(event, server_actor)).is_true()

	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	await _net.pump_until(
		func() -> bool:
			var screen := client_actor.screens.run_event_screen()
			return screen != null and screen.is_open()
	)
	var screen := client_actor.screens.run_event_screen()
	assert_bool(screen != null).is_true()
	if screen == null:
		return

	_net.server_arena._pending_run_events.erase(peer_id)
	assert_bool(screen.choose(RunUpgrades.LEAVE_CHOICE_ID)).is_true()
	await _net.pump_until(func() -> bool: return not screen.is_open())
	assert_bool(screen.is_open()).is_false()


## Co-op (RFC 0007 B3): a remote player lets go while the host's body still
## stands. Only that body's life ends — it is reborn in place holding the skill
## it named, with a fresh downing count, and nothing is reloaded: the client
## stays connected and the party's run and floor go on untouched.
func test_a_remote_let_go_is_reborn_in_place_while_the_host_stands() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(5252)
	var host_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	for skill_id: String in ["skill:kept", "skill:lost"]:
		var skill := TestSupport.make_skill({"id": skill_id, "proficiency": 30.0})
		assert_bool(SkillLedger.apply_grant(server_actor.actor_id, skill)).is_true()
	var host_skill := TestSupport.make_skill({"id": "skill:host", "proficiency": 25.0})
	assert_bool(SkillLedger.apply_grant(host_actor.actor_id, host_skill)).is_true()
	# The surviving body carries run state of its own into the other's death: a
	# downing already on its count, and a wound. A rebirth that restarted the run,
	# or reset every body rather than the dead one, would wipe both.
	_net.server_arena.run_state.record_downing(host_actor.actor_id)
	host_actor.hp = host_actor.hp_max * 0.5
	var host_before := _host_run_state(host_actor)
	var run_before := _net.server_arena.run_state.snapshot()
	# The let-go prunes the dead body's hand (RFC 0016 B1), so the hands are
	# asserted per body below rather than in the whole-run comparison.
	var hands_before: Dictionary = run_before[RunState.ARMED_HANDS_KEY]
	run_before.erase(RunState.ARMED_HANDS_KEY)
	var floor_before := _net.server_arena.floor_index
	var floor_doc_before := _net.server_arena.floor_state.floor_doc.duplicate(true)
	var checkpoint_before := _net.server_arena.floor_state.last_checkpoint_key
	TestSupport.down_player(self, server_actor, 1000.0)
	await _net.pump_until(func() -> bool: return client_actor.is_downed)

	client_actor.request_downed_action(
		DownedResolver.LET_GO, "", "", PackedStringArray(["skill:kept"])
	)
	await _net.pump_until(func() -> bool: return server_actor.is_dead)
	_net.server_arena.game_over.death_deadline_ms = Time.get_ticks_msec() - 1
	await _net.pump_until(func() -> bool: return not server_actor.is_dead)
	await _net.pump_until(func() -> bool: return not client_actor.is_dead)

	assert_bool(server_actor.is_game_over).is_false()
	assert_bool(host_actor.is_game_over).is_false()
	assert_bool(host_actor.is_dead).is_false()
	assert_bool(_net.server_arena.run_state.is_active()).is_true()
	assert_int(_net.server_arena.floor_index).is_equal(floor_before)
	(
		assert_int(_net.client_peer.get_connection_status())
		. override_failure_message("a co-op rebirth dropped the connection to the reborn peer")
		. is_equal(MultiplayerPeer.CONNECTION_CONNECTED)
	)
	assert_int(_net.server_arena.run_state.downing_count(server_actor.actor_id)).is_equal(0)
	var kept := SkillLedger.skills_for(server_actor.actor_id)
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal("skill:kept")
	# The surviving peer's run and floor are exactly as the other body's death
	# found them: the shared run (the dead body's own downing came and went), the
	# floor document and its checkpoint, and every piece of the host body's own.
	var run_after := _net.server_arena.run_state.snapshot()
	var hands_after: Dictionary = run_after[RunState.ARMED_HANDS_KEY]
	run_after.erase(RunState.ARMED_HANDS_KEY)
	(
		assert_dict(run_after)
		. override_failure_message("the other body's rebirth changed the party's run")
		. is_equal(run_before)
	)
	assert_array(hands_after[server_actor.actor_id]).is_equal(["skill:kept"])
	assert_array(hands_after[host_actor.actor_id]).is_equal(hands_before[host_actor.actor_id])
	assert_dict(_net.server_arena.floor_state.floor_doc).is_equal(floor_doc_before)
	assert_str(_net.server_arena.floor_state.last_checkpoint_key).is_equal(checkpoint_before)
	(
		assert_dict(_host_run_state(host_actor))
		. override_failure_message("the other body's rebirth touched the surviving host's body")
		. is_equal(host_before)
	)


## Co-op with nothing left: the remote body is reborn in place from its origin
## (D-LOAN), so the authority re-arms the First Loan for it alone and the owning
## client is asked again — the same prompt a joining player gets.
func test_a_remote_nothing_left_rebirth_offers_that_player_the_origin_again() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(5254)
	var host_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	assert_bool(_net.server_arena.run_state._origin_pending_for(server_actor)).is_false()
	server_actor.hp_max = 1.0

	server_actor.take_damage(1.0e6, "enemy:downer")
	assert_bool(server_actor.is_dead).is_true()
	_net.server_arena.game_over.death_deadline_ms = Time.get_ticks_msec() - 1
	await _net.pump_until(func() -> bool: return not server_actor.is_dead)
	await _net.pump_until(
		func() -> bool:
			var screen := client_actor._origin_screen()
			return screen != null and screen.is_open()
	)

	assert_bool(host_actor.is_game_over).is_false()
	assert_bool(server_actor.is_game_over).is_false()
	assert_bool(_net.server_arena.run_state._origin_pending_for(server_actor)).is_true()
	assert_bool(_net.server_arena.run_state._origin_pending_for(host_actor)).is_false()
	var screen := client_actor._origin_screen()
	assert_object(screen).is_not_null()
	if screen != null:
		assert_bool(screen.is_open()).is_true()


## What of a standing body's run is its own: where it stands, its vitals, its
## downing count, what it holds and whether it is owed a loan. The position is
## rounded to whole pixels so sub-pixel settling cannot read as a move.
func _host_run_state(host: PlayerActor) -> Dictionary:
	var run_state := _net.server_arena.run_state
	return {
		"position": host.global_position.round(),
		"hp": host.hp,
		"hp_max": host.hp_max,
		"will": host.will,
		"downing_count": run_state.downing_count(host.actor_id),
		"skills": SkillLedger.skills_for(host.actor_id).duplicate(true),
		"owed_loan": run_state._origin_pending_for(host),
		"is_downed": host.is_downed,
		"is_dead": host.is_dead,
		"is_game_over": host.is_game_over,
	}


func test_game_over_state_reaches_a_remote_player() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.run_state.start_run(5253)
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor

	_net.server_arena.game_over.end_game(server_actor)
	await _net.pump_until(func() -> bool: return client_actor.is_game_over)

	assert_bool(client_actor.is_game_over).is_true()
	assert_str(client_actor.game_over_reason).is_equal(GameOverFlow.GAME_OVER_NO_SACRIFICE)
	assert_bool(_net.client_arena.run_state.is_active()).is_false()
	await _net.pump_until(
		func() -> bool:
			var screen := client_actor.screens.game_over_screen()
			return screen != null and screen.is_open()
	)
	var screen := client_actor.screens.game_over_screen()
	assert_bool(screen != null).is_true()
	if screen != null:
		assert_bool(screen.is_open()).is_true()


## D-AUTH gives a player's own body's position authority to the owning peer,
## not the server (see the split-authority test below) — so the authoritative
## write for a player's position now originates on the client, not the
## server, and this asserts the replication direction that actually matches.
func test_an_authoritative_move_replicates_from_the_owning_peer() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	var moved := Vector2(128.0, -64.0)
	client_actor.position = moved
	await _net.pump_until(
		func() -> bool:
			var mirror: Actor = _net.server_arena.actor_for_peer(peer_id)
			return mirror != null and mirror.position.distance_to(moved) < POSITION_EPSILON
	)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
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


## D-AUTH splits one Godot flag two ways: movement/mana authority belongs
## to the owning peer, verb resolution stays the server's. The position-write
## test above bypasses the input/authority path entirely, so it cannot catch
## a regression here — this one drives movement through the real mechanism a
## second peer actually uses: its own local `MovementComponent` ticking under
## its own multiplayer authority.
func test_a_non_host_peers_own_body_is_its_own_movement_authority() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	_net.server_arena.build_floor(floor_doc)
	_net.client_arena.build_floor(floor_doc)
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	(
		assert_int(server_actor.get_multiplayer_authority())
		. override_failure_message("movement/mana authority must belong to the owning peer")
		. is_equal(peer_id)
	)
	(
		assert_int(server_actor.verb_controller.get_multiplayer_authority())
		. override_failure_message(
			"verb resolution must stay server-authoritative regardless of who owns movement"
		)
		. is_equal(1)
	)

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	await _net.pump_until(func() -> bool: return client_actor.is_multiplayer_authority())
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
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	# Through the real authoritative path, not a property poke: `crouch`
	# resolves on the server's VerbController and that is what moves the layer.
	server_actor.verb_controller.request_verb("crouch", {})
	server_actor.take_damage(25.0)
	var expected_hp := server_actor.hp

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	await _net.pump_until(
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


## The regression this cycle's fix closes: `ManaComponent:current` still
## sat on the client-owned synchronizer after the authority split, so a
## server-side spend never replicated — this drives a costed verb through the
## real authoritative path (VerbController.request_verb on the server actor,
## same as the crouch/hp case above) and asserts the client's mirror
## converges downward to match.
func test_a_costed_verb_replicates_body_to_the_client() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	# A verb is spent only in combat (D-MANA), so there has to be an
	# opponent standing there for the spend this case is about to happen at all.
	var opponent: Actor = TestSupport.make_combat_arena(_net.server_arena, server_actor)["enemy"]
	auto_free(opponent)
	var before := server_actor.body_component.current
	server_actor.verb_controller.request_verb("dodge", {})
	var expected := server_actor.body_component.current
	(
		assert_float(expected)
		. override_failure_message("dodge should have spent body on the server")
		. is_less(before)
	)

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	await _net.pump_until(
		func() -> bool: return is_equal_approx(client_actor.body_component.current, expected)
	)
	(
		assert_float(client_actor.body_component.current)
		. override_failure_message(
			(
				"server holds body %f, client still reads %f"
				% [expected, client_actor.body_component.current]
			)
		)
		. is_equal_approx(expected, 0.001)
	)


## A locally predicted dodge must be reversible even when the authority refuses
## it before changing its server-owned `dodging` field (D-AUTH).
func test_a_refused_remote_dodge_rolls_back_local_prediction() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor := _net.server_arena.actor_for_peer(peer_id) as PlayerActor
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	server_actor.cooldowns["dodge"] = server_actor.turn_count + 1
	var prediction_id := client_actor._predict_dodge()
	assert_bool(client_actor.dodging).is_true()
	client_actor.verb_controller.request_verb.rpc_id(1, "dodge", {}, prediction_id)

	await _net.pump_until(func() -> bool: return not client_actor.dodging)
	assert_bool(client_actor.dodging).is_false()


## B4 adds a second replicated pool and a replicated backlash beside the first,
## and a `NodePath` that points at nothing resolves to nothing rather than to an
## error — so a mistyped entry in the three actor scenes would fail silently, the
## exact way `ManaComponent:current` once did. Driven through the real
## authoritative path: a failed red roll is what credits exhaustion on the
## server, and what the client has to see.
func test_a_failed_red_roll_replicates_its_exhaustion_to_the_client() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	var opponent := TestSupport.add_enemy_to_arena(
		_net.server_arena, "enemy:red", server_actor.global_position + Vector2(40.0, 0.0)
	)
	auto_free(opponent)
	opponent.set_physics_process(false)
	TestSupport.force_red_failure(server_actor)
	var event: Dictionary = server_actor.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	var expected := server_actor.exhaustion_component.current
	assert_float(expected).is_greater(0.0)

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	await _net.pump_until(
		func() -> bool: return is_equal_approx(client_actor.exhaustion_component.current, expected)
	)
	(
		assert_float(client_actor.exhaustion_component.current)
		. override_failure_message(
			(
				"server holds exhaustion %f, client still reads %f"
				% [expected, client_actor.exhaustion_component.current]
			)
		)
		. is_equal_approx(expected, 0.001)
	)


## The backlash a dark-energy backfire stamps is replicated for the same reason:
## every peer draws what a body is labouring under, and only one of them wrote it.
func test_a_stamped_backlash_replicates_to_the_client() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)

	var server_actor: Actor = _net.server_arena.actor_for_peer(peer_id)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var backlash := BacklashCatalog.pick(rng)
	BacklashRemap.apply(server_actor, backlash, rng)
	var expected := str(backlash["id"])

	var client_actor: Actor = _net.client_arena.actor_for_peer(peer_id)
	await _net.pump_until(func() -> bool: return client_actor.active_backlash_id == expected)
	assert_str(client_actor.active_backlash_id).is_equal(expected)
	assert_str(client_actor.active_backlash_op).is_equal(str(backlash["op"]))


## The oracle's grown vitals are the authority's to apply (D-AUTH), and every
## peer draws the bar they move. The wire dispatch that gets a vitals frame this
## far is `test_oracle_link_refresh.gd`'s; this test is about what replicates once it
## lands — including the third maximum, which lives on a sub-resource of a child
## node rather than on the body itself.
func test_a_refresh_carrying_vitals_raises_maximums_on_every_peer() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	var expected_hp_max := server_actor.hp_max + 12.5
	var expected_will_max := server_actor.will_max + 4.0
	var expected_mana_max := server_actor.mana_component.mana_params.max_mana + 6.0

	(
		_net
		. server_arena
		. _on_vitals_received(
			server_actor.actor_id,
			LinkSupport.make_vitals(12.5, 4.0, 6.0),
		)
	)

	await _net.pump_until(
		func() -> bool: return absf(client_actor.hp_max - expected_hp_max) < VITALS_EPSILON
	)
	assert_float(client_actor.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)
	await _net.pump_until(
		func() -> bool: return absf(client_actor.will_max - expected_will_max) < VITALS_EPSILON
	)
	assert_float(client_actor.will_max).is_equal_approx(expected_will_max, VITALS_EPSILON)
	await _net.pump_until(
		func() -> bool:
			return (
				absf(client_actor.mana_component.mana_params.max_mana - expected_mana_max)
				< VITALS_EPSILON
			)
	)
	(
		assert_float(client_actor.mana_component.mana_params.max_mana)
		. override_failure_message("the nested sub-resource path is what carries a grown pool")
		. is_equal_approx(expected_mana_max, VITALS_EPSILON)
	)


## D-DEATH's decay sends a smaller bonus, never a negative one, so the ceiling
## comes down and whatever was standing above it comes down with it — on the
## client's copy as much as the server's.
func test_a_lowered_refresh_after_decay_clamps_current_on_every_peer() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	var hp_max_start := server_actor.hp_max
	var grown := LinkSupport.make_vitals(40.0, 40.0, 40.0)
	_net.server_arena._on_vitals_received(server_actor.actor_id, grown)
	server_actor.hp = server_actor.hp_max
	server_actor.will = server_actor.will_max

	var decayed := LinkSupport.make_vitals(10.0, 10.0, 10.0)
	_net.server_arena._on_vitals_received(server_actor.actor_id, decayed)

	var expected_hp_max := hp_max_start + 10.0
	(
		assert_float(server_actor.hp_max)
		. override_failure_message("a decayed refresh lowers the ceiling on the authority first")
		. is_equal_approx(expected_hp_max, VITALS_EPSILON)
	)
	(
		assert_float(server_actor.hp)
		. override_failure_message("a current left above the lowered ceiling is clamped to it")
		. is_equal_approx(expected_hp_max, VITALS_EPSILON)
	)
	await _net.pump_until(
		func() -> bool: return absf(client_actor.hp_max - expected_hp_max) < VITALS_EPSILON
	)
	assert_float(client_actor.hp_max).is_equal_approx(expected_hp_max, VITALS_EPSILON)
	await _net.pump_until(
		func() -> bool: return absf(client_actor.hp - expected_hp_max) < VITALS_EPSILON
	)
	(
		assert_float(client_actor.hp)
		. override_failure_message("the clamped current has to reach the peer drawing the bar")
		. is_equal_approx(expected_hp_max, VITALS_EPSILON)
	)


## The oracle's verb offsets are the authority's to apply (D-AUTH), and every
## peer predicts and draws against them. The wire dispatch that gets a verbs
## frame this far is `test_oracle_link_refresh.gd`'s; this is about what replicates once
## it lands — a Dictionary on a *child* node, which neither existing precedent
## (`.:active_backlash_data`, `ManaComponent:mana_params:max_mana`) covers on its
## own.
func test_a_refresh_carrying_verbs_changes_the_modified_spec_on_every_peer() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor

	_net.server_arena._on_verbs_received(
		server_actor.actor_id, {"dodge": {"range": 30.0, "cost": -1.5}}
	)

	await _net.pump_until(
		func() -> bool: return not client_actor.verb_controller.verb_modifiers.is_empty()
	)
	var client_spec := client_actor.verb_controller.modified_spec(VerbParams.DODGE)
	(
		assert_float(client_spec.range)
		. override_failure_message("the offset has to reach the peer that reads its own reach")
		. is_equal_approx(170.0, VITALS_EPSILON)
	)
	assert_float(client_spec.cost).is_equal_approx(20.5, VITALS_EPSILON)
	(
		assert_float(client_actor.verb_controller.verb_params.dodge.range)
		. override_failure_message("the authored table is untouched on the client")
		. is_equal_approx(140.0, VITALS_EPSILON)
	)
	(
		assert_float(server_actor.verb_controller.verb_params.dodge.cost)
		. override_failure_message("the authored table is untouched on the authority")
		. is_equal_approx(22.0, VITALS_EPSILON)
	)


## D-DEATH's decay lowers what proficiency has bought, so a later frame carries a
## smaller offset — and the smaller one has to replace the larger everywhere, not
## sit behind it.
func test_a_lower_verbs_frame_after_decay_replicates_the_lower_offset() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	_net.server_arena._on_verbs_received(server_actor.actor_id, {"dodge": {"range": 120.0}})
	await _net.pump_until(
		func() -> bool: return is_equal_approx(_client_dodge_range(client_actor), 260.0)
	)

	_net.server_arena._on_verbs_received(server_actor.actor_id, {"dodge": {"range": 20.0}})

	await _net.pump_until(
		func() -> bool: return is_equal_approx(_client_dodge_range(client_actor), 160.0)
	)
	(
		assert_float(_client_dodge_range(client_actor))
		. override_failure_message("a decayed frame replaces the offset rather than adding to it")
		. is_equal_approx(160.0, VITALS_EPSILON)
	)


## D-AUTH's half of the same story: the frame arrives on the socket every peer
## shares, and only the authority's arena is allowed to act on it.
func test_a_client_arena_ignores_a_verbs_frame() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var peer_id := _net.client_api.get_unique_id()
	var server_actor := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_actor := _net.client_arena.actor_for_peer(peer_id) as PlayerActor

	_net.client_arena._on_verbs_received(server_actor.actor_id, {"dodge": {"range": 30.0}})

	(
		assert_dict(client_actor.verb_controller.verb_modifiers)
		. override_failure_message("a client that applied its own frame would fight the authority")
		. is_empty()
	)


func _client_dodge_range(client_actor: PlayerActor) -> float:
	return client_actor.verb_controller.modified_spec(VerbParams.DODGE).range
