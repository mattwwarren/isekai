extends GdUnitTestSuite

# The downed panel's result line (RFC 0015 D3, #988), as a pure formatter: no
# arena, no panel. `DownedResult.make` builds the replicated entry and
# `DownedResult.line` turns it into the sentence the panel shows. The panel and
# stamping suites live in `test_downed_result_panel.gd`.


func _line(
	serial: int,
	option: String,
	outcome: String,
	paid_with: String,
	cost: float,
	skill_name := "",
	ember_paid := false
) -> String:
	var entry := DownedResult.make(
		serial, option, {"outcome": outcome, "cost": cost}, paid_with, skill_name, ember_paid
	)
	return DownedResult.line(entry)


## Every option x outcome x payer reads its own sentence, from a literal table
## that uses the formatter's own sentence-case labels.
func test_every_option_outcome_and_payer_reads_its_literal_sentence() -> void:
	assert_str(_line(1, "struggle", "success", "hp_max", 8.0)).is_equal(
		"Struggle landed. Paid 8 ceiling."
	)
	assert_str(_line(1, "aggress", "fail", "scar", 1.0)).is_equal("Aggress failed. Paid a scar.")
	assert_str(_line(1, "escape", "success", "skill", 5.0, "Tide Step")).is_equal(
		"Escape landed. Paid 5 Tide Step proficiency."
	)
	assert_str(_line(1, "call_out", "success", "hp_max", 10.0, "", true)).is_equal(
		"Call out landed. Paid 10 ceiling and an ember."
	)
	assert_str(_line(1, "call_out", "fail", "hp_max", 10.0)).is_equal(
		"Call out failed. Paid 10 ceiling."
	)


## The label is sentence case, not the button's "Call Out".
func test_call_out_reads_sentence_case_not_the_button_label() -> void:
	var sentence := _line(1, "call_out", "fail", "hp_max", 4.0)
	assert_bool(sentence.begins_with("Call out ")).is_true()
	assert_bool(sentence.contains("Call Out")).is_false()


## The ember is named only when one was spent.
func test_call_out_names_the_ember_only_when_one_paid() -> void:
	assert_bool(_line(1, "call_out", "success", "hp_max", 10.0).contains("ember")).is_false()
	(
		assert_bool(
			_line(1, "call_out", "success", "hp_max", 10.0, "", true).contains("and an ember")
		)
		. is_true()
	)


## Zero cost reads "nothing", never zero; an ember alone reads as the ember.
func test_zero_cost_reads_nothing_and_an_ember_alone_reads_as_the_ember() -> void:
	assert_str(_line(1, "escape", "success", "hp_max", 0.0)).is_equal(
		"Escape landed. Paid nothing."
	)
	assert_str(_line(1, "escape", "success", "skill", 0.4, "Tide Step")).is_equal(
		"Escape landed. Paid nothing."
	)
	assert_str(_line(1, "call_out", "success", "hp_max", 0.0, "", true)).is_equal(
		"Call out landed. Paid an ember."
	)
	# A scar is a payment of its own, whatever its cost reads as.
	assert_str(_line(1, "aggress", "fail", "scar", 1.0)).is_equal("Aggress failed. Paid a scar.")


## An empty, malformed or unknown-option entry reads empty and never errors.
func test_empty_malformed_and_unknown_entries_read_empty() -> void:
	assert_str(DownedResult.line({})).is_equal("")
	assert_str(DownedResult.line({"option": "struggle"})).is_equal("")
	assert_str(_line(1, "let_go", "success", "hp_max", 0.0)).is_equal("")
	assert_str(_line(1, "no_such_option", "success", "hp_max", 3.0)).is_equal("")
	assert_str(_line(1, "struggle", "maybe", "hp_max", 3.0)).is_equal("")


## `make` yields exactly the seven keys, every one a primitive.
func test_make_yields_exactly_seven_primitive_keys() -> void:
	var entry := DownedResult.make(
		2, "aggress", {"outcome": "fail", "cost": 1.0}, "scar", "", false
	)
	assert_int(entry.size()).is_equal(7)
	for key: String in ["n", "option", "outcome", "paid_with", "cost", "skill", "ember"]:
		assert_bool(entry.has(key)).is_true()
	for value: Variant in entry.values():
		var kind := typeof(value)
		assert_bool(kind in [TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_BOOL]).is_true()


## Two identical fails differ in the serial and read the same line.
func test_identical_fails_differ_in_serial_and_read_the_same() -> void:
	var first := DownedResult.make(
		3, "struggle", {"outcome": "fail", "cost": 2.0}, "hp_max", "", false
	)
	var second := DownedResult.make(
		4, "struggle", {"outcome": "fail", "cost": 2.0}, "hp_max", "", false
	)
	assert_bool(first != second).is_true()
	assert_str(DownedResult.line(first)).is_equal(DownedResult.line(second))


## A long skill name survives into the line.
func test_a_sixty_character_skill_name_survives_into_the_line() -> void:
	var name := "A".repeat(60)
	var sentence := _line(1, "escape", "success", "skill", 5.0, name)
	assert_bool(sentence.contains(name)).is_true()
	assert_str(sentence).is_equal("Escape landed. Paid 5 %s proficiency." % name)
