extends GdUnitTestSuite

## Epoch stamping (#335): the link stamps its own process epoch onto every
## death, panel_resolved and returned frame it buffers, on a copy, and the
## stamped envelope still passes the link-message contract. Every test here
## drives `OracleLink` through the peer-factory seam against a stub socket: no
## test opens a real one (R9). The `before_test` `peer_factory` lambda is needed
## only so `connect_oracle_link()` does not dial a real socket; these tests read
## the link's buffer, not what the stub was sent.

var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## The link stamps its own process epoch onto every death it buffers (#335), and
## onto a duplicate: other `death_submitted` listeners see the frame exactly as
## the game reported it.
func test_a_submitted_death_is_stamped_with_the_links_epoch_on_a_copy() -> void:
	LinkSupport.connect_oracle_link()
	var death := _death_payload(9000)

	assert_bool(EventSink.submit_death(death)).is_true()

	var envelope := _first_of_type(OracleLink.buffer().pending(), "death")
	assert_str(str(envelope["payload"].get("epoch", ""))).is_not_empty()
	assert_str(envelope["payload"]["epoch"]).is_equal(OracleLink.buffer().epoch())
	(
		assert_bool(death.has("epoch"))
		. override_failure_message("the caller's own payload must not be stamped")
		. is_false()
	)


func test_a_submitted_panel_resolution_is_stamped_with_the_links_epoch_on_a_copy() -> void:
	LinkSupport.connect_oracle_link()
	var resolution := _panel_payload()

	assert_bool(EventSink.submit_panel_resolved(resolution)).is_true()

	var envelope := _first_of_type(OracleLink.buffer().pending(), "panel_resolved")
	assert_str(str(envelope["payload"].get("epoch", ""))).is_not_empty()
	assert_str(envelope["payload"]["epoch"]).is_equal(OracleLink.buffer().epoch())
	(
		assert_bool(resolution.has("epoch"))
		. override_failure_message("the caller's own payload must not be stamped")
		. is_false()
	)


func test_two_submitted_deaths_from_one_link_carry_the_same_epoch() -> void:
	LinkSupport.connect_oracle_link()

	EventSink.submit_death(_death_payload(9000))
	EventSink.submit_death(_death_payload(10000))

	var deaths := _all_of_type(OracleLink.buffer().pending(), "death")
	assert_array(deaths).has_size(2)
	assert_str(str(deaths[0]["payload"].get("epoch", ""))).is_not_empty()
	assert_str(deaths[1]["payload"]["epoch"]).is_equal(deaths[0]["payload"]["epoch"])


## The wire shape, epoch included, must pass the same mirror the oracle's frames
## are judged by — a stamp the contract refuses would close the socket.
func test_a_stamped_death_envelope_is_still_a_legal_link_message() -> void:
	LinkSupport.connect_oracle_link()
	EventSink.submit_death(_death_payload(9000))

	var envelope := _first_of_type(OracleLink.buffer().pending(), "death")
	assert_bool(envelope["payload"].has("epoch")).is_true()
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()


func test_a_stamped_panel_resolved_envelope_is_still_a_legal_link_message() -> void:
	LinkSupport.connect_oracle_link()
	EventSink.submit_panel_resolved(_panel_payload())

	var envelope := _first_of_type(OracleLink.buffer().pending(), "panel_resolved")
	assert_bool(envelope["payload"].has("epoch")).is_true()
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()


## A return (D-RETURN, RFC 0008 B3): dropped with no link; buffered with the epoch (#335).
func test_a_submitted_return_is_a_no_op_offline_and_a_legal_stamped_frame_online() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	assert_bool(EventSink.submit_returned({"actor": "player:1", "deepest_floor": 10})).is_true()
	assert_object(OracleLink.buffer()).is_null()
	LinkSupport.connect_oracle_link()
	EventSink.submit_returned({"actor": "player:1", "deepest_floor": 10})
	var envelope := _first_of_type(OracleLink.buffer().pending(), "returned")
	assert_str(str(envelope["payload"].get("epoch", ""))).is_equal(OracleLink.buffer().epoch())
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()


func _first_of_type(envelopes: Array, type_name: String) -> Dictionary:
	for envelope in envelopes:
		if envelope["type"] == type_name:
			return envelope
	return {}


func _all_of_type(envelopes: Array, type_name: String) -> Array:
	var matches: Array = []
	for envelope in envelopes:
		if envelope["type"] == type_name:
			matches.append(envelope)
	return matches


## A death as `GameOverFlow` reports it — no epoch, which the link adds.
func _death_payload(t_ms: int) -> Dictionary:
	return {"actor": "player:1", "floor": 2, "killer": "npc:persona:2:0", "t_ms": t_ms}


## A panel resolution as `GameOverFlow` reports it — no epoch, which the link adds.
func _panel_payload() -> Dictionary:
	return {
		"actor": "player:1",
		"floor": 2,
		"option": "struggle",
		"outcome": "fail",
		"cost": 10.0,
		"hp_max": 90.0,
		"t_ms": 9000,
	}
