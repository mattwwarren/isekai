extends GdUnitTestSuite

## The level-up offer relay through `OracleLink`: an `offer_request` and an
## `offer_choice` going up, and an inbound `offer` frame coming down as
## `offer_received` with the actor the link correlated to it. Distinct from
## `test_oracle_link_offer_poll.gd`, which covers the ack nudge a listening menu
## sends for a ready offer (#609). Every frame here goes through the peer-factory
## seam against a stub socket: no test opens a real one (R9).

var _peer: TestSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_request_offer_enqueues_offer_request() -> void:
	TestSupport.connect_oracle_link()

	var offer_id := OracleLink.request_offer("player:1", 3, true)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_str(offer_id).is_not_empty()
	var request: Dictionary = _first_of_type(_peer.sent, "offer_request")
	assert_str(String(request.get("type", ""))).is_equal("offer_request")
	var payload: Dictionary = request["payload"]
	assert_str(String(payload["actor"])).is_equal("player:1")
	assert_int(int(payload["level"])).is_equal(3)
	assert_str(String(payload["offer_id"])).is_equal(offer_id)
	assert_bool(bool(payload["prefetch"])).is_true()


func test_send_offer_choice_enqueues_offer_choice_and_evicts_the_actor_entry() -> void:
	TestSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, false)

	OracleLink.send_offer_choice(offer_id, "skill:chosen")
	OracleLink.poll(TestSupport.LINK_TICK)

	var choice: Dictionary = _first_of_type(_peer.sent, "offer_choice")
	assert_str(String(choice["payload"]["offer_id"])).is_equal(offer_id)
	assert_str(String(choice["payload"]["skill_id"])).is_equal("skill:chosen")
	(
		assert_bool(OracleLink._offer_actors.has(offer_id))
		. override_failure_message("a named outcome is the end of that offer's correlation")
		. is_false()
	)


func test_receive_frame_offer_emits_offer_received_with_the_correlated_actor() -> void:
	TestSupport.connect_oracle_link()
	var offer_id := OracleLink.request_offer("player:1", 1, true)
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(id: String, actor_id: String, candidates: Array, exhausted: bool) -> void:
			seen.append([id, actor_id, candidates.size(), exhausted])
	)

	(
		_peer
		. deliver(
			{
				"type": "offer",
				"seq": 1,
				"payload": TestSupport.make_offer_frame({"offer_id": offer_id}),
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
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(_id: String, _actor: String, _candidates: Array, _exhausted: bool) -> void:
			seen.append(true)
	)

	(
		OracleLink
		. receive_frame(
			{
				"type": "offer",
				"seq": 1,
				"payload": TestSupport.make_offer_frame({"offer_id": "offer:never-requested"}),
			}
		)
	)

	(
		assert_array(seen)
		. override_failure_message("an offer nothing asked for names no actor, so it is dropped")
		. is_empty()
	)


func _first_of_type(envelopes: Array, type_name: String) -> Dictionary:
	for envelope in envelopes:
		if envelope["type"] == type_name:
			return envelope
	return {}
