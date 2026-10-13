extends GdUnitTestSuite

# OracleLink is the autoload that carries EventSink's events up to the oracle
# and grants back down (RFC 0001 C1). Every test here drives it through the
# peer-factory seam against a stub socket: no test opens a real one (R9).

## The `verbs` object of `contract/fixtures/link_message/valid/
## 15_refresh_with_vitals_and_verbs.json`, verbatim — two verbs, four columns
## between them, and negative offsets among them.
const _FIXTURE_VERBS := {
	"dodge": {"cost": -1.5},
	"strike": {"power": 2.25, "cooldown_turns": -1, "range": 0.5},
}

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


func test_an_http_base_url_becomes_a_ws_link_url() -> void:
	assert_str(OracleLink.link_url(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD)).is_equal(
		"ws://oracle.invalid:8000/worlds/world-1/link"
	)


func test_an_https_base_url_becomes_a_wss_link_url() -> void:
	assert_str(OracleLink.link_url("https://oracle.invalid", TestSupport.ORACLE_WORLD)).is_equal(
		"wss://oracle.invalid/worlds/world-1/link"
	)


func test_a_trailing_slash_does_not_double_up() -> void:
	assert_str(OracleLink.link_url("http://oracle.invalid/", TestSupport.ORACLE_WORLD)).is_equal(
		"ws://oracle.invalid/worlds/world-1/link"
	)


func test_no_oracle_flag_creates_no_link() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")

	(
		assert_bool(OracleLink.is_active())
		. override_failure_message("the offline sandbox must not open a link")
		. is_false()
	)
	assert_str(_peer.url).is_empty()


func test_configuring_an_oracle_opens_the_socket_with_the_shared_secret() -> void:
	OracleLink.configure(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD, "a-shared-secret")

	assert_bool(OracleLink.is_active()).is_true()
	assert_str(_peer.url).is_equal("ws://oracle.invalid:8000/worlds/world-1/link")
	assert_array(Array(_peer.handshake_headers)).contains(["X-Isekai-Token: a-shared-secret"])


func test_a_hello_is_sent_on_connect_carrying_the_current_last_ack() -> void:
	TestSupport.connect_oracle_link()

	var hello: Dictionary = _peer.sent[0]
	assert_str(hello["type"]).is_equal("hello")
	# int(): the stub reads back what went over the wire, and JSON has one
	# number type, so every seq comes home as a float.
	assert_int(int(hello["seq"])).is_equal(1)
	assert_str(hello["payload"]["world"]).is_equal(TestSupport.ORACLE_WORLD)
	assert_int(int(hello["payload"]["last_ack"])).is_equal(0)


func test_a_reconnect_sends_a_fresh_hello_carrying_what_it_has_applied() -> void:
	TestSupport.connect_oracle_link()
	OracleLink.receive_frame(_ack_frame(3, 1))
	_peer = TestSupport.reconnect_link(_peer)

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
	TestSupport.connect_oracle_link()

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


func test_a_submitted_meditation_reaches_the_link_buffer() -> void:
	TestSupport.connect_oracle_link()

	var meditation := {
		"actor": "player:1",
		"floor": 2,
		"t_ms": 9000,
		"exhaustion_cleared": 42.0,
		"exhaustion_residue": 0.0,
	}

	assert_bool(EventSink.submit_meditate(meditation)).is_true()

	var buffered: Array = []
	for envelope in OracleLink.buffer().pending():
		if envelope["type"] == "meditate":
			buffered.append(envelope["payload"]["actor"])
	(
		assert_array(buffered)
		. override_failure_message(
			"EventSink.meditate_submitted must feed the link's outbound queue"
		)
		. contains(["player:1"])
	)


func test_a_submitted_panel_resolution_reaches_the_link_buffer() -> void:
	TestSupport.connect_oracle_link()

	var resolution := {
		"actor": "player:1",
		"floor": 2,
		"option": "struggle",
		"outcome": "fail",
		"cost": 10.0,
		"hp_max": 90.0,
		"t_ms": 9000,
	}

	assert_bool(EventSink.submit_panel_resolved(resolution)).is_true()

	var buffered: Array = []
	for envelope in OracleLink.buffer().pending():
		if envelope["type"] == "panel_resolved":
			buffered.append(envelope["payload"]["option"])
	(
		assert_array(buffered)
		. override_failure_message(
			"EventSink.panel_resolved_submitted must feed the link's outbound queue"
		)
		. contains(["struggle"])
	)


## The link stamps its own process epoch onto every death it buffers (#335), and
## onto a duplicate: other `death_submitted` listeners see the frame exactly as
## the game reported it.
func test_a_submitted_death_is_stamped_with_the_links_epoch_on_a_copy() -> void:
	TestSupport.connect_oracle_link()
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
	TestSupport.connect_oracle_link()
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
	TestSupport.connect_oracle_link()

	EventSink.submit_death(_death_payload(9000))
	EventSink.submit_death(_death_payload(10000))

	var deaths := _all_of_type(OracleLink.buffer().pending(), "death")
	assert_array(deaths).has_size(2)
	assert_str(str(deaths[0]["payload"].get("epoch", ""))).is_not_empty()
	assert_str(deaths[1]["payload"]["epoch"]).is_equal(deaths[0]["payload"]["epoch"])


## The wire shape, epoch included, must pass the same mirror the oracle's frames
## are judged by — a stamp the contract refuses would close the socket.
func test_a_stamped_death_envelope_is_still_a_legal_link_message() -> void:
	TestSupport.connect_oracle_link()
	EventSink.submit_death(_death_payload(9000))

	var envelope := _first_of_type(OracleLink.buffer().pending(), "death")
	assert_bool(envelope["payload"].has("epoch")).is_true()
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()


func test_a_stamped_panel_resolved_envelope_is_still_a_legal_link_message() -> void:
	TestSupport.connect_oracle_link()
	EventSink.submit_panel_resolved(_panel_payload())

	var envelope := _first_of_type(OracleLink.buffer().pending(), "panel_resolved")
	assert_bool(envelope["payload"].has("epoch")).is_true()
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()


func test_a_buffered_event_is_transmitted_once_per_connection() -> void:
	TestSupport.connect_oracle_link()
	EventSink.submit(TestSupport.make_event({"id": "event-once"}))
	OracleLink.poll(TestSupport.LINK_TICK)

	OracleLink.poll(TestSupport.LINK_TICK)

	assert_int(_sent_event_count("event-once")).is_equal(1)


func test_a_drop_mid_stream_loses_no_event_and_replays_it_after_reconnect() -> void:
	TestSupport.connect_oracle_link()
	EventSink.submit(TestSupport.make_event({"id": "event-a"}))
	OracleLink.poll(TestSupport.LINK_TICK)
	EventSink.submit(TestSupport.make_event({"id": "event-b"}))

	_peer = TestSupport.reconnect_link(_peer)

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
	TestSupport.connect_oracle_link()
	EventSink.submit(TestSupport.make_event({"id": "event-acked"}))
	OracleLink.poll(TestSupport.LINK_TICK)
	OracleLink.receive_frame(_ack_frame(1, OracleLink.buffer().pending()[-1]["seq"]))

	_peer = TestSupport.reconnect_link(_peer)

	assert_int(_sent_event_count("event-acked")).is_equal(0)


func test_receiving_an_ack_frame_never_queues_an_ack_in_reply() -> void:
	TestSupport.connect_oracle_link()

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
	TestSupport.connect_oracle_link()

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
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(SkillLedger.skills_for("player:1")).has_size(1)


func test_an_off_contract_frame_is_dropped_rather_than_applied() -> void:
	TestSupport.connect_oracle_link()

	OracleLink.receive_frame({"type": "grant", "seq": 1, "payload": {"actor": "player:1"}})

	assert_array(SkillLedger.skills).is_empty()


## `downed` and `panel_resolved` travel game-to-oracle only (RFC 0006 S2), the
## same way `event`, `death` and `meditate` do. The match in `receive_frame`
## has no default arm, so without an arm of its own an inbound one would pass
## validation, match nothing, and still be acked — refused silently is not
## refused. Payloads verbatim from the valid fixtures 23 and 25.
func test_an_inbound_downed_frame_is_refused_by_the_direction_guard() -> void:
	TestSupport.connect_oracle_link()
	var frame := {
		"type": "downed",
		"seq": 1,
		"payload":
		{
			"actor": "player:1",
			"floor": 3,
			"downed_by": "npc:persona:3:0",
			"hp_max": 96.0,
			"t_ms": 421300,
		},
	}

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: the oracle does not send downed frames")
	)


func test_an_inbound_panel_resolved_frame_is_refused_by_the_direction_guard() -> void:
	TestSupport.connect_oracle_link()
	var frame := {
		"type": "panel_resolved",
		"seq": 1,
		"payload":
		{
			"actor": "player:1",
			"floor": 3,
			"option": "struggle",
			"outcome": "success",
			"cost": 8.0,
			"hp_max": 88.0,
			"t_ms": 422100,
		},
	}

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: the oracle does not send panel resolutions")
	)


func test_processing_an_inbound_frame_sends_an_ack_back_with_its_watermark() -> void:
	TestSupport.connect_oracle_link()

	# Delivered through the socket, not handed straight to receive_frame(), so
	# this exercises the producing side rather than the already-covered
	# consuming side (LinkBuffer.ack()).
	_peer.deliver(
		{"type": "hello", "seq": 5, "payload": {"world": TestSupport.ORACLE_WORLD, "last_ack": 0}}
	)
	OracleLink.poll(TestSupport.LINK_TICK)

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
	TestSupport.connect_oracle_link()
	EventSink.submit(TestSupport.make_event({"id": "event-rtt"}))
	OracleLink.poll(TestSupport.LINK_TICK)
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


func test_hello_carries_hosted_actors_once_registered() -> void:
	OracleLink.add_hosted_actor("player:1")

	TestSupport.connect_oracle_link()

	var hello: Dictionary = _first_of_type(_peer.sent, "hello")
	(
		assert_array(hello["payload"]["actors"])
		. override_failure_message("the first hello must name the bodies this client already hosts")
		. is_equal(["player:1"])
	)


func test_no_hosted_actors_omits_the_actors_key() -> void:
	TestSupport.connect_oracle_link()

	var hello: Dictionary = _first_of_type(_peer.sent, "hello")
	(
		assert_bool(hello["payload"].has("actors"))
		. override_failure_message("hosting nothing asks for no resend; the key stays absent")
		. is_false()
	)


func test_adding_a_hosted_actor_after_greeting_sends_a_fresh_hello() -> void:
	TestSupport.connect_oracle_link()

	OracleLink.add_hosted_actor("player:1")
	OracleLink.poll(TestSupport.LINK_TICK)

	var hellos := _all_of_type(_peer.sent, "hello")
	(
		assert_array(hellos)
		. override_failure_message("a body joining after the greeting needs its own hello")
		. has_size(2)
	)
	assert_array(hellos[1]["payload"]["actors"]).is_equal(["player:1"])


func test_hosted_actors_are_capped_at_the_contract_maximum() -> void:
	for index in ContractLinkChecks.MAX_HELLO_ACTORS + 1:
		OracleLink.add_hosted_actor("player:%d" % index)

	(
		assert_int(OracleLink._hosted_actors.size())
		. override_failure_message(
			"a hello over the cap is rejected whole, so the list stops there"
		)
		. is_equal(ContractLinkChecks.MAX_HELLO_ACTORS)
	)


func test_a_refresh_carrying_vitals_emits_vitals_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(actor_id: String, vitals: Dictionary) -> void: seen.append([actor_id, vitals])
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	var vitals: Dictionary = seen[0][1]
	assert_float(float(vitals["hp_max_bonus"])).is_equal_approx(12.5, 0.001)
	assert_float(float(vitals["will_max_bonus"])).is_equal_approx(4.0, 0.001)
	assert_float(float(vitals["mana_max_bonus"])).is_equal_approx(0.0, 0.001)


func test_a_refresh_without_vitals_does_not_emit_vitals_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("a floor-only refresh has grown nothing on any body")
		. is_empty()
	)


func test_a_refresh_with_vitals_still_emits_refresh_requested_too() -> void:
	TestSupport.connect_oracle_link()
	var floors: Array = []
	var vitals_seen: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: vitals_seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(1, 3, "player:1", 1.0, 2.0, 3.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(floors)
		. override_failure_message("vitals ride along with the refresh; they do not replace it")
		. is_equal([3])
	)
	assert_array(vitals_seen).has_size(1)


## Calm is the fourth vital and the only optional one (D-CALM, RFC 0006 S1).
## This node emits the vitals object it was handed, so the test is that calm
## survives the trip through `receive_frame`'s validation untouched.
func test_a_refresh_carrying_calm_emits_it_inside_the_vitals() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0, {}, true, 7.5))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	assert_float(float(vitals["calm_bonus"])).is_equal_approx(7.5, 0.001)


## The old frame shape, which stays legal: the three pools and no calm at all.
func test_a_refresh_omitting_calm_is_accepted_and_carries_no_calm_key() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	(
		assert_bool(vitals.has("calm_bonus"))
		. override_failure_message("an omitted calm must not arrive as a figure the game reads")
		. is_false()
	)


## The distinction the default argument exists to keep: an explicit zero is a
## present key, even though it means the same depth as an absent one.
func test_a_refresh_carrying_an_explicit_zero_calm_keeps_the_key() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0, {}, true, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	assert_bool(vitals.has("calm_bonus")).is_true()
	assert_float(float(vitals["calm_bonus"])).is_equal_approx(0.0, 0.001)


## The verb offsets the credit engine derived from proficiency (D-VERBMOD, RFC
## 0004 B3). Emitted rather than applied here for the same reason vitals are:
## this node owns the socket, not what is standing on a floor.
func test_a_refresh_carrying_verbs_emits_verbs_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(actor_id: String, verbs: Dictionary) -> void: seen.append([actor_id, verbs])
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 0.0, 0.0, 0.0, _FIXTURE_VERBS, false))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	# Column by column rather than dictionary against dictionary: the frame goes
	# through a real JSON round trip on the way in, and JSON has one number type
	# — the fixture's `30` and `-40` arrive as 30.0 and -40.0. That is the shape
	# the socket really hands over, which is why `apply_verb_modifiers` casts.
	var verbs: Dictionary = seen[0][1]
	assert_array(verbs.keys()).contains_exactly_in_any_order(["dodge", "strike"])
	assert_float(float(verbs["dodge"]["cost"])).is_equal_approx(-1.5, 0.001)
	assert_float(float(verbs["strike"]["power"])).is_equal_approx(2.25, 0.001)
	assert_float(float(verbs["strike"]["cooldown_turns"])).is_equal_approx(-1.0, 0.001)
	assert_float(float(verbs["strike"]["range"])).is_equal_approx(0.5, 0.001)


func test_a_floor_only_refresh_does_not_emit_verbs_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("a floor-only refresh has trained nothing on any body")
		. is_empty()
	)


func test_a_vitals_only_refresh_does_not_emit_verbs_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("the two growth objects are independently optional")
		. is_empty()
	)


func test_fixture_15_emits_vitals_and_verbs_and_refresh_once_each() -> void:
	TestSupport.connect_oracle_link()
	var floors: Array = []
	var vitals_seen: Array = []
	var verbs_seen: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: vitals_seen.append(true)
	)
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: verbs_seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(11, 3, "player:1", 12.5, 4.0, 0.0, _FIXTURE_VERBS))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(floors)
		. override_failure_message("both growth objects ride along; neither replaces the refresh")
		. is_equal([3])
	)
	assert_array(vitals_seen).has_size(1)
	assert_array(verbs_seen).has_size(1)


## D-VERBS is the fixed thirteen, and `ContractLinkChecks._validate_verb_modifiers`
## already holds the wire to it — so an off-contract verb never reaches a
## subscriber at all, rather than reaching one and being dropped there.
func test_a_refresh_naming_an_unknown_verb_is_rejected_and_emits_nothing() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(
		_vitals_refresh_frame(1, 3, "player:1", 0.0, 0.0, 0.0, {"flurry": {"cost": 1.0}}, false)
	)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_empty()
	(
		assert_array(floors)
		. override_failure_message("a frame the schema refuses is dropped whole, refresh and all")
		. is_empty()
	)


## D-TAUNT, RFC 0008 A4: a reconnect's hello resends every taunt still armed.
## This node relays each one, unconditionally and without dedup — whether a
## taunt should show is `RunTaunt`'s question, not the socket's.
func test_a_hello_carrying_taunts_emits_taunt_received_once_per_actor() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.taunt_received.connect(
		func(actor_id: String, taunt: Dictionary) -> void: seen.append([actor_id, taunt])
	)
	var taunt := TestSupport.make_taunt("player:1", 5, "Ossery", "Keep walking down.")

	_peer.deliver(TestSupport.make_hello_frame(17, [taunt]))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	var relayed: Dictionary = seen[0][1]
	assert_str(String(relayed["boss_name"])).is_equal("Ossery")
	assert_str(String(relayed["text"])).is_equal("Keep walking down.")
	assert_int(int(relayed["floor"])).is_equal(5)


## The live push (`45_refresh_with_taunt.json`). `refresh_requested` still fires
## for a taunt-only refresh — the arena re-reads its floor on every refresh, and a
## re-read that finds nothing new is a no-op (`Arena.apply_refresh`).
func test_a_refresh_carrying_a_taunt_emits_taunt_received() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.taunt_received.connect(
		func(actor_id: String, taunt: Dictionary) -> void: seen.append([actor_id, taunt])
	)
	var taunt := TestSupport.make_taunt("player:1", 5, "Ossery", "Keep walking down.")

	_peer.deliver(TestSupport.make_taunt_refresh_frame(18, 5, [taunt]))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	assert_str(String((seen[0][1] as Dictionary)["boss_name"])).is_equal("Ossery")
	assert_array(floors).is_equal([5])


func test_a_hello_without_taunts_emits_nothing() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.taunt_received.connect(
		func(_actor_id: String, _taunt: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(TestSupport.make_hello_frame(1))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("an absent taunts list means no taunt has fired")
		. is_empty()
	)


func test_a_refresh_without_taunts_emits_nothing() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.taunt_received.connect(
		func(_actor_id: String, _taunt: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_empty()


func test_a_hello_with_two_taunts_for_two_actors_emits_twice() -> void:
	TestSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.taunt_received.connect(
		func(actor_id: String, _taunt: Dictionary) -> void: seen.append(actor_id)
	)
	var taunts := [
		TestSupport.make_taunt("player:1", 5, "Ossery", "Keep walking down."),
		TestSupport.make_taunt("player:2", 5, "Ossery", "You too, then."),
	]

	_peer.deliver(TestSupport.make_hello_frame(17, taunts))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_equal(["player:1", "player:2"])


func test_removing_a_hosted_actor_omits_it_from_the_next_hello() -> void:
	OracleLink.add_hosted_actor("player:1")
	TestSupport.connect_oracle_link()
	assert_array(_first_of_type(_peer.sent, "hello")["payload"]["actors"]).is_equal(["player:1"])

	OracleLink.remove_hosted_actor("player:1")
	OracleLink.add_hosted_actor("player:2")
	OracleLink.poll(TestSupport.LINK_TICK)

	var hellos := _all_of_type(_peer.sent, "hello")
	var freshest: Dictionary = hellos[hellos.size() - 1]
	(
		assert_array(freshest["payload"]["actors"])
		. override_failure_message("a body that left must not keep spending room under the cap")
		. is_equal(["player:2"])
	)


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


## Field names verbatim from `contract/fixtures/link_message/valid/
## 15_refresh_with_vitals_and_verbs.json`, which is what the schema validates
## every inbound frame against on the way through `receive_frame`.
##
## `verbs` and `include_vitals` trail the vitals arguments so every positional
## caller above stays byte-identical: a non-empty `verbs` adds the object the
## fixture carries beside the vitals, and `include_vitals = false` drops the
## vitals to leave a verbs-only frame. `actor` stays either way — the schema's
## `dependentRequired` needs it for both.
##
## `calm` trails them all and defaults to `null`, which means *omit the key* —
## never `0.0`. The two are the same depth but not the same frame, so a test
## about an omitted calm must not be able to become a test about a zero one by
## accident; passing `0.0` is a real argument and puts a present `0.0` on the wire.
func _vitals_refresh_frame(
	seq: int,
	floor: int,
	actor_id: String,
	hp_bonus: float,
	will_bonus: float,
	mana_bonus: float,
	verbs: Dictionary = {},
	include_vitals: bool = true,
	calm: Variant = null
) -> Dictionary:
	var payload := {"floor": floor, "actor": actor_id}
	if include_vitals:
		payload["vitals"] = {
			"hp_max_bonus": hp_bonus,
			"will_max_bonus": will_bonus,
			"mana_max_bonus": mana_bonus,
		}
		if calm != null:
			(payload["vitals"] as Dictionary)["calm_bonus"] = calm
	if not verbs.is_empty():
		payload["verbs"] = verbs
	return {"type": "refresh", "seq": seq, "payload": payload}


## A return (D-RETURN, RFC 0008 B3): dropped with no link; buffered with the epoch (#335).
func test_a_submitted_return_is_a_no_op_offline_and_a_legal_stamped_frame_online() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	assert_bool(EventSink.submit_returned({"actor": "player:1", "deepest_floor": 10})).is_true()
	assert_object(OracleLink.buffer()).is_null()
	TestSupport.connect_oracle_link()
	EventSink.submit_returned({"actor": "player:1", "deepest_floor": 10})
	var envelope := _first_of_type(OracleLink.buffer().pending(), "returned")
	assert_str(str(envelope["payload"].get("epoch", ""))).is_equal(OracleLink.buffer().epoch())
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()
