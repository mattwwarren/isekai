extends GdUnitTestSuite

# The downed state's `link_message` frames (D-DOWNED, D-SACRIFICE): downed, the
# panel resolution, and the death that may follow. Split out of
# `test_contract_loader.gd` by document (#712). The `link_message` fixture sweep,
# and the calm fixtures whose reason the named cases below cite, live in
# `test_contract_link_message.gd`.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


## A body whose HP reached zero is downed, not dead (D-DOWNED, RFC 0006 S2).
## Named beside the sweep for the calm fixtures' reason: the sweep counts files,
## and what matters here is that the downed frame and the death that may follow
## it are two separate shapes the game accepts.
func test_the_downed_fixtures_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"23_downed.json",
				"24_downed_by_self.json",
				"30_death_after_downed.json",
				"31_death_after_downed_by_self.json",
			],
			true
		)
	)


## One valid frame per panel option, plus the ceiling that reads 0 after its
## spend — a legal figure the contract deliberately says nothing more about —
## one frame per payer (D-SACRIFICE, RFC 0007 S1), and a let go.
func test_the_panel_option_fixtures_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"25_panel_struggle.json",
				"26_panel_aggress.json",
				"27_panel_escape.json",
				"28_panel_call_out.json",
				"29_panel_ceiling_spent.json",
				"33_panel_paid_with_hp_max.json",
				"34_panel_paid_with_skill.json",
				"35_panel_paid_with_scar.json",
				"36_panel_let_go.json",
			],
			true
		)
	)


## The other side of the same grammar: a missing attribution, a negative
## ceiling, a killer on a body that has not been killed, four ways to spell an
## option wrong, a missing option, an outcome outside the vocabulary, a negative
## cost, a death that tried to grow a field, a skill payment naming no skill, a
## skill named on a payment no skill made, a payer outside the set, and a
## downing ordinal below the first downing.
func test_the_fixtures_breaking_the_downed_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"21_downed_missing_downed_by.json",
				"22_downed_negative_hp_max.json",
				"23_downed_unknown_key.json",
				"24_panel_option_outside_the_set.json",
				"25_panel_option_call_out_with_a_space.json",
				"26_panel_option_is_a_verb.json",
				"27_panel_missing_option.json",
				"28_panel_outcome_outside_the_set.json",
				"29_panel_negative_cost.json",
				"30_death_with_panel_option.json",
				"33_panel_skill_missing_skill_id.json",
				"34_panel_skill_id_without_skill_paid_with.json",
				"35_panel_paid_with_outside_the_set.json",
				"36_downed_downing_ordinal_zero.json",
			],
			false
		)
	)


## A verdict says the frame was refused; only the message says it was refused
## for being outside the closed set of five rather than for some other key.
func test_an_option_outside_the_set_is_refused_with_the_error_naming_option() -> void:
	var file_names := [
		"24_panel_option_outside_the_set.json",
		"25_panel_option_call_out_with_a_space.json",
		"26_panel_option_is_a_verb.json",
	]

	for file_name in file_names:
		var path := (
			"%s/fixtures/link_message/invalid/%s" % [ContractLoader.contract_dir(), file_name]
		)
		var doc: Dictionary = ContractFixtures.load_doc(self, path)

		var errors: Array = ContractLoader.validate("link_message", doc)

		var expected := (
			"link_message.payload.option: %s is not a legal value" % str(doc["payload"]["option"])
		)
		(
			assert_array(errors)
			. override_failure_message(
				"%s: expected [%s], got %s" % [file_name, expected, str(errors)]
			)
			. is_equal([expected])
		)


## A skill payment and the skill that paid travel together (D-SACRIFICE, RFC
## 0007 S1). Refused either way round — a skill payment naming no skill, a
## skill named on the ceiling's payment, and a skill named on a frame that
## names no payer at all, which is the ceiling by default — and refused for
## the pairing rather than for some other key.
func test_a_skill_id_rides_only_a_skill_payment() -> void:
	var dir := ContractLoader.contract_dir()
	var implicit_ceiling: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/valid/25_panel_struggle.json" % dir
	)
	implicit_ceiling["payload"]["skill_id"] = "skill:answering-step"
	var docs := {
		"33_panel_skill_missing_skill_id.json":
		ContractFixtures.load_doc(
			self, "%s/fixtures/link_message/invalid/33_panel_skill_missing_skill_id.json" % dir
		),
		"34_panel_skill_id_without_skill_paid_with.json":
		ContractFixtures.load_doc(
			self,
			"%s/fixtures/link_message/invalid/34_panel_skill_id_without_skill_paid_with.json" % dir
		),
		"25_panel_struggle.json with a skill_id": implicit_ceiling,
	}
	var expected := (
		"%s: %s"
		% [
			"link_message.payload",
			"skill_id names the skill that paid, exactly when paid_with is skill"
		]
	)

	for label: String in docs:
		var errors: Array = ContractLoader.validate("link_message", docs[label])

		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [label, expected, str(errors)])
			. is_equal([expected])
		)


## The payer is a closed set of three; an ember is not a general sacrifice
## (D-EMBER), and the refusal names `paid_with`.
func test_a_payer_outside_the_set_is_refused_naming_paid_with() -> void:
	var path := (
		"%s/fixtures/link_message/invalid/35_panel_paid_with_outside_the_set.json"
		% ContractLoader.contract_dir()
	)

	var errors: Array = ContractLoader.validate(
		"link_message", ContractFixtures.load_doc(self, path)
	)

	(
		assert_array(errors)
		. override_failure_message("expected the paid_with message, got %s" % str(errors))
		. is_equal(["link_message.payload.paid_with: ember is not a legal value"])
	)


## The downing ordinal counts from the first downing, and rides the downed frame
## both when named and when a game without the count leaves it out.
func test_the_downing_ordinal_is_optional_and_counts_from_one() -> void:
	var dir := ContractLoader.contract_dir()
	var without_ordinal: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/valid/23_downed.json" % dir
	)
	without_ordinal["payload"].erase("downing_ordinal")
	assert_array(ContractLoader.validate("link_message", without_ordinal)).is_empty()

	var zero: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/invalid/36_downed_downing_ordinal_zero.json" % dir
	)
	assert_array(ContractLoader.validate("link_message", zero)).is_equal(
		["link_message.payload.downing_ordinal: below 1.0"]
	)


## The three frames one downed state produces, for each of the five options.
## The death carries no option — its shape is frozen — so the only thing tying
## it to the downed frame is the killer, which is that frame's `downed_by`.
func test_a_downed_sequence_validates_for_every_option() -> void:
	for option in ContractLoader.downed_options():
		var frames := _downed_sequence(str(option))

		for frame in frames:
			var errors: Array = ContractLoader.validate("link_message", frame)
			(
				assert_array(errors)
				. override_failure_message(
					"%s (%s) should be accepted, got %s" % [frame["type"], str(option), str(errors)]
				)
				. is_empty()
			)

		(
			assert_str(str(frames[2]["payload"]["killer"]))
			. override_failure_message("the death's killer is the downed frame's downed_by")
			. is_equal(str(frames[0]["payload"]["downed_by"]))
		)


## Death did not grow a field: a death from downed is the ordinary death frame,
## and a `panel_option` on one is an unexpected key rather than a new column.
func test_the_death_frame_did_not_grow_a_panel_option() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", ["05_death.json"], true)
	ContractFixtures.assert_named_fixtures(
		self, "invalid", ["30_death_with_panel_option.json"], false
	)

	var path := (
		"%s/fixtures/link_message/invalid/30_death_with_panel_option.json"
		% ContractLoader.contract_dir()
	)

	var errors: Array = ContractLoader.validate(
		"link_message", ContractFixtures.load_doc(self, path)
	)

	(
		assert_array(errors)
		. override_failure_message("expected the unexpected-key message, got %s" % str(errors))
		. contains(["link_message.payload: unexpected key panel_option"])
	)


## The three frames one downed state produces: downed, the panel resolution,
## and the death that ends it. The panel frame's option is replaced rather than
## a fixture being added per option, because the death carries no option and
## would be byte-identical four times over.
func _downed_sequence(option: String) -> Array:
	var dir := ContractLoader.contract_dir()
	var downed: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/valid/23_downed.json" % dir
	)
	var panel: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/valid/25_panel_struggle.json" % dir
	)
	var death: Dictionary = ContractFixtures.load_doc(
		self, "%s/fixtures/link_message/valid/30_death_after_downed.json" % dir
	)
	panel["payload"]["option"] = option
	return [downed, panel, death]
