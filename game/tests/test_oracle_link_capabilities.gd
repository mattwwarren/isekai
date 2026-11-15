extends GdUnitTestSuite

## Capability advertisement on the link hello (RFC 0012 proposal, #739). The
## game's hello always says it reads `shape_effect`, `mined_motif` (#781) and
## `skill_proficiency` (#784); the
## oracle's hello says it
## reads `world_shaped` only when this socket's oracle can. A `world_shaped`
## frame is written only once the oracle on the current socket has advertised
## it: one buffered before the oracle's hello, or replayed on a reconnect ahead
## of the new hello, is skipped and logged rather than written, and nothing
## closes. Driven through the peer-factory seam against a stub socket: no test
## opens a real one or reaches a model (D-LLM).

const WORLD_SHAPED_PAYLOAD := {
	"actor": "player:1",
	"floor": 3,
	"damage_type": "shock",
	"cell_count": 9,
	"t_ticks": 4200,
}
const DEATH_PAYLOAD := {"actor": "player:1", "floor": 3, "killer": "npc:1", "t_ms": 9000}

var _peer: LinkSupport.StubPeer
## Built only by the real-cast cases (`_cast_fixture`), so the other cases build none.
var _arena: Arena
var _log: TestSupport.LogCapture


## A stub whose writes fail while `failing` is set, for the flush's early return.
class FailingPeer:
	extends LinkSupport.StubPeer

	var failing := false

	func send_text(text: String) -> int:
		if failing:
			return FAILED
		return super.send_text(text)


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = null
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	_log = null
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_game_hello_says_it_reads_shapes_and_mined_motifs() -> void:
	LinkSupport.connect_oracle_link()

	var hello: Dictionary = LinkSupport.first_of_type(_peer.sent, ContractLinkChecks.TYPE_HELLO)
	assert_array(hello["payload"]["capabilities"]).is_equal(
		[
			ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
			ContractLinkChecks.CAPABILITY_MINED_MOTIF,
			ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
			ContractLinkChecks.CAPABILITY_GRANT_REPORT,
			ContractLinkChecks.CAPABILITY_OFFER_ENTRIES,
			ContractLinkChecks.CAPABILITY_OFFER_UPGRADE,
			ContractLinkChecks.CAPABILITY_SKILL_XP
		]
	)
	assert_array(hello["payload"]["capabilities"]).contains(
		[ContractLinkChecks.CAPABILITY_OFFER_ENTRIES]
	)
	assert_array(ContractLoader.validate("link_message", hello)).is_empty()


func test_every_game_hello_carries_the_capabilities_with_actors_and_run() -> void:
	OracleLink.add_hosted_actor("player:1")
	LinkSupport.connect_oracle_link()
	OracleLink.name_run(7)
	OracleLink.poll(TestSupport.LINK_TICK)

	var hellos := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)
	assert_array(hellos).has_size(2)
	for hello: Dictionary in hellos:
		assert_array(hello["payload"]["capabilities"]).is_equal(
			[
				ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
				ContractLinkChecks.CAPABILITY_MINED_MOTIF,
				ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
				ContractLinkChecks.CAPABILITY_GRANT_REPORT,
				ContractLinkChecks.CAPABILITY_OFFER_ENTRIES,
				ContractLinkChecks.CAPABILITY_OFFER_UPGRADE,
				ContractLinkChecks.CAPABILITY_SKILL_XP
			]
		)
		assert_array(ContractLoader.validate("link_message", hello)).is_empty()
	assert_array(hellos[0]["payload"]["actors"]).is_equal(["player:1"])
	assert_bool(hellos[1]["payload"].has("run")).is_true()


func test_a_world_shaped_before_the_oracle_hello_is_not_written() -> void:
	LinkSupport.connect_oracle_link()

	var shaped := _enqueue_world_shaped()

	_assert_withheld(shaped)


func test_an_oracle_hello_without_the_field_withholds_world_shaped() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello([])

	var shaped := _enqueue_world_shaped()

	_assert_withheld(shaped)


func test_an_oracle_hello_advertising_only_shape_effect_withholds_world_shaped() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["shape_effect"])

	var shaped := _enqueue_world_shaped()

	_assert_withheld(shaped)


func test_an_oracle_hello_advertising_world_shaped_lets_it_through() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["world_shaped"])

	var shaped := _enqueue_world_shaped()
	OracleLink.poll(TestSupport.LINK_TICK)

	var written := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)
	assert_array(written).has_size(1)
	assert_int(int(written[0]["seq"])).is_equal(int(shaped["seq"]))
	assert_array(OracleLink._capabilities.logged_withheld()).is_empty()


func test_the_skip_is_logged_once_even_across_a_failed_flush() -> void:
	var failing := FailingPeer.new()
	_peer = failing
	OracleLink.peer_factory = func() -> Variant: return failing
	LinkSupport.connect_oracle_link()
	# Both queued before one flush: the skipped frame sits ahead of a write that fails.
	# The sink enqueues without flushing, so the order holds.
	assert_bool(EventSink.submit_world_shaped(WORLD_SHAPED_PAYLOAD.duplicate())).is_true()
	var shaped: Dictionary = OracleLink.buffer().pending().back()
	var death := OracleLink.buffer().enqueue(ContractLinkChecks.TYPE_DEATH, DEATH_PAYLOAD)

	failing.failing = true
	OracleLink.poll(TestSupport.LINK_TICK)
	failing.failing = false
	OracleLink.poll(TestSupport.LINK_TICK)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)).is_empty()
	var deaths := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_DEATH)
	assert_array(deaths).has_size(1)
	assert_int(int(deaths[0]["seq"])).is_equal(int(death["seq"]))
	(
		assert_array(OracleLink._capabilities.logged_withheld())
		. override_failure_message("a skip is logged once per seq, not once per flush")
		. is_equal([int(shaped["seq"])])
	)


func test_the_withheld_log_line_names_the_frame_and_what_it_needs() -> void:
	var envelope := {"type": ContractLinkChecks.TYPE_WORLD_SHAPED, "seq": 12, "payload": {}}

	assert_str(OracleLink.withheld_log_line(envelope)).is_equal(
		"link_withheld: type=world_shaped seq=12 needs=world_shaped"
	)


func test_a_reconnect_forgets_what_the_oracle_advertised() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["world_shaped"])
	var shaped := _enqueue_world_shaped()
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)).has_size(1)

	_peer = LinkSupport.reconnect_link(_peer)

	(
		assert_bool(OracleLink._capabilities.permits(ContractLinkChecks.TYPE_WORLD_SHAPED))
		. override_failure_message("a new link session starts with nothing advertised")
		. is_false()
	)
	# The unacked frame replays ahead of the new hello, before the oracle has spoken.
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)).is_empty()
	assert_array(OracleLink._capabilities.logged_withheld()).is_equal([int(shaped["seq"])])


func test_after_a_reconnect_world_shaped_is_written_only_if_the_new_oracle_advertises_it() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["world_shaped"])
	_peer = LinkSupport.reconnect_link(_peer)

	_deliver_oracle_hello([])
	_enqueue_world_shaped()
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)).is_empty()

	_deliver_oracle_hello(["world_shaped"])
	var later := _enqueue_world_shaped()
	OracleLink.poll(TestSupport.LINK_TICK)
	var written := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)
	assert_array(written).has_size(1)
	assert_int(int(written[0]["seq"])).is_equal(int(later["seq"]))


func test_shutdown_forgets_what_the_oracle_advertised() -> void:
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["world_shaped"])

	OracleLink.shutdown()

	assert_bool(OracleLink._capabilities.permits(ContractLinkChecks.TYPE_WORLD_SHAPED)).is_false()


func test_a_real_cast_before_the_oracle_hello_is_withheld_and_the_skip_is_logged() -> void:
	var player := _cast_fixture()
	LinkSupport.connect_oracle_link()
	_log = TestSupport.start_log_capture()

	var shaped := _cast(player)

	_assert_withheld(shaped)
	var line := "link_withheld: type=world_shaped seq=%d needs=world_shaped" % int(shaped["seq"])
	assert_array(_log.matching(line)).has_size(1)


func test_a_real_cast_after_a_hello_without_world_shaped_is_withheld() -> void:
	var player := _cast_fixture()
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["shape_effect"])

	var shaped := _cast(player)

	_assert_withheld(shaped)


func test_a_real_cast_after_a_hello_listing_world_shaped_is_written() -> void:
	var player := _cast_fixture()
	LinkSupport.connect_oracle_link()
	_deliver_oracle_hello(["world_shaped"])

	var shaped := _cast(player)

	var written := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED)
	assert_array(written).has_size(1)
	assert_int(int(written[0]["seq"])).is_equal(int(shaped["seq"]))
	var payload: Dictionary = written[0]["payload"]
	assert_int(int(payload["cell_count"])).is_equal(_arena.floor_overlay.stored_count())
	assert_int(int(payload["cell_count"])).is_greater(0)
	assert_str(payload["epoch"]).is_equal(OracleLink.buffer().epoch())
	assert_str(payload["actor"]).is_equal("player:1")


func test_a_frame_no_capability_gates_is_always_permitted() -> void:
	var capabilities := LinkCapabilities.new()

	assert_bool(capabilities.permits(ContractLinkChecks.TYPE_DEATH)).is_true()
	assert_bool(capabilities.permits(ContractLinkChecks.TYPE_WORLD_SHAPED)).is_false()
	capabilities.note_oracle_hello({"capabilities": ["world_shaped"]})
	assert_bool(capabilities.permits(ContractLinkChecks.TYPE_WORLD_SHAPED)).is_true()
	capabilities.note_oracle_hello({})
	assert_bool(capabilities.permits(ContractLinkChecks.TYPE_WORLD_SHAPED)).is_false()


## Submitted through the sink, the path the game's one emitter (`ShapeCast`,
## RFC 0012 B9, an RFC 0012 proposal) takes to the transmit point, then flushed.
func _enqueue_world_shaped() -> Dictionary:
	assert_bool(EventSink.submit_world_shaped(WORLD_SHAPED_PAYLOAD.duplicate())).is_true()
	var envelope: Dictionary = OracleLink.buffer().pending().back()
	OracleLink.poll(TestSupport.LINK_TICK)
	return envelope


## An arena with one player and no hostile, primed and granted a dodge shape
## before the link connects, so no priming frame is buffered. Out of combat a
## cast needs no roll.
func _cast_fixture() -> PlayerActor:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:1")
	player.global_position = Vector2.ZERO
	TestSupport.prime_dodge_burst(player)
	assert_bool(TestSupport.grant_to(player, [TestSupport.make_shape_effect()])).is_true()
	return player


## One real dodge carrying the shape, then a poll. Returns the `world_shaped`
## envelope the cast buffered.
func _cast(player: PlayerActor) -> Dictionary:
	player.cooldowns.clear()
	player.mana_component.reset()
	var event := player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("success")
	var pending: Array = OracleLink.buffer().pending()
	var envelope := LinkSupport.first_of_type(pending, ContractLinkChecks.TYPE_WORLD_SHAPED)
	assert_dict(envelope).is_not_empty()
	OracleLink.poll(TestSupport.LINK_TICK)
	return envelope


## An oracle hello numbered after what the peer has been sent, read by one poll.
func _deliver_oracle_hello(capabilities: Array) -> void:
	_peer.deliver(LinkSupport.make_hello_frame(_peer.sent.size() + 1, [], {}, capabilities))
	OracleLink.poll(TestSupport.LINK_TICK)


## `shaped` was skipped and logged, a `death` queued behind it is written, and an
## ack covering the death prunes the skipped frame from the buffer.
func _assert_withheld(shaped: Dictionary) -> void:
	OracleLink.poll(TestSupport.LINK_TICK)
	(
		assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_WORLD_SHAPED))
		. override_failure_message("world_shaped must not be written before the oracle reads it")
		. is_empty()
	)
	assert_array(OracleLink._capabilities.logged_withheld()).is_equal([int(shaped["seq"])])
	var death := OracleLink.buffer().enqueue(ContractLinkChecks.TYPE_DEATH, DEATH_PAYLOAD)
	OracleLink.poll(TestSupport.LINK_TICK)
	var deaths := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_DEATH)
	assert_array(deaths).has_size(1)
	assert_int(int(deaths[0]["seq"])).is_equal(int(death["seq"]))
	assert_int(_peer.get_ready_state()).is_equal(WebSocketPeer.STATE_OPEN)

	OracleLink.receive_frame(LinkSupport.make_ack_frame(_peer.sent.size() + 1, int(death["seq"])))

	(
		assert_bool(OracleLink.buffer().has_pending_of_type([ContractLinkChecks.TYPE_WORLD_SHAPED]))
		. is_false()
	)
	assert_array(OracleLink._capabilities.logged_withheld()).is_equal([int(shaped["seq"])])
