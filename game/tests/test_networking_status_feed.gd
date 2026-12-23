extends GdUnitTestSuite

# RFC 0018 H2 (#1085) over the real ENet loopback: `StatusFeed` sends each remote
# body's status view to its owner only, over one owner-only RPC, on change
# (D-AUTH, D-SELF). The guest's strip reads the streak, the remaining turns, an
# open chain and a running regen it cannot derive itself (operator resolution
# R1/R2). No test hits a model (D-LLM).

const SETTLE_FRAMES := 10

var _net: NetLoopback
var _sent: Array = []
var _clock: TimelineClock


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())
	_sent = []
	_clock = TimelineClock.new()


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _server_feed() -> StatusFeed:
	return _net.server_arena.status_feed


func _client_feed() -> StatusFeed:
	return _net.client_arena.status_feed


## Records every send as `[peer, view]`, then sends it as the feed would.
func _record() -> void:
	var feed := _server_feed()
	feed._send = func(peer_id: int, view: Dictionary) -> void:
		_sent.append([peer_id, view])
		feed._receive_status.rpc_id(peer_id, peer_id, view)


func _strip(client_actor: Actor) -> StatusStrip:
	var panel := client_actor.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	# A headless viewport is 64x64, which leaves the strip no room: fit the full form first.
	panel._fit_to(StatusSupport.DESKTOP)
	return panel.status_strip()


## Refreshes the client strip now and returns the text of its rows.
func _rows(client_actor: Actor) -> Array:
	var strip := _strip(client_actor)
	strip.refresh(client_actor as PlayerActor, Time.get_ticks_msec())
	var rows: Array = []
	for index: int in strip.entry_keys().size():
		rows.append(strip.entry_text(index))
	return rows


## Waits until the client feed holds a view `done` accepts, then returns it.
func _received_when(done: Callable) -> Dictionary:
	await _net.advance_frames(self, 2)
	await _net.pump_until(func() -> bool: return done.call(_client_feed().received_view()))
	return _client_feed().received_view()


func _settled() -> Array:
	var joined := await _net.joined(self)
	await _net.advance_frames(self, SETTLE_FRAMES)
	await _net.pump_until(func() -> bool: return _server_feed()._sent.size() > 0)
	await _net.advance_frames(self, 2)
	return joined


# --- The guest's own streak ---------------------------------------------------


func test_a_remote_players_client_shows_its_own_streak_and_its_reset() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var opponent := MomentumSupport.opponent_beside(self, _net.server_arena, server_actor)
	var aim := {"target_path": server_actor.get_path_to(opponent)}
	client_actor.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, aim, 0)
	await _net.pump_until(func() -> bool: return TestSupport.strike_events().size() >= 1)
	client_actor.verb_controller.request_verb.rpc_id(1, VerbParams.STRIKE, aim, 0)
	await _net.pump_until(func() -> bool: return TestSupport.strike_events().size() >= 2)
	var view := await _received_when(func(v: Dictionary) -> bool: return v["streak"] == 2)
	assert_str(view["streak_verb"]).is_equal("strike")
	assert_int(view["streak"]).is_equal(2)
	assert_array(_rows(client_actor)).contains(["Streak, strike ×2"])
	assert_int(client_actor.verb_momentum_component._run).is_equal(0)

	server_actor.take_damage(5.0, "enemy:test")
	view = await _received_when(func(v: Dictionary) -> bool: return v["streak"] == 0)
	assert_int(view["streak"]).is_equal(0)
	_rows(client_actor)
	assert_str(_strip(client_actor).callout_text()).contains("Streak ended: strike")


func test_no_client_receives_another_bodys_streak() -> void:
	_record()
	var joined := await _settled()
	var client_actor: Actor = joined[1]
	var host_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(1) != null)
	await _net.advance_frames(self, SETTLE_FRAMES)
	var before := StatusFeed.view_for(client_actor as PlayerActor)
	var opponent := MomentumSupport.opponent_beside(self, _net.server_arena, host_actor)
	host_actor.verb_controller.resolve(VerbParams.STRIKE, {"target": opponent})
	assert_int(host_actor.verb_momentum_component.run_length()).is_equal(1)
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_dict(StatusFeed.view_for(client_actor as PlayerActor)).is_equal(before)
	assert_int(before["streak"]).is_equal(0)
	assert_array(_rows(client_actor)).is_empty()
	assert_int(_sent.size()).is_greater(0)
	for record: Array in _sent:
		assert_int(record[0]).is_equal((client_actor as PlayerActor).owner_peer_id)
		assert_int(record[0]).is_not_equal(1)


# --- Change detection on the wire ----------------------------------------------


func test_the_feed_sends_only_on_change_and_once_per_change() -> void:
	_record()
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var opponent := MomentumSupport.opponent_beside(self, _net.server_arena, server_actor)
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				server_actor, [EffectSupport.chain("dodge", "strike", 2)], {"id": "skill:chain"}
			)
		)
		. is_true()
	)
	# Set the streak directly: resolving a strike here would fire the chain's `to`
	# verb and close the window before the chain-drop step below.
	server_actor.verb_momentum_component._last_verb = "strike"
	server_actor.verb_momentum_component._run = 1
	await _net.advance_frames(self, SETTLE_FRAMES)
	_sent.clear()

	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(_sent.size()).override_failure_message("sent an unchanged view").is_equal(0)

	server_actor.verb_momentum_component.reset()
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(_sent.size()).override_failure_message("one streak change").is_equal(1)

	_sent.clear()
	SkillLedger.clear()
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(_sent.size()).override_failure_message("one chain change").is_equal(1)
	assert_array(_sent[0][1]["chains"]).is_empty()

	_sent.clear()
	EffectSupport.apply_effects(server_actor, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(_sent.size()).override_failure_message("one regen change").is_equal(1)
	assert_array(_sent[0][1]["regens"]).is_equal([{"pool": "hp", "turns_left": 3}])
	assert_object(opponent).is_not_null()


func test_a_raw_streak_count_above_display_width_changes_the_sent_view() -> void:
	_record()
	var joined := await _settled()
	var server_actor := joined[0] as PlayerActor
	server_actor.verb_momentum_component._last_verb = "strike"
	server_actor.verb_momentum_component._run = 999
	var first := await _received_when(func(v: Dictionary) -> bool: return v["streak"] == 999)
	assert_int(first["streak"]).is_equal(999)
	_sent.clear()
	server_actor.verb_momentum_component._run = 1000
	await _net.pump_until(func() -> bool: return _sent.size() > 0)
	assert_int(_sent.size()).is_equal(1)
	assert_int(_sent[0][1]["streak"]).is_equal(1000)
	var second := await _received_when(func(v: Dictionary) -> bool: return v["streak"] == 1000)
	assert_int(second["streak"]).is_equal(1000)


func test_both_living_forms_go_to_the_owner_only_and_the_host_body_sends_nothing() -> void:
	_record()
	var joined := await _settled()
	var server_actor := joined[0] as PlayerActor
	var host_actor := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(1) != null)
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				server_actor, [EffectSupport.chain("dodge", "strike", 2)], {"id": "skill:chain"}
			)
		)
		. is_true()
	)
	EffectSupport.apply_effects(server_actor, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	EffectSupport.apply_effects(host_actor, "skill:regen", [EffectSupport.regen("will", 5.0, 3)])
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(_sent.size()).is_greater(0)
	for record: Array in _sent:
		assert_int(record[0]).is_equal(server_actor.owner_peer_id)
	var last: Dictionary = _sent[-1][1]
	assert_array(last["chains"]).is_not_empty()
	assert_array(last["regens"]).is_equal([{"pool": "hp", "turns_left": 3}])
	assert_int(host_actor.owner_peer_id).is_equal(_net.server_api.get_unique_id())


# --- Living forms on a guest (R2) ------------------------------------------------


func test_an_open_chain_shows_on_a_guest_and_drops_when_the_window_closes() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				server_actor, [EffectSupport.chain("dodge", "strike", 2)], {"id": "skill:chain"}
			)
		)
		. is_true()
	)
	var view := await _received_when(
		func(v: Dictionary) -> bool: return not (v["chains"] as Array).is_empty()
	)
	assert_array(view["chains"]).is_equal([{"from": "dodge", "to": "strike", "turns_left": 2}])
	assert_array(_rows(client_actor)).contains(["Chain open, 2 turns left"])
	_clock.advance(server_actor)
	view = await _received_when(
		func(v: Dictionary) -> bool:
			return (v["chains"] as Array).is_empty() or v["chains"][0]["turns_left"] == 1
	)
	assert_array(_rows(client_actor)).contains(["Chain open, 1 turn left"])
	_clock.advance(server_actor)
	view = await _received_when(
		func(v: Dictionary) -> bool: return (v["chains"] as Array).is_empty()
	)
	assert_array(view["chains"]).is_empty()
	for row: String in _rows(client_actor):
		assert_str(row).not_contains("Chain open")


func test_a_running_regen_shows_on_a_guest_in_its_hue_and_drops_at_expiry() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	EffectSupport.apply_effects(server_actor, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	var view := await _received_when(
		func(v: Dictionary) -> bool: return not (v["regens"] as Array).is_empty()
	)
	assert_array(view["regens"]).is_equal([{"pool": "hp", "turns_left": 3}])
	assert_array(_rows(client_actor)).contains(["HP regeneration, 3 turns left"])
	var strip := _strip(client_actor)
	var index := strip.entry_keys().find("regen:hp")
	TestSupport.assert_color(self, strip.entry_color(index), UITokens.POOL_HP, "regen row hue")
	_clock.advance(server_actor)
	await _received_when(
		func(v: Dictionary) -> bool:
			return not (v["regens"] as Array).is_empty() and v["regens"][0]["turns_left"] == 2
	)
	assert_array(_rows(client_actor)).contains(["HP regeneration, 2 turns left"])
	_clock.advance(server_actor)
	_clock.advance(server_actor)
	await _received_when(func(v: Dictionary) -> bool: return (v["regens"] as Array).is_empty())
	assert_array(_rows(client_actor)).is_empty()


# --- The guest's own opening (RFC 0020 B3) -----------------------------------------


func test_a_guest_reads_its_opening_through_the_feed() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var opponent := MomentumSupport.opponent_beside(self, _net.server_arena, server_actor)
	server_actor.opening_component.record(opponent)
	var view := await _received_when(
		func(v: Dictionary) -> bool: return not (v["openings"] as Array).is_empty()
	)
	assert_array(view["openings"]).is_equal([{"actor_id": opponent.actor_id, "turns_left": 2}])
	assert_array(client_actor.opening_component.open_rows()).is_empty()
	assert_array(_rows(client_actor)).contains(["Opening, 2 turns left"])

	# D-AUTH: the guest's own copy refuses the write and keeps nothing.
	client_actor.opening_component.record(client_actor)
	assert_array(client_actor.opening_component.open_rows()).is_empty()

	assert_bool(server_actor.opening_component.spend(opponent)).is_true()
	view = await _received_when(
		func(v: Dictionary) -> bool: return (v["openings"] as Array).is_empty()
	)
	assert_array(view["openings"]).is_empty()
	assert_array(_rows(client_actor)).not_contains(["Opening, 2 turns left"])


# --- Remaining turns and exhaustion on a guest -----------------------------------


func test_a_guest_counts_a_backlash_down_from_the_authority_turns() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var drift := {"id": "backlash:drift", "op": "aim_drift", "duration_turns": 3, "drift": 0.2}
	BacklashRemap.apply(server_actor, drift, rng)
	var until := server_actor.active_backlash_until_turn
	_clock.advance(server_actor)
	await _net.pump_until(func() -> bool: return client_actor.active_backlash_until_turn == until)
	await _received_when(
		func(v: Dictionary) -> bool: return v["turns_taken"] == server_actor.turns_taken
	)
	assert_array(_rows(client_actor)).contains(["Wide aim, 2 turns left"])


func test_a_guest_names_its_exhaustion_checkpoint_with_no_number() -> void:
	var joined := await _settled()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	server_actor.exhaustion_component.current = 45.0
	await _net.pump_until(func() -> bool: return client_actor.exhaustion_component.current >= 40.0)
	var rows := _rows(client_actor)
	assert_array(rows).contains(["Steeper odds", "Woozy"])
	var digit := RegEx.create_from_string("\\d")
	for row: String in rows:
		assert_object(digit.search(row)).override_failure_message(row).is_null()


# --- Receiver guards, store and replica read (D-AUTH) -----------------------------


func test_the_receiver_stores_only_a_well_formed_view_for_its_own_peer() -> void:
	var joined := await _settled()
	var client_actor := joined[1] as PlayerActor
	var feed := _client_feed()
	var me := _net.client_api.get_unique_id()
	assert_dict(StatusFeed.view_for(client_actor)).is_equal(StatusFeed.empty_view())

	var stored := StatusFeed.empty_view()
	stored["streak_verb"] = "block"
	stored["streak"] = 3
	feed._receive_status(me, stored)
	assert_dict(StatusFeed.view_for(client_actor)).is_equal(stored)

	var other := StatusFeed.empty_view()
	other["streak_verb"] = "strike"
	other["streak"] = 1
	feed._receive_status(me + 1, other)
	assert_dict(StatusFeed.view_for(client_actor)).is_equal(stored)

	feed._receive_status(me, "not a view")
	assert_dict(StatusFeed.view_for(client_actor)).is_equal(stored)

	feed._receive_status(me, {"streak_verb": "fireball", "streak": 4})
	var cleaned := StatusFeed.view_for(client_actor)
	assert_str(cleaned["streak_verb"]).is_equal("")
	assert_int(cleaned["streak"]).is_equal(0)


func test_a_disconnected_peer_is_pruned() -> void:
	await _settled()
	var leaving := _net.client_api.get_unique_id()
	assert_bool(_server_feed()._sent.has(leaving)).is_true()
	_net.client_arena.process_mode = Node.PROCESS_MODE_DISABLED
	_net.client_peer.close()
	await _net.pump_until(func() -> bool: return not _net.server_api.get_peers().has(leaving))
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_bool(_server_feed()._sent.has(leaving)).is_false()


# --- A replaced body does not inherit its predecessor's view ------------------


func test_a_guest_drops_its_view_when_its_body_is_replaced() -> void:
	var joined := await _settled()
	var client_actor := joined[1] as PlayerActor
	var feed := _client_feed()
	var me := _net.client_api.get_unique_id()
	await _net.advance_frames(self, 2)

	var stored := StatusFeed.empty_view()
	stored["streak_verb"] = "block"
	stored["streak"] = 3
	feed._receive_status(me, stored)
	assert_dict(feed.received_view()).is_equal(stored)

	_net.client_arena.actors.remove_child(client_actor)
	client_actor.free()
	await _net.advance_frames(self, 2)
	assert_dict(feed.received_view()).is_equal(StatusFeed.empty_view())
