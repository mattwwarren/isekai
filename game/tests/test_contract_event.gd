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
func test_the_body_pool_fixtures_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"valid",
		["13_body_pct_only.json", "14_red_pool_body.json", "15_red_pool_mana.json"],
		true,
		"event"
	)


func test_the_body_pool_fixtures_breaking_their_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"12_red_pool_unknown.json",
				"13_red_pool_null.json",
				"14_body_pct_out_of_range.json",
				"15_body_pct_null.json",
			],
			false,
			"event"
		)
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


## RFC 0015 S3: ctx.infused_type, ctx.fallback and ctx.streak, named so a
## failure says which field broke rather than only that a fixture changed verdict.
func test_the_infusion_fallback_streak_fixtures_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"16_infused_type_strike.json",
				"17_fallback_only.json",
				"18_streak_only.json",
				"19_infusion_fallback_streak.json",
			],
			true,
			"event"
		)
	)


func test_the_infusion_fallback_streak_fixtures_breaking_their_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"16_infused_type_null.json",
				"17_fallback_null.json",
				"18_streak_null.json",
				"19_infused_type_unknown.json",
				"20_fallback_false.json",
				"21_streak_negative.json",
				"22_streak_fractional.json",
				"23_fallback_not_boolean.json",
			],
			false,
			"event"
		)
	)


func test_a_negative_streak_mutation_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD] = -1
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


func test_a_string_streak_mutation_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD] = "1"
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


func test_a_null_infused_type_mutation_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"][ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD] = null
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


func test_a_false_fallback_mutation_is_rejected() -> void:
	var doc := _red_success_doc()
	doc["ctx"][ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD] = false
	assert_array(ContractLoader.validate("event", doc)).is_not_empty()


## The game's integer check (`ContractChecks.is_integer`) accepts a whole-valued
## float such as 1.0, as JSON parsing yields one; only the oracle is strict, so
## the B4 stamper must write an int.
func test_a_doc_carrying_all_three_is_accepted() -> void:
	var doc := _red_success_doc()
	doc["ctx"][ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD] = "heat"
	doc["ctx"][ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD] = true
	doc["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD] = 3
	assert_array(ContractLoader.validate("event", doc)).is_empty()


## RFC 0020 S2: ctx.met_by, ctx.pressure and ctx.opening, named so a failure says
## which field broke rather than only that a fixture changed verdict.
func test_the_clash_fixtures_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"20_clash_counter_pressure.json",
				"21_clash_opening_spent.json",
				"22_clash_dodge.json",
			],
			true,
			"event"
		)
	)


func test_the_clash_fixtures_breaking_their_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"24_met_by_null.json",
				"25_met_by_unknown.json",
				"26_pressure_null.json",
				"27_pressure_negative.json",
				"28_pressure_not_number.json",
				"29_opening_null.json",
				"30_opening_false.json",
				"31_opening_not_boolean.json",
			],
			false,
			"event"
		)
	)


## The message, not only the verdict: an unlisted key is refused too, as unexpected.
func test_each_broken_clash_field_draws_its_own_message() -> void:
	var met_by := ContractConditionChecks.EVENT_CTX_MET_BY_FIELD
	var pressure := ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD
	var opening := ContractConditionChecks.EVENT_CTX_OPENING_FIELD
	for row: Array in [
		[met_by, "parry", "event.ctx.met_by: parry is not a legal value"],
		[pressure, "1.3", "event.ctx.pressure: expected a number"],
		[pressure, -0.1, "event.ctx.pressure: outside [0.0, inf]"],
		[opening, false, "event.ctx.opening: expected true or absent"],
		[opening, 1, "event.ctx.opening: expected true or absent"],
	]:
		var doc := _red_success_doc()
		doc["ctx"][row[0]] = row[1]
		assert_array(ContractLoader.validate("event", doc)).is_equal([row[2]])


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
