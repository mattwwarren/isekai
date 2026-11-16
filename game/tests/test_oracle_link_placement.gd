extends GdUnitTestSuite

## The game's half of the `placement` frame and the placed layer coming back
## (RFC 0017 B2, #1067): `OracleLink.send_placement`, `placed_received`, the
## death fence and the unacked-frame drop. Driven through the peer-factory seam
## against a stub socket; no test opens a real one.

const ACTOR := "player:a"
const OTHER := "player:b"

var _peer: LinkSupport.StubPeer
var _log: TestSupport.LogCapture
var _placed: Array = []


func before_test() -> void:
	EventSink.clear()
	_placed = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_log = TestSupport.start_log_capture()


func after_test() -> void:
	if OracleLink.placed_received.is_connected(_on_placed):
		OracleLink.placed_received.disconnect(_on_placed)
	TestSupport.stop_log_capture(_log)
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_oracle_link_idle(self)
	TestSupport.assert_input_flag_clear(self)


func test_send_placement_on_an_inactive_link_sends_nothing_and_returns_zero() -> void:
	assert_int(OracleLink.send_placement(_payload(ACTOR, "str"))).is_equal(0)
	assert_object(OracleLink.buffer()).is_null()


func test_an_active_link_writes_one_epoch_stamped_valid_placement_frame() -> void:
	LinkSupport.connect_oracle_link()

	var seq := OracleLink.send_placement(_payload(ACTOR, "str"))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_int(seq).is_greater_equal(1)
	var frames := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)
	assert_array(frames).has_size(1)
	assert_int(int(frames[0]["seq"])).is_equal(seq)
	assert_str(str(frames[0]["payload"]["epoch"])).is_equal(OracleLink.buffer().epoch())
	assert_int(int(frames[0]["payload"]["points"])).is_equal(1)
	assert_array(ContractLoader.validate("link_message", frames[0])).is_empty()


func test_a_resend_after_a_reconnect_carries_the_identical_epoch_and_seq() -> void:
	LinkSupport.connect_oracle_link()
	var seq := OracleLink.send_placement(_payload(ACTOR, "str"))
	OracleLink.poll(TestSupport.LINK_TICK)
	var first: Dictionary = LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)[0]

	_peer = LinkSupport.reconnect_link(_peer)

	var again := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)
	assert_array(again).has_size(1)
	assert_int(int(again[0]["seq"])).is_equal(seq)
	assert_str(str(again[0]["payload"]["epoch"])).is_equal(str(first["payload"]["epoch"]))


func test_a_bad_attribute_is_refused_with_a_push_error_and_enqueues_nothing() -> void:
	LinkSupport.connect_oracle_link()
	var stamped := _payload(ACTOR, "luck")
	stamped["epoch"] = OracleLink.buffer().epoch()
	var expected := (
		"link: placement rejected: %s" % str(ContractLoader.validate("placement", stamped))
	)
	var result := [0]

	await (
		assert_error(func() -> void: result[0] = OracleLink.send_placement(_payload(ACTOR, "luck")))
		. is_push_error(expected)
	)

	assert_int(result[0]).is_equal(0)
	(
		assert_bool(OracleLink.buffer().has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, ACTOR))
		. is_false()
	)


func test_acked_through_follows_an_ack_and_a_hello_last_ack() -> void:
	LinkSupport.connect_oracle_link()
	var seq := OracleLink.send_placement(_payload(ACTOR, "str"))
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_int(OracleLink.buffer().acked_through()).is_less(seq)

	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, seq))
	assert_int(OracleLink.buffer().acked_through()).is_greater_equal(seq)

	var second := OracleLink.send_placement(_payload(ACTOR, "dex"))
	assert_int(OracleLink.buffer().acked_through()).is_less(second)
	LinkSupport.deliver_frame(_peer, _hello(2, second))
	assert_int(OracleLink.buffer().acked_through()).is_greater_equal(second)


func test_placed_received_fires_with_the_layer_and_with_nothing_for_attributes_alone() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 3, "cha": 2}, false)
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {}, false)

	assert_array(_placed).has_size(2)
	assert_str(_placed[0][0]).is_equal(ACTOR)
	assert_int(int(_placed[0][1]["dex"])).is_equal(3)
	assert_int(int(_placed[0][1]["cha"])).is_equal(2)
	assert_dict(_placed[1][1]).is_empty()


func test_a_skills_only_or_skill_xp_only_refresh_does_not_emit_placed() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)

	LinkSupport.deliver_frame(_peer, LinkSupport.make_skills_refresh_frame(1, 1, ACTOR, []))
	LinkSupport.deliver_frame(
		_peer, LinkSupport.make_skill_xp_refresh_frame(2, 1, ACTOR, {"earned": 1, "required": 5})
	)

	assert_array(_placed).is_empty()


func test_a_layer_read_before_the_death_is_acked_is_ignored_and_logged() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)
	var death_seq := _send_death(ACTOR)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 3}, false)

	assert_array(_placed).is_empty()
	assert_array(_log.matching(OracleLink.fenced_log_line(ACTOR, death_seq))).has_size(1)


func test_an_ack_covering_the_death_lifts_the_fence() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)
	var death_seq := _send_death(ACTOR)
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 3}, false)

	assert_array(_placed).has_size(1)


func test_a_hello_last_ack_covering_the_death_lifts_the_fence() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)
	var death_seq := _send_death(ACTOR)
	LinkSupport.deliver_frame(_peer, _hello(1, death_seq))

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 3}, false)

	assert_array(_placed).has_size(1)


func test_another_bodys_refresh_is_never_fenced() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.placed_received.connect(_on_placed)
	_send_death(ACTOR)

	LinkSupport.deliver_placed_refresh(_peer, OTHER, {"dex": 1}, false)

	assert_array(_placed).has_size(1)
	assert_str(_placed[0][0]).is_equal(OTHER)


func test_a_death_drops_that_bodys_unacked_placements_and_keeps_the_others() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.send_placement(_payload(ACTOR, "str"))
	OracleLink.send_placement(_payload(OTHER, "dex"))
	OracleLink.send_placement(_payload(ACTOR, "wis"))
	var before := OracleLink.buffer().last_seq()

	var death_seq := _send_death(ACTOR)

	(
		assert_bool(OracleLink.buffer().has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, ACTOR))
		. is_false()
	)
	(
		assert_bool(OracleLink.buffer().has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, OTHER))
		. is_true()
	)
	assert_int(death_seq).is_equal(before + 1)
	assert_array(_log.matching(OracleLink.placements_dropped_log_line(2, ACTOR, "death"))).has_size(
		1
	)


func test_a_death_with_nothing_buffered_logs_no_drop_line() -> void:
	LinkSupport.connect_oracle_link()

	_send_death(ACTOR)

	assert_array(_log.matching("dropped")).is_empty()


func test_leaving_drops_the_bodys_unacked_placements() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.send_placement(_payload(ACTOR, "str"))
	OracleLink.send_placement(_payload(OTHER, "dex"))

	OracleLink.remove_hosted_actor(ACTOR)

	(
		assert_bool(OracleLink.buffer().has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, ACTOR))
		. is_false()
	)
	(
		assert_bool(OracleLink.buffer().has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, OTHER))
		. is_true()
	)
	assert_array(_log.matching(OracleLink.placements_dropped_log_line(1, ACTOR, "left"))).has_size(
		1
	)


func test_shutdown_clears_the_fences() -> void:
	LinkSupport.connect_oracle_link()
	_send_death(ACTOR)
	assert_bool(OracleLink._death_fences.has(ACTOR)).is_true()

	OracleLink.shutdown()

	assert_dict(OracleLink._death_fences).is_empty()


func test_a_dropped_socket_keeps_the_fence() -> void:
	LinkSupport.connect_oracle_link()
	_send_death(ACTOR)

	_peer = LinkSupport.reconnect_link(_peer)

	assert_bool(OracleLink._death_fences.has(ACTOR)).is_true()


func test_the_log_lines_are_pinned_and_hold_no_retired_pattern() -> void:
	assert_str(OracleLink.placements_dropped_log_line(2, ACTOR, "death")).is_equal(
		"link: dropped 2 unacked placement frame(s) for player:a (death)"
	)
	assert_str(OracleLink.fenced_log_line(ACTOR, 7)).is_equal(
		"link: ignored a placed layer for player:a: its death frame (seq 7) is not acked yet"
	)


func _on_placed(actor_id: String, layer: Dictionary) -> void:
	_placed.append([actor_id, layer])


func _payload(actor: String, attribute: String) -> Dictionary:
	return {"actor": actor, "attribute": attribute, "points": 1, "level_up_ordinal": 1}


func _hello(seq: int, last_ack: int) -> Dictionary:
	return {
		"type": "hello",
		"seq": seq,
		"payload": {"world": TestSupport.ORACLE_WORLD, "last_ack": last_ack},
	}


## Reports `actor`'s death the way `GameOverFlow` does, lets the link send it, and
## returns the seq it went out under.
func _send_death(actor: String) -> int:
	var recorded := ContractFixtures.link_message_fixture(
		self, "valid", "37_death_keeps_a_skill.json"
	)
	var payload: Dictionary = recorded["payload"]
	payload["actor"] = actor
	assert_bool(EventSink.submit_death(payload)).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	var deaths := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_DEATH)
	return int(deaths.back()["seq"]) if not deaths.is_empty() else -1
