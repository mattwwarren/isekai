extends GdUnitTestSuite

# #508 (D-AUTH): every `any_peer` RPC that acts on a body acts only for the peer
# that owns it. Each case sends a forged RPC from the client, then the owner's
# own legitimate RPC as an ordering sentinel (the reliable channel is ordered),
# and only then asserts the forged one had no effect. Every case drives a real
# ENet loopback. At an `actor_id`-claim site the body is resolved from the
# sender, so those pins assert on the sender's own body, the one a lost compare
# would act on.

const _RITE := "skill:loan:borrowed-step"

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_remote_request_verb_naming_the_hosts_body_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var taken := server_host.turns_taken
	EventSink.clear()

	_net.client_arena.actor_for_peer(1).verb_controller.request_verb.rpc_id(
		1, VerbParams.STRIKE, {}
	)
	await _net.sentinel(self, fight)

	assert_array(EventSink.events()).is_empty()
	assert_int(server_host.turns_taken).is_equal(taken)
	assert_int(_net.server_arena.turn_controller.turn_index).is_equal(1)


func test_a_remote_release_block_on_the_hosts_body_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	server_host.blocking = true

	_net.client_arena.actor_for_peer(1).verb_controller.release_block.rpc_id(1)
	await _net.sentinel(self, fight)

	assert_bool(server_host.blocking).is_true()
	assert_bool((fight["server_remote"] as PlayerActor).blocking).is_false()


func test_a_remote_release_stance_on_the_hosts_body_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	server_host.movement_component.mode = MovementComponent.Mode.SPRINT
	server_remote.movement_component.mode = MovementComponent.Mode.SPRINT

	_net.client_arena.actor_for_peer(1).verb_controller.release_stance.rpc_id(1, VerbParams.SPRINT)
	(fight["client_remote"] as PlayerActor).verb_controller.release_stance.rpc_id(
		1, VerbParams.SPRINT
	)
	await _net.pump_until(
		func() -> bool: return server_remote.movement_component.mode == MovementComponent.Mode.WALK
	)

	assert_int(server_remote.movement_component.mode).is_equal(MovementComponent.Mode.WALK)
	assert_int(server_host.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)


## A spawner-built hostile keeps `Actor.owner_peer_id`'s default of the host
## peer, so a remote sender is never its owner.
func test_a_remote_request_verb_on_a_hostile_controller_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var hostile := _net.server_arena.floor_spawner.spawn_enemy(Vector2(-3000.0, 0.0))
	hostile.process_mode = Node.PROCESS_MODE_DISABLED
	await _net.pump_until(
		func() -> bool: return _net.client_arena.actor_for_id(hostile.actor_id) != null
	)
	var client_hostile := _net.client_arena.actor_for_id(hostile.actor_id)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_int(hostile.owner_peer_id).is_equal(1)
	EventSink.clear()

	client_hostile.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, {})
	await _net.sentinel(self, fight)

	assert_array(EventSink.events()).is_empty()


## Both halves of the owner's path: the host's own body through RPC-to-self on
## the listen server, then the remote's own body from its client.
func test_the_owners_own_verb_and_releases_are_still_honoured() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	var turns := _net.server_arena.turn_controller

	await _assert_honoured(server_host.verb_controller, server_host)
	assert_int(turns.turn_index).is_equal(2)
	await _assert_honoured((fight["client_remote"] as PlayerActor).verb_controller, server_remote)
	assert_int(turns.turn_index).is_equal(3)


func test_a_remote_pass_and_move_naming_the_hosts_body_are_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	_net.open_the_remotes_turn(self, fight)
	var taken := server_remote.turns_taken

	_net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_host.actor_id)
	_net.client_arena.turn_controller.request_player_move.rpc_id(1, server_host.actor_id)
	await _net.sentinel(self, fight)

	assert_int(_net.server_arena.turn_controller.turn_index).is_equal(2)
	assert_int(server_remote.turns_taken).is_equal(taken)


func test_a_remote_call_out_answer_claiming_the_hosts_identity_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var turns := _net.server_arena.turn_controller
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	TestSupport.down_player(self, server_host, TestSupport.ROOMY_CEILING)
	turns.request_downed_action(server_host.actor_id, DownedResolver.CALL_OUT)
	assert_bool(server_host.awaiting_call_out).is_true()
	await _net.pump_until(func() -> bool: return turns._turn_player == server_remote)
	assert_object(turns._turn_player).is_same(server_remote)
	var taken := server_remote.turns_taken

	_net.client_arena.turn_controller.request_answer_call_out.rpc_id(
		1, server_host.actor_id, server_host.actor_id
	)
	await _net.sentinel(self, fight)

	assert_bool(server_host.is_downed).is_true()
	assert_bool(server_host.awaiting_call_out).is_true()
	assert_int(server_remote.turns_taken).is_equal(taken)


## Both bodies are downed, or the remote's own `is_downed` check would refuse
## the forged request by itself.
func test_a_remote_downed_action_naming_the_hosts_body_is_refused() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	TestSupport.down_player(self, server_host, TestSupport.ROOMY_CEILING)
	TestSupport.down_player(self, server_remote, TestSupport.ROOMY_CEILING)
	var attempts := server_remote._downed_panel_attempts
	var embers := _net.server_arena.run_state.embers

	_net.client_arena.turn_controller.request_downed_action.rpc_id(
		1, server_host.actor_id, DownedResolver.CALL_OUT
	)
	await _net.sentinel(self, fight)

	assert_int(server_remote._downed_panel_attempts).is_equal(attempts)
	assert_bool(server_remote.is_downed).is_true()
	assert_bool(server_remote.awaiting_call_out).is_false()
	assert_int(_net.server_arena.run_state.embers).is_equal(embers)
	assert_bool(server_host.is_downed).is_true()


## A legal step on the remote's own open turn, so only the `actor_id` compare
## can refuse it: with the compare gone the step pairs and spends the turn.
func test_a_remote_move_step_naming_the_hosts_body_does_not_displace_it() -> void:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	_net.open_the_remotes_turn(self, fight)
	var host_at := server_host.global_position
	var taken := server_remote.turns_taken

	(
		_net
		. client_arena
		. turn_controller
		. _remote_player_protocol
		. request_remote_player_move_step
		. rpc_id(1, server_host.actor_id, NetLoopback.REMOTE_AT + NetLoopback.STEP, 1)
	)
	await _net.sentinel(self, fight)

	assert_int(_net.server_arena.turn_controller.turn_index).is_equal(2)
	assert_int(server_remote.turns_taken).is_equal(taken)
	assert_vector(server_remote.global_position).is_equal_approx(
		NetLoopback.REMOTE_AT, NetLoopback.NEAR
	)
	assert_vector(server_host.global_position).is_equal_approx(host_at, NetLoopback.NEAR)


## The sentinel is the remote's own origin pick with a different leaning, so a
## forged pick that took the remote's origin first would leave the wrong one.
func test_a_remote_origin_and_level_up_choice_naming_another_body_is_refused() -> void:
	var bodies := await _bodies(true)
	if bodies.is_empty():
		return
	var run_state := _net.server_arena.run_state
	var server_host: PlayerActor = bodies["server_host"]
	var server_remote: PlayerActor = bodies["server_remote"]
	assert_bool(run_state._origin_pending_for(server_remote)).is_true()
	TestSupport.owe_level_up(_net.server_arena, server_host)
	TestSupport.owe_level_up(_net.server_arena, server_remote)
	var choice := String(RunUpgrades.level_up_choices(_net.server_arena.run_state)[0]["id"])
	var client_run := _net.client_arena.run_state

	client_run._request_origin_choice.rpc_id(1, server_host.actor_id, "leaning:swift", _RITE)
	_net.client_arena.run_level_up._request_level_up_choice.rpc_id(1, server_host.actor_id, choice)
	client_run._request_origin_choice.rpc_id(1, server_remote.actor_id, "leaning:unseen", _RITE)
	await _net.pump_until(func() -> bool: return not run_state._origin_pending_for(server_remote))

	assert_bool(run_state._origin_pending_for(server_remote)).is_false()
	assert_str(String(run_state.origin_choices[server_remote.actor_id]["leaning"])).is_equal(
		"leaning:unseen"
	)
	assert_array(SkillLedger.skills_for(server_host.actor_id)).is_empty()
	var level_up := _net.server_arena.run_level_up
	assert_int(level_up.pending_for(server_host.actor_id)).is_equal(1)
	assert_int(level_up.pending_for(server_remote.actor_id)).is_equal(1)


func test_a_remote_armed_request_naming_the_hosts_body_is_refused() -> void:
	var bodies := await _bodies(true)
	if bodies.is_empty():
		return
	var server_host: PlayerActor = bodies["server_host"]
	var server_remote: PlayerActor = bodies["server_remote"]
	var client_remote: PlayerActor = bodies["client_remote"]
	LedgerSupport.grant_skill(self, server_host.actor_id, "skill:armed", 0.0)
	LedgerSupport.grant_skill(self, server_remote.actor_id, "skill:armed", 0.0)
	await _net.pump_until(
		func() -> bool:
			return ArmedHand.is_armed(
				_net.server_arena.run_state.armed_hands, server_host.actor_id, "skill:armed"
			)
	)
	var host_before := ArmedHand.ids_for(
		_net.server_arena.run_state.armed_hands, server_host.actor_id
	)
	var recorder := _record_armed_results(client_remote)
	if recorder == null:
		return
	var client_run := _net.client_arena.run_armed
	client_run._request_armed_hand.rpc_id(1, server_host.actor_id, [])
	client_run._request_armed_hand.rpc_id(1, server_remote.actor_id, [])
	await _net.pump_until(
		func() -> bool:
			return (
				(
					ArmedHand
					. ids_for(_net.server_arena.run_state.armed_hands, server_remote.actor_id)
					. is_empty()
				)
				and recorder.replies >= 1
			)
	)
	(
		assert_array(
			ArmedHand.ids_for(_net.server_arena.run_state.armed_hands, server_host.actor_id)
		)
		. is_equal(host_before)
	)
	assert_int(recorder.replies).is_equal(1)


## The sender's own body holds points and a stored baseline, with the link up, so a lost
## compare would write a `dex` frame for it. The forged request names the host's body
## and `dex`; the owner's own request, the ordering sentinel, names `str`. Exactly one
## frame goes out, and it is the sentinel's.
func test_a_remote_placement_request_naming_the_hosts_body_is_refused() -> void:
	var bodies := await _bodies(true)
	if bodies.is_empty():
		return
	var server_host: PlayerActor = bodies["server_host"]
	var server_remote: PlayerActor = bodies["server_remote"]
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	LinkSupport.connect_oracle_link()
	LedgerSupport.award_and_store_baseline(_net.server_arena, server_remote.actor_id)
	var points_before := AttributePoints.unspent_for(
		_net.server_arena.run_state.attribute_points, server_remote.actor_id
	)
	var client_run := _net.client_arena.run_placement

	client_run._request_placement.rpc_id(1, server_host.actor_id, "dex")
	client_run._request_placement.rpc_id(1, server_remote.actor_id, "str")
	await _net.pump_until(
		func() -> bool:
			OracleLink.poll(TestSupport.LINK_TICK)
			return not LinkSupport.sent_of_type(peer, ContractLinkChecks.TYPE_PLACEMENT).is_empty()
	)

	var frames := LinkSupport.sent_of_type(peer, ContractLinkChecks.TYPE_PLACEMENT)
	assert_array(frames).has_size(1)
	assert_str(str(frames[0]["payload"]["attribute"])).is_equal("str")
	assert_str(str(frames[0]["payload"]["actor"])).is_equal(server_remote.actor_id)
	var run := _net.server_arena.run_placement
	assert_bool(run.is_pending(server_host.actor_id)).is_false()
	(
		assert_int(
			AttributePoints.unspent_for(
				_net.server_arena.run_state.attribute_points, server_host.actor_id
			)
		)
		. is_equal(0)
	)
	(
		assert_int(
			AttributePoints.unspent_for(
				_net.server_arena.run_state.attribute_points, server_remote.actor_id
			)
		)
		. is_equal(points_before)
	)


## The authority answers any request that reaches `begin_conversation` with a
## result for the sender, so the forged request and the sentinel carry distinct
## request ids and the client's screen records every result it is handed.
func test_a_remote_conversation_request_naming_the_hosts_body_is_refused() -> void:
	var bodies := await _bodies()
	if bodies.is_empty():
		return
	var client_remote: PlayerActor = bodies["client_remote"]
	var recorder := _record_conversation_results(client_remote)
	if recorder == null:
		return
	var flow := _net.client_arena.conversation_flow

	flow.request_conversation.rpc_id(
		1, (bodies["server_host"] as PlayerActor).actor_id, "npc:absent", "hello", "req:forged"
	)
	flow.request_conversation.rpc_id(
		1, client_remote.actor_id, "npc:absent", "hello", "req:sentinel"
	)
	await _net.pump_until(func() -> bool: return recorder.received.has("req:sentinel"))

	assert_array(recorder.received).contains_exactly(["req:sentinel"])


func test_a_remote_oracle_offer_choice_naming_the_hosts_body_is_refused() -> void:
	var bodies := await _bodies()
	if bodies.is_empty():
		return
	var host_id := (bodies["server_host"] as PlayerActor).actor_id
	var remote_id := (bodies["server_remote"] as PlayerActor).actor_id
	var level_up := _net.server_arena.run_level_up
	level_up._offer_state[host_id] = {"presented_offer_id": "offer:1"}
	level_up._offer_state[remote_id] = {"presented_offer_id": "offer:2"}
	var client_level_up := _net.client_arena.run_level_up

	client_level_up._request_oracle_offer_choice.rpc_id(1, host_id, "offer:1", "skill:x")
	client_level_up._request_oracle_offer_choice.rpc_id(1, remote_id, "offer:2", "skill:y")
	await _net.pump_until(func() -> bool: return level_up._awaiting_oracle_grant.has(remote_id))

	assert_bool(level_up._awaiting_oracle_grant.has(remote_id)).is_true()
	assert_bool(level_up._awaiting_oracle_grant.has(host_id)).is_false()
	# A direct call on the authority reads a sender of 0 and resolves by the id.
	level_up._request_oracle_offer_choice(host_id, "offer:1", "skill:x")
	assert_bool(level_up._awaiting_oracle_grant.has(host_id)).is_true()
	level_up._request_oracle_offer_choice("player:nobody", "offer:1", "skill:x")
	assert_bool(level_up._awaiting_oracle_grant.has("player:nobody")).is_false()


## The `connect_peers()` path with no fight, as `test_networking_authority.gd`
## takes it: the client's body, then the host's. `with_run` starts a run that
## owes each joiner its origin before either body spawns.
func _bodies(with_run := false) -> Dictionary:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	if port <= 0:
		return {}
	var peer_id := _net.client_api.get_unique_id()
	if with_run:
		_net.server_arena.run_state.start_run(4246, false, true)
	var server_remote := _net.server_arena.floor_spawner.spawn_player(peer_id) as PlayerActor
	var server_host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.actor_for_peer(peer_id) != null
				and _net.client_arena.actor_for_peer(1) != null
			)
	)
	var client_remote := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		return {}
	return {
		"client_remote": client_remote, "server_remote": server_remote, "server_host": server_host
	}


## `controller` sends a strike and both releases through `rpc_id(1, ...)` for
## `body`, its own owner's body on the server, and each one lands.
func _assert_honoured(controller: VerbController, body: PlayerActor) -> void:
	var taken := body.turns_taken
	controller.request_verb.rpc_id(1, VerbParams.STRIKE, {})
	await _net.pump_until(func() -> bool: return body.turns_taken == taken + 1)
	assert_int(body.turns_taken).is_equal(taken + 1)
	var strikes := EventSink.events().filter(
		func(event: Dictionary) -> bool:
			return event["actor"] == body.actor_id and event["verb"] == VerbParams.STRIKE
	)
	assert_array(strikes).is_not_empty()

	body.blocking = true
	controller.release_block.rpc_id(1)
	await _net.pump_until(func() -> bool: return not body.blocking)
	assert_bool(body.blocking).is_false()

	body.movement_component.mode = MovementComponent.Mode.SPRINT
	controller.release_stance.rpc_id(1, VerbParams.SPRINT)
	await _net.pump_until(
		func() -> bool: return body.movement_component.mode == MovementComponent.Mode.WALK
	)
	assert_int(body.movement_component.mode).is_equal(MovementComponent.Mode.WALK)


## Swaps the client body's conversation screen for one that records every
## result it is handed, matching or not. The original is renamed and kept, so
## anything already pointing at it still does.
func _record_conversation_results(client_remote: PlayerActor) -> RecordingScreen:
	var original := client_remote.screens.conversation_screen()
	assert_object(original).is_not_null()
	if original == null:
		return null
	var layer := original.get_parent()
	original.name = "ConversationScreenOriginal"
	var recorder := RecordingScreen.new()
	recorder.name = "ConversationScreen"
	layer.add_child(recorder)
	assert_object(client_remote.screens.conversation_screen()).is_same(recorder)
	return recorder


func _record_armed_results(client_remote: PlayerActor) -> RecordingArmedScreen:
	var original := client_remote.screens.armed_screen()
	assert_object(original).is_not_null()
	if original == null:
		return null
	var layer := original.get_parent()
	original.name = "ArmedScreenOriginal"
	var recorder := RecordingArmedScreen.new()
	recorder.name = "ArmedScreen"
	layer.add_child(recorder)
	assert_object(client_remote.screens.armed_screen()).is_same(recorder)
	return recorder


class RecordingScreen:
	extends ConversationScreen

	var received: Array[String] = []

	func receive_result(
		request_id: String,
		persona_id: String,
		persona_name: String,
		response: String,
		history: Array,
		reason: String
	) -> void:
		received.append(request_id)
		super.receive_result(request_id, persona_id, persona_name, response, history, reason)


class RecordingArmedScreen:
	extends ArmedScreen

	var replies := 0

	func resolve(_reason: String) -> void:
		replies += 1
