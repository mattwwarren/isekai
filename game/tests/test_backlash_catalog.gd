extends GdUnitTestSuite

# The canned set is the contract's fixtures, read as shipped data rather than
# re-authored here (D-BACKLASH). The invented pool is A6/B7's; nothing in this
# suite — or any suite that touches a backlash — ever reaches a model (D-LLM).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_catalog_loads_every_canned_fixture() -> void:
	var canned := BacklashCatalog.canned()
	var dir_path := "%s/fixtures/backlash/valid" % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	assert_object(dir).is_not_null()
	var expected := 0
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			expected += 1
	(
		assert_int(canned.size())
		. override_failure_message("the catalog is the directory, not a subset of it")
		. is_equal(expected)
	)
	assert_int(canned.size()).is_greater(0)


func test_every_canned_entry_validates_against_the_contract() -> void:
	for backlash: Dictionary in BacklashCatalog.canned():
		(
			assert_array(ContractLoader.validate("backlash", backlash))
			. override_failure_message(
				"canned backlash %s is off-contract" % backlash.get("id", "")
			)
			. is_empty()
		)
		assert_str(str(backlash["id"])).is_not_empty()
		assert_int(int(backlash["duration_turns"])).is_greater(0)


## Replay parity: the authority and every peer have to draw the same backlash
## from the same seed, or `red.backlash_id` agrees while the game does not.
func test_a_pick_is_deterministic_for_a_given_seed() -> void:
	for seed_value: int in [1, 17, 4242]:
		var first := BacklashCatalog.pick(_rng(seed_value))
		var second := BacklashCatalog.pick(_rng(seed_value))
		assert_str(str(first["id"])).is_equal(str(second["id"]))


func test_a_pick_can_reach_every_canned_entry() -> void:
	var seen := {}
	for seed_value in 400:
		seen[str(BacklashCatalog.pick(_rng(seed_value))["id"])] = true
	(
		assert_int(seen.size())
		. override_failure_message(
			"a draw that can never reach an entry is not a draw from the set"
		)
		. is_equal(BacklashCatalog.canned().size())
	)


func test_the_catalog_touches_no_model() -> void:
	(
		assert_str(FileAccess.get_file_as_string("res://autoload/backlash_catalog.gd"))
		. override_failure_message("the canned path is files only (D-LLM)")
		. not_contains("HTTPClient")
	)


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng
