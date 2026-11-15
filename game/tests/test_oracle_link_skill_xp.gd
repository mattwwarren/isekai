extends GdUnitTestSuite

## A refresh's `skill_xp` reaches `OracleLink.skill_xp_received` (RFC 0017 A2,
## read by B1, #1066): once per frame that carries it, never for one that does
## not, and never for a frame the contract refuses. Driven through
## `OracleLink.receive_frame` against a stub socket: no test opens a real one or
## reaches a model (D-LLM).

var _peer: LinkSupport.StubPeer
var _seen: Array = []
var _slots_seen: Array = []
var _on_skill_xp: Callable
var _on_slots: Callable


func before_test() -> void:
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()
	_seen = []
	_slots_seen = []
	_on_skill_xp = func(actor_id: String, skill_xp: Dictionary) -> void:
		_seen.append({"actor": actor_id, "skill_xp": skill_xp})
	_on_slots = func(actor_id: String, _slots: Dictionary) -> void: _slots_seen.append(actor_id)
	OracleLink.skill_xp_received.connect(_on_skill_xp)
	OracleLink.slots_received.connect(_on_slots)


func after_test() -> void:
	OracleLink.skill_xp_received.disconnect(_on_skill_xp)
	OracleLink.slots_received.disconnect(_on_slots)
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


func test_a_refresh_carrying_skill_xp_emits_it_once_with_its_actor() -> void:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "191_refresh_with_skill_xp.json"
	)

	OracleLink.receive_frame(frame)

	assert_array(_seen).has_size(1)
	assert_str(_seen[0]["actor"]).is_equal("player:1")
	# A JSON number reads back as a float; the gate takes `int()` of it.
	assert_int(int(_seen[0]["skill_xp"]["earned"])).is_equal(3)
	assert_int(int(_seen[0]["skill_xp"]["required"])).is_equal(5)


func test_earned_over_required_is_delivered_as_it_stands() -> void:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "192_refresh_skill_xp_earned_over_required.json"
	)
	var expected: Dictionary = frame["payload"]["skill_xp"]

	OracleLink.receive_frame(frame)

	assert_array(_seen).has_size(1)
	assert_dict(_seen[0]["skill_xp"]).is_equal(expected)
	assert_int(int(expected["earned"])).is_greater_equal(int(expected["required"]))


func test_a_refresh_without_skill_xp_emits_nothing() -> void:
	var frame := {"type": "refresh", "seq": 1, "payload": {"floor": 3, "actor": "player:1"}}
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()

	OracleLink.receive_frame(frame)

	assert_array(_seen).is_empty()


func test_slots_and_skill_xp_on_one_frame_both_emit() -> void:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "193_refresh_with_slots_and_skill_xp.json"
	)

	OracleLink.receive_frame(frame)

	assert_array(_slots_seen).is_equal(["player:1"])
	assert_array(_seen).has_size(1)
	assert_int(int(_seen[0]["skill_xp"]["earned"])).is_equal(0)
	assert_int(int(_seen[0]["skill_xp"]["required"])).is_equal(5)


func test_the_frame_builder_matches_the_golden_shape() -> void:
	var golden := ContractFixtures.link_message_fixture(
		self, "valid", "191_refresh_with_skill_xp.json"
	)
	var built := LinkSupport.make_skill_xp_refresh_frame(
		191, 3, "player:1", {"earned": 3, "required": 5}
	)

	# Through JSON, as on the wire, where a whole number reads back as a float.
	assert_dict(JSON.parse_string(JSON.stringify(built))).is_equal(golden)
	assert_array(ContractLoader.validate("link_message", built)).is_empty()
	var anonymous := LinkSupport.make_skill_xp_refresh_frame(1, 3, "", {"earned": 1, "required": 2})
	assert_dict(anonymous["payload"]).not_contains_keys("actor")


func test_the_invalid_frames_emit_nothing() -> void:
	for name in [
		"191_refresh_skill_xp_earned_negative.json", "196_refresh_skill_xp_without_actor.json"
	]:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", name)
		var errors: Array = ContractLoader.validate("link_message", frame)
		assert_array(errors).is_not_empty()
		await (
			assert_error(func() -> void: OracleLink.receive_frame(frame))
			. is_push_error("link: frame rejected: %s" % str(errors))
		)

	assert_array(_seen).is_empty()
