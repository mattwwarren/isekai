extends GdUnitTestSuite

## `OracleLink.request_ready_offers()`, the nudge a listening level-up menu sends
## (#609). The oracle only ever replies to an inbound frame, and a paused menu
## sends none, so a ready offer waited for the 60 s fallback. The nudge is an
## `ack` carrying the inbound watermark, the oracle drains its ready offers when
## it handles one, and the offer rides the reply. No new frame type: this is the
## frame `contract/fixtures/link_message/valid/03_ack.json` already pins.
## Every frame here goes through the peer-factory seam against a stub socket: no
## test opens a real one or reaches a model (D-LLM). The nudge is its own concern,
## so these live beside `test_oracle_link_offers.gd` rather than inside it.
##
## The oracle holds a ready offer for the actor that requested it and cannot tell
## a restarted game (a listen host is always `player:1`) from the one that asked,
## so an `offer` frame for an id this process never minted is expected: it is a
## quiet, counted drop (#613), not an error.

var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_request_ready_offers_enqueues_an_ack_carrying_the_inbound_watermark() -> void:
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(5))
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.sent.clear()

	var queued: bool = OracleLink.request_ready_offers()
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(queued).override_failure_message("a greeted link with a watermark queues").is_true()
	var acks := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)
	assert_array(acks).has_size(1)
	if acks.size() != 1:
		return
	var frame: Dictionary = acks[0]
	assert_int(int((frame["payload"] as Dictionary)["seq"])).is_equal(5)
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


## The contract refuses an ack below seq 1 and the oracle closes the socket with
## 1008 on an invalid frame, so a link that has heard nothing has nothing to say.
func test_request_ready_offers_sends_nothing_before_any_frame_was_received() -> void:
	LinkSupport.connect_oracle_link()
	_peer.sent.clear()

	var queued: bool = OracleLink.request_ready_offers()
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(queued).is_false()
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)).is_empty()


func test_request_ready_offers_is_a_no_op_offline_and_with_the_socket_down() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	assert_bool(OracleLink.request_ready_offers()).is_false()

	TestSupport.reset_oracle_link()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TestSupport.LINK_TICK)
	LinkSupport.drop_link(_peer)
	_peer.sent.clear()

	assert_bool(OracleLink.request_ready_offers()).is_false()
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)).is_empty()


func test_an_offer_for_an_id_this_process_never_requested_is_a_quiet_counted_drop() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.offer_received.connect(
		func(
			id: String, _actor: String, _candidates: Array, _exhausted: bool, _entries: Dictionary
		) -> void:
			seen.append(id)
	)
	var stranger := _offer_frame(1, "offer:player:1:9")

	await assert_error(func() -> void: OracleLink.receive_frame(stranger)).is_success()

	assert_array(seen).override_failure_message("nobody here asked for it").is_empty()
	assert_int(OracleLink._unknown_offers_dropped).is_equal(1)

	await (
		assert_error(func() -> void: OracleLink.receive_frame(_offer_frame(2, "offer:player:1:10")))
		. is_success()
	)
	assert_int(OracleLink._unknown_offers_dropped).is_equal(2)

	var known := OracleLink.request_offer("player:1", 1, false)
	OracleLink.receive_frame(_offer_frame(3, known))

	(
		assert_array(seen)
		. override_failure_message("an offer this process asked for still arrives")
		. is_equal([known])
	)
	(
		assert_int(OracleLink._unknown_offers_dropped)
		. override_failure_message("a delivered offer is not a drop")
		. is_equal(2)
	)


func _offer_frame(seq: int, offer_id: String) -> Dictionary:
	return {
		"type": "offer",
		"seq": seq,
		"payload": LinkSupport.make_offer_frame({"offer_id": offer_id}),
	}
