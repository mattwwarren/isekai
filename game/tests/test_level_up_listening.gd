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


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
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
