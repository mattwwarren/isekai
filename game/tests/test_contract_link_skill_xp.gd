extends GdUnitTestSuite

## A body's skill XP toward its next offer on a `refresh` (`skill_xp`, RFC 0017
## A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md) on the game's side of the
## contract. It is oracle to game and is accepted here, read by nothing yet (B1,
## #1066), and this build does not list the `skill_xp` capability, so an oracle
## never sends it the field. The shape is held to the schema, and each invalid
## fixture's refusal is pinned to one message.
## The game never ships `link_message.json`, so the schema is read from the repo.

const VALID_FRAMES := [
	"191_refresh_with_skill_xp.json",
	"192_refresh_skill_xp_earned_over_required.json",
	"193_refresh_with_slots_and_skill_xp.json",
]
const INVALID_FRAMES := [
	"191_refresh_skill_xp_earned_negative.json",
	"192_refresh_skill_xp_required_zero.json",
	"193_refresh_skill_xp_missing_required.json",
	"194_refresh_skill_xp_unknown_key.json",
	"195_refresh_skill_xp_null.json",
	"196_refresh_skill_xp_without_actor.json",
	"197_refresh_skill_xp_fractional_earned.json",
]

var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _schema() -> Dictionary:
	return ContractLoader.read_json("%s/schema/link_message.json" % ContractLoader.contract_dir())


func _def(name: String) -> Dictionary:
	return _schema()["$defs"][name]


func test_the_valid_skill_xp_frames_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", VALID_FRAMES, true)


func test_the_invalid_skill_xp_frames_are_refused() -> void:
	ContractFixtures.assert_named_fixtures(self, "invalid", INVALID_FRAMES, false)


func test_the_skill_xp_keys_and_bounds_match_the_schema() -> void:
	var definition := _def(ContractSkillXpChecks.SKILL_XP_FIELD)
	assert_array(definition["required"]).is_equal(ContractSkillXpChecks.SKILL_XP_KEYS)
	var properties: Dictionary = definition["properties"]
	assert_array(properties.keys()).contains_exactly_in_any_order(
		ContractSkillXpChecks.SKILL_XP_KEYS
	)
	assert_str(str(properties["earned"]["type"])).is_equal("integer")
	assert_int(int(properties["earned"]["minimum"])).is_equal(0)
	assert_bool(properties["earned"].has("maximum")).is_false()
	assert_str(str(properties["required"]["type"])).is_equal("integer")
	assert_int(int(properties["required"]["minimum"])).is_equal(1)
	assert_bool(definition["additionalProperties"]).is_false()


func test_the_refresh_names_skill_xp_as_growth_needing_an_actor() -> void:
	var refresh := _def("refresh")
	assert_dict(refresh["properties"][ContractSkillXpChecks.SKILL_XP_FIELD]).is_equal(
		{"$ref": "#/$defs/skill_xp"}
	)
	assert_array(refresh["dependentRequired"][ContractSkillXpChecks.SKILL_XP_FIELD]).is_equal(
		["actor"]
	)


func test_the_skill_xp_messages_are_exact() -> void:
	var cases := {
		"191_refresh_skill_xp_earned_negative.json":
		["link_message.payload.skill_xp.earned: below 0.0"],
		"192_refresh_skill_xp_required_zero.json":
		["link_message.payload.skill_xp.required: below 1.0"],
		"193_refresh_skill_xp_missing_required.json":
		["link_message.payload.skill_xp: missing required key required"],
		"194_refresh_skill_xp_unknown_key.json":
		["link_message.payload.skill_xp: unexpected key ordinal"],
		"195_refresh_skill_xp_null.json": ["link_message.payload.skill_xp: expected an object"],
		"196_refresh_skill_xp_without_actor.json":
		["link_message.payload: skill_xp needs the actor it grew on"],
		"197_refresh_skill_xp_fractional_earned.json":
		["link_message.payload.skill_xp.earned: expected an integer"],
	}
	for name: String in cases:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", name)
		assert_array(ContractLoader.validate("link_message", frame)).is_equal(cases[name])


func test_earned_may_exceed_required() -> void:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "192_refresh_skill_xp_earned_over_required.json"
	)
	var skill_xp: Dictionary = frame["payload"][ContractSkillXpChecks.SKILL_XP_FIELD]
	assert_int(int(skill_xp["earned"])).is_greater(int(skill_xp["required"]))
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()
