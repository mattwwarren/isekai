extends GdUnitTestSuite

# The Event document: the fixture sweep first, then `_validate_red`'s rejection
# branches (D-RED), which only a mutated fixture reaches. Split out of
# `test_contract_loader.gd` by document (#712).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_event_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "event")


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
