extends GdUnitTestSuite

# The Event document: the fixture sweep first, then `_validate_red`'s rejection
# branches (D-RED), which only a mutated fixture reaches. Split out of
# `test_contract_loader.gd` by document (#712).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_event_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "event")


## RFC 0015 S1: ctx.body_pct and ctx.red.pool, named so a failure says which
## field broke rather than only that a fixture changed verdict.
func _assert_event_fixtures(kind: String, file_names: Array, expect_valid: bool) -> void:
	for file_name in file_names:
		var path := "%s/fixtures/event/%s/%s" % [ContractLoader.contract_dir(), kind, file_name]
		var file := FileAccess.open(path, FileAccess.READ)
		assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
		var errors := ContractLoader.validate("event", JSON.parse_string(file.get_as_text()))
		(
			assert_bool(errors.is_empty())
			. override_failure_message("%s verdict wrong: %s" % [file_name, errors])
			. is_equal(expect_valid)
		)


func test_the_body_pool_fixtures_are_accepted() -> void:
	_assert_event_fixtures(
		"valid", ["13_body_pct_only.json", "14_red_pool_body.json", "15_red_pool_mana.json"], true
	)


func test_the_body_pool_fixtures_breaking_their_grammar_are_rejected() -> void:
	_assert_event_fixtures(
		"invalid",
		[
			"12_red_pool_unknown.json",
			"13_red_pool_null.json",
			"14_body_pct_out_of_range.json",
			"15_body_pct_null.json",
		],
		false
	)


func _red_success_doc() -> Dictionary:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var file := FileAccess.open(path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
	return JSON.parse_string(file.get_as_text())


func test_a_body_pct_mutation_past_the_share_range_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"]["body_pct"] = -101.0
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


func test_a_null_red_pool_mutation_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"]["red"]["pool"] = null
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


func test_a_body_red_pool_mutation_is_accepted() -> void:
	var doc := _red_success_doc()
	doc["ctx"]["red"]["pool"] = "body"
	assert_array(ContractLoader.validate("event", doc)).is_empty()


## _validate_red's rejection branches (D-RED) have no coverage anywhere else:
## the fixture sweep above only ever feeds it well-formed `red` objects.
## Mutating a captured valid one keeps each case sparse and targeted instead
## of hand-inventing a whole event document per case.
func test_red_missing_a_required_key_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = ContractFixtures.load_doc(self, path)
	(doc["ctx"]["red"] as Dictionary).erase("chance")

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red missing chance should be rejected, got no errors")
		. is_not_empty()
	)


func test_red_chance_above_one_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = ContractFixtures.load_doc(self, path)
	doc["ctx"]["red"]["chance"] = 1.4

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red.chance above 1 should be rejected, got no errors")
		. is_not_empty()
	)


func test_red_deficit_pct_above_max_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = ContractFixtures.load_doc(self, path)
	doc["ctx"]["red"]["deficit_pct"] = 150.0

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red.deficit_pct above 100 should be rejected, got no errors")
		. is_not_empty()
	)
