extends GdUnitTestSuite

## The `world_shaped` frame's way up (RFC 0012 B9, an RFC 0012 proposal): the
## sink validates it against the contract, prints one line and emits it, keeping
## it out of the Event ring; the link buffers it stamped with its own epoch on a
## duplicate. The frame is a report, not a terminal one, so it never holds a
## scene reload. Driven through the peer-factory seam against a stub socket: no
## test opens a real one or reaches a model (D-LLM).

const PAYLOAD := {
	"actor": "player:1",
	"floor": 2,
	"damage_type": "heat",
	"cell_count": 29,
	"t_ticks": 700,
}

var _peer: LinkSupport.StubPeer
var _seen: Array = []
var _log: TestSupport.LogCapture


func before_test() -> void:
	EventSink.clear()
	_seen = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	EventSink.world_shaped_submitted.connect(_on_world_shaped)


func after_test() -> void:
	EventSink.world_shaped_submitted.disconnect(_on_world_shaped)
	TestSupport.stop_log_capture(_log)
	_log = null
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_valid_payload_is_accepted_emitted_once_and_kept_out_of_the_ring() -> void:
	assert_bool(EventSink.submit_world_shaped(PAYLOAD.duplicate())).is_true()

	assert_array(_seen).is_equal([PAYLOAD])
	assert_array(EventSink.events()).is_empty()


func test_the_printed_line_is_the_log_helpers() -> void:
	_log = TestSupport.start_log_capture()

	EventSink.submit_world_shaped(PAYLOAD.duplicate())

	var line := EventSink.world_shaped_log_line(PAYLOAD)
	assert_str(line).is_equal(
		"link_world_shaped: actor=player:1 floor=2 damage_type=heat cell_count=29 t_ticks=700"
	)
	assert_array(_log.matching(line)).has_size(1)


func test_an_invalid_payload_is_refused_and_emits_nothing() -> void:
	var renamed := PAYLOAD.duplicate()
	renamed.erase("t_ticks")
	renamed["t_ms"] = 700
	var invalid: Array = [
		PAYLOAD.merged({"damage_type": "acid"}, true),
		PAYLOAD.merged({"cell_count": -1}, true),
		renamed,
		PAYLOAD.merged({"actor": ""}, true),
	]
	for payload: Dictionary in invalid:
		(
			assert_bool(EventSink.submit_world_shaped(payload))
			. override_failure_message(str(payload))
			. is_false()
		)

	assert_array(_seen).is_empty()
	assert_array(EventSink.events()).is_empty()


func test_the_link_buffers_one_frame_stamped_with_its_epoch_on_a_duplicate() -> void:
	LinkSupport.connect_oracle_link()
	var before: int = OracleLink.buffer().pending().size()

	EventSink.submit_world_shaped(PAYLOAD.duplicate())

	var pending: Array = OracleLink.buffer().pending()
	assert_int(pending.size()).is_equal(before + 1)
	var envelope: Dictionary = pending.back()
	assert_str(envelope["type"]).is_equal(ContractLinkChecks.TYPE_WORLD_SHAPED)
	assert_str(envelope["payload"]["epoch"]).is_equal(OracleLink.buffer().epoch())
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()
	# Every listener saw the frame as the game reported it.
	assert_bool((_seen[0] as Dictionary).has("epoch")).is_false()
	assert_bool(OracleLink.terminal_frames_unacked()).is_false()


func test_with_no_link_configured_the_submit_is_a_no_op_on_the_link() -> void:
	TestSupport.reset_oracle_link()
	assert_object(OracleLink.buffer()).is_null()

	assert_bool(EventSink.submit_world_shaped(PAYLOAD.duplicate())).is_true()

	assert_object(OracleLink.buffer()).is_null()
	assert_array(_seen).has_size(1)


func _on_world_shaped(payload: Dictionary) -> void:
	_seen.append(payload)
