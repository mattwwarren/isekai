extends GdUnitTestSuite

## The game's twin of the oracle's strike typing (RFC 0012 B4, D-TYPE, an RFC
## 0012 proposal not yet in ARCHITECTURE.md), held to the golden vectors in
## `contract/fixtures/strike_typing/01_vectors.json`. The oracle asserts the
## same file in `test_strike_typing_vectors.py` against
## `stats.strike_damage_type` and `stats.strike_damage_multiplier`, so a change to
## either rule that forgets the other fails on one side rather than drifting
## (D-SPLIT). Read from the dev tree: `scripts/sync-game-contract.sh` does not
## bundle the directory.
##
## The multiplier rows go through `Attack.engine_type` before `Attack.from_shape`
## and `Attack.damage_multiplier`, the route `VerbController._resolve` takes, so a
## disabled type reaches 1.0 the way production reaches it.

const VECTORS_DIR := "%s/fixtures/strike_typing"
const VECTORS_FILE := "01_vectors.json"
const RETUNE := "retune: update contract/fixtures/strike_typing/ and the oracle's twin"
const TYPE_CASE_IDS := [
	"untyped",
	"single_heat",
	"last_wins",
	"negative_add",
	"mul_below_one",
	"set",
	"gated_by_when",
	"typed_on_persuade_power",
	"typed_on_strike_cost",
	"disabled_dark_is_the_raw_type",
	"typed_then_untyped",
]
const MULTIPLIER_CASE_IDS := [
	"heat_resist_half",
	"heat_weak_half",
	"heat_immune",
	"heat_weak_full",
	"type_absent_from_table",
	"untyped",
	"disabled_dark",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(self, VECTORS_DIR, VECTORS_FILE, RETUNE)


func test_the_disabled_list_is_the_games() -> void:
	var vectors := ContractFixtures.strike_typing_vectors(self)
	(
		assert_array(vectors.get("disabled", []))
		. override_failure_message("Attack.DISABLED_TYPES drifted from the vectors; %s" % RETUNE)
		. contains_exactly_in_any_order(Attack.DISABLED_TYPES)
	)


func test_every_disabled_type_has_no_engine_type() -> void:
	var vectors := ContractFixtures.strike_typing_vectors(self)
	var disabled: Array = vectors.get("disabled", [])
	assert_array(disabled).is_not_empty()
	for raw: Variant in disabled:
		(
			assert_str(Attack.engine_type(str(raw)))
			. override_failure_message("%s should reach the engine untyped" % raw)
			. is_empty()
		)


func test_every_named_row_is_present_once() -> void:
	var vectors := ContractFixtures.strike_typing_vectors(self)
	assert_array(_ids(vectors.get("type_cases", []))).is_equal(TYPE_CASE_IDS)
	assert_array(_ids(vectors.get("multiplier_cases", []))).is_equal(MULTIPLIER_CASE_IDS)


func test_every_type_case_is_the_interpreters_type() -> void:
	var rows: Array = ContractFixtures.strike_typing_vectors(self).get("type_cases", [])
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var expected: Variant = row["expect_type"]
		var want := "" if expected == null else str(expected)
		(
			assert_str(EffectInterpreter.strike_damage_type("strike", row["effects"]))
			. override_failure_message("%s; %s" % [row["id"], RETUNE])
			. is_equal(want)
		)


func test_a_typed_strike_effect_types_no_other_verb() -> void:
	var rows: Array = ContractFixtures.strike_typing_vectors(self).get("type_cases", [])
	for row: Dictionary in rows:
		(
			assert_str(EffectInterpreter.strike_damage_type("persuade", row["effects"]))
			. override_failure_message("%s typed a persuade" % row["id"])
			. is_empty()
		)


func test_every_multiplier_case_is_the_attacks_multiplier() -> void:
	var rows: Array = ContractFixtures.strike_typing_vectors(self).get("multiplier_cases", [])
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var attack := Attack.from_shape(
			"", 1.0, Attack.engine_type(str(row.get("damage_type", "")))
		)
		(
			assert_float(attack.damage_multiplier(row["resist"]))
			. override_failure_message("%s; %s" % [row["id"], RETUNE])
			. is_equal(float(row["expect_multiplier"]))
		)


func _ids(rows: Array) -> Array:
	var ids: Array = []
	for row: Dictionary in rows:
		ids.append(row["id"])
	return ids
