extends GdUnitTestSuite

# OracleLink is the autoload that carries EventSink's events up to the oracle
# and grants back down (RFC 0001 C1). Every test here drives it through the
# peer-factory seam against a stub socket: no test opens a real one (R9).

const ORACLE_URL := "http://oracle.invalid:8000"
const WORLD := "world-1"
const TICK := 1.0 / 60.0

var _peer: StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	OracleLink.shutdown()
	OracleLink.peer_factory = OracleLink.default_peer_factory()
	EventSink.clear()
	SkillLedger.clear()


func test_an_http_base_url_becomes_a_ws_link_url() -> void:
	assert_str(OracleLink.link_url(ORACLE_URL, WORLD)).is_equal(
		"ws://oracle.invalid:8000/worlds/world-1/link"
	)


func test_an_https_base_url_becomes_a_wss_link_url() -> void:
	assert_str(OracleLink.link_url("https://oracle.invalid", WORLD)).is_equal(
		"wss://oracle.invalid/worlds/world-1/link"
	)


func test_a_trailing_slash_does_not_double_up() -> void:
	assert_str(OracleLink.link_url("http://oracle.invalid/", WORLD)).is_equal(
		"ws://oracle.invalid/worlds/world-1/link"
	)


func test_no_oracle_flag_creates_no_link() -> void:
	OracleLink.configure("", WORLD, "")

	(
		assert_bool(OracleLink.is_active())
		. override_failure_message("the offline sandbox must not open a link")
		. is_false()
	)
	assert_str(_peer.url).is_empty()


func test_configuring_an_oracle_opens_the_socket_with_the_shared_secret() -> void:
	OracleLink.configure(ORACLE_URL, WORLD, "a-shared-secret")

	assert_bool(OracleLink.is_active()).is_true()
	assert_str(_peer.url).is_equal("ws://oracle.invalid:8000/worlds/world-1/link")
	assert_array(Array(_peer.handshake_headers)).contains(["X-Isekai-Token: a-shared-secret"])


func test_a_hello_is_sent_on_connect_carrying_the_current_last_ack() -> void:
	_connect()

	var hello: Dictionary = _peer.sent[0]
	assert_str(hello["type"]).is_equal("hello")
	# int(): the stub reads back what went over the wire, and JSON has one
	# number type, so every seq comes home as a float.
	assert_int(int(hello["seq"])).is_equal(1)
	assert_str(hello["payload"]["world"]).is_equal(WORLD)
	assert_int(int(hello["payload"]["last_ack"])).is_equal(0)


func test_a_reconnect_sends_a_fresh_hello_carrying_what_it_has_applied() -> void:
	_connect()
	OracleLink.receive_frame(_ack_frame(3, 1))
	_peer.drop()
	OracleLink.poll(TICK)
	_peer = StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer

	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TICK)

	# Not sent[0]: the ack `receive_frame` now emits for the hand-fed ack above
	# is itself unacked and replays ahead of the fresh hello on reconnect.
	var hello: Dictionary = _first_of_type(_peer.sent, "hello")
	assert_str(hello["type"]).is_equal("hello")
	(
		assert_int(int(hello["payload"]["last_ack"]))
		. override_failure_message(
			"the reconnect hello must report the inbound seq already applied"
		)
		. is_equal(3)
	)
	(
		assert_int(int(hello["seq"]))
		. override_failure_message("the outbound seq must not restart on reconnect")
		. is_greater(1)
	)


func test_a_submitted_event_reaches_the_link_buffer() -> void:
	_connect()

	assert_bool(EventSink.submit(TestSupport.make_event({"id": "event-wired"}))).is_true()

	var buffered: Array = []
	for envelope in OracleLink.buffer().pending():
		if envelope["type"] == "event":
			buffered.append(envelope["payload"]["id"])
	(
		assert_array(buffered)
		. override_failure_message("EventSink.event_submitted must feed the link's outbound queue")
		. contains(["event-wired"])
	)


func test_a_buffered_event_is_transmitted_once_per_connection() -> void:
	_connect()
	EventSink.submit(TestSupport.make_event({"id": "event-once"}))
	OracleLink.poll(TICK)

	OracleLink.poll(TICK)

	assert_int(_sent_event_count("event-once")).is_equal(1)


func test_a_drop_mid_stream_loses_no_event_and_replays_it_after_reconnect() -> void:
	_connect()
	EventSink.submit(TestSupport.make_event({"id": "event-a"}))
	OracleLink.poll(TICK)
	EventSink.submit(TestSupport.make_event({"id": "event-b"}))

	_peer.drop()
	OracleLink.poll(TICK)
	_peer = StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TICK)

	(
		assert_int(_sent_event_count("event-a"))
		. override_failure_message("an unacked event must be replayed after the drop")
		. is_equal(1)
	)
	(
		assert_int(_sent_event_count("event-b"))
		. override_failure_message("an event queued while disconnected must still be sent")
		. is_equal(1)
	)


func test_an_ack_prunes_the_replay_after_a_drop() -> void:
	_connect()
	EventSink.submit(TestSupport.make_event({"id": "event-acked"}))
	OracleLink.poll(TICK)
	OracleLink.receive_frame(_ack_frame(1, OracleLink.buffer().pending()[-1]["seq"]))

	_peer.drop()
	OracleLink.poll(TICK)
	_peer = StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TICK)

	assert_int(_sent_event_count("event-acked")).is_equal(0)


func test_receiving_an_ack_frame_never_queues_an_ack_in_reply() -> void:
	_connect()

	# Watermark 1 covers the connect hello, so anything still buffered after this
	# is something `receive_frame` itself queued.
	OracleLink.receive_frame(_ack_frame(3, 1))

	(
		assert_dict(_first_of_type(OracleLink.buffer().pending(), "ack"))
		. override_failure_message("acking an ack would ack-of-ack forever")
		. is_empty()
	)
	(
		assert_int(OracleLink.buffer().last_ack())
		. override_failure_message("the ack must still advance the inbound watermark")
		. is_equal(3)
	)


func test_a_grant_frame_reaches_the_skill_ledger() -> void:
	_connect()

	# Delivered through the socket rather than handed straight to the handler,
	# so the packet-read path is exercised too.
	(
		_peer
		. deliver(
			{
				"type": "grant",
				"seq": 1,
				"payload": {"actor": "player:1", "skill": TestSupport.make_skill()},
			}
		)
	)
	OracleLink.poll(TICK)

	assert_array(SkillLedger.skills_for("player:1")).has_size(1)


func test_an_off_contract_frame_is_dropped_rather_than_applied() -> void:
	_connect()

	OracleLink.receive_frame({"type": "grant", "seq": 1, "payload": {"actor": "player:1"}})

	assert_array(SkillLedger.skills).is_empty()


func test_processing_an_inbound_frame_sends_an_ack_back_with_its_watermark() -> void:
	_connect()

	# Delivered through the socket, not handed straight to receive_frame(), so
	# this exercises the producing side rather than the already-covered
	# consuming side (LinkBuffer.ack()).
	_peer.deliver({"type": "hello", "seq": 5, "payload": {"world": WORLD, "last_ack": 0}})
	OracleLink.poll(TICK)

	var ack: Dictionary = _first_of_type(_peer.sent, "ack")
	(
		assert_str(ack.get("type", ""))
		. override_failure_message("processing an inbound frame must emit an outbound ack")
		. is_equal("ack")
	)
	# int(): JSON has one number type, so a seq that went over the wire comes
	# back as a float even though it started life as an int.
	assert_int(int(ack["payload"]["seq"])).is_equal(5)


func test_an_ack_covering_an_event_settles_its_round_trip() -> void:
	_connect()
	EventSink.submit(TestSupport.make_event({"id": "event-rtt"}))
	OracleLink.poll(TICK)
	var sent_seq: int = OracleLink.buffer().pending()[-1]["seq"]

	OracleLink.receive_frame(_ack_frame(1, sent_seq))

	(
		assert_int(OracleLink._round_trips.size())
		. override_failure_message("an ack covering an event's seq must settle a round trip")
		. is_equal(1)
	)
	assert_int(OracleLink._round_trips[0]).is_greater_equal(0)


func test_median_round_trip_averages_the_two_middle_values_on_an_even_sample_count() -> void:
	OracleLink._round_trips = [10, 40, 20, 30]

	assert_float(OracleLink._median_round_trip_ms()).is_equal_approx(25.0, 0.001)


func _connect() -> void:
	OracleLink.configure(ORACLE_URL, WORLD, "")
	OracleLink.poll(TICK)


func _ack_frame(seq: int, watermark: int) -> Dictionary:
	return {"type": "ack", "seq": seq, "payload": {"seq": watermark}}


func _sent_event_count(event_id: String) -> int:
	var count := 0
	for envelope in _peer.sent:
		if envelope["type"] == "event" and envelope["payload"]["id"] == event_id:
			count += 1
	return count


func _first_of_type(envelopes: Array, type_name: String) -> Dictionary:
	for envelope in envelopes:
		if envelope["type"] == type_name:
			return envelope
	return {}


## A WebSocketPeer stand-in with only the surface OracleLink actually uses, so a
## drop and a reconnect are a method call rather than a real socket teardown.
class StubPeer:
	extends RefCounted

	var handshake_headers := PackedStringArray()
	var url := ""
	var sent: Array = []
	var state := WebSocketPeer.STATE_CONNECTING

	var _inbox: Array = []

	func connect_to_url(target: String) -> int:
		url = target
		state = WebSocketPeer.STATE_OPEN
		return OK

	func poll() -> void:
		pass

	func get_ready_state() -> int:
		return state

	func get_available_packet_count() -> int:
		return _inbox.size()

	func get_packet() -> PackedByteArray:
		var text: String = _inbox.pop_front()
		return text.to_utf8_buffer()

	func send_text(text: String) -> int:
		sent.append(JSON.parse_string(text))
		return OK

	func close(_code: int = 1000, _reason: String = "") -> void:
		state = WebSocketPeer.STATE_CLOSED

	func deliver(document: Dictionary) -> void:
		_inbox.append(JSON.stringify(document))

	func drop() -> void:
		state = WebSocketPeer.STATE_CLOSED
