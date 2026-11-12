extends GdUnitTestSuite

## The level-up menu asks the oracle what this player has earned, and falls back
## to the canned `RunUpgrades.UPGRADE_DEFS` only when there is no answer (#142). This suite
## covers the request/answer protocol (the prefetch, an exhausted answer, the
## offer slot's TTL, one offer per player), the happy path from a choice to its
## grant, and the canned upgrades' own effects (Quickstep, the level-up heal).
##
## Every test drives `OracleLink` through the peer-factory seam against
## `LinkSupport.StubPeer`, exactly as `test_oracle_link.gd` does: no test here
## opens a real socket or reaches a model (D-LLM).
##
## The offer slot's TTL stays on the wall clock on purpose: it bounds a round
## trip to the oracle rather than deciding anything in play (D-AUTH;
## `RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)` marks), so the TTL case
## back-dates the stamp `RunLevelUp` writes rather than moving the timeline clock.
##
## How the menu draws an offer is `test_level_up_panel.gd`, the LISTENING mode
## and a late offer are `test_level_up_listening.gd`, the leg between
## `offer_choice` and the grant is `test_level_up_grant_leg.gd`, and the owed-pick
## window is `test_level_up_pick_window.gd`.

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	# Removed first: the engine holds the logger until then, so a leaked one would
	# record the next suite's output.
	TestSupport.stop_log_capture(_log)
	# `LevelUpScreen._rebuild()` detaches the previous panel with `remove_child`
	# and `queue_free`, so every mode change this suite drives leaves a subtree
	# alive-but-detached until the free queue flushes. These tests change mode
	# several times inside one frame, so without the flush the run reports orphan
	# nodes and exits 101 with every case passing.
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_prefetch_fires_at_75_percent_xp() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:prefetch")

	_arena.run_state.add_experience(50)
	OracleLink.poll(TICK)

	(
		assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST))
		. override_failure_message("half a level is not close enough to spend a request on")
		. is_empty()
	)

	_arena.run_state.add_experience(25)
	OracleLink.poll(TICK)

	var requests := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)
	assert_array(requests).has_size(1)
	var payload: Dictionary = requests[0]["payload"]
	assert_str(String(payload["actor"])).is_equal(player.actor_id)
	assert_int(int(payload["level"])).is_equal(1)
	(
		assert_bool(bool(payload["prefetch"]))
		. override_failure_message("a request sent before the menu opens is a prefetch")
		. is_true()
	)


func test_offer_exhausted_falls_back_immediately() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:exhausted")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var canned_ids := TestSupport.canned_ids(_arena)

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [], "exhausted": true})

	var screen := _screen(player)
	(
		assert_array(screen._buttons.keys())
		. override_failure_message("an exhausted answer is a real answer: show the canned upgrades")
		. contains(canned_ids)
	)
	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("nothing was invented, so nothing is worth holding the slot for")
		. is_empty()
	)
	var fallbacks := _log.matching("canned fallback")
	assert_array(fallbacks).has_size(1)
	assert_str(fallbacks[0]).contains(player.actor_id)
	assert_str(fallbacks[0]).contains("reason=offer_exhausted")
	assert_str(fallbacks[0]).contains("elapsed_ms=")
	(
		assert_str(fallbacks[0])
		. override_failure_message("LISTENING had opened, so the wait it ended is reported")
		. not_contains("elapsed_ms=none")
	)


func test_choice_sends_offer_choice_and_closes_on_grant() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:pick")
	player.hp = 1.0
	player.mana_component.current = 0.0
	player.body_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var screen := _screen(player)

	assert_bool(screen.choose("skill:taken")).is_true()
	OracleLink.poll(TICK)

	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
	assert_array(choices).has_size(1)
	assert_str(String(choices[0]["payload"]["offer_id"])).is_equal(offer_id)
	assert_str(String(choices[0]["payload"]["skill_id"])).is_equal("skill:taken")
	(
		assert_bool(screen.is_open())
		. override_failure_message("the menu closes on the grant, never on the click")
		. is_true()
	)
	assert_bool((screen._buttons["skill:taken"] as Button).disabled).is_true()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(1)

	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	assert_bool(screen.is_open()).is_false()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)
	assert_float(player.body_component.current).is_equal_approx(
		player.body_component.body_params.max_body, 0.001
	)


## The oracle answers an `offer_choice` with the grant it just created (#614), so
## the game sends nothing while it waits: the grant frame alone closes the menu.
func test_a_grant_frame_closes_the_menu_with_no_event_sent_in_between() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:pick-idle")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var screen := _screen(player)

	assert_bool(screen.choose("skill:taken")).is_true()
	OracleLink.poll(TICK)
	var events_before := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_EVENT).size()
	assert_bool(screen.is_open()).is_true()

	(
		_peer
		. deliver(
			{
				"type": ContractLinkChecks.TYPE_GRANT,
				"seq": _peer.sent.size() + 1,
				"payload": {"actor": player.actor_id, "skill": candidate},
			}
		)
	)
	OracleLink.poll(TICK)

	assert_bool(screen.is_open()).is_false()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	(
		assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_EVENT).size())
		. override_failure_message("the grant closed the menu with no event sent in between")
		. is_equal(events_before)
	)


## D-WINDOW left Quickstep nothing to widen, so it shortens what dodge and parry
## make the body wait instead: one turn off each cooldown per level.
func test_quickstep_takes_a_turn_off_dodge_and_parry_cooldowns() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:quickstep")
	var params := player.verb_controller.verb_params
	assert_int(params.dodge.cooldown_turns).is_equal(1)
	assert_int(params.parry.cooldown_turns).is_equal(1)

	_arena.run_state.upgrade_levels["quickstep"] = 1
	_arena.run_state.apply_to_player(player)

	assert_int(params.dodge.cooldown_turns).is_equal(0)
	assert_int(params.parry.cooldown_turns).is_equal(0)


## A cooldown cannot run below zero turns, however many levels are stacked.
func test_quickstep_floors_the_cooldowns_at_zero() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:quickstep-floor")
	var params := player.verb_controller.verb_params

	_arena.run_state.upgrade_levels["quickstep"] = RunState.MAX_UPGRADE_LEVEL
	_arena.run_state.apply_to_player(player)

	assert_int(params.dodge.cooldown_turns).is_equal(0)
	assert_int(params.parry.cooldown_turns).is_equal(0)


func test_level_up_heals_to_max() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:heal")
	player.hp = 5.0
	player.will = 10.0
	player.mana_component.current = 0.0
	player.body_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var candidate := TestSupport.make_skill({"id": "skill:heal"})
	LinkSupport.deliver_offer(
		_peer,
		{
			"offer_id": TestSupport.live_offer_id(_arena.run_level_up, player.actor_id),
			"candidates": [candidate]
		}
	)

	_screen(player).choose("skill:heal")
	SkillLedger.apply_grant(player.actor_id, candidate)

	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)
	assert_float(player.body_component.current).is_equal_approx(
		player.body_component.body_params.max_body, 0.001
	)
	(
		assert_float(player.will)
		. override_failure_message("A2: will is deliberately not part of the level-up heal")
		. is_equal_approx(10.0, 0.001)
	)


func test_offer_abandoned_after_ttl_frees_the_slot() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:ttl")
	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()

	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	state["requested_at_ms"] = Time.get_ticks_msec() - RunLevelUp.OFFER_TTL_MS
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("an answer that never came must not hold the slot forever")
		. is_empty()
	)

	_arena.run_level_up._maybe_prefetch_offer(player.actor_id, 1)
	OracleLink.poll(TICK)

	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)).has_size(2)
	assert_array(_log.matching("abandoned, no answer within")).has_size(1)
	(
		assert_array(_log.matching("canned fallback"))
		. override_failure_message("the TTL leg releases the slot; it shows no canned menu")
		. is_empty()
	)


## `_maybe_prefetch_offer` is the third writer of `listening_until_ms = 0`, and
## the only one that does not consume the open stamp. A stamp left from an open
## the TTL abandoned must not survive to date a later fallback line.
func test_a_prefetch_re_request_clears_a_stale_listening_stamp() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:stale-stamp")
	_arena.run_level_up._offer_state[player.actor_id] = {
		"offer_id": "", "listening_until_ms": 0, "listening_opened_ms": Time.get_ticks_msec()
	}

	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)

	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()
	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	(
		assert_bool(state.has("listening_opened_ms"))
		. override_failure_message("a re-request must not carry the abandoned open's stamp")
		. is_false()
	)


func test_two_players_level_up_independently_with_own_offers() -> void:
	var net := NetLoopback.new(get_tree())
	var client_body := await net.spawn_client_owned_player()
	assert_bool(client_body != null).is_true()
	if client_body == null:
		net.teardown()
		return
	var client_peer_id := net.client_api.get_unique_id()
	net.server_arena.floor_spawner.spawn_player(1)
	await net.pump_until(func() -> bool: return net.server_arena.actor_for_peer(1) != null)
	var host := net.server_arena.actor_for_peer(1)
	var guest := net.server_arena.actor_for_peer(client_peer_id)
	assert_bool(host != null and guest != null).is_true()
	if host == null or guest == null:
		net.teardown()
		return
	LinkSupport.connect_oracle_link()
	net.server_arena.run_state.start_run(4242)
	var run_level_up: RunLevelUp = net.server_arena.run_level_up

	net.server_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)

	var requested_actors: Array = []
	for frame: Dictionary in LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST):
		requested_actors.append(String(frame["payload"]["actor"]))
	(
		assert_array(requested_actors)
		. override_failure_message("A5: every connected player gets its own offer_request")
		. contains([host.actor_id, guest.actor_id])
	)

	TestSupport.owe_level_up(net.server_arena, host)
	TestSupport.owe_level_up(net.server_arena, guest)
	run_level_up._present_level_up_screens()
	var guest_offer_id := TestSupport.live_offer_id(run_level_up, guest.actor_id)
	var host_offer_id := TestSupport.live_offer_id(run_level_up, host.actor_id)
	assert_str(guest_offer_id).is_not_empty()
	assert_str(host_offer_id).is_not_empty()
	assert_str(guest_offer_id).is_not_equal(host_offer_id)

	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": guest_offer_id,
				"candidates": [TestSupport.make_skill({"id": "skill:guest-only"})],
			}
		)
	)
	var guest_screen := (client_body as PlayerActor)._level_up_screen()
	await net.pump_until(func() -> bool: return guest_screen._buttons.has("skill:guest-only"))

	assert_array(guest_screen._buttons.keys()).contains(["skill:guest-only"])
	var host_screen := host._level_up_screen()
	(
		assert_bool(host_screen._buttons.has("skill:guest-only"))
		. override_failure_message("one player's candidates must never reach the other's menu")
		. is_false()
	)
	(
		assert_str(TestSupport.live_offer_id(run_level_up, host.actor_id))
		. override_failure_message("resolving one actor's offer must not touch the other's slot")
		. is_equal(host_offer_id)
	)

	net.teardown()


func _screen(player: PlayerActor) -> LevelUpScreen:
	return player._level_up_screen()
