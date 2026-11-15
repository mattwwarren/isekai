extends GdUnitTestSuite

## The level-up offer relay through `OracleLink`: an `offer_request` and an
## `offer_choice` going up, an inbound `offer` frame coming down as
## `offer_received` with the actor the link correlated to it, and an inbound
## `offer_status` cached per offer and relayed as `offer_status_received` (RFC
## 0012 A10, D-WALL: presentation only). Distinct from
## `test_oracle_link_offer_poll.gd`, which covers the ack nudge a listening menu
## sends for a ready offer (#609). Every frame here goes through the peer-factory
## seam against a stub socket: no test opens a real one (R9).

var _peer: LinkSupport.StubPeer
# Every `offer_status_received` this case saw, as `[offer_id, actor_id, state]`.
# Recorded by a suite method rather than a lambda: `OracleLink` is an autoload,
# so a connection made here outlives the case unless `after_test` removes it.
var _statuses: Array = []
# Every `offer_received` as `[offer_id, actor_id]`, recorded for the same reason.
var _answers: Array = []


func before_test() -> void:
	EventSink.clear()
	_statuses = []
	_answers = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	if OracleLink.offer_status_received.is_connected(_record_status):
		OracleLink.offer_status_received.disconnect(_record_status)
	if OracleLink.offer_received.is_connected(_record_answer):
		OracleLink.offer_received.disconnect(_record_answer)
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_request_offer_enqueues_offer_request() -> void:
	LinkSupport.connect_oracle_link()

	var offer_id := OracleLink.request_offer("player:1", 3, true)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_str(offer_id).is_not_empty()
	var request: Dictionary = LinkSupport.first_of_type(
		_peer.sent, ContractLinkChecks.TYPE_OFFER_REQUEST
	)
	assert_str(String(request.get("type", ""))).is_equal("offer_request")
	var payload: Dictionary = request["payload"]
	assert_str(String(payload["actor"])).is_equal("player:1")
	assert_int(int(payload["level"])).is_equal(3)
	assert_str(String(payload["offer_id"])).is_equal(offer_id)
	assert_bool(bool(payload["prefetch"])).is_true()


func test_send_offer_choice_enqueues_offer_choice_and_evicts_the_actor_entry() -> void:
	LinkSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, false)

	OracleLink.send_offer_choice(offer_id, "skill:chosen")
	OracleLink.poll(TestSupport.LINK_TICK)

	var choice: Dictionary = LinkSupport.first_of_type(
		_peer.sent, ContractLinkChecks.TYPE_OFFER_CHOICE
	)
	assert_str(String(choice["payload"]["offer_id"])).is_equal(offer_id)
	assert_str(String(choice["payload"]["skill_id"])).is_equal("skill:chosen")
	(
		assert_bool(OracleLink._offer_actors.has(offer_id))
		. override_failure_message("a named outcome is the end of that offer's correlation")
		. is_false()
	)


func test_receive_frame_offer_emits_offer_received_with_the_correlated_actor() -> void:
	LinkSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, true)
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(
			id: String, actor_id: String, candidates: Array, exhausted: bool, _entries: Dictionary
		) -> void:
			seen.append([id, actor_id, candidates.size(), exhausted])
	)

	(
		_peer
		. deliver(
			{
				"type": "offer",
				"seq": 1,
				"payload": LinkSupport.make_offer_frame({"offer_id": offer_id}),
			}
		)
	)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	(
		assert_array(seen[0])
		. override_failure_message("the offer frame carries no actor; the link resolves it")
		. is_equal([offer_id, "player:1", 1, false])
	)


func test_receive_frame_offer_with_an_unknown_id_is_dropped_and_logged() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(
			_id: String, _actor: String, _candidates: Array, _exhausted: bool, _entries: Dictionary
		) -> void:
			seen.append(true)
	)

	(
		OracleLink
		. receive_frame(
			{
				"type": "offer",
				"seq": 1,
				"payload": LinkSupport.make_offer_frame({"offer_id": "offer:never-requested"}),
			}
		)
	)

	(
		assert_array(seen)
		. override_failure_message("an offer nothing asked for names no actor, so it is dropped")
		. is_empty()
	)


## `offer_status` (RFC 0012 S5) is where an offer stands, not its answer: a valid
## one is accepted and handled, emitting no `offer_received` and pushing no error.
func test_receive_frame_offer_status_is_accepted_without_an_offer() -> void:
	LinkSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, true)
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(
			_id: String, _actor: String, _candidates: Array, _exhausted: bool, _entries: Dictionary
		) -> void:
			seen.append(true)
	)
	var frame := LinkSupport.make_offer_status_frame(7, offer_id)

	await assert_error(func() -> void: OracleLink.receive_frame(frame)).is_success()

	(
		assert_array(seen)
		. override_failure_message("a status is not the answer; only an offer frame is")
		. is_empty()
	)


## Accepted like any other valid frame, so it is acked with its own seq.
func test_an_offer_status_delivered_through_the_socket_is_acked() -> void:
	LinkSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, true)

	_peer.deliver(LinkSupport.make_offer_status_frame(7, offer_id))
	OracleLink.poll(TestSupport.LINK_TICK)

	var ack: Dictionary = LinkSupport.first_of_type(_peer.sent, ContractLinkChecks.TYPE_ACK)
	(
		assert_str(ack.get("type", ""))
		. override_failure_message("an accepted offer_status must be acked")
		. is_equal("ack")
	)
	# int(): JSON has one number type, so a seq that went over the wire comes
	# back as a float even though it started life as an int.
	assert_int(int(ack["payload"]["seq"])).is_equal(7)


func test_offer_status_for_a_requested_offer_is_cached_and_emitted() -> void:
	var offer_id := _requested_offer()

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)

	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_THINKING)
	(
		assert_array(_statuses)
		. override_failure_message("the status names no actor; the link resolves it")
		. is_equal([[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_THINKING]])
	)


func test_each_status_replaces_the_cached_state_and_emits() -> void:
	var offer_id := _requested_offer()

	for state: String in ContractLinkChecks.OFFER_STATUS_STATES:
		LinkSupport.deliver_offer_status(_peer, offer_id, state)

	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_VALIDATING)
	(
		assert_array(_statuses)
		. is_equal(
			[
				[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_QUEUED],
				[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_THINKING],
				[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_VALIDATING],
			]
		)
	)


## The oracle sends a status only when it changes, so a frame that says nothing
## about an offer leaves its state as it was: silence is "unchanged".
func test_silence_keeps_the_last_state() -> void:
	var offer_id := _requested_offer()
	var other_id := OracleLink.request_offer("player:2", 1, false)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	_statuses.clear()

	_peer.deliver(LinkSupport.make_hello_frame(_peer.sent.size() + 1))
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.deliver(LinkSupport.make_ack_frame(_peer.sent.size() + 1, 1))
	OracleLink.poll(TestSupport.LINK_TICK)
	LinkSupport.deliver_offer_status(_peer, other_id, LevelUpScreen.OFFER_STATUS_QUEUED)

	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_THINKING)
	(
		assert_array(_statuses)
		. override_failure_message("only the offer the status names hears about it")
		. is_equal([[other_id, "player:2", LevelUpScreen.OFFER_STATUS_QUEUED]])
	)


## R9: a status for an id this process never minted is expected (a prior
## process asked, or it trails its own answer), so it is dropped with no line,
## and acked like any other accepted frame.
func test_a_status_for_an_unrequested_offer_is_dropped_quietly_but_acked() -> void:
	_requested_offer()
	var stray := "offer:never-requested"
	var frame := LinkSupport.make_offer_status_frame(9, stray, LevelUpScreen.OFFER_STATUS_QUEUED)
	var capture := TestSupport.start_log_capture()

	await assert_error(func() -> void: OracleLink.receive_frame(frame)).is_success()

	TestSupport.stop_log_capture(capture)
	assert_str(OracleLink.offer_state(stray)).is_empty()
	assert_array(_statuses).is_empty()
	(
		assert_array(capture.matching(stray))
		. override_failure_message("an unrequested status is expected, not worth a line")
		. is_empty()
	)
	OracleLink.poll(TestSupport.LINK_TICK)
	var acks := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)
	assert_array(acks).is_not_empty()
	assert_int(int(acks[acks.size() - 1]["payload"]["seq"])).is_equal(9)


## Fixtures 58 (18400) and 61 (600000, the ceiling): the figure is validated and
## then dropped. Only the state is held, and the signal carries no latency.
func test_a_status_with_a_latency_is_accepted_and_only_its_state_is_kept() -> void:
	var offer_id := _requested_offer()

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_QUEUED, 18400)
	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_QUEUED)
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING, 600000)

	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_THINKING)
	(
		assert_array(_statuses)
		. is_equal(
			[
				[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_QUEUED],
				[offer_id, "player:1", LevelUpScreen.OFFER_STATUS_THINKING],
			]
		)
	)


func test_the_answer_a_choice_and_a_release_forget_the_state() -> void:
	var answered := _requested_offer()
	LinkSupport.deliver_offer_status(_peer, answered, LevelUpScreen.OFFER_STATUS_VALIDATING)
	LinkSupport.deliver_offer(_peer, {"offer_id": answered})
	(
		assert_str(OracleLink.offer_state(answered))
		. override_failure_message("the answer supersedes where the offer stood")
		. is_empty()
	)

	var chosen := OracleLink.request_offer("player:2", 1, false)
	LinkSupport.deliver_offer_status(_peer, chosen, LevelUpScreen.OFFER_STATUS_THINKING)
	OracleLink.send_offer_choice(chosen, "skill:chosen")
	assert_str(OracleLink.offer_state(chosen)).is_empty()

	var released := OracleLink.request_offer("player:3", 1, false)
	LinkSupport.deliver_offer_status(_peer, released, LevelUpScreen.OFFER_STATUS_QUEUED)
	OracleLink.release_offer(released)
	assert_str(OracleLink.offer_state(released)).is_empty()


## A replaced offer's line is withdrawn as a dropped socket withdraws one, rather
## than waiting on a status or an answer for an offer nobody waits on any more.
func test_a_new_request_for_the_actor_forgets_the_superseded_offers_state() -> void:
	var superseded := _requested_offer()
	LinkSupport.deliver_offer_status(_peer, superseded, LevelUpScreen.OFFER_STATUS_THINKING)
	_statuses.clear()

	await (
		assert_error(func() -> void: OracleLink.request_offer("player:1", 2, false))
		. is_push_error("link: offer request for player:1 superseded a still-live entry")
	)

	assert_str(OracleLink.offer_state(superseded)).is_empty()
	assert_array(_statuses).is_equal([[superseded, "player:1", ""]])


## R11: the oracle dedups statuses per connection and restates every offer still
## in flight on a new one, so a drop clears and withdraws what is held, while the
## correlation survives for the replayed request's answer.
func test_a_dropped_socket_clears_the_state_and_withdraws_it() -> void:
	var offer_id := _requested_offer()
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	_statuses.clear()

	_peer = LinkSupport.reconnect_link(_peer)

	assert_str(OracleLink.offer_state(offer_id)).is_empty()
	assert_array(_statuses).is_equal([[offer_id, "player:1", ""]])

	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_VALIDATING)
	assert_str(OracleLink.offer_state(offer_id)).is_equal(LevelUpScreen.OFFER_STATUS_VALIDATING)

	OracleLink.offer_received.connect(_record_answer)
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id})
	(
		assert_array(_answers)
		. override_failure_message("the correlation outlives the dropped socket")
		. is_equal([[offer_id, "player:1"]])
	)


## A new link is a new world: the cache goes with it, and no signal is sent for
## a scene the link is not going to outlive.
func test_shutdown_clears_the_state() -> void:
	var offer_id := _requested_offer()
	LinkSupport.deliver_offer_status(_peer, offer_id, LevelUpScreen.OFFER_STATUS_THINKING)
	_statuses.clear()

	OracleLink.shutdown()

	assert_str(OracleLink.offer_state(offer_id)).is_empty()
	assert_array(_statuses).is_empty()


## #1152: the offer id is `offer:<actor>:<session nonce>:<seq>`, and the nonce is
## the link buffer's epoch, fresh per link session. Two sessions for the same
## actor must never mint the same id, or the oracle's per-id reads close the new
## offer against the old session's resolved row.
func test_two_link_sessions_never_mint_the_same_offer_id() -> void:
	var ids: Dictionary = {}
	for _session in 3:
		LinkSupport.connect_oracle_link()
		ids[OracleLink.request_offer("player:1", 1, false)] = true
		OracleLink.shutdown()

	assert_int(ids.size()).override_failure_message("three sessions, three distinct ids").is_equal(
		3
	)


## A socket drop keeps the link buffer, so the live offer's id and its replayed
## `offer_request` must carry the same session nonce and the same id.
func test_a_reconnect_replays_the_live_offers_id_unchanged() -> void:
	var offer_id := _requested_offer()

	_peer = LinkSupport.reconnect_link(_peer)

	var replay: Dictionary = LinkSupport.first_of_type(
		_peer.sent, ContractLinkChecks.TYPE_OFFER_REQUEST
	)
	assert_str(String((replay["payload"] as Dictionary)["offer_id"])).is_equal(offer_id)
	assert_bool(OracleLink._offer_actors.has(offer_id)).is_true()


## The minted frame still round-trips the contract: the id is an opaque non-empty
## string, so the nonce segment adds no schema constraint.
func test_the_minted_id_is_a_valid_offer_request_frame() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.request_offer("player:1", 2, true)
	OracleLink.poll(TestSupport.LINK_TICK)

	var request: Dictionary = LinkSupport.first_of_type(
		_peer.sent, ContractLinkChecks.TYPE_OFFER_REQUEST
	)
	assert_array(ContractLoader.validate("link_message", request)).is_empty()


## A live link with one offer requested for `player:1` and a recorder on the
## status signal. Returns the minted `offer_id`.
func _requested_offer() -> String:
	LinkSupport.connect_oracle_link()
	OracleLink.offer_status_received.connect(_record_status)
	return OracleLink.request_offer("player:1", 1, false)


func _record_status(offer_id: String, actor_id: String, state: String) -> void:
	_statuses.append([offer_id, actor_id, state])


func _record_answer(
	offer_id: String, actor_id: String, _candidates: Array, _exhausted: bool, _entries: Dictionary
) -> void:
	_answers.append([offer_id, actor_id])
