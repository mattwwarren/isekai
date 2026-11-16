extends GdUnitTestSuite

# LinkBuffer owns the two things a dropped socket must not lose: the outbound
# seq, which is monotonic per direction and never restarts on reconnect, and
# the frames no cumulative ack has covered yet (RFC 0001 C1).

var _buffer: LinkBuffer


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func before_test() -> void:
	_buffer = LinkBuffer.new()


func test_the_first_seq_is_one() -> void:
	assert_int(_buffer.enqueue("event", TestSupport.make_event())["seq"]).is_equal(1)


func test_seq_is_monotonic_within_a_direction() -> void:
	var seqs: Array = []
	for index in 3:
		seqs.append(_buffer.enqueue("event", TestSupport.make_event())["seq"])
	assert_array(seqs).is_equal([1, 2, 3])


func test_seq_never_resets_across_a_reconnect() -> void:
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.on_disconnected()
	(
		assert_int(_buffer.enqueue("hello", {"world": "world-1", "last_ack": 0})["seq"])
		. override_failure_message("a reconnect must not restart the outbound stream at 1")
		. is_equal(3)
	)


func test_an_envelope_carries_its_type_and_payload() -> void:
	var envelope := _buffer.enqueue("ack", {"seq": 2})
	assert_str(envelope["type"]).is_equal("ack")
	assert_dict(envelope["payload"]).is_equal({"seq": 2})


func test_a_cumulative_ack_prunes_every_frame_at_or_below_it() -> void:
	for index in 4:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))

	_buffer.ack(3)

	var pending := _buffer.pending()
	assert_array(pending).has_size(1)
	assert_int(pending[0]["seq"]).is_equal(4)


func test_an_ack_behind_the_watermark_prunes_nothing_further() -> void:
	for index in 4:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))
	_buffer.ack(3)

	_buffer.ack(1)

	assert_array(_buffer.pending()).has_size(1)


func test_replay_after_a_drop_preserves_order() -> void:
	for index in 4:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))
	_buffer.ack(2)

	_buffer.on_disconnected()

	var ids: Array = []
	for envelope in _buffer.pending():
		ids.append(envelope["payload"]["id"])
	assert_array(ids).is_equal(["event-2", "event-3"])


func test_a_drop_mid_stream_loses_no_unacked_frame() -> void:
	for index in 3:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))
	_buffer.mark_transmitted(3)

	_buffer.on_disconnected()

	(
		assert_array(_buffer.untransmitted())
		. override_failure_message("a drop must re-offer every frame no ack has covered")
		. has_size(3)
	)


func test_a_transmitted_frame_is_not_offered_twice_on_one_connection() -> void:
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.mark_transmitted(2)

	assert_array(_buffer.untransmitted()).is_empty()


func test_the_reported_last_ack_is_the_highest_inbound_seq_seen() -> void:
	_buffer.note_inbound(1)
	_buffer.note_inbound(2)

	assert_int(_buffer.last_ack()).is_equal(2)


func test_an_out_of_order_inbound_seq_does_not_lower_the_last_ack() -> void:
	_buffer.note_inbound(5)

	_buffer.note_inbound(2)

	assert_int(_buffer.last_ack()).is_equal(5)


func test_epoch_is_a_non_empty_string() -> void:
	(
		assert_str(_buffer.epoch())
		. override_failure_message("a buffer must name the process its seq stream belongs to")
		. is_not_empty()
	)


# A fresh buffer is what a game process restart builds, and its seq starts back
# at 1 — so its epoch must differ, or the oracle cannot tell the streams apart.
func test_two_fresh_buffers_mint_different_epochs() -> void:
	assert_str(LinkBuffer.new().epoch()).is_not_equal(_buffer.epoch())


# The epoch lives exactly as long as the seq stream it names: nothing that
# leaves the seq running may change it.
func test_epoch_is_unchanged_by_enqueue_ack_and_a_reconnect() -> void:
	var minted := _buffer.epoch()

	_buffer.enqueue("event", TestSupport.make_event())
	assert_str(_buffer.epoch()).is_equal(minted)
	_buffer.ack(1)
	assert_str(_buffer.epoch()).is_equal(minted)
	_buffer.on_disconnected()
	assert_str(_buffer.epoch()).is_equal(minted)


func test_a_hello_round_trip_prunes_and_replays() -> void:
	for index in 3:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))
	_buffer.mark_transmitted(3)
	_buffer.on_disconnected()

	# The peer's hello reports it applied everything through seq 2.
	_buffer.ack(2)

	var ids: Array = []
	for envelope in _buffer.untransmitted():
		ids.append(envelope["payload"]["id"])
	assert_array(ids).is_equal(["event-2"])


func test_last_seq_is_zero_when_fresh_and_follows_enqueue_never_an_ack() -> void:
	assert_int(_buffer.last_seq()).is_equal(0)
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.enqueue("event", TestSupport.make_event())
	assert_int(_buffer.last_seq()).is_equal(2)

	_buffer.ack(2)

	assert_int(_buffer.last_seq()).is_equal(2)


func test_acked_through_follows_the_highest_watermark_and_never_moves_back() -> void:
	assert_int(_buffer.acked_through()).is_equal(0)
	for index in 4:
		_buffer.enqueue("event", TestSupport.make_event({"id": "event-%d" % index}))

	_buffer.ack(3)
	assert_int(_buffer.acked_through()).is_equal(3)
	_buffer.ack(1)

	assert_int(_buffer.acked_through()).is_equal(3)
	_buffer.on_disconnected()
	assert_int(_buffer.acked_through()).is_equal(3)


func test_a_fresh_buffer_starts_unacked_under_a_new_epoch() -> void:
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.ack(1)
	var fresh := LinkBuffer.new()

	assert_int(fresh.acked_through()).is_equal(0)
	assert_str(fresh.epoch()).is_not_equal(_buffer.epoch())


func test_drop_pending_removes_one_actors_frames_of_one_type_and_returns_the_count() -> void:
	_buffer.enqueue("placement", {"actor": "player:a", "attribute": "str"})
	_buffer.enqueue("event", TestSupport.make_event())
	_buffer.enqueue("placement", {"actor": "player:b", "attribute": "dex"})
	_buffer.enqueue("placement", {"actor": "player:a", "attribute": "wis"})

	var dropped := _buffer.drop_pending("placement", "player:a")

	assert_int(dropped).is_equal(2)
	var kept: Array = []
	for envelope: Dictionary in _buffer.pending():
		kept.append(envelope["seq"])
	assert_array(kept).is_equal([2, 3])


func test_drop_pending_never_moves_the_seq_and_a_later_ack_still_prunes() -> void:
	_buffer.enqueue("placement", {"actor": "player:a"})
	_buffer.enqueue("event", TestSupport.make_event())
	assert_int(_buffer.last_seq()).is_equal(2)

	assert_int(_buffer.drop_pending("placement", "player:a")).is_equal(1)

	assert_int(_buffer.last_seq()).is_equal(2)
	assert_int(_buffer.enqueue("event", TestSupport.make_event())["seq"]).is_equal(3)
	_buffer.ack(2)
	assert_array(_buffer.pending().map(func(e: Dictionary) -> int: return e["seq"])).is_equal([3])


func test_drop_pending_with_nothing_to_drop_returns_zero() -> void:
	_buffer.enqueue("placement", {"actor": "player:b"})

	assert_int(_buffer.drop_pending("placement", "player:a")).is_equal(0)
	assert_int(_buffer.pending().size()).is_equal(1)


func test_has_pending_for_names_the_type_and_the_actor() -> void:
	_buffer.enqueue("placement", {"actor": "player:a"})

	assert_bool(_buffer.has_pending_for("placement", "player:a")).is_true()
	assert_bool(_buffer.has_pending_for("placement", "player:b")).is_false()
	assert_bool(_buffer.has_pending_for("death", "player:a")).is_false()


func test_has_pending_for_is_false_after_an_ack_or_a_drop_and_true_across_a_disconnect() -> void:
	_buffer.enqueue("placement", {"actor": "player:a"})
	_buffer.on_disconnected()
	assert_bool(_buffer.has_pending_for("placement", "player:a")).is_true()

	_buffer.ack(1)
	assert_bool(_buffer.has_pending_for("placement", "player:a")).is_false()

	_buffer.enqueue("placement", {"actor": "player:a"})
	_buffer.drop_pending("placement", "player:a")
	assert_bool(_buffer.has_pending_for("placement", "player:a")).is_false()
