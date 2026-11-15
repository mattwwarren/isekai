extends GdUnitTestSuite

## A level-up pick has no clock (#672). The authority never spends it, never
## replaces the candidates on screen, and never times the player out of it. While
## another body shares the run, a body whose menu is open is held instead: it is
## protected (D-ORDER), out of the turn queue, and takes no world-acting input
## but its pick until its last owed pick is answered. Alone, it is not held.
##
## The hold poller runs once an authority physics frame: each case drives it with
## direct `LevelUpPickHolds._poll_pick_holds()` calls, plus real frames where the
## node's own loop must agree. The listening and grant deadlines stay on the wall
## clock (`RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)` marks), so those are
## back-dated stamps. Oracle traffic goes through `LinkSupport.StubPeer`: no case
## reaches a model (D-LLM).

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _host: PlayerActor
var _guest: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_host = TestSupport.add_player_to_arena(self, _arena, "player:host")
	_guest = TestSupport.add_player_to_arena(self, _arena, "player:guest")


func after_test() -> void:
	# Mode changes detach `LevelUpScreen` panels with `queue_free`; flush them so
	# the run reports no orphans (see `test_level_up_offers.gd`).
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_solo_canned_menu_is_never_spent() -> void:
	_guest.is_game_over = true
	var screen := TestSupport.open_level_up(_arena, _host)

	_poll_long()
	await _advance_frames(3)

	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_bool(screen.is_open()).is_true()
	assert_bool(_host.turn_idle_protected).is_false()


func test_a_solo_oracle_menu_is_never_replaced() -> void:
	var screen := _solo_oracle_menu()

	await _assert_oracle_menu_kept(screen)


func test_a_long_wait_hosts_solo_oracle_menu_is_never_replaced() -> void:
	_arena.run_level_up.configure_listening_wait(300)
	var screen := _solo_oracle_menu()

	await _assert_oracle_menu_kept(screen)


## The offer TTL only ever abandons a request not yet presented: the correlation
## is released at presentation, so candidates on screen have no TTL at all.
func test_the_offer_ttl_never_abandons_presented_candidates() -> void:
	var screen := _solo_oracle_menu()
	var level_up := _arena.run_level_up
	var state: Dictionary = level_up._offer_state[_host.actor_id]
	var presented := String(state["presented_offer_id"])
	state["requested_at_ms"] = Time.get_ticks_msec() - level_up._offer_ttl_ms - 1

	await _advance_frames(1)

	assert_str(String(state["presented_offer_id"])).is_equal(presented)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.ORACLE)
	assert_bool(screen.choose("skill:kept")).is_true()


## The done-when: a body that owes a pick holds no other body. It is protected
## and out of the queue, and the party's fight goes on without it.
func test_a_held_body_is_out_of_the_queue_and_the_party_fights_on() -> void:
	var turns := _hold_guest()
	var hp := _guest.hp
	assert_bool(_guest.turn_idle_protected).is_true()
	assert_bool(_guest.is_targetable()).is_false()
	assert_bool(turns._turn_queue.has(_guest)).is_false()
	assert_bool(turns.can_player_act(_host)).is_true()
	EventSink.clear()
	var turn := turns.turn_index

	for _turn: int in 3:
		_host.verb_controller.resolve("dodge", {})
		_poll()

	assert_int(turns.turn_index).is_equal(turn + 3)
	assert_object(turns._turn_player).is_same(_host)
	assert_float(_guest.hp).is_equal(hp)
	for event: Dictionary in EventSink.events():
		assert_str(str(event.get(ContractVocabulary.EVENT_TARGET_FIELD))).is_not_equal(
			_guest.actor_id
		)
	assert_bool(_arena.game_over._no_living_player_remains()).is_false()
	_assert_held(turns, _guest)


func test_the_pick_releases_the_held_body_to_the_back_of_the_queue() -> void:
	var turns := _hold_guest()

	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_bool(_guest.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_host, _guest])
	assert_array(turns._idle_bound._pick_holds).is_empty()


func test_a_body_owing_two_picks_is_held_until_the_second_is_answered() -> void:
	var turns := _fight()
	TestSupport.owe_level_up(_arena, _guest, 2)
	_arena.run_level_up._present_level_up_screens()
	_poll()
	var screen := _guest._level_up_screen()

	assert_bool(screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()
	_poll()
	turns._physics_process(0.0)

	_assert_held(turns, _guest)
	assert_bool(screen.is_open()).is_true()

	assert_bool(screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_bool(_guest.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_host, _guest])


## R4: a held body takes no world-acting input but its pick, and each one is
## refused outright, not merely denied the release.
func test_a_held_body_is_refused_every_world_acting_input_but_its_pick() -> void:
	var turns := _hold_guest()
	var queue := turns._turn_queue.duplicate()
	var turn := turns.turn_index
	var at := _guest.global_position
	EventSink.clear()

	_guest.verb_controller.request_verb("dodge", {})
	assert_array(EventSink.events()).is_empty()
	_assert_held(turns, _guest)
	assert_bool(turns.request_player_move_step(_guest, Vector2.RIGHT)).is_false()
	assert_vector(_guest.global_position).is_equal(at)
	_assert_held(turns, _guest)
	turns.pass_player_turn(_guest)
	assert_array(turns._turn_queue).is_equal(queue)
	assert_int(turns.turn_index).is_equal(turn)
	turns._begin_or_join_battle(_guest, true)
	_assert_held(turns, _guest)
	assert_bool(turns.can_player_act(_guest)).is_false()
	assert_object(turns._turn_player).is_not_same(_guest)

	var persona := TestSupport.make_persona("persona:pick:0", "Wren")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:pick:0", Vector2(-40.0, 40.0), persona)
	)
	_arena.conversation_client.configure("http://127.0.0.1:1", "world-1", "")
	assert_bool(_arena.conversation_flow.begin_conversation(_guest, npc, "hello")).is_false()
	assert_dict(_arena.conversation_flow._pending_conversations).is_empty()
	_assert_held(turns, _guest)

	var event := _shop_event("event:pick:hold")
	assert_bool(_arena.activate_run_event(event, _guest)).is_true()
	assert_bool(_arena.complete_run_event(event, RunUpgrades.LEAVE_CHOICE_ID, _guest)).is_false()
	assert_bool(_arena._pending_run_events.has(_guest.owner_peer_id)).is_true()
	assert_str(_arena._run_event_refusal(_guest)).is_equal(TurnIdleBound.HELD_FOR_PICK_TEXT)
	assert_str(_arena._run_event_refusal(_host)).is_equal(
		"That choice is no longer affordable or valid."
	)
	_assert_held(turns, _guest)

	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_bool(_arena.complete_run_event(event, RunUpgrades.LEAVE_CHOICE_ID, _guest)).is_true()


## R4 with the host held, the body its peer resolves to: the refusal reaches its
## own screen with the one text every refusal of a held body carries.
func test_a_held_hosts_conversation_refusal_reaches_its_screen_with_the_reason() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _host)
	_poll()
	var persona := TestSupport.make_persona("persona:pick:1", "Wren")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:pick:1", Vector2(-40.0, 0.0), persona)
	)
	_arena.conversation_client.configure("http://127.0.0.1:1", "world-1", "")
	var screen := _host.screens.conversation_screen()
	assert_bool(screen.open(npc, _host)).is_true()
	var request_id := "player-request:held"
	screen._pending_request_id = request_id

	(
		assert_bool(_arena.conversation_flow.begin_conversation(_host, npc, "hi", request_id))
		. is_false()
	)

	assert_str(screen._status.text).is_equal(TurnIdleBound.HELD_FOR_PICK_TEXT)
	var event := _shop_event("event:pick:host")
	assert_bool(_arena.activate_run_event(event, _host)).is_true()
	assert_bool(_arena.complete_run_event(event, RunUpgrades.LEAVE_CHOICE_ID, _host)).is_false()
	_assert_held(turns, _host)
	screen.close()


func test_when_both_bodies_owe_both_are_held_and_the_first_pick_starts_a_fresh_fight() -> void:
	var turns := _fight()
	_present_after(1)
	_poll()

	assert_bool(_host.turn_idle_protected).is_true()
	assert_bool(_guest.turn_idle_protected).is_true()
	assert_array(turns._turn_queue).is_empty()
	assert_bool(turns._battle_started).is_false()

	assert_bool(_host._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()
	assert_array(turns._turn_queue).contains_exactly([_host])
	assert_int(turns.turn_index).is_equal(1)

	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()
	assert_array(turns._turn_queue).contains_exactly([_host, _guest])


func test_a_listening_menu_is_held_and_its_canned_fallback_is_never_spent() -> void:
	LinkSupport.connect_oracle_link()
	var turns := _fight()
	var screen := TestSupport.open_level_up_on_link(self, _arena, _guest)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)
	_poll()
	assert_bool(_guest.turn_idle_protected).is_true()

	TestSupport.back_date_listening(_arena, _guest.actor_id)
	await _advance_frames(1)

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.CANNED)
	_poll_long()
	assert_int(_upgrades_applied()).is_equal(0)
	_assert_held(turns, _guest)


## An oracle pick is answered when its grant lands, not at the click, so the body
## stays protected through the grant wait and through its canned fallback. The
## host is the one held: a local click resolves its sender to peer 1's body.
func test_a_grant_in_flight_keeps_the_hold_until_the_grant_lands() -> void:
	LinkSupport.connect_oracle_link()
	var turns := _fight()
	var screen := TestSupport.open_level_up_on_link(self, _arena, _host)
	var candidate := TestSupport.make_skill({"id": "skill:inflight"})
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	_poll()

	assert_bool(screen.choose("skill:inflight")).is_true()
	_assert_held(turns, _host)
	TestSupport.back_date_grant(_arena, _host.actor_id)
	await _advance_frames(1)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.CANNED)
	_assert_held(turns, _host)

	assert_bool(SkillLedger.apply_grant(_host.actor_id, candidate)).is_true()

	assert_int(_pending(_host)).is_equal(0)
	assert_bool(_host.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([_guest, _host])


## R3: a departing held body takes its pick, marker and offer with it at once,
## and its hold once the node frees; a rejoin under its id inherits nothing.
func test_a_departing_held_body_takes_its_hold_with_it() -> void:
	var turns := _hold_guest()
	var guest := _guest
	var guest_id := guest.actor_id
	var level_up := _arena.run_level_up
	guest.owner_peer_id = 7

	_arena.despawn_player(7)

	assert_bool(_arena.run_state.level_ups_pending.has(guest_id)).is_false()
	assert_bool(level_up._presented_menu.has(guest_id)).is_false()
	assert_bool(level_up._offer_state.has(guest_id)).is_false()
	await get_tree().process_frame
	turns._physics_process(0.0)
	assert_bool(is_instance_valid(guest)).is_false()
	assert_array(turns._idle_bound._protected).is_empty()
	assert_array(turns._idle_bound.unjoined()).is_empty()
	assert_array(turns._idle_bound._pick_holds).is_empty()
	assert_array(turns._turn_queue).contains_exactly([_host])
	_host.verb_controller.resolve("dodge", {})
	assert_object(turns._turn_player).is_same(_host)

	var rejoined := TestSupport.add_player_to_arena(self, _arena, guest_id)
	_poll()
	assert_int(_pending(rejoined)).is_equal(0)
	assert_bool(rejoined.turn_idle_protected).is_false()


## R16, R21: a body that cannot answer its menu is neither held nor spent, and
## is held from the first poll it can.
func test_a_downed_or_rite_pending_owing_body_is_held_only_once_it_is_up() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _guest)
	TestSupport.down_player(self, _guest, 50.0)

	_poll_long()

	assert_bool(_guest.turn_idle_protected).is_false()
	assert_int(_pending(_guest)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	_guest.is_downed = false
	_poll()
	_assert_held(turns, _guest)

	_arena.run_state.origin_pending_players[_guest.actor_id] = true
	_poll()
	assert_bool(_guest.turn_idle_protected).is_false()
	assert_int(_pending(_guest)).is_equal(1)
	_arena.run_state._forget_origin_for(_guest)
	_poll()
	_assert_held(turns, _guest)


func test_a_downed_owing_body_holds_neither_the_beat_nor_the_squares() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _host)
	TestSupport.down_player(self, _host, 50.0)

	await TestSupport.advance_one_physics_frame(self)

	assert_bool(LevelUpPickHolds.any_pending(_arena.run_level_up)).is_false()
	assert_bool(turns._turn_queue.has(_host)).is_false()
	assert_bool(turns.can_player_act(_guest)).is_true()
	assert_bool(turns.can_player_act(_host)).is_false()


func test_an_origin_pending_body_does_not_count_in_any_pending() -> void:
	TestSupport.owe_level_up(_arena, _host)
	_arena.run_state.origin_pending_players[_host.actor_id] = true

	assert_bool(LevelUpPickHolds.any_pending(_arena.run_level_up)).is_false()

	_arena.run_state._forget_origin_for(_host)

	assert_bool(LevelUpPickHolds.any_pending(_arena.run_level_up)).is_true()


## The squares freeze for a pick only while no up body is free to act. A body
## protected for being undecided that owes nothing is still free.
func test_the_world_is_held_only_while_no_up_body_is_free_to_act() -> void:
	var level_up := _arena.run_level_up
	TestSupport.owe_level_up(_arena, _host)
	_guest.is_game_over = true
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_true()
	_guest.is_game_over = false
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_false()
	_guest.turn_idle_protected = true
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_false()
	_guest.turn_idle_protected = false

	var answers := _arena.run_state.bottom_answers
	answers[_guest.actor_id] = {"state": RunBottom.RETURNED, "floor": 3}
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_true()
	answers.erase(_guest.actor_id)
	TestSupport.down_player(self, _guest, 50.0)
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_true()
	_guest.is_downed = false
	TestSupport.owe_level_up(_arena, _guest)
	assert_bool(LevelUpPickHolds.holds_world(level_up)).is_true()


func test_a_body_owing_a_pick_never_lets_a_standing_hostile_run() -> void:
	var turns := _fight()
	TestSupport.owe_level_up(_arena, _guest)
	var enemy: EnemySquare = null
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			enemy = child as EnemySquare

	assert_bool(LevelUpPickHolds.holds_world(_arena.run_level_up)).is_false()
	assert_bool(turns.should_pause_enemy(enemy)).is_true()


## The hold is keyed on the menu the authority rendered for a screen-less remote,
## and the flag replicates; the host's fight goes on while the remote chooses.
func test_a_screenless_remote_is_held_and_the_hosts_fight_goes_on() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight(false)
	assert_bool(fight.is_empty()).override_failure_message("loopback never connected").is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server := net.server_arena
	server.run_state.start_run(4242)
	var turns := server.turn_controller
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]
	TestSupport.owe_level_up(server, server_remote)
	server.run_level_up._present_level_up_screens()
	var client_screen := client_remote._level_up_screen()

	await net.pump_until(
		func() -> bool: return client_screen.is_open() and client_remote.turn_idle_protected
	)

	assert_bool(server_remote.turn_idle_protected).is_true()
	assert_bool(client_remote.turn_idle_protected).is_true()
	var turn := turns.turn_index
	turns.request_player_move(server_host.actor_id)
	assert_int(turns.turn_index).is_equal(turn + 1)
	assert_object(turns._turn_player).is_same(server_host)
	assert_bool(client_screen.is_open()).is_true()
	assert_int(server.run_level_up.pending_for(server_remote.actor_id)).is_equal(1)
	net.teardown()


## R13, R19: a defeat re-presents every owing body. A held screen-less remote
## whose oracle menu is up is re-sent that menu, never re-decided, and stays held.
func test_a_held_screenless_remotes_oracle_menu_survives_a_defeat() -> void:
	LinkSupport.connect_oracle_link()
	_strip_screen(_guest)
	var turns := _fight()
	var level_up := _arena.run_level_up
	var guest_id := _guest.actor_id
	TestSupport.open_level_up(_arena, _guest)
	OracleLink.poll(TICK)
	LinkSupport.deliver_offer(_peer, {"offer_id": TestSupport.live_offer_id(level_up, guest_id)})
	_poll()
	var presented := String(level_up._offer_state[guest_id]["presented_offer_id"])
	var marker: Dictionary = (level_up._presented_menu[guest_id] as Dictionary).duplicate(true)
	assert_str(presented).is_not_empty()
	assert_int(int(marker["mode"])).is_equal(LevelUpScreen.Mode.ORACLE)
	var requests := _offer_requests()
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:defeated", Vector2(4000.0, 0.0))
	)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED

	_arena.run_state._record_hostile_defeat(enemy, 0, false, _host)
	OracleLink.poll(TICK)
	_poll()

	_assert_held(turns, _guest)
	assert_str(String(level_up._offer_state[guest_id]["presented_offer_id"])).is_equal(presented)
	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(0)
	assert_str(String(level_up._presented_menu[guest_id]["offer_id"])).is_equal(
		String(marker["offer_id"])
	)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(int(marker["mode"]))
	assert_int(_offer_requests()).is_equal(requests)


## Adopted Assumption 9: a body with its own screen is judged by that screen. A
## death closes it while the pick persists, so it must re-open; a closed menu
## never ends a hold, since the menu is read only when a hold is set.
func test_a_held_bodys_closed_menu_is_re_presented_and_the_hold_stands() -> void:
	var turns := _hold_guest()
	var screen := _guest._level_up_screen()
	screen.close()
	_poll()
	_assert_held(turns, _guest)

	_arena.run_level_up._present_level_up_screens()

	assert_bool(screen.is_open()).is_true()
	assert_dict(screen._buttons).is_not_empty()
	_assert_held(turns, _guest)


## R20: a lost first menu RPC is healed by re-sending the menu the authority
## already decided, without re-deciding it.
func test_a_dropped_present_rpc_is_re_sent_without_re_deciding_the_offer() -> void:
	var net := NetLoopback.new(get_tree())
	var client_body := await net.spawn_client_owned_player() as PlayerActor
	assert_bool(client_body != null).is_true()
	if client_body == null:
		net.teardown()
		return
	var peer_id := net.client_api.get_unique_id()
	net.server_arena.floor_spawner.spawn_player(1)
	await net.pump_until(func() -> bool: return net.server_arena.actor_for_peer(1) != null)
	LinkSupport.connect_oracle_link()
	net.server_arena.run_state.start_run(4242)
	var level_up := net.server_arena.run_level_up
	var guest := net.server_arena.actor_for_peer(peer_id)
	TestSupport.owe_level_up(net.server_arena, guest)

	# The first send is lost on the not-connected leg, with no await in between.
	guest.owner_peer_id = peer_id + 1000
	level_up._present_level_up_screens()
	guest.owner_peer_id = peer_id
	OracleLink.poll(TICK)
	var client_screen := client_body._level_up_screen()
	for _frame: int in 10:
		await get_tree().process_frame
	assert_bool(client_screen.is_open()).is_false()
	assert_int(int(level_up._presented_menu[guest.actor_id]["mode"])).is_equal(
		LevelUpScreen.Mode.LISTENING
	)
	var until := Time.get_ticks_msec() + 30_000
	level_up._offer_state[guest.actor_id]["listening_until_ms"] = until
	var offer_id := TestSupport.live_offer_id(level_up, guest.actor_id)
	assert_str(offer_id).is_not_empty()
	var requests := _offer_requests()

	level_up._present_level_up_screens()
	await net.pump_until(func() -> bool: return client_screen.is_open())
	OracleLink.poll(TICK)

	assert_bool(client_screen.is_open()).is_true()
	assert_int(client_screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)
	assert_int(int(level_up._offer_state[guest.actor_id]["listening_until_ms"])).is_equal(until)
	assert_str(TestSupport.live_offer_id(level_up, guest.actor_id)).is_equal(offer_id)
	assert_int(_offer_requests()).is_equal(requests)
	net.teardown()


## Alone, a body is not held: a dead, returned or game-over partner shares no
## run with it. A body that joins mid-menu is company from the next poll.
func test_a_body_is_held_only_while_another_body_shares_the_run() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _guest)
	_host.is_dead = true
	_poll()
	assert_bool(_guest.turn_idle_protected).is_false()
	_host.is_dead = false
	var answers := _arena.run_state.bottom_answers
	answers[_host.actor_id] = {"state": RunBottom.RETURNED, "floor": 3}
	_poll()
	assert_bool(_guest.turn_idle_protected).is_false()
	answers.erase(_host.actor_id)
	_host.is_game_over = true
	_poll()
	assert_bool(_guest.turn_idle_protected).is_false()

	TestSupport.add_player_to_arena(self, _arena, "player:late")
	_poll()

	assert_array(turns._idle_bound._pick_holds).contains_exactly([_guest])
	_assert_held(turns, _guest)


func test_the_poller_still_sweeps_the_markers_of_bodies_that_owe_nothing() -> void:
	var level_up := _arena.run_level_up
	TestSupport.owe_level_up(_arena, _guest)
	level_up._presented_menu[_host.actor_id] = {"choices": [], "mode": 0, "offer_id": ""}
	level_up._presented_menu[_guest.actor_id] = {"choices": [], "mode": 0, "offer_id": ""}

	_poll()

	assert_bool(level_up._presented_menu.has(_host.actor_id)).is_false()
	assert_bool(level_up._presented_menu.has(_guest.actor_id)).is_true()


## R5: alone, a body is not held, in this direction too. A hold whose company
## dies is released with the pick still owed and the menu still up, the pick
## joins it, and company coming back holds it again.
func test_a_hold_whose_company_dies_is_released_and_its_pick_still_joins_it() -> void:
	var turns := _hold_guest()
	_host.is_dead = true
	_poll()
	_assert_released_owing(turns)
	_host.is_dead = false
	_poll()
	assert_array(turns._idle_bound._pick_holds).contains_exactly([_guest])
	_host.is_dead = true
	_poll()

	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()
	turns._physics_process(0.0)

	assert_bool(turns._turn_queue.has(_guest)).is_true()
	assert_array(turns._idle_bound.unjoined()).is_empty()


func test_a_hold_whose_company_returns_to_the_hub_is_released() -> void:
	var turns := _hold_guest()
	_arena.run_state.bottom_answers[_host.actor_id] = {"state": RunBottom.RETURNED, "floor": 3}

	_poll()

	_assert_released_owing(turns)


## `Arena.despawn_player` only queues the leaver for deletion, so it is still a
## child this frame; it shares no run from the moment it is leaving.
func test_a_hold_whose_company_leaves_is_released_before_the_leaver_frees() -> void:
	var turns := _hold_guest()
	_host.owner_peer_id = 9
	_arena.despawn_player(9)
	assert_bool(is_instance_valid(_host)).is_true()

	_poll()

	_assert_released_owing(turns)


func test_a_new_run_releases_every_pick_hold_at_once() -> void:
	var turns := _hold_guest()

	_arena.run_state.start_run(999)

	assert_bool(_guest.turn_idle_protected).is_false()
	assert_array(turns._idle_bound._pick_holds).is_empty()
	assert_int(_pending(_guest)).is_equal(0)


## The bot's fallback spends through `choose_level_up` with no release; the next
## poll frees the hold of a body that owes nothing, and it joins the frame after.
func test_a_pick_spent_with_no_release_frees_its_hold_on_the_next_poll() -> void:
	var turns := _hold_guest()
	var choice_id := String(TestSupport.canned_ids(_arena)[0])

	assert_bool(_arena.run_level_up.choose_level_up(choice_id, _guest)).is_true()
	assert_bool(_guest.turn_idle_protected).is_true()
	_poll()
	assert_bool(_guest.turn_idle_protected).is_false()
	turns._physics_process(0.0)

	assert_array(turns._turn_queue).contains_exactly([_host, _guest])


## R6: when every body owes, every body is held and the battle ends; the first
## pick starts a fresh one. The fight after it never stalls and plays the same
## way on a second arena from the same seed.
func test_a_co_op_level_up_restarts_the_fight_the_same_way_every_time() -> void:
	var first := _co_op_level_up_run(_arena, _host, _guest)
	var again: Arena = auto_free(TestSupport.make_arena())
	add_child(again)
	again.run_state.start_run(12345)
	var second := _co_op_level_up_run(
		again,
		TestSupport.add_player_to_arena(self, again, "player:host"),
		TestSupport.add_player_to_arena(self, again, "player:guest")
	)

	var host_id := _host.actor_id
	var guest_id := _guest.actor_id
	assert_array(first).is_equal(
		[[1, host_id], [2, host_id], [3, host_id], [4, host_id], [5, guest_id], [6, host_id]]
	)
	assert_array(second).is_equal(first)


## A returned body standing in the hub can owe a pick and be shown a menu. It is
## never held, so `_prune` never clears a hold the poller set that frame: no
## protect, no release, no replicated flag flip, however many frames run.
func test_a_returned_owing_body_is_never_held_and_never_flaps() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _guest)
	var answers := _arena.run_state.bottom_answers
	answers[_guest.actor_id] = {"state": RunBottom.RETURNED, "floor": 3}

	for _frame: int in 30:
		_poll()
		turns._physics_process(0.0)
		assert_bool(_guest.turn_idle_protected).is_false()
		assert_array(turns._idle_bound._protected).is_empty()
		assert_array(turns._idle_bound._pick_holds).is_empty()

	answers.erase(_guest.actor_id)
	_poll()
	assert_bool(_guest.turn_idle_protected).is_true()


## A solo body protected for being undecided that then owes is no pick hold, so
## its conversation and its run-event answer end the protection as they always
## have.
func test_a_solo_protected_owing_body_is_released_by_its_inputs_as_before() -> void:
	var turns := _fight()
	_guest.is_game_over = true
	turns._idle_bound.protect(_host)
	turns._remove_from_queue(_host)
	TestSupport.open_level_up(_arena, _host)
	_poll()
	assert_array(turns._idle_bound._pick_holds).is_empty()
	var persona := TestSupport.make_persona("persona:pick:2", "Wren")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:pick:2", Vector2(-40.0, 0.0), persona)
	)
	_arena.conversation_client.configure("http://127.0.0.1:1", "world-1", "")

	assert_bool(_arena.conversation_flow.begin_conversation(_host, npc, "hello")).is_true()

	assert_dict(_arena.conversation_flow._pending_conversations).is_not_empty()
	assert_bool(_host.turn_idle_protected).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_array(turns._idle_bound.unjoined()).contains_exactly([_host])
	_arena.conversation_client.cancel_all()

	turns._idle_bound.protect(_host)
	var event := _shop_event("event:pick:solo")
	assert_bool(_arena.activate_run_event(event, _host)).is_true()
	assert_bool(_arena.complete_run_event(event, RunUpgrades.LEAVE_CHOICE_ID, _host)).is_true()
	assert_bool(_host.turn_idle_protected).is_false()


## Comment 4's party corner: protected for being undecided and then owing a
## pick, a body is no pick hold. Its own input releases it, as before, and the
## next poll holds it; from then on its inputs are refused.
func test_an_undecided_protected_body_that_then_owes_is_held_only_after_its_input() -> void:
	var turns := _fight()
	turns._idle_bound.protect(_guest)
	turns._remove_from_queue(_guest)
	TestSupport.open_level_up(_arena, _guest)
	_poll()
	assert_bool(_guest.turn_idle_protected).is_true()
	assert_array(turns._idle_bound._pick_holds).is_empty()
	var persona := TestSupport.make_persona("persona:pick:3", "Wren")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:pick:3", Vector2(-40.0, 40.0), persona)
	)
	_arena.conversation_client.configure("http://127.0.0.1:1", "world-1", "")

	assert_bool(_arena.conversation_flow.begin_conversation(_guest, npc, "hello")).is_true()
	assert_bool(_guest.turn_idle_protected).is_false()
	_poll()

	assert_array(turns._idle_bound._pick_holds).contains_exactly([_guest])
	var event := _shop_event("event:pick:corner")
	assert_bool(_arena.activate_run_event(event, _guest)).is_true()
	assert_bool(_arena.complete_run_event(event, RunUpgrades.LEAVE_CHOICE_ID, _guest)).is_false()
	_assert_held(turns, _guest)
	_arena.conversation_client.cancel_all()


## Only `hold_for_pick` records a pick hold, and only when it is the call that
## set the flag; the release door refuses a recorded hold until its last pick.
func test_only_a_recorded_pick_hold_is_refused_its_release() -> void:
	var bound := TurnIdleBound.new()
	assert_bool(bound.protect(_host, TurnIdleBound.HOLD_UNDECIDED)).is_true()
	assert_bool(bound.protect(_guest, TurnIdleBound.HOLD_PICK)).is_true()
	assert_bool(_host.turn_idle_protected).is_true()
	assert_bool(_guest.turn_idle_protected).is_true()
	assert_array(bound._pick_holds).is_empty()
	assert_bool(bound.hold_for_pick(_guest)).is_false()
	assert_bool(bound.is_pick_held(_guest)).is_false()
	assert_bool(bound.release_pick_hold(_guest, TurnIdleBound.REASON_HOLD_ENDED)).is_false()
	assert_bool(_guest.turn_idle_protected).is_true()
	bound.release(_host, TurnIdleBound.REASON_DECISION)
	bound.release(_guest, TurnIdleBound.REASON_DECISION)

	var turns := _hold_guest()

	assert_bool(turns._release_idle(_guest, TurnIdleBound.REASON_DECISION)).is_false()
	assert_bool(_guest.turn_idle_protected).is_true()
	assert_array(turns._idle_bound.unjoined()).is_empty()
	TestSupport.owe_level_up(_arena, _guest, 0)
	assert_bool(turns._release_idle(_guest, TurnIdleBound.REASON_PICK)).is_true()
	assert_bool(_guest.turn_idle_protected).is_false()


func test_a_held_remotes_run_event_answer_is_refused_with_the_reason_on_its_screen() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight(false)
	assert_bool(fight.is_empty()).override_failure_message("loopback never connected").is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server := net.server_arena
	server.run_state.start_run(4242)
	var server_remote: PlayerActor = fight["server_remote"]
	var client_remote: PlayerActor = fight["client_remote"]
	TestSupport.owe_level_up(server, server_remote)
	server.run_level_up._present_level_up_screens()
	var pick_screen := client_remote._level_up_screen()
	await net.pump_until(
		func() -> bool: return pick_screen.is_open() and server_remote.turn_idle_protected
	)
	var event_id := "event:pick:wire"
	var event := _shop_event(event_id)
	assert_bool(server.activate_run_event(event, server_remote)).is_true()
	var event_screen := client_remote.screens.run_event_screen()
	await net.pump_until(func() -> bool: return event_screen.is_open())

	assert_bool(event_screen.choose(RunUpgrades.LEAVE_CHOICE_ID)).is_true()
	await net.pump_until(func() -> bool: return not event_screen._status_override.is_empty())

	assert_str(event_screen._status_override).is_equal(TurnIdleBound.HELD_FOR_PICK_TEXT)
	assert_bool(server._pending_run_events.has(server_remote.owner_peer_id)).is_true()
	var choice_id := String((pick_screen.choices()[0] as Dictionary)["id"])
	assert_bool(pick_screen.choose(choice_id)).is_true()
	await net.pump_until(func() -> bool: return not server_remote.turn_idle_protected)
	assert_bool(event_screen.choose(RunUpgrades.LEAVE_CHOICE_ID)).is_true()
	await net.pump_until(func() -> bool: return server.run_state.is_event_claimed(event_id))
	assert_bool(server.run_state.is_event_claimed(event_id)).is_true()
	net.teardown()


## Adopted Assumption 15: a canned click that leaves a pick owed is rebuilt by
## the peer itself, so the marker must survive it or the next re-present would
## re-decide a menu that is up.
func test_a_canned_click_leaving_a_pick_owed_keeps_the_marker_against_a_re_decide() -> void:
	LinkSupport.connect_oracle_link()
	_strip_screen(_guest)
	var level_up := _arena.run_level_up
	var guest_id := _guest.actor_id
	_present_after(2)
	OracleLink.poll(TICK)
	TestSupport.back_date_listening(_arena, guest_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(LevelUpScreen.Mode.CANNED)
	var offer_id := TestSupport.live_offer_id(level_up, guest_id)
	var requests := _offer_requests()
	assert_int(_pending(_guest)).is_equal(2)

	assert_bool(level_up._complete_level_up(_guest, TestSupport.canned_ids(_arena)[0])).is_true()

	assert_int(_pending(_guest)).is_equal(1)
	assert_bool(level_up._presented_menu.has(guest_id)).is_true()

	level_up._present_level_up_screens()
	OracleLink.poll(TICK)

	assert_bool(level_up._presented_menu.has(guest_id)).is_true()
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(LevelUpScreen.Mode.CANNED)
	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(0)
	assert_str(TestSupport.live_offer_id(level_up, guest_id)).is_equal(offer_id)
	assert_int(_offer_requests()).is_equal(requests)

	assert_bool(level_up._complete_level_up(_guest, TestSupport.canned_ids(_arena)[0])).is_true()

	assert_int(_pending(_guest)).is_equal(0)
	assert_bool(level_up._presented_menu.has(guest_id)).is_false()


## Host at the front of one fight, guest queued behind it, both beside one inert
## hostile. Bodies join before they owe: an owing body is not admitted.
func _fight() -> TurnBasedCombat:
	return TestSupport.two_body_fight(self, _arena, _host, _guest)


## `_fight()`, then the guest owes a pick with its menu open and one poll holds
## it: protected and out of the queue, with the host left at the front.
func _hold_guest() -> TurnBasedCombat:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _guest)
	_poll()
	assert_array(turns._idle_bound._pick_holds).contains_exactly([_guest])
	return turns


## Protected, still owing, and out of the queue.
func _assert_held(turns: TurnBasedCombat, body: PlayerActor) -> void:
	assert_bool(body.turn_idle_protected).is_true()
	assert_int(_pending(body)).is_equal(1)
	assert_bool(turns._turn_queue.has(body)).is_false()


## A hold released while its body still owes: unprotected, out of the record,
## its menu still up, and listed to join on the first frame it may act.
func _assert_released_owing(turns: TurnBasedCombat) -> void:
	assert_bool(_guest.turn_idle_protected).is_false()
	assert_array(turns._idle_bound._pick_holds).is_empty()
	assert_int(_pending(_guest)).is_equal(1)
	assert_bool(_guest._level_up_screen().is_open()).is_true()
	assert_array(turns._idle_bound.unjoined()).contains_exactly([_guest])


## A solo host's oracle menu with one candidate on screen.
func _solo_oracle_menu() -> LevelUpScreen:
	LinkSupport.connect_oracle_link()
	_guest.is_game_over = true
	var screen := TestSupport.open_level_up_on_link(self, _arena, _host)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:kept"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.ORACLE)
	return screen


## Far past every wait a pick ever had, the candidates on screen are still the
## presented ones, and the click still sends the one `offer_choice` for them.
func _assert_oracle_menu_kept(screen: LevelUpScreen) -> void:
	var state: Dictionary = _arena.run_level_up._offer_state[_host.actor_id]
	var presented := String(state["presented_offer_id"])
	assert_str(presented).is_not_empty()

	_poll_long()
	await _advance_frames(3)

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.ORACLE)
	assert_str(String(state["presented_offer_id"])).is_equal(presented)
	assert_int(_pending(_host)).is_equal(1)
	assert_bool(screen.choose("skill:kept")).is_true()
	OracleLink.poll(TICK)
	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
	assert_array(choices).has_size(1)


## The co-op level-up (R6) on `arena`: both bodies owe and are held, the host's
## pick starts a fresh fight, the host passes three turns, then the guest's pick
## joins it behind and both take a turn. Returns each `[turn_index, front id]`.
func _co_op_level_up_run(arena: Arena, host: PlayerActor, guest: PlayerActor) -> Array:
	for body: PlayerActor in [host, guest]:
		body.hp_max = TestSupport.ROOMY_CEILING
		body.hp = TestSupport.ROOMY_CEILING
	var turns := TestSupport.two_body_fight(self, arena, host, guest)
	TestSupport.owe_level_up(arena, host)
	TestSupport.owe_level_up(arena, guest)
	arena.run_level_up._present_level_up_screens()
	LevelUpPickHolds._poll_pick_holds(arena.run_level_up)
	assert_array(turns._turn_queue).is_empty()
	assert_int(turns.turn_index).is_equal(0)
	var seen: Array = []

	assert_bool(host._level_up_screen().choose(TestSupport.canned_ids(arena)[0])).is_true()
	seen.append([turns.turn_index, turns._turn_player.actor_id])
	for _pass: int in 3:
		turns.pass_player_turn(host)
		seen.append([turns.turn_index, turns._turn_player.actor_id])
	assert_bool(guest._level_up_screen().choose(TestSupport.canned_ids(arena)[0])).is_true()
	assert_array(turns._turn_queue).contains_exactly([host, guest])
	turns.pass_player_turn(host)
	seen.append([turns.turn_index, turns._turn_player.actor_id])
	turns.pass_player_turn(guest)
	seen.append([turns.turn_index, turns._turn_player.actor_id])
	return seen


## `picks` skill offers owed to both bodies (a level-up awards points, not picks), then the menus.
func _present_after(picks: int) -> void:
	TestSupport.owe_level_up(_arena, _host, picks)
	TestSupport.owe_level_up(_arena, _guest, picks)
	_arena.run_level_up._present_level_up_screens()


## A remote body as the authority sees it: no `LevelUpScreen` in reach.
func _strip_screen(player: PlayerActor) -> void:
	player.get_node("LevelUpLayer").free()
	assert_object(player._level_up_screen()).is_null()


## One authority physics frame of the pick-hold poller.
func _poll() -> void:
	LevelUpPickHolds._poll_pick_holds(_arena.run_level_up)


## Five idle-bound budgets of polls: far past any wait a pick ever had.
func _poll_long() -> void:
	for _frame: int in 5 * TurnIdleBound.budget():
		_poll()


func _advance_frames(count: int) -> void:
	for _frame: int in count:
		await TestSupport.advance_one_physics_frame(self)


func _shop_event(event_id: String) -> Dictionary:
	return {"id": event_id, "kind": "shop", "title": "A counter", "text": "Choose carefully."}


func _pending(player: PlayerActor) -> int:
	return _arena.run_level_up.pending_for(player.actor_id)


func _upgrades_applied() -> int:
	var total := 0
	for level: Variant in _arena.run_state.upgrade_levels.values():
		total += int(level)
	return total


func _offer_requests() -> int:
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size()
