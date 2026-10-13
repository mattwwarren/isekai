extends GdUnitTestSuite

## `OracleLink.request_ready_offers()`, the nudge a listening level-up menu sends
## (#609). The oracle only ever replies to an inbound frame, and a paused menu
## sends none, so a ready offer waited for the 60 s fallback. The nudge is an
## `ack` carrying the inbound watermark, the oracle drains its ready offers when
## it handles one, and the offer rides the reply. No new frame type: this is the
## frame `contract/fixtures/link_message/valid/03_ack.json` already pins.
## Every frame here goes through the peer-factory seam against a stub socket: no
## test opens a real one or reaches a model (D-LLM). `test_oracle_link.gd` is at
## its line ceiling, so these live beside it.

var _peer: TestSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_request_ready_offers_enqueues_an_ack_carrying_the_inbound_watermark() -> void:
	TestSupport.connect_oracle_link()
	_peer.deliver(TestSupport.make_hello_frame(5))
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.sent.clear()

	var queued: bool = OracleLink.request_ready_offers()
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(queued).override_failure_message("a greeted link with a watermark queues").is_true()
	var acks := TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)
	assert_array(acks).has_size(1)
	if acks.size() != 1:
		return
	var frame: Dictionary = acks[0]
	assert_int(int((frame["payload"] as Dictionary)["seq"])).is_equal(5)
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


## The contract refuses an ack below seq 1 and the oracle closes the socket with
## 1008 on an invalid frame, so a link that has heard nothing has nothing to say.
func test_request_ready_offers_sends_nothing_before_any_frame_was_received() -> void:
	TestSupport.connect_oracle_link()
	_peer.sent.clear()

	var queued: bool = OracleLink.request_ready_offers()
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(queued).is_false()
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)).is_empty()


func test_request_ready_offers_is_a_no_op_offline_and_with_the_socket_down() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	assert_bool(OracleLink.request_ready_offers()).is_false()

	TestSupport.reset_oracle_link()
	OracleLink.peer_factory = func() -> Variant: return _peer
	TestSupport.connect_oracle_link()
	_peer.deliver(TestSupport.make_hello_frame(1))
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.drop()
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer.sent.clear()

	assert_bool(OracleLink.request_ready_offers()).is_false()
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)).is_empty()
