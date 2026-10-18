extends GdUnitTestSuite

# The damage type vocabulary on the game side (RFC 0012 S1, D-TYPE): one closed
# set of five, in order, optional and never null on a simple effect and on an
# Event (top level, never ctx). `dark` and `light` are reserved: the contract
# accepts them and nothing here gives them behavior. The validator takes the
# whole enum from the schema, so it has no per-value branch. A suite of its own
# because `test_contract_loader.gd` once sat at the 1000-line lint cap; its fixture
# sweeps now live in `test_contract_skill.gd` and `test_contract_event.gd` and still
# pick up the new fixtures by directory glob. B4 (#700) adds `resist_applied`, the
# resistance a landed typed strike's damage used, here beside the type it needs.

const VALUES := ["heat", "chill", "shock", "dark", "light"]
const RESERVED := ["dark", "light"]
const OUT_OF_SET := "magic"
const SIMPLE := "effect/valid/01_simple_add.json"
const STRIKE := "event/valid/01_strike_hit.json"
const EVENT_FRAME := "link_message/valid/02_event.json"
const COMPOSED := [
	"effect/valid/04_chain.json", "effect/valid/05_convert.json", "effect/valid/06_aura.json"
]
const RESIST_APPLIED := "resist_applied"
const RESIST_IN_RANGE := [-1.0, -0.5, 0.0, 0.5, 1.0]
const RESIST_OUT_OF_RANGE := [-1.5, 1.5]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_vocabulary_is_the_five_in_order() -> void:
	for root: String in [ContractLoader.contract_dir(), ContractLoader.BUNDLED_CONTRACT_DIR]:
		var schema: Dictionary = ContractLoader.read_json("%s/schema/common.json" % root)
		assert_array(schema["$defs"]["damage_type"]["enum"]).is_equal(VALUES)


func test_every_value_is_accepted_on_each_carrier() -> void:
	var dir := ContractLoader.contract_dir()
	for value: String in VALUES:
		var effect: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, SIMPLE])
		var event: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, STRIKE])
		var frame: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, EVENT_FRAME])
		effect["damage_type"] = value
		event["damage_type"] = value
		frame["payload"]["damage_type"] = value
		for case: Array in [["effect", effect], ["event", event], ["link_message", frame]]:
			var errors: Array = ContractLoader.validate(case[0], case[1])
			(
				assert_array(errors)
				. override_failure_message("%s %s: %s" % [case[0], value, errors])
				. is_empty()
			)


## The validator takes the whole enum from the schema, with no per-value
## branch, so a reserved value is accepted like any other; S1 gives it no
## behavior, and nothing here asserts any.
func test_reserved_values_are_accepted() -> void:
	var dir := ContractLoader.contract_dir()
	for value: String in RESERVED:
		var effect: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, SIMPLE])
		var event: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, STRIKE])
		var frame: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, EVENT_FRAME])
		effect["damage_type"] = value
		event["damage_type"] = value
		frame["payload"]["damage_type"] = value
		for case: Array in [["effect", effect], ["event", event], ["link_message", frame]]:
			var errors: Array = ContractLoader.validate(case[0], case[1])
			(
				assert_array(errors)
				. override_failure_message("%s %s: %s" % [case[0], value, errors])
				. is_empty()
			)


func test_untyped_documents_are_still_accepted() -> void:
	var dir := ContractLoader.contract_dir()
	var effect: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, SIMPLE])
	var event: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, STRIKE])
	var frame: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, EVENT_FRAME])
	assert_array(ContractLoader.validate("effect", effect)).is_empty()
	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


func test_a_value_outside_the_five_is_refused_by_name() -> void:
	var dir := ContractLoader.contract_dir()
	var effect: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, SIMPLE])
	var event: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, STRIKE])
	var frame: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, EVENT_FRAME])
	effect["damage_type"] = OUT_OF_SET
	event["damage_type"] = OUT_OF_SET
	frame["payload"]["damage_type"] = OUT_OF_SET
	assert_array(ContractLoader.validate("effect", effect)).is_equal(
		["effect.damage_type: magic is not a legal value"]
	)
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event.damage_type: magic is not a legal value"]
	)
	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.damage_type: magic is not a legal value"]
	)


func test_an_explicit_null_is_refused() -> void:
	var dir := ContractLoader.contract_dir()
	var effect: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, SIMPLE])
	var event: Dictionary = ContractLoader.read_json("%s/fixtures/%s" % [dir, STRIKE])
	effect["damage_type"] = null
	event["damage_type"] = null
	assert_array(ContractLoader.validate("effect", effect)).is_equal(
		["effect.damage_type: <null> is not a legal value"]
	)
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event.damage_type: <null> is not a legal value"]
	)


func test_a_damage_type_inside_ctx_is_refused() -> void:
	var event: Dictionary = ContractLoader.read_json(
		"%s/fixtures/%s" % [ContractLoader.contract_dir(), STRIKE]
	)
	event["ctx"]["damage_type"] = "heat"
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event.ctx: unexpected key damage_type"]
	)


func test_a_chain_convert_or_aura_effect_has_no_such_key() -> void:
	for fixture: String in COMPOSED:
		var effect: Dictionary = ContractLoader.read_json(
			"%s/fixtures/%s" % [ContractLoader.contract_dir(), fixture]
		)
		effect["damage_type"] = "heat"
		(
			assert_array(ContractLoader.validate("effect", effect))
			. override_failure_message(fixture)
			. is_equal(["effect: unexpected key damage_type"])
		)


## RFC 0012 B4: `resist_applied`, the resistance that scaled a landed typed
## strike's HP damage. Optional and never null, a number in the resistance range,
## top level and never ctx, and only beside a `damage_type` (the schema's
## `dependentRequired`, written out by hand here).
func test_a_resist_applied_in_range_is_accepted_on_an_event_and_a_frame() -> void:
	for value: float in RESIST_IN_RANGE:
		var event := _typed_strike()
		var frame: Dictionary = ContractLoader.read_json(
			"%s/fixtures/%s" % [ContractLoader.contract_dir(), EVENT_FRAME]
		)
		event[RESIST_APPLIED] = value
		frame["payload"]["damage_type"] = "heat"
		frame["payload"][RESIST_APPLIED] = value
		for case: Array in [["event", event], ["link_message", frame]]:
			var errors: Array = ContractLoader.validate(case[0], case[1])
			(
				assert_array(errors)
				. override_failure_message("%s %s: %s" % [case[0], value, errors])
				. is_empty()
			)


func test_a_resist_applied_outside_the_range_is_refused() -> void:
	for value: float in RESIST_OUT_OF_RANGE:
		var event := _typed_strike()
		event[RESIST_APPLIED] = value
		assert_array(ContractLoader.validate("event", event)).is_equal(
			["event.resist_applied: outside [-1.0, 1.0]"]
		)


func test_an_explicit_null_resist_applied_is_refused() -> void:
	var event := _typed_strike()
	event[RESIST_APPLIED] = null
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event.resist_applied: expected a number"]
	)


func test_a_resist_applied_without_a_damage_type_is_refused() -> void:
	var event: Dictionary = ContractLoader.read_json(
		"%s/fixtures/%s" % [ContractLoader.contract_dir(), STRIKE]
	)
	var frame: Dictionary = ContractLoader.read_json(
		"%s/fixtures/%s" % [ContractLoader.contract_dir(), EVENT_FRAME]
	)
	event[RESIST_APPLIED] = 0.5
	frame["payload"].erase("damage_type")
	frame["payload"][RESIST_APPLIED] = 0.5
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event: resist_applied needs the damage_type it resisted"]
	)
	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload: resist_applied needs the damage_type it resisted"]
	)


func test_a_resist_applied_inside_ctx_is_refused() -> void:
	var event := _typed_strike()
	event["ctx"][RESIST_APPLIED] = 0.5
	assert_array(ContractLoader.validate("event", event)).is_equal(
		["event.ctx: unexpected key resist_applied"]
	)


func _typed_strike() -> Dictionary:
	var event: Dictionary = ContractLoader.read_json(
		"%s/fixtures/%s" % [ContractLoader.contract_dir(), STRIKE]
	)
	event["damage_type"] = "heat"
	return event
