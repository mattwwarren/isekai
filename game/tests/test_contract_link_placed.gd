extends GdUnitTestSuite

## The placed attribute layer and the `placement` frame (RFC 0017 S3, D-PLACED)
## on the game's side of the contract. `refresh.placed` is oracle to game and is
## accepted here and read by `OracleLink` (B2). `placement` is game to oracle and
## is refused as a direction the oracle does not send; `ContractLoader.validate`
## has its own `placement` document type, which `OracleLink.send_placement`
## checks before it enqueues. The ceiling of 20 is an E1 placeholder (#989), held to the schema.
## The game never ships `link_message.json`, so the schema is read from the repo.

const VALID_FRAMES := [
	"170_placement.json",
	"171_placement_at_ceiling.json",
	"172_refresh_with_placed.json",
	"173_refresh_with_attributes_and_placed.json",
	"174_refresh_placed_at_bounds.json",
	"195_placement_with_epoch.json",
]
const INVALID_FRAMES := [
	"175_placement_over_ceiling.json",
	"176_placement_unknown_attribute.json",
	"177_placement_points_zero.json",
	"178_placement_points_fractional.json",
	"179_placement_level_up_ordinal_zero.json",
	"180_placement_actor_missing.json",
	"181_placement_points_missing.json",
	"182_placement_unknown_key.json",
	"183_refresh_placed_over_ceiling.json",
	"184_refresh_placed_missing_attribute.json",
	"185_refresh_placed_unknown_attribute.json",
	"186_refresh_placed_null.json",
	"187_refresh_placed_without_actor.json",
	"188_refresh_placed_negative.json",
	"189_refresh_placed_fractional.json",
	"199_placement_epoch_null.json",
	"200_placement_epoch_empty_string.json",
]

## The placement fixtures, by file name: the bare numbers collide with other fixtures.
const PLACEMENT_VALID := [
	"170_placement.json", "171_placement_at_ceiling.json", "195_placement_with_epoch.json"
]
const PLACEMENT_INVALID := [
	"175_placement_over_ceiling.json",
	"176_placement_unknown_attribute.json",
	"177_placement_points_zero.json",
	"178_placement_points_fractional.json",
	"179_placement_level_up_ordinal_zero.json",
	"180_placement_actor_missing.json",
	"181_placement_points_missing.json",
	"182_placement_unknown_key.json",
	"199_placement_epoch_null.json",
	"200_placement_epoch_empty_string.json",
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


func test_the_valid_placed_frames_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", VALID_FRAMES, true)


func test_the_invalid_placed_frames_are_refused() -> void:
	ContractFixtures.assert_named_fixtures(self, "invalid", INVALID_FRAMES, false)


func test_the_ceiling_matches_the_schema_in_both_places() -> void:
	assert_int(ContractAttributeChecks.PLACED_CEILING).is_equal(20)
	assert_int(int(_def("placed_points")["maximum"])).is_equal(
		ContractAttributeChecks.PLACED_CEILING
	)
	var points: Dictionary = _def("placement")["properties"]["points"]
	assert_int(int(points["maximum"])).is_equal(ContractAttributeChecks.PLACED_CEILING)


func test_the_placement_keys_match_the_schema() -> void:
	var definition := _def("placement")
	assert_array(definition["required"]).is_equal(ContractAttributeChecks.PLACEMENT_KEYS)
	assert_array((definition["properties"] as Dictionary).keys()).contains_exactly_in_any_order(
		ContractAttributeChecks.PLACEMENT_KEYS + ContractAttributeChecks.PLACEMENT_OPTIONAL_KEYS
	)


func test_the_attribute_keys_match_the_schema_enum() -> void:
	assert_array(_def("placement_attribute")["enum"]).is_equal(ActorAttributes.ATTRIBUTE_KEYS)


func test_placement_is_a_link_type_after_grant_report() -> void:
	var types: Array = _schema()["properties"]["type"]["enum"]
	assert_str(str(types.back())).is_equal(ContractLinkChecks.TYPE_PLACEMENT)
	assert_str(ContractLinkChecks.TYPE_PLACEMENT).is_equal("placement")


func test_points_zero_and_points_past_the_ceiling_share_one_message() -> void:
	var low := ContractFixtures.link_message_fixture(
		self, "invalid", "177_placement_points_zero.json"
	)
	var high := ContractFixtures.link_message_fixture(
		self, "invalid", "175_placement_over_ceiling.json"
	)
	assert_array(ContractLoader.validate("link_message", low)).is_equal(
		["link_message.payload.points: placement_points_outside_range"]
	)
	assert_array(ContractLoader.validate("link_message", high)).is_equal(
		["link_message.payload.points: placement_points_outside_range"]
	)


func test_the_placement_messages_are_exact() -> void:
	var cases := {
		"178_placement_points_fractional.json":
		["link_message.payload.points: expected an integer"],
		"176_placement_unknown_attribute.json":
		["link_message.payload.attribute: luck is not a legal value"],
		"179_placement_level_up_ordinal_zero.json":
		["link_message.payload.level_up_ordinal: below 1.0"],
		"180_placement_actor_missing.json": ["link_message.payload: missing required key actor"],
		"182_placement_unknown_key.json": ["link_message.payload: unexpected key body"],
		"199_placement_epoch_null.json":
		["link_message.payload.epoch: expected a non-empty string"],
		"200_placement_epoch_empty_string.json":
		["link_message.payload.epoch: expected a non-empty string"],
	}
	for name: String in cases:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", name)
		assert_array(ContractLoader.validate("link_message", frame)).is_equal(cases[name])


func test_the_placed_messages_are_exact() -> void:
	var cases := {
		"183_refresh_placed_over_ceiling.json":
		["link_message.payload.placed.dex: placed_outside_range"],
		"189_refresh_placed_fractional.json":
		["link_message.payload.placed.con: expected an integer"],
		"187_refresh_placed_without_actor.json":
		["link_message.payload: placed needs the actor it grew on"],
	}
	for name: String in cases:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", name)
		assert_array(ContractLoader.validate("link_message", frame)).is_equal(cases[name])


func test_the_two_range_tokens_are_message_text_not_wire_codes() -> void:
	var text := FileAccess.get_file_as_string(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	assert_bool(text.contains(ContractAttributeChecks.PLACEMENT_POINTS_OUTSIDE_RANGE)).is_false()
	assert_bool(text.contains(ContractAttributeChecks.PLACED_OUTSIDE_RANGE)).is_false()


func test_a_placement_is_refused_by_the_direction_guard() -> void:
	LinkSupport.connect_oracle_link()
	var frame := ContractFixtures.link_message_fixture(self, "valid", "170_placement.json")

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: the oracle does not send placements")
	)


func test_a_refresh_carrying_placed_is_accepted_and_requests_the_floor() -> void:
	LinkSupport.connect_oracle_link()
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "172_refresh_with_placed.json"
	)

	OracleLink.receive_frame(frame)

	assert_array(floors).is_equal([3])


func test_the_placement_document_type_accepts_each_valid_payload() -> void:
	for name: String in PLACEMENT_VALID:
		var frame := ContractFixtures.link_message_fixture(self, "valid", name)
		assert_array(ContractLoader.validate("placement", frame["payload"])).is_empty()


func test_the_placement_document_type_refuses_each_invalid_payload() -> void:
	for name: String in PLACEMENT_INVALID:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", name)
		var errors := ContractLoader.validate("placement", frame["payload"])
		assert_bool(errors.is_empty()).is_false()
		for message: String in errors:
			assert_bool(message.contains("unknown document type")).is_false()
