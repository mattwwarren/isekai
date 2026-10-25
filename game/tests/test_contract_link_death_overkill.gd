extends GdUnitTestSuite

# `death.overkill`, `death.verb` and `death.damage_type` (RFC 0013 S1,
# D-OVERKILL): the killing blow's damage over the HP the body had before it,
# never below 1.0, its verb and, for a typed kill, its type. The schema and,
# since B2 (#799) made the emitter send them, the game's validator both require
# `overkill` and `verb`, so a bare four-key death is refused here.
# The directory sweep in `test_contract_link_message.gd` holds the verdicts;
# this suite names the new fixtures and the exact refusal each case draws.

## The four keys every death carries from before RFC 0013, mirroring
## `test_contract_link_message.gd`'s death base; `PAIR` completes it.
const BASE := {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}
const PAIR := {"overkill": 1.0, "verb": "strike"}


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _errors(extra: Dictionary) -> Array:
	return ContractLoader.validate("death", BASE.merged(PAIR).merged(extra, true))


func test_the_new_valid_death_fixtures_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"70_death_overkill_untyped.json",
				"71_death_overkill_typed.json",
				"72_death_overkill_exact.json",
			],
			true
		)
	)


func test_the_new_invalid_death_fixtures_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"100_death_overkill_below_one.json",
				"101_death_overkill_null.json",
				"102_death_overkill_not_a_number.json",
				"103_death_verb_unknown.json",
				"104_death_verb_null.json",
				"105_death_damage_type_null.json",
				"106_death_damage_type_unknown.json",
			],
			false
		)
	)


## B2 (#799): the emitter sends both keys on every death, so the game validator
## requires them, as the schema does. The oracle's model still accepts their
## absence (contract/README.md), which is why no invalid fixture omits them.
func test_a_bare_four_key_death_is_refused() -> void:
	assert_array(ContractLoader.validate("death", BASE)).is_equal(
		["death: missing required key overkill", "death: missing required key verb"]
	)
	assert_array(ContractLoader.validate("death", BASE.merged({"overkill": 1.0}))).is_equal(
		["death: missing required key verb"]
	)
	assert_array(ContractLoader.validate("death", BASE.merged({"verb": "strike"}))).is_equal(
		["death: missing required key overkill"]
	)


func test_the_overkill_pair_and_a_damage_type_validate() -> void:
	assert_array(_errors({})).is_empty()
	assert_array(_errors({"overkill": 4.2, "damage_type": "heat"})).is_empty()
	assert_array(_errors({"overkill": 2})).is_empty()


func test_the_reserved_damage_types_are_accepted() -> void:
	for damage_type: String in ["dark", "light"]:
		(
			assert_array(_errors({"damage_type": damage_type}))
			. override_failure_message("%s should be accepted" % damage_type)
			. is_empty()
		)


## The maximum is `INF`, which `ContractChecks.number` formats with `str`, so
## only the prefix is asserted: Godot's float formatting cannot make it brittle.
func test_an_overkill_below_one_is_refused() -> void:
	var errors := _errors({"overkill": 0.99})
	assert_int(errors.size()).is_equal(1)
	assert_str(str(errors[0]) if not errors.is_empty() else "").starts_with(
		"death.overkill: outside [1.0, "
	)


func test_an_overkill_that_is_not_a_number_is_refused() -> void:
	for value: Variant in ["3.0", true, null]:
		(
			assert_array(_errors({"overkill": value}))
			. override_failure_message("%s should be refused as not a number" % str(value))
			. is_equal(["death.overkill: expected a number"])
		)


func test_an_unknown_verb_or_damage_type_is_refused() -> void:
	assert_array(_errors({"verb": "fireball"})).is_equal(
		["death.verb: fireball is not a legal value"]
	)
	assert_array(_errors({"damage_type": "acid"})).is_equal(
		["death.damage_type: acid is not a legal value"]
	)


func test_a_null_verb_or_damage_type_is_refused() -> void:
	for key: String in ["verb", "damage_type"]:
		var errors := _errors({key: null})
		(
			assert_int(errors.size())
			. override_failure_message("a null %s should draw one error, got %s" % [key, errors])
			. is_equal(1)
		)
		assert_str(str(errors[0]) if not errors.is_empty() else "").ends_with(
			"is not a legal value"
		)
