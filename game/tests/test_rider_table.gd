extends GdUnitTestSuite

## The game's twin of the oracle's rider-table pin (RFC 0014 S1, proposals
## D-RIDERTABLE, D-RIDERSCALE and D-RIDERSTACK, not yet in ARCHITECTURE.md). The
## oracle asserts the same table and the same vectors file in
## `test_rider_table.py`. `common.json`'s `$defs/rider` is a `const` no document
## validates against, so it is pinned here, and the vectors' shape is held to it:
## the directory, the header keys and each case's consistency with the table.
## Magnitudes are tuning and never compared here; the readers (A1, B1) hold them.
## Read from the dev tree: `scripts/sync-game-contract.sh` does not bundle the
## vectors directory. There is no `ContractLoader` rider accessor in S1, so the
## table is read straight from the schema.

const VECTORS_DIR := "%s/fixtures/rider_vectors"
const VECTORS_FILE := "01_vectors.json"
const RETUNE := "retune: update contract/fixtures/rider_vectors/ and the oracle's twin"
const CASE_LISTS := ["strength_cases", "refresh_cases", "coexist_cases"]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_schema_entry_is_a_const_object_with_its_proposal() -> void:
	var entry := _entry()
	assert_str(entry["type"]).is_equal("object")
	assert_str(entry["description"]).contains("D-RIDERTABLE")
	assert_str(entry["description"]).contains("tuning, not contract")


func test_the_table_has_exactly_the_three_rows_and_none_for_dark_or_light() -> void:
	var table := _table()
	assert_array(table.keys()).contains_exactly_in_any_order(["heat", "chill", "shock"])
	assert_bool(table.has("dark")).is_false()
	assert_bool(table.has("light")).is_false()


func test_each_row_is_its_kind_and_attribute() -> void:
	var table := _table()
	assert_dict(table["heat"]).is_equal({"kind": "attr", "attribute": "con"})
	assert_dict(table["chill"]).is_equal({"kind": "attr", "attribute": "dex"})
	assert_dict(table["shock"]).is_equal({"kind": "delay"})
	assert_bool(Dictionary(table["shock"]).has("attribute")).is_false()


func test_an_attr_row_names_an_attribute() -> void:
	var table := _table()
	for damage_type: String in table:
		var row: Dictionary = table[damage_type]
		if row["kind"] == "attr":
			assert_array(ContractFloorChecks.ATTRIBUTE_KEYS).contains([row["attribute"]])


func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(self, VECTORS_DIR, VECTORS_FILE, RETUNE)


func test_the_header_keys_are_the_documented_ones() -> void:
	var vectors := _vectors()
	var table := _table()
	assert_array(vectors.keys()).contains_exactly_in_any_order(
		["magnitudes", "strength_cases", "refresh_cases", "coexist_cases"]
	)
	var magnitudes: Dictionary = vectors["magnitudes"]
	assert_array(magnitudes.keys()).contains_exactly_in_any_order(table.keys())
	for damage_type: String in table:
		var per_type: Dictionary = magnitudes[damage_type]
		var expected: Array = (
			["base_delta", "turns"] if table[damage_type]["kind"] == "attr" else ["base_delay"]
		)
		assert_array(per_type.keys()).contains_exactly_in_any_order(expected)
		for key: String in per_type:
			assert_bool(typeof(per_type[key]) in [TYPE_INT, TYPE_FLOAT]).is_true()


func test_every_case_list_is_non_empty_with_unique_ids() -> void:
	var vectors := _vectors()
	for list_name: String in CASE_LISTS:
		var cases: Array = vectors[list_name]
		assert_array(cases).is_not_empty()
		var ids: Array = cases.map(func(case: Dictionary) -> Variant: return case["id"])
		var seen := {}
		for id: Variant in ids:
			(
				assert_bool(seen.has(id))
				. override_failure_message("%s repeats %s" % [list_name, id])
				. is_false()
			)
			seen[id] = true


func test_every_strength_case_is_consistent_with_the_table() -> void:
	var table := _table()
	var cases: Array = _vectors()["strength_cases"]
	for case: Dictionary in cases:
		assert_bool(table.has(case["type"])).override_failure_message(str(case["id"])).is_true()
		var expect: Variant = case["expect"]
		if expect == null:
			continue
		var row: Dictionary = table[case["type"]]
		assert_str(expect["kind"]).override_failure_message(str(case["id"])).is_equal(row["kind"])
		if row["kind"] == "attr":
			assert_str(expect["attribute"]).override_failure_message(str(case["id"])).is_equal(
				row["attribute"]
			)
		else:
			assert_bool(Dictionary(expect).has("attribute")).is_false()


func test_a_strength_zero_case_per_type_expects_no_rider_and_a_weakness_exists() -> void:
	var table := _table()
	var cases: Array = _vectors()["strength_cases"]
	for damage_type: String in table:
		var zero := cases.filter(
			func(case: Dictionary) -> bool:
				return case["type"] == damage_type and float(case["strength"]) == 0.0
		)
		(
			assert_array(zero)
			. override_failure_message("no strength 0 case for %s" % damage_type)
			. is_not_empty()
		)
		for case: Dictionary in zero:
			assert_bool(case["expect"] == null).is_true()
	var weaknesses := cases.filter(
		func(case: Dictionary) -> bool: return float(case["strength"]) > 1.0
	)
	assert_array(weaknesses).is_not_empty()


func test_every_refresh_case_is_an_attr_type() -> void:
	var table := _table()
	var cases: Array = _vectors()["refresh_cases"]
	for case: Dictionary in cases:
		assert_bool(table.has(case["type"])).override_failure_message(str(case["id"])).is_true()
		assert_str(table[case["type"]]["kind"]).override_failure_message(str(case["id"])).is_equal(
			"attr"
		)
		assert_str(case["type"]).is_not_equal("shock")


func test_every_coexist_row_is_a_known_type() -> void:
	var table := _table()
	var cases: Array = _vectors()["coexist_cases"]
	for case: Dictionary in cases:
		for key: String in ["held", "expect"]:
			var rows: Array = case[key]
			for row: Dictionary in rows:
				(
					assert_bool(table.has(row["type"]))
					. override_failure_message(str(case["id"]))
					. is_true()
				)


func _entry() -> Dictionary:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	return schema["$defs"]["rider"]


func _table() -> Dictionary:
	return _entry()["const"]


## The vectors file with its `_reason` annotations stripped. Godot parses every
## number as a float, so this suite compares key sets and kinds, never a number.
func _vectors() -> Dictionary:
	var path := "%s/%s" % [VECTORS_DIR % ContractLoader.contract_dir(), VECTORS_FILE]
	return ContractLoader.strip_underscore_keys(ContractFixtures.load_doc(self, path))
