extends GdUnitTestSuite

## The bounded wait on an owed level-up pick (#610, R8). A body that owes a pick,
## is up, and is waiting on nothing but its player has it spent for it with the
## first canned upgrade after `LISTENING_DEADLINE_MS` counted in authority
## physics frames, so an absent player's pick cannot hold the queue for ever. A
## body is never passed, and a downed or rite-pending body is never timed out.
##
## The pick window is a physics-frame counter, never slept: each case drives it
## with direct `RunLevelUp._poll_pick_windows()` calls, one call per frame, and
## back-dates it with `TestSupport.back_date_pick_window`. The listening and
## grant deadlines stay on the wall clock (`RunLevelUp`'s
## `# wall-clock: round-trip (D-AUTH)` marks), so those are back-dated stamps.
## Oracle traffic goes through `TestSupport.StubPeer`: no case reaches a model
## (D-LLM).

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: TestSupport.StubPeer
var _host: PlayerActor
var _guest: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = TestSupport.StubPeer.new()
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


## R8, as R15 words it: the window stops the pick holding the beat. It claims
## nothing about the absent body's own undecided turn (D-ORDER, #635).
func test_an_afk_front_body_has_its_pick_spent_as_canned_after_the_window() -> void:
	var turns := _fight()
	_present_after(100)
	var first_id := String(TestSupport.canned_ids(_arena)[0])

	_poll()
	assert_bool(turns.can_player_act(_host)).is_false()
	assert_bool(turns._pick_owed(_host)).is_true()

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_int(int(_arena.run_state.upgrade_levels.get(first_id, 0))).is_equal(1)
	assert_bool(_host._level_up_screen().is_open()).is_false()
	assert_bool(turns._pick_owed(_host)).is_false()
	assert_int(_pending(_guest)).is_equal(1)
	assert_bool(_guest._level_up_screen().is_open()).is_true()


func test_each_owing_body_has_its_own_parallel_window_and_spends_only_its_own_pick() -> void:
	var turns := _fight()
	_present_after(100)

	_poll()
	assert_int(_window(_host)).is_equal(_budget())
	assert_int(_window(_guest)).is_equal(_budget())
	var guest_left := _window(_guest)
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_int(_pending(_guest)).is_equal(1)
	assert_bool(_guest._level_up_screen().is_open()).is_true()
	assert_int(_window(_guest)).is_equal(guest_left - 1)

	# The host deciding stands in for D-ORDER's own rule; the window passes no turn.
	_host.verb_controller.resolve("dodge", {})
	assert_object(turns._turn_player).is_same(_guest)
	assert_bool(turns.can_player_act(_guest)).is_false()

	TestSupport.back_date_pick_window(_arena, _guest.actor_id)
	_poll()

	assert_bool(turns.can_player_act(_guest)).is_true()


func test_a_pick_made_before_the_window_ends_wins_and_nothing_is_auto_spent() -> void:
	_present_after(100)
	var first_id := String(TestSupport.canned_ids(_arena)[0])
	_poll()

	assert_bool(_host._level_up_screen().choose(first_id)).is_true()
	assert_bool(_armed(_host)).is_false()
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_bool(_armed(_host)).is_false()
	assert_int(int(_arena.run_state.upgrade_levels[first_id])).is_equal(1)
	assert_int(_pending(_host)).is_equal(0)


func test_a_body_owing_two_picks_gets_a_fresh_window_for_each() -> void:
	TestSupport.owe_level_up(_arena, _host, 2)
	_arena.run_level_up._present_level_up_screens()
	var screen := _host._level_up_screen()
	_poll()

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(1)
	assert_bool(screen.is_open()).is_true()
	(
		assert_bool(_armed(_host))
		. override_failure_message("a body spent in a call was re-armed in the same call")
		. is_false()
	)

	_poll()
	assert_int(_window(_host)).is_equal(_budget())
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_bool(screen.is_open()).is_false()
	assert_int(_upgrades_applied()).is_equal(2)


func test_a_listening_menu_is_never_auto_spent_and_is_windowed_once_it_falls_to_canned() -> void:
	TestSupport.connect_oracle_link()
	TestSupport.open_level_up_on_link(self, _arena, _host)
	assert_int(_host._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.LISTENING)

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(1)
	assert_bool(_armed(_host)).is_false()

	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_host._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_bool(_armed(_host)).is_true()
	assert_int(_window(_host)).is_greater(0)
	assert_int(_pending(_host)).is_equal(1)


func test_a_grant_in_flight_is_not_auto_spent_over() -> void:
	TestSupport.connect_oracle_link()
	TestSupport.open_level_up_on_link(self, _arena, _host)
	var candidate := TestSupport.make_skill({"id": "skill:inflight"})
	(
		TestSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id),
				"candidates": [candidate],
			}
		)
	)
	assert_bool(_host._level_up_screen().choose("skill:inflight")).is_true()

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(1)
	assert_bool(_armed(_host)).is_false()
	assert_int(_upgrades_applied()).is_equal(0)

	assert_bool(SkillLedger.apply_grant(_host.actor_id, candidate)).is_true()

	assert_int(_pending(_host)).is_equal(0)
	assert_int(_upgrades_applied()).is_equal(0)


## Adopted Assumption 6: oracle candidates nobody chose from degrade to canned
## first, so an auto-spend only ever takes a canned upgrade.
func test_an_unpicked_oracle_menu_degrades_to_canned_then_is_auto_spent_a_window_later() -> void:
	TestSupport.connect_oracle_link()
	TestSupport.open_level_up_on_link(self, _arena, _host)
	var level_up := _arena.run_level_up
	TestSupport.deliver_offer(
		_peer, {"offer_id": TestSupport.live_offer_id(level_up, _host.actor_id)}
	)
	var screen := _host._level_up_screen()
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.ORACLE)

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_str(String(level_up._offer_state[_host.actor_id]["presented_offer_id"])).is_empty()
	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_bool(_armed(_host)).is_false()

	_poll()
	assert_int(_window(_host)).is_equal(_budget())
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_int(_upgrades_applied()).is_equal(1)


func test_an_auto_spend_closes_only_that_bodys_menu_and_leaves_the_others_count() -> void:
	_present_after(100)
	_poll()

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_bool(_host._level_up_screen().is_open()).is_false()
	assert_bool(_guest._level_up_screen().is_open()).is_true()
	assert_int(_pending(_guest)).is_equal(1)


## R21: a reborn body that kept nothing walks through the origin rite before its
## owed pick is timed again, and then gets a whole window, never a resumed one.
func test_a_dead_body_is_never_auto_spent_and_its_rebirth_walks_through_the_rite() -> void:
	var level_up := _arena.run_level_up
	TestSupport.open_level_up(_arena, _host)
	_poll()
	assert_bool(_armed(_host)).is_true()

	_host.is_dead = true
	_poll()
	assert_bool(_armed(_host)).is_false()
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()
	assert_bool(_armed(_host)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_bool(level_up.any_pending()).is_false()

	_host.is_dead = false
	_arena.run_state.origin_pending_players[_host.actor_id] = true
	_poll()
	assert_bool(_armed(_host)).is_false()
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()
	assert_bool(_armed(_host)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_bool(level_up.any_pending()).is_false()

	_arena.run_state._forget_origin_for(_host)
	_poll()

	assert_int(_window(_host)).is_equal(_budget())
	assert_int(_pending(_host)).is_equal(1)


## D-ASK: the owing body is never the acting player while it waits, so no beat
## lands on it and nothing passes its turn; only the spend itself heals it.
func test_the_wait_never_touches_the_queue_or_the_bodys_health_before_the_spend() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _host)
	_host.hp = 5.0
	# The real frame first, so the turn controller runs before the window is
	# measured: an awaited frame also runs the poller (Plan Reviewer note 1).
	await TestSupport.advance_one_physics_frame(self)
	EventSink.clear()
	var queue := turns._turn_queue.duplicate()
	var turn := turns.turn_index

	TestSupport.back_date_pick_window(_arena, _host.actor_id, 3)
	_poll()
	_poll()

	assert_array(turns._turn_queue).is_equal(queue)
	assert_int(turns.turn_index).is_equal(turn)
	assert_float(_host.hp).is_equal(5.0)
	assert_array(EventSink.events()).is_empty()
	assert_int(_pending(_host)).is_equal(1)

	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_array(turns._turn_queue).is_equal(queue)
	assert_int(turns.turn_index).is_equal(turn)
	assert_float(_host.hp).is_equal_approx(_host.hp_max, 0.001)


## R13, R19: a defeat re-presents every owing body. A screen-less remote whose
## oracle menu is up is re-sent that menu, never re-decided.
func test_a_screenless_remote_bodys_armed_window_survives_a_defeat() -> void:
	TestSupport.connect_oracle_link()
	_strip_screen(_guest)
	var level_up := _arena.run_level_up
	_present_after(100)
	OracleLink.poll(TICK)
	var guest_id := _guest.actor_id
	TestSupport.deliver_offer(_peer, {"offer_id": TestSupport.live_offer_id(level_up, guest_id)})
	_poll()
	var left := _window(_guest)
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

	assert_int(_window(_guest)).is_less_equal(left)
	assert_bool(_armed(_guest)).is_true()
	assert_str(String(level_up._offer_state[guest_id]["presented_offer_id"])).is_equal(presented)
	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(0)
	assert_str(String(level_up._presented_menu[guest_id]["offer_id"])).is_equal(
		String(marker["offer_id"])
	)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(int(marker["mode"]))
	assert_int(_offer_requests()).is_equal(requests)
	assert_int(_pending(_guest)).is_equal(1)


func test_a_listening_screenless_remote_is_not_restamped_by_a_re_present() -> void:
	TestSupport.connect_oracle_link()
	_strip_screen(_guest)
	var level_up := _arena.run_level_up
	var guest_id := _guest.actor_id
	_present_after(100)
	OracleLink.poll(TICK)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(
		LevelUpScreen.Mode.LISTENING
	)
	var until := Time.get_ticks_msec() + 30_000
	level_up._offer_state[guest_id]["listening_until_ms"] = until
	var offer_id := TestSupport.live_offer_id(level_up, guest_id)
	var requests := _offer_requests()

	level_up._present_level_up_screens()
	OracleLink.poll(TICK)

	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(until)
	assert_str(TestSupport.live_offer_id(level_up, guest_id)).is_equal(offer_id)
	assert_int(_offer_requests()).is_equal(requests)


## Adopted Assumption 9: a body with its own screen is judged by that screen. A
## death closes it while the pick and the window persist, so it must re-open.
func test_a_local_bodys_closed_menu_is_re_presented_even_with_an_armed_window() -> void:
	var screen := TestSupport.open_level_up(_arena, _host)
	_poll()
	assert_bool(_armed(_host)).is_true()
	screen.close()

	_arena.run_level_up._present_level_up_screens()

	assert_bool(screen.is_open()).is_true()
	assert_dict(screen._buttons).is_not_empty()


## R14: an auto-spend runs the click path end to end, heal included.
func test_an_auto_spend_restores_hp_and_mana_for_a_body_that_is_up() -> void:
	TestSupport.open_level_up(_arena, _host)
	_host.hp = 5.0
	_host.mana_component.current = 0.0
	_poll()

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)
	assert_float(_host.hp).is_equal_approx(_host.hp_max, 0.001)
	assert_float(_host.mana_component.current).is_equal_approx(
		_host.mana_component.mana_params.max_mana, 0.001
	)
	assert_bool(_host.is_downed).is_false()


## R16: a timer never acts on a downed body, so it never heals one for free.
func test_a_downed_body_is_never_auto_spent_and_keeps_its_pick() -> void:
	TestSupport.open_level_up(_arena, _host)
	_poll()
	TestSupport.down_player(self, _host, 50.0)
	var hp := _host.hp

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_float(_host.hp).is_equal(hp)
	assert_bool(_host.is_downed).is_true()
	assert_bool(_armed(_host)).is_false()

	_host.is_downed = false
	_poll()
	assert_int(_window(_host)).is_equal(_budget())
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)


func test_a_downed_owing_body_holds_neither_the_beat_nor_the_squares() -> void:
	var turns := _fight()
	TestSupport.open_level_up(_arena, _host)
	TestSupport.down_player(self, _host, 50.0)

	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_arena.run_level_up.any_pending()).is_false()
	assert_bool(turns._turn_queue.has(_host)).is_false()
	assert_bool(turns.can_player_act(_guest)).is_true()
	assert_bool(turns.can_player_act(_host)).is_false()


func test_an_afk_remote_bodys_pick_is_auto_spent_and_its_peer_menu_closes() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight(false)
	assert_bool(fight.is_empty()).override_failure_message("loopback never connected").is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server := net.server_arena
	server.run_state.start_run(4242)
	var level_up := server.run_level_up
	var server_host: PlayerActor = fight["server_host"]
	var server_remote: PlayerActor = fight["server_remote"]
	var remote_id := server_remote.actor_id
	TestSupport.owe_level_up(server, server_host)
	TestSupport.owe_level_up(server, server_remote)
	level_up._present_level_up_screens()
	var client_screen := (fight["client_remote"] as PlayerActor)._level_up_screen()
	await net.pump_until(func() -> bool: return client_screen.is_open())
	assert_bool(client_screen.is_open()).is_true()

	level_up._poll_pick_windows()
	TestSupport.back_date_pick_window(server, remote_id)
	level_up._poll_pick_windows()

	assert_int(level_up.pending_for(remote_id)).is_equal(0)
	await net.pump_until(func() -> bool: return not client_screen.is_open())
	assert_bool(client_screen.is_open()).is_false()
	assert_bool(net.client_arena.run_state.level_ups_pending.has(remote_id)).is_false()
	assert_int(level_up.pending_for(server_host.actor_id)).is_equal(1)
	assert_bool(server_host._level_up_screen().is_open()).is_true()
	net.teardown()


## R19: a downed screen-less remote has no window and no listening wait, and its
## marker is what keeps a re-present from flipping its canned menu to listening.
func test_a_downed_screenless_remotes_canned_menu_is_not_re_decided_by_a_re_present() -> void:
	TestSupport.connect_oracle_link()
	_strip_screen(_guest)
	var level_up := _arena.run_level_up
	var guest_id := _guest.actor_id
	_present_after(100)
	OracleLink.poll(TICK)
	TestSupport.back_date_listening(_arena, guest_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(LevelUpScreen.Mode.CANNED)

	TestSupport.down_player(self, _guest, 50.0)
	_poll()
	assert_bool(_armed(_guest)).is_false()
	var offer_id := TestSupport.live_offer_id(level_up, guest_id)
	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(0)
	var requests := _offer_requests()

	level_up._present_level_up_screens()
	OracleLink.poll(TICK)

	assert_int(int(level_up._offer_state[guest_id]["listening_until_ms"])).is_equal(0)
	assert_int(int(level_up._presented_menu[guest_id]["mode"])).is_equal(LevelUpScreen.Mode.CANNED)
	assert_str(TestSupport.live_offer_id(level_up, guest_id)).is_equal(offer_id)
	assert_int(_offer_requests()).is_equal(requests)
	assert_int(_pending(_guest)).is_equal(1)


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
	TestSupport.connect_oracle_link()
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


func test_an_origin_pending_body_is_never_windowed_and_gets_a_fresh_one_after_the_rite() -> void:
	TestSupport.open_level_up(_arena, _host)
	_arena.run_state.origin_pending_players[_host.actor_id] = true

	for _frame: int in 4:
		_poll()
		assert_bool(_armed(_host)).is_false()

	_arena.run_state._forget_origin_for(_host)
	_poll()

	assert_int(_window(_host)).is_equal(_budget())


func test_an_origin_pending_body_is_never_auto_spent() -> void:
	TestSupport.open_level_up(_arena, _host)
	_host.hp = 5.0
	_poll()
	_arena.run_state.origin_pending_players[_host.actor_id] = true

	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_bool(_armed(_host)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)
	assert_float(_host.hp).is_equal(5.0)

	_arena.run_state._forget_origin_for(_host)
	_poll()
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_poll()

	assert_int(_pending(_host)).is_equal(0)


func test_an_origin_pending_body_does_not_count_in_any_pending() -> void:
	TestSupport.owe_level_up(_arena, _host)
	_arena.run_state.origin_pending_players[_host.actor_id] = true

	assert_bool(_arena.run_level_up.any_pending()).is_false()

	_arena.run_state._forget_origin_for(_host)

	assert_bool(_arena.run_level_up.any_pending()).is_true()


## R23: a spend the run refuses erases the entry silently; the next call arms a
## whole window, and the one after only ticks it, so nothing loops per frame.
func test_an_auto_spend_the_run_refuses_erases_its_entry_and_does_not_loop() -> void:
	TestSupport.open_level_up(_arena, _host)
	_poll()
	TestSupport.back_date_pick_window(_arena, _host.actor_id)
	_arena.run_state.active = false

	_poll()

	assert_bool(_armed(_host)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_int(_upgrades_applied()).is_equal(0)

	_poll()
	assert_int(_window(_host)).is_equal(_budget())
	_poll()
	assert_int(_window(_host)).is_equal(_budget() - 1)


## R18: the window is the listening deadline counted in authority physics frames,
## and the node's own frame loop is what counts it down.
func test_the_pick_window_is_the_listening_deadline_counted_in_authority_physics_frames() -> void:
	TestSupport.open_level_up(_arena, _host)
	_poll()
	var armed := _window(_host)
	assert_int(armed).is_equal(
		roundi(
			(
				float(RunLevelUp.LISTENING_DEADLINE_MS)
				/ 1000.0
				* float(Engine.physics_ticks_per_second)
			)
		)
	)

	for _frame: int in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_int(_window(_host)).is_greater_equal(1)
	assert_int(_window(_host)).is_less(armed)
	(
		assert_bool(_arena.run_level_up._offer_state.is_empty())
		. override_failure_message("the offline window lives outside the offer state")
		. is_true()
	)


## Adopted Assumption 15: a canned click that leaves a pick owed is rebuilt by
## the peer itself, so the marker must survive it or the next re-present would
## re-decide a menu that is up.
func test_a_canned_click_leaving_a_pick_owed_keeps_the_marker_against_a_re_decide() -> void:
	TestSupport.connect_oracle_link()
	_strip_screen(_guest)
	var level_up := _arena.run_level_up
	var guest_id := _guest.actor_id
	_present_after(250)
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
	var turns := _arena.turn_controller
	turns.enabled = true
	_host.global_position = Vector2.ZERO
	_guest.global_position = Vector2(0.0, 40.0)
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:beat", Vector2(40.0, 0.0))
	)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns._begin_or_join_battle(_host)
	turns._begin_or_join_battle(_guest)
	assert_object(turns._turn_player).is_same(_host)
	return turns


## XP for both bodies, then the menus — the order `_record_hostile_defeat` uses.
func _present_after(xp: int) -> void:
	_arena.run_state.add_experience(xp)
	_arena.run_level_up._present_level_up_screens()


## A remote body as the authority sees it: no `LevelUpScreen` in reach.
func _strip_screen(player: PlayerActor) -> void:
	player.get_node("LevelUpLayer").free()
	assert_object(player._level_up_screen()).is_null()


## One authority physics frame of the pick-window poller.
func _poll() -> void:
	_arena.run_level_up._poll_pick_windows()


func _budget() -> int:
	return roundi(
		float(RunLevelUp.LISTENING_DEADLINE_MS) / 1000.0 * float(Engine.physics_ticks_per_second)
	)


func _armed(player: PlayerActor) -> bool:
	return _arena.run_level_up._pick_window_frames_left.has(player.actor_id)


func _window(player: PlayerActor) -> int:
	return int(_arena.run_level_up._pick_window_frames_left.get(player.actor_id, -1))


func _pending(player: PlayerActor) -> int:
	return _arena.run_level_up.pending_for(player.actor_id)


func _upgrades_applied() -> int:
	var total := 0
	for level: Variant in _arena.run_state.upgrade_levels.values():
		total += int(level)
	return total


func _offer_requests() -> int:
	return TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size()
