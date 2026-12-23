extends GdUnitTestSuite

# The shape effect, a floor's ambient and resilience, and the `world_shaped`
# link frame on the game side (RFC 0012 proposal, S4). A shape rides a verb and
# writes typed cells: a radius of 1 to 12 tiles, an intensity of 1 to 100 on
# the world scale and a `duration_ticks` of 700 to 14000, with no `when`. A
# floor may carry an `ambient` (a type and an intensity) and a `resilience`
# (0 to 100), and its `pool_on_defeat` defeat shares (RFC 0015 S2), each
# optional and never null. `world_shaped` reports the cells one
# shape wrote, game to oracle only. The fixture-directory sweeps in the
# effect, floor and link_message suites already pick the new fixtures up by
# glob; this suite pins why each invalid fixture is refused and that the
# game's constants are the schema's. A suite of its own, following
# `test_contract_offer_status.gd`.

const VALUES := ["heat", "chill", "shock", "dark", "light"]
const SHAPE := "13_shape_at_lower_bounds.json"
const FLOOR_BOTH := "11_ambient_and_resilience.json"
const FRAME := "62_world_shaped.json"
const DEFEAT_FIXTURES := [
	"16_pool_on_defeat.json",
	"17_pool_on_defeat_at_bounds.json",
]
const SHAPE_FIXTURES := [
	"13_shape_at_lower_bounds.json",
	"14_shape_at_upper_bounds.json",
	"15_shape_shock.json",
	"16_shape_dark_reserved.json",
	"17_shape_light_reserved.json",
]
const FLOOR_FIXTURES := [
	"11_ambient_and_resilience.json",
	"12_ambient_only.json",
	"13_resilience_only.json",
	"14_ambient_and_resilience_at_upper_bounds.json",
]
const FRAME_FIXTURES := [
	"62_world_shaped.json",
	"63_world_shaped_without_epoch.json",
	"64_world_shaped_cell_count_zero.json",
]
const RADIUS_MESSAGE := "effect.radius: shape_radius_outside_range (1..12)"
const INTENSITY_MESSAGE := "effect.intensity: shape_intensity_outside_scale (1..100)"
const DURATION_MESSAGE := "effect.duration_ticks: shape_duration_outside_range (700..14000)"
const AMBIENT_MESSAGE := "floor.ambient.intensity: ambient_intensity_outside_scale (1..100)"
const RESILIENCE_MESSAGE := "floor.resilience: resilience_outside_scale (0..100)"
const DEFEAT_MESSAGE_BODY := "floor.pool_on_defeat.body: defeat_share_outside_range (0..1)"
const DEFEAT_MESSAGE_MANA := "floor.pool_on_defeat.mana: defeat_share_outside_range (0..1)"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_every_valid_fixture_is_accepted() -> void:
	for file_name: String in SHAPE_FIXTURES:
		_assert_accepted("effect", _doc("effect", "valid", file_name), file_name)
	for file_name: String in FLOOR_FIXTURES + DEFEAT_FIXTURES:
		_assert_accepted("floor", _doc("floor", "valid", file_name), file_name)
	ContractFixtures.assert_named_fixtures(self, "valid", FRAME_FIXTURES, true)


func test_a_shape_bound_broken_names_its_own_code() -> void:
	for case: Array in [
		["09_shape_radius_above_clamp.json", RADIUS_MESSAGE],
		["10_shape_radius_below_clamp.json", RADIUS_MESSAGE],
		["11_shape_intensity_above_scale.json", INTENSITY_MESSAGE],
		["12_shape_intensity_zero.json", INTENSITY_MESSAGE],
		["13_shape_duration_above_clamp.json", DURATION_MESSAGE],
		["14_shape_duration_below_clamp.json", DURATION_MESSAGE],
	]:
		ContractFixtures.assert_refused(self, "effect", case[0], [case[1]])


func test_a_malformed_shape_is_refused_naming_the_key() -> void:
	ContractFixtures.assert_refused(
		self,
		"effect",
		"15_shape_unknown_damage_type.json",
		["effect.damage_type: magic is not a legal value"]
	)
	ContractFixtures.assert_refused(
		self,
		"effect",
		"16_shape_damage_type_null.json",
		["effect.damage_type: <null> is not a legal value"]
	)
	ContractFixtures.assert_refused(
		self, "effect", "17_shape_missing_verb.json", ["effect: missing required key verb"]
	)
	ContractFixtures.assert_refused(
		self, "effect", "18_shape_extra_key.json", ["effect: unexpected key when"]
	)
	ContractFixtures.assert_refused(
		self, "effect", "20_shape_radius_fractional.json", ["effect.radius: expected an integer"]
	)


## An aura carrying the shape keys is judged as an aura: it lacks the aura's own
## keys and every shape key is unexpected, and no shape code is raised.
func test_an_aura_carrying_shape_keys_is_not_a_shape() -> void:
	var errors := ContractLoader.validate(
		"effect", _doc("effect", "invalid", "19_shape_form_mismatch.json")
	)
	(
		assert_array(errors)
		. contains(
			[
				"effect: missing required key disposition_delta",
				"effect: missing required key when",
				"effect: unexpected key verb",
				"effect: unexpected key duration_ticks",
			]
		)
	)
	for message: String in errors:
		assert_str(message).not_contains("shape_")


func test_a_shape_at_either_end_of_each_range_is_accepted_and_one_past_is_refused() -> void:
	for case: Array in [
		[
			"radius",
			ContractLoader.SHAPE_RADIUS_MIN,
			ContractLoader.SHAPE_RADIUS_MAX,
			RADIUS_MESSAGE
		],
		[
			"intensity",
			ContractFloorChecks.WORLD_INTENSITY_MIN,
			ContractFloorChecks.WORLD_SCALE_MAX,
			INTENSITY_MESSAGE
		],
		[
			"duration_ticks",
			ContractLoader.SHAPE_DURATION_TICKS_MIN,
			ContractLoader.SHAPE_DURATION_TICKS_MAX,
			DURATION_MESSAGE
		],
	]:
		for edge: int in [case[1], case[2]]:
			_assert_accepted("effect", _shape_with(case[0], edge), "%s %d" % [case[0], edge])
		for past: int in [case[1] - 1, case[2] + 1]:
			assert_array(ContractLoader.validate("effect", _shape_with(case[0], past))).is_equal(
				[case[3]]
			)


func test_a_floor_block_off_its_scale_names_its_own_code() -> void:
	ContractFixtures.assert_refused(
		self, "floor", "33_ambient_intensity_above_scale.json", [AMBIENT_MESSAGE]
	)
	ContractFixtures.assert_refused(
		self, "floor", "34_ambient_intensity_zero.json", [AMBIENT_MESSAGE]
	)
	ContractFixtures.assert_refused(
		self, "floor", "35_resilience_above_scale.json", [RESILIENCE_MESSAGE]
	)
	ContractFixtures.assert_refused(
		self, "floor", "36_resilience_negative.json", [RESILIENCE_MESSAGE]
	)


func test_a_malformed_floor_block_is_refused_naming_the_key() -> void:
	ContractFixtures.assert_refused(
		self, "floor", "28_ambient_null.json", ["floor.ambient: expected an object"]
	)
	ContractFixtures.assert_refused(
		self, "floor", "29_resilience_null.json", ["floor.resilience: expected an integer"]
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"30_ambient_missing_intensity.json",
		["floor.ambient: missing required key intensity"]
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"31_ambient_missing_damage_type.json",
		["floor.ambient: missing required key damage_type"]
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"32_ambient_unknown_damage_type.json",
		["floor.ambient.damage_type: magic is not a legal value"]
	)
	(
		ContractFixtures
		. assert_refused(
			self,
			"floor",
			"37_ambient_empty_object.json",
			[
				"floor.ambient: missing required key damage_type",
				"floor.ambient: missing required key intensity",
			]
		)
	)
	ContractFixtures.assert_refused(
		self, "floor", "38_ambient_unknown_key.json", ["floor.ambient: unexpected key radius"]
	)
	ContractFixtures.assert_refused(
		self, "floor", "39_resilience_not_whole.json", ["floor.resilience: expected an integer"]
	)


func test_a_floor_block_at_either_end_of_its_scale_is_accepted_and_one_past_is_refused() -> void:
	var low := ContractFloorChecks.WORLD_INTENSITY_MIN
	var high := ContractFloorChecks.WORLD_SCALE_MAX
	for intensity: int in [low, high]:
		_assert_accepted(
			"floor",
			ContractFixtures.floor_with(self, "ambient", _ambient("shock", intensity)),
			"ambient"
		)
	for intensity: int in [low - 1, high + 1]:
		(
			assert_array(
				ContractLoader.validate(
					"floor",
					ContractFixtures.floor_with(self, "ambient", _ambient("shock", intensity))
				)
			)
			. is_equal([AMBIENT_MESSAGE])
		)
	for resilience: int in [ContractFloorChecks.WORLD_SCALE_MIN, high]:
		_assert_accepted(
			"floor", ContractFixtures.floor_with(self, "resilience", resilience), "resilience"
		)
	for resilience: int in [ContractFloorChecks.WORLD_SCALE_MIN - 1, high + 1]:
		(
			assert_array(
				ContractLoader.validate(
					"floor", ContractFixtures.floor_with(self, "resilience", resilience)
				)
			)
			. is_equal([RESILIENCE_MESSAGE])
		)


func test_an_invalid_world_shaped_frame_is_refused_naming_the_key() -> void:
	for case: Array in [
		[
			"90_world_shaped_unknown_damage_type.json",
			["link_message.payload.damage_type: magic is not a legal value"]
		],
		[
			"91_world_shaped_cell_count_negative.json",
			["link_message.payload.cell_count: below 0.0"]
		],
		[
			"92_world_shaped_cell_count_fractional.json",
			["link_message.payload.cell_count: expected an integer"]
		],
		[
			"93_world_shaped_actor_missing.json",
			["link_message.payload: missing required key actor"]
		],
		["94_world_shaped_unknown_key.json", ["link_message.payload: unexpected key verb"]],
		[
			"95_world_shaped_epoch_null.json",
			["link_message.payload.epoch: expected a non-empty string"]
		],
		[
			"96_world_shaped_damage_type_null.json",
			["link_message.payload.damage_type: <null> is not a legal value"]
		],
		[
			"97_world_shaped_t_ms_instead_of_t_ticks.json",
			[
				"link_message.payload: missing required key t_ticks",
				"link_message.payload: unexpected key t_ms",
			]
		],
	]:
		ContractFixtures.assert_refused(self, "link_message", case[0], case[1])


## The bare doc type validates the payload alone, so a later `submit_*` can judge
## the frame at the sink the way `death` and `returned` are.
func test_world_shaped_is_a_doc_type_of_its_own() -> void:
	var frame := _doc("link_message", "valid", FRAME)
	assert_str(ContractLinkChecks.TYPE_WORLD_SHAPED).is_equal("world_shaped")
	(
		assert_array(
			ContractLoader.validate(ContractLinkChecks.TYPE_WORLD_SHAPED, frame["payload"])
		)
		. is_empty()
	)
	var negative: Dictionary = frame["payload"].duplicate()
	negative["cell_count"] = -1
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_WORLD_SHAPED, negative)).is_equal(
		["world_shaped.cell_count: below 0.0"]
	)


func test_cell_count_has_no_maximum() -> void:
	var frame := _doc("link_message", "valid", FRAME)
	frame["payload"]["cell_count"] = 1000000
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


func test_every_damage_type_is_accepted_on_each_carrier() -> void:
	for value: String in VALUES:
		var shape := _doc("effect", "valid", SHAPE)
		shape["damage_type"] = value
		_assert_accepted("effect", shape, "shape %s" % value)
		_assert_accepted(
			"floor",
			ContractFixtures.floor_with(self, "ambient", _ambient(value, 40)),
			"ambient %s" % value
		)
		var frame := _doc("link_message", "valid", FRAME)
		frame["payload"]["damage_type"] = value
		_assert_accepted("link_message", frame, "world_shaped %s" % value)


func test_shape_is_an_effect_form() -> void:
	assert_array(ContractLoader.effect_forms()).contains(["shape"])


## The bounds live in three places; this ties the game's copy to the schema's.
func test_the_game_constants_are_the_schema_bounds() -> void:
	var dir := ContractLoader.contract_dir()
	var effect: Dictionary = ContractLoader.read_json("%s/schema/effect.json" % dir)
	var common: Dictionary = ContractLoader.read_json("%s/schema/common.json" % dir)
	var radius: Dictionary = effect["$defs"]["shape_radius_tiles"]
	var duration: Dictionary = effect["$defs"]["shape_duration_ticks"]
	var scale: Dictionary = common["$defs"]["world_scale"]
	assert_int(int(radius["minimum"])).is_equal(ContractLoader.SHAPE_RADIUS_MIN)
	assert_int(int(radius["maximum"])).is_equal(ContractLoader.SHAPE_RADIUS_MAX)
	assert_int(int(duration["minimum"])).is_equal(ContractLoader.SHAPE_DURATION_TICKS_MIN)
	assert_int(int(duration["maximum"])).is_equal(ContractLoader.SHAPE_DURATION_TICKS_MAX)
	assert_int(int(scale["minimum"])).is_equal(ContractFloorChecks.WORLD_SCALE_MIN)
	assert_int(int(scale["maximum"])).is_equal(ContractFloorChecks.WORLD_SCALE_MAX)
	assert_int(int(common["$defs"]["world_intensity"]["allOf"][1]["minimum"])).is_equal(
		ContractFloorChecks.WORLD_INTENSITY_MIN
	)


func test_a_defeat_share_off_its_range_names_its_own_code() -> void:
	ContractFixtures.assert_refused(
		self, "floor", "44_pool_on_defeat_body_above_one.json", [DEFEAT_MESSAGE_BODY]
	)
	ContractFixtures.assert_refused(
		self, "floor", "45_pool_on_defeat_mana_below_zero.json", [DEFEAT_MESSAGE_MANA]
	)


func test_a_malformed_pool_on_defeat_is_refused_naming_the_key() -> void:
	ContractFixtures.assert_refused(
		self,
		"floor",
		"46_pool_on_defeat_unknown_key.json",
		["floor.pool_on_defeat: unexpected key spirit"]
	)
	ContractFixtures.assert_refused(
		self, "floor", "47_pool_on_defeat_null.json", ["floor.pool_on_defeat: expected an object"]
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"48_pool_on_defeat_null_share.json",
		["floor.pool_on_defeat.mana: expected a number"]
	)
	(
		ContractFixtures
		. assert_refused(
			self,
			"floor",
			"49_pool_on_defeat_empty_object.json",
			[
				"floor.pool_on_defeat: missing required key body",
				"floor.pool_on_defeat: missing required key mana",
			]
		)
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"50_pool_on_defeat_string_share.json",
		["floor.pool_on_defeat.body: expected a number"]
	)
	ContractFixtures.assert_refused(
		self,
		"floor",
		"51_pool_on_defeat_boolean_share.json",
		["floor.pool_on_defeat.body: expected a number"]
	)


func test_a_defeat_share_at_either_end_is_accepted_and_one_past_is_refused() -> void:
	var field := ContractFloorChecks.POOL_ON_DEFEAT_FIELD
	for share: Variant in [0, 1, 0.5]:
		_assert_accepted(
			"floor",
			ContractFixtures.floor_with(self, field, _shares(share, share)),
			"share %s" % str(share)
		)
	for share: Variant in [-0.01, 1.01]:
		(
			assert_array(
				ContractLoader.validate(
					"floor", ContractFixtures.floor_with(self, field, _shares(share, 0.5))
				)
			)
			. is_equal([DEFEAT_MESSAGE_BODY])
		)
		(
			assert_array(
				ContractLoader.validate(
					"floor", ContractFixtures.floor_with(self, field, _shares(0.5, share))
				)
			)
			. is_equal([DEFEAT_MESSAGE_MANA])
		)


func test_the_game_defeat_bounds_are_the_schema_bounds() -> void:
	var floor_schema: Dictionary = ContractLoader.read_json(
		"%s/schema/floor.json" % ContractLoader.contract_dir()
	)
	var shares: Dictionary = floor_schema["$defs"]["pool_on_defeat"]["properties"]
	assert_float(float(shares["body"]["minimum"])).is_equal(ContractFloorChecks.DEFEAT_SHARE_MIN)
	assert_float(float(shares["body"]["maximum"])).is_equal(ContractFloorChecks.DEFEAT_SHARE_MAX)
	assert_float(float(shares["mana"]["minimum"])).is_equal(ContractFloorChecks.DEFEAT_SHARE_MIN)
	assert_float(float(shares["mana"]["maximum"])).is_equal(ContractFloorChecks.DEFEAT_SHARE_MAX)


func _shares(body: Variant, mana: Variant) -> Dictionary:
	return {"body": body, "mana": mana}


func _assert_accepted(doc_type: String, doc: Dictionary, label: String) -> void:
	var errors := ContractLoader.validate(doc_type, doc)
	assert_array(errors).override_failure_message("%s: %s" % [label, errors]).is_empty()


func _doc(doc_type: String, kind: String, file_name: String) -> Dictionary:
	return ContractFixtures.load_doc(self, ContractFixtures.fixture_path(doc_type, kind, file_name))


func _shape_with(key: String, value: int) -> Dictionary:
	var shape := _doc("effect", "valid", "15_shape_shock.json")
	shape[key] = value
	return shape


func _ambient(damage_type: String, intensity: int) -> Dictionary:
	return {"damage_type": damage_type, "intensity": intensity}
