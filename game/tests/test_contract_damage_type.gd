extends GdUnitTestSuite

# The damage type vocabulary on the game side (RFC 0012 S1, D-TYPE): one closed
# set of five, in order, optional and never null on a simple effect and on an
# Event (top level, never ctx). `dark` and `light` are reserved: the contract
# accepts them and nothing here gives them behavior. The validator takes the
# whole enum from the schema, so it has no per-value branch. A suite of its own
# because `test_contract_loader.gd` once sat at the 1000-line lint cap; its fixture
# sweeps now live in `test_contract_skill.gd` and `test_contract_event.gd` and still
# pick up the new fixtures by directory glob.

const VALUES := ["heat", "chill", "shock", "dark", "light"]
const RESERVED := ["dark", "light"]
const OUT_OF_SET := "magic"
const SIMPLE := "effect/valid/01_simple_add.json"
const STRIKE := "event/valid/01_strike_hit.json"
const EVENT_FRAME := "link_message/valid/02_event.json"
const COMPOSED := [
	"effect/valid/04_chain.json", "effect/valid/05_convert.json", "effect/valid/06_aura.json"
]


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
