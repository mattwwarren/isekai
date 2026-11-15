extends GdUnitTestSuite

## The alive level-up wait (#692, RFC 0012 A10, D-WALL): a LISTENING menu says
## where its offer stands, one plain line per `offer_status` the oracle sends,
## read from `OracleLink`'s cache at every render. The line is presentation
## only: it sends no request, moves no deadline and never re-renders a menu
## that has stopped listening. With no status the panel is the one it always
## was, and the oracle-unreachable fallback is pinned where it already lives
## (`test_level_up_listening.gd`'s
## `test_offer_absent_shows_listening_then_falls_back_after_deadline` and
## `test_offline_shows_canned_upgrades`).
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM).

const TICK := 1.0 / 60.0
## Words the plain register keeps off the panel (D-CARD): the machinery behind
## the wait, never the wait itself.
const MECHANICS_WORDS := (
	"(?i)\\b(model|llm|queue|queued|slot|latency|" + "validat\\w*|ms|tokens?|generat\\w*)\\b"
)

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


func test_listening_with_no_status_is_the_panel_it_always_was() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:silent")

	var screen := TestSupport.open_level_up_on_link(self, _arena, player)

	assert_str(LinkSupport.screen_text(screen)).contains(LinkSupport.LISTENING_PHRASE)
	(
		assert_object(_wait_state_label(screen))
		. override_failure_message("an oracle that has said nothing draws no state line")
		. is_null()
	)
	assert_dict(screen._buttons).is_empty()


func test_a_status_after_open_shows_a_state_and_each_change_replaces_it() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:changes")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var previous := ""

	for state: String in ContractLinkChecks.OFFER_STATUS_STATES:
		LinkSupport.deliver_offer_status(_peer, offer_id, state)

		var copy := LevelUpScreen.wait_state_text(state)
		assert_str(_wait_state_label(screen).text).is_equal(copy)
		assert_str(LinkSupport.screen_text(screen)).contains(LinkSupport.LISTENING_PHRASE)
		if not previous.is_empty():
			(
				assert_str(LinkSupport.screen_text(screen))
				. override_failure_message("a new state replaces the old line, never adds to it")
				. not_contains(previous)
			)
		previous = copy
	assert_dict(screen._buttons).is_empty()


func test_a_repeat_status_re_renders_without_changing_the_text() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:repeat")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	var before := LinkSupport.screen_text(screen)

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)

	assert_str(LinkSupport.screen_text(screen)).is_equal(before)
	(
		assert_int(screen.find_children("WaitState", "", true, false).size())
		. override_failure_message("a re-render draws one state line, not a second")
		. is_equal(1)
	)


func test_a_status_that_landed_before_the_menu_opened_shows_at_the_open() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:early")
	LinkSupport.deliver_skill_xp_refresh(_peer, player.actor_id, 3, 4)
	OracleLink.poll(TICK)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	assert_str(offer_id).is_not_empty()
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)

	var screen := TestSupport.open_level_up_on_link(self, _arena, player)

	(
		assert_object(_wait_state_label(screen))
		. override_failure_message("the cache is read at the open, with no further frame")
		. is_not_null()
	)
	assert_str(_wait_state_label(screen).text).is_equal(
		LevelUpScreen.wait_state_text(LevelUpScreen.OFFER_STATUS_THINKING)
	)


## The oracle sends a status only when it changes, so frames, polls and other
## traffic that say nothing about this offer leave its line alone.
func test_silence_does_not_clear_the_state() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:quiet")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_VALIDATING)
	var copy := LevelUpScreen.wait_state_text(LevelUpScreen.OFFER_STATUS_VALIDATING)

	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)
		OracleLink.poll(TICK)
	_peer.deliver(LinkSupport.make_ack_frame(_peer.sent.size() + 1, 1))
	OracleLink.poll(TICK)
	_peer.deliver(LinkSupport.make_hello_frame(_peer.sent.size() + 1))
	OracleLink.poll(TICK)

	assert_str(_wait_state_label(screen).text).is_equal(copy)


func test_a_status_for_another_offer_changes_nothing() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:mine")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	var other_id := OracleLink.request_offer("player:other", 1, false)
	OracleLink.poll(TICK)
	var before := LinkSupport.screen_text(screen)
	var requests := LinkSupport.offer_requests_for(_peer, player.actor_id)

	LinkSupport.deliver_offer_status(_peer, other_id, LevelUpScreen.OFFER_STATUS_VALIDATING)

	(
		assert_str(LinkSupport.screen_text(screen))
		. override_failure_message("another body's status is not this menu's to show")
		. is_equal(before)
	)
	assert_int(LinkSupport.offer_requests_for(_peer, player.actor_id)).is_equal(requests)


## R1: a status is presentation, never a trigger. Neither a listening body nor a
## prefetching one sends a request for it, and no listening deadline moves.
func test_a_status_is_not_a_trigger_it_sends_no_offer_request() -> void:
	LinkSupport.connect_oracle_link()
	var listening := TestSupport.add_player_to_arena(self, _arena, "player:listening")
	var prefetching := TestSupport.add_player_to_arena(self, _arena, "player:prefetching")
	LinkSupport.deliver_skill_xp_refresh(_peer, listening.actor_id, 3, 4)
	LinkSupport.deliver_skill_xp_refresh(_peer, prefetching.actor_id, 3, 4)
	OracleLink.poll(TICK)
	TestSupport.open_level_up_on_link(self, _arena, listening)
	var level_up := _arena.run_level_up
	var listening_id := TestSupport.live_offer_id(level_up, listening.actor_id)
	var prefetch_id := TestSupport.live_offer_id(level_up, prefetching.actor_id)
	assert_str(prefetch_id).is_not_empty()
	var listening_requests := LinkSupport.offer_requests_for(_peer, listening.actor_id)
	var prefetch_requests := LinkSupport.offer_requests_for(_peer, prefetching.actor_id)
	var until := int(level_up._offer_state[listening.actor_id]["listening_until_ms"])
	assert_int(until).is_greater(0)

	for state: String in ContractLinkChecks.OFFER_STATUS_STATES:
		LinkSupport.deliver_offer_status(_peer, listening_id, state)
		LinkSupport.deliver_offer_status(_peer, prefetch_id, state)
	OracleLink.poll(TICK)

	assert_int(LinkSupport.offer_requests_for(_peer, listening.actor_id)).is_equal(
		listening_requests
	)
	assert_int(LinkSupport.offer_requests_for(_peer, prefetching.actor_id)).is_equal(
		prefetch_requests
	)
	(
		assert_int(int(level_up._offer_state[listening.actor_id]["listening_until_ms"]))
		. override_failure_message("a status never moves the listening deadline")
		. is_equal(until)
	)
	(
		assert_int(int(level_up._offer_state[prefetching.actor_id]["listening_until_ms"]))
		. override_failure_message("a status never opens a wait for a body with no menu")
		. is_equal(0)
	)


func test_a_status_never_extends_the_wait_and_never_re_renders_the_fallback() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:deadline")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)

	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.CANNED)
	var fallbacks := _log.matching("canned fallback")
	(
		assert_array(fallbacks)
		. override_failure_message("a status held at the deadline does not stretch the wait")
		. has_size(1)
	)
	assert_str(fallbacks[0]).contains("reason=listening_deadline")

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_VALIDATING)

	(
		assert_int(screen._mode)
		. override_failure_message("a status after the fallback leaves the canned menu up")
		. is_equal(LevelUpScreen.Mode.CANNED)
	)
	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	assert_object(_wait_state_label(screen)).is_null()


func test_an_answer_replaces_the_state_with_the_candidates() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:answered")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_VALIDATING)

	LinkSupport.deliver_offer(
		_peer, {"offer_id": offer_id, "candidates": [TestSupport.make_skill({"id": "s:answer"})]}
	)

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.ORACLE)
	assert_bool(screen._buttons.has("s:answer")).is_true()
	(
		assert_object(_wait_state_label(screen))
		. override_failure_message("the answer supersedes where the offer stood")
		. is_null()
	)


## R11: a dropped socket is a new connection, and the oracle restates every offer
## still in flight on it, so the line goes with the old one and comes back on
## the restate. The listening panel itself stays up throughout.
func test_a_dropped_socket_withdraws_the_line_and_the_reconnect_restores_it() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:dropped")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	assert_object(_wait_state_label(screen)).is_not_null()

	_peer = LinkSupport.reconnect_link(_peer)

	(
		assert_object(_wait_state_label(screen))
		. override_failure_message("a status from a closed connection is not left to go stale")
		. is_null()
	)
	assert_str(LinkSupport.screen_text(screen)).contains(LinkSupport.LISTENING_PHRASE)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)

	assert_str(_wait_state_label(screen).text).is_equal(
		LevelUpScreen.wait_state_text(LevelUpScreen.OFFER_STATUS_THINKING)
	)


## D-CARD: the copy covers exactly the states the wire can carry, and says how
## the wait is going without naming the machinery behind it.
func test_the_wait_state_copy_is_plain_and_covers_every_state() -> void:
	var keys: Array = LevelUpScreen.WAIT_STATE_TEXT.keys()
	keys.sort()
	var states: Array = ContractLinkChecks.OFFER_STATUS_STATES.duplicate()
	states.sort()
	assert_array(keys).is_equal(states)
	assert_str(LevelUpScreen.wait_state_text("")).is_empty()
	assert_str(LevelUpScreen.wait_state_text("not-a-state")).is_empty()
	var mechanics := RegEx.create_from_string(MECHANICS_WORDS)
	for state: String in states:
		var copy := LevelUpScreen.wait_state_text(state)
		assert_str(copy).is_not_empty()
		(
			assert_object(mechanics.search(copy))
			. override_failure_message("'%s' names the machinery, not the wait" % copy)
			. is_null()
		)


## R8: a remote body's menu travels by `_present_level_up`, so the state rides
## that RPC. The client arena's own `RunLevelUp` hears the autoload's signal too,
## and ignores it: it holds no offer slot.
func test_the_remote_render_carries_the_state() -> void:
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
	var guest := net.server_arena.actor_for_peer(peer_id)
	TestSupport.owe_level_up(net.server_arena, guest)
	net.server_arena.run_level_up._present_level_up_screens()
	OracleLink.poll(TICK)
	var offer_id := TestSupport.live_offer_id(net.server_arena.run_level_up, guest.actor_id)
	assert_str(offer_id).is_not_empty()
	var screen := client_body._level_up_screen()
	await net.pump_until(func() -> bool: return screen.is_open())
	assert_str(LinkSupport.screen_text(screen)).contains(LinkSupport.LISTENING_PHRASE)
	assert_object(_wait_state_label(screen)).is_null()
	var copy := LevelUpScreen.wait_state_text(LevelUpScreen.OFFER_STATUS_VALIDATING)

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_VALIDATING)
	await net.pump_until(func() -> bool: return copy in LinkSupport.screen_text(screen))

	assert_str(LinkSupport.screen_text(screen)).contains(copy)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)
	net.teardown()


## The state line on `screen`'s open panel, or null when none is drawn.
func _wait_state_label(screen: LevelUpScreen) -> Label:
	return screen.find_child("WaitState", true, false) as Label
