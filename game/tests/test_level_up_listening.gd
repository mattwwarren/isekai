extends GdUnitTestSuite

## The level-up menu's LISTENING mode (#142, #609): a menu with no answer yet
## says the oracle is listening, polls it on an interval, falls back to the
## canned upgrades at its deadline, and caches an answer that arrives too late
## for the next level-up. Offline, there is no listening at all.
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM).
##
## The listening, offer and grant deadlines stay on the wall clock on purpose:
## each bounds a round trip to the oracle rather than deciding anything in play
## (D-AUTH; `RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)` marks), so these
## cases back-date the wall-clock stamps `RunLevelUp` writes rather than moving
## the timeline clock.

const TICK := 1.0 / 60.0
const LISTENING_PHRASE := "oracle is naming what you have been doing"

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
	# The engine holds the logger until it is removed, so a leaked one would
	# record the next suite's output (`--reverse` exposes that).
	TestSupport.stop_log_capture(_log)
	# Mode changes detach `LevelUpScreen` panels with `queue_free`; flush them so
	# the run reports no orphans (see `test_level_up_offers.gd`).
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_offer_absent_shows_listening_then_falls_back_after_deadline() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:listening")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)

	assert_bool(screen.is_open()).is_true()
	(
		assert_dict(screen._buttons)
		. override_failure_message("a listening panel has nothing to click yet")
		. is_empty()
	)
	assert_str(_screen_text(screen)).contains(LISTENING_PHRASE)

	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("A4: a listening deadline must not release the offer slot")
		. is_equal(offer_id)
	)
	var fallbacks := _log.matching("canned fallback")
	(
		assert_array(fallbacks)
		. override_failure_message("one deadline expiry is one canned fallback line")
		. has_size(1)
	)
	assert_str(fallbacks[0]).contains(player.actor_id)
	assert_str(fallbacks[0]).contains("reason=listening_deadline")
	(
		assert_int(_elapsed_ms(fallbacks[0]))
		. override_failure_message("the wait the menu sat through is what the line reports")
		. is_greater_equal(RunLevelUp.LISTENING_DEADLINE_MS)
	)


func test_opening_listening_logs_actor_offer_wait_and_requested_source() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:open-log")

	TestSupport.open_level_up_on_link(self, _arena, player)

	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var opens := _log.matching("listening open")
	assert_array(opens).has_size(1)
	assert_str(opens[0]).contains(player.actor_id)
	assert_str(opens[0]).contains("offer_id=%s" % offer_id)
	assert_str(opens[0]).contains("wait_ms=60000")
	assert_str(opens[0]).contains("source=requested")


func test_opening_a_prefetched_offer_logs_prefetched_source() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:open-prefetched")
	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)
	var prefetched_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	assert_str(prefetched_id).is_not_empty()

	TestSupport.open_level_up_on_link(self, _arena, player)

	var opens := _log.matching("listening open")
	assert_array(opens).has_size(1)
	assert_str(opens[0]).contains("offer_id=%s" % prefetched_id)
	assert_str(opens[0]).contains("source=prefetched")


func test_a_configured_wait_is_what_the_open_line_reports() -> void:
	LinkSupport.connect_oracle_link()
	_arena.run_level_up.configure_listening_wait(300)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:open-wait")

	TestSupport.open_level_up_on_link(self, _arena, player)

	var opens := _log.matching("listening open")
	assert_array(opens).has_size(1)
	assert_str(opens[0]).contains("wait_ms=300000")


## R5: `_present_next_pick` has no `_menu_is_up` guard, so the next owed pick
## re-opens LISTENING after a grant and is logged as its own open.
func test_a_second_owed_pick_reopens_listening_and_logs_its_own_line() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:open-twice")
	TestSupport.owe_level_up(_arena, player, 2)
	_arena.run_level_up._present_level_up_screens()
	OracleLink.poll(TICK)
	var first_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:first-pick"})
	LinkSupport.deliver_offer(_peer, {"offer_id": first_id, "candidates": [candidate]})
	assert_bool(_screen(player).choose("skill:first-pick")).is_true()
	OracleLink.poll(TICK)

	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	var second_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	assert_str(second_id).is_not_empty()
	assert_str(second_id).is_not_equal(first_id)
	var opens := _log.matching("listening open")
	assert_array(opens).has_size(2)
	assert_str(opens[0]).contains("offer_id=%s" % first_id)
	assert_str(opens[1]).contains(player.actor_id)
	assert_str(opens[1]).contains("offer_id=%s" % second_id)
	assert_str(opens[1]).contains("source=requested")


func test_the_log_line_builders_have_the_pinned_format() -> void:
	(
		assert_str(RunLevelUp.listening_open_log_line("player:1", "offer:player:1:1", 60000, true))
		. is_equal(
			"level-up: player:1 listening open offer_id=offer:player:1:1 wait_ms=60000 source=prefetched"
		)
	)
	(
		assert_str(
			RunLevelUp.listening_open_log_line("player:1", "offer:player:1:2", 300000, false)
		)
		. is_equal(
			"level-up: player:1 listening open offer_id=offer:player:1:2 wait_ms=300000 source=requested"
		)
	)
	(
		assert_str(RunLevelUp.canned_fallback_log_line("player:1", "listening_deadline", 61234))
		. is_equal("level-up: player:1 canned fallback reason=listening_deadline elapsed_ms=61234")
	)
	(
		assert_str(RunLevelUp.canned_fallback_log_line("player:1", "grant_timeout", -1))
		. override_failure_message("a fallback that ended no wait has no elapsed to report")
		. is_equal("level-up: player:1 canned fallback reason=grant_timeout elapsed_ms=none")
	)
	assert_str(RunLevelUp.REASON_LISTENING_DEADLINE).is_equal("listening_deadline")
	assert_str(RunLevelUp.REASON_OFFER_EXHAUSTED).is_equal("offer_exhausted")
	assert_str(RunLevelUp.REASON_GRANT_TIMEOUT).is_equal("grant_timeout")


func test_offline_shows_canned_upgrades() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:offline")
	player.hp = 5.0
	player.mana_component.current = 0.0
	var canned_ids := TestSupport.canned_ids(_arena)

	TestSupport.open_level_up_on_link(self, _arena, player)

	assert_bool(OracleLink.is_active()).is_false()
	var screen := _screen(player)
	assert_array(screen._buttons.keys()).contains(canned_ids)
	assert_str(_screen_text(screen)).not_contains(LISTENING_PHRASE)
	(
		assert_bool(_arena.run_level_up._offer_state.is_empty())
		. override_failure_message("the offline sandbox tracks no offers at all")
		. is_true()
	)
	(
		assert_array(_log.matching("listening open"))
		. override_failure_message("oracle unavailable never opens LISTENING (unlogged by design)")
		. is_empty()
	)
	(
		assert_array(_log.matching("canned fallback"))
		. override_failure_message("a canned menu that is not a fallback caller stays unlogged")
		. is_empty()
	)

	assert_bool(screen.choose(canned_ids[0])).is_true()

	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)


func test_late_offer_is_cached_and_presented_at_next_level_up() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:late")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	var canned_ids := TestSupport.canned_ids(_arena)
	assert_array(screen._buttons.keys()).contains(canned_ids)

	LinkSupport.deliver_offer(
		_peer, {"offer_id": offer_id, "candidates": [TestSupport.make_skill({"id": "s:late"})]}
	)

	(
		assert_array(screen._buttons.keys())
		. override_failure_message("a late answer must not rewrite a menu already being read")
		. contains(canned_ids)
	)
	assert_bool(screen._buttons.has("s:late")).is_false()

	assert_bool(screen.choose(canned_ids[0])).is_true()
	OracleLink.poll(TICK)
	var requests_before := (
		LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size()
	)

	TestSupport.open_level_up_on_link(self, _arena, player)
	OracleLink.poll(TICK)

	assert_array(screen._buttons.keys()).contains(["s:late"])
	(
		assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size())
		. override_failure_message("a cached answer has already been paid for")
		. is_equal(requests_before)
	)


## #609: a menu that is listening sends no event, and the oracle only replies to
## an inbound frame, so the game nudges it with an `ack` on an interval. The
## hello comes first because a link that has heard nothing has no watermark to
## report, and `request_ready_offers` sends nothing then (an `ack` below seq 1
## is a contract violation the oracle closes the socket over).
func test_a_listening_menu_polls_the_oracle_and_renders_oracle_mode_without_canned() -> void:
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:poll")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	var baseline := _ack_count()

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	assert_int(_ack_count()).override_failure_message("the first poll is immediate").is_equal(
		baseline + 1
	)
	var acks := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)
	assert_int(int((acks[acks.size() - 1]["payload"] as Dictionary)["seq"])).is_equal(1)

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a second poll inside the interval is a flood")
		. is_equal(baseline + 1)
	)

	_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	assert_int(_ack_count()).override_failure_message("a due poll goes out").is_equal(baseline + 2)

	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": offer_id,
				"candidates":
				[TestSupport.make_skill({"id": "skill:polled", "name": "Polled Step"})],
			}
		)
	)

	assert_array(screen._buttons.keys()).contains(["skill:polled"])
	for canned_id: String in TestSupport.canned_ids(_arena):
		assert_bool(screen._buttons.has(canned_id)).is_false()
	(
		assert_str(String(_arena.run_level_up._offer_state[player.actor_id]["presented_offer_id"]))
		. is_equal(offer_id)
	)
	(
		assert_int(
			int(_arena.run_level_up._offer_state[player.actor_id].get("listening_until_ms", 0))
		)
		. override_failure_message("the offer arrived by the poll, not by the fallback")
		. is_equal(0)
	)


func test_no_poll_goes_out_without_a_listening_menu() -> void:
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:nopoll")
	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()
	var baseline := _ack_count()

	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)
		OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a prefetch outstanding with no menu is not a reason to poll")
		. is_equal(baseline)
	)

	TestSupport.open_level_up_on_link(self, _arena, player)
	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	var after_fallback := _ack_count()

	for _frame in 3:
		_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
		await TestSupport.advance_one_physics_frame(self)
		OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a menu past its listening deadline has stopped listening")
		. is_equal(after_fallback)
	)


func _screen(player: PlayerActor) -> LevelUpScreen:
	return player._level_up_screen()


## The `elapsed_ms=` figure on a `canned fallback` line, or -1 when it is `none`.
func _elapsed_ms(line: String) -> int:
	var found := RegEx.create_from_string("elapsed_ms=(\\d+)").search(line)
	return int(found.get_string(1)) if found != null else -1


func _ack_count() -> int:
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK).size()


## Every Label in the open panel, joined — the listening state is text rather
## than a button, so there is nothing in `_buttons` to assert against.
func _screen_text(screen: LevelUpScreen) -> String:
	return "\n".join(_labels_under(screen))


func _labels_under(node: Node) -> Array:
	var texts: Array = []
	for child in node.get_children():
		if child is Label:
			texts.append((child as Label).text)
		texts.append_array(_labels_under(child))
	return texts
