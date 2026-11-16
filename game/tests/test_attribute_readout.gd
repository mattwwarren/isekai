extends GdUnitTestSuite

## The build screen's attribute rows as pure copy and arithmetic (RFC 0017 B2,
## #1067): `AttributeReadout`, static, so no scene.

const GLOSSARY_ORDER := ["str", "dex", "wis", "cha", "con", "lck"]
const GLOSSARY_NAMES := ["Strength", "Dexterity", "Wisdom", "Charisma", "Constitution", "Luck"]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_rows_follow_the_glossary_order_and_name_each_attribute_in_full() -> void:
	assert_array(AttributeReadout.keys()).is_equal(GLOSSARY_ORDER)
	var names: Array = []
	for key: String in AttributeReadout.keys():
		names.append(AttributeReadout.name_of(key))
	assert_array(names).is_equal(GLOSSARY_NAMES)
	assert_array(AttributeReadout.keys()).contains_exactly_in_any_order(
		ActorAttributes.ATTRIBUTE_KEYS
	)


func test_the_names_are_the_effects_summary_names() -> void:
	for key: String in AttributeReadout.keys():
		assert_str(AttributeReadout.name_of(key)).is_equal(EffectsSummary.name_for("attr." + key))
		assert_int(AttributeReadout.name_of(key).length()).is_greater(3)


func test_a_row_reads_the_total_the_placed_and_the_rest_as_from_play() -> void:
	var attributes := {"str": 57.4}
	var layer := {"str": 5}

	var row := AttributeReadout.row("str", attributes, layer)

	assert_int(int(row["total"])).is_equal(57)
	assert_int(int(row["placed"])).is_equal(5)
	assert_int(int(row["from_play"])).is_equal(52)
	assert_str(str(row["name_line"])).is_equal("Strength: 57")
	assert_str(str(row["caption"])).is_equal("from play 52, placed 5")


func test_an_absent_key_reads_the_neutral_value() -> void:
	var row := AttributeReadout.row("dex", {}, {})

	assert_int(int(row["total"])).is_equal(roundi(ActorAttributes.NEUTRAL))
	assert_int(int(row["placed"])).is_equal(0)
	assert_int(int(row["from_play"])).is_equal(roundi(ActorAttributes.NEUTRAL))


func test_from_play_is_never_negative_for_any_total_and_placed_pair() -> void:
	for total in range(0, 105, 7):
		for placed in range(0, ContractAttributeChecks.PLACED_CEILING + 1, 3):
			var row := AttributeReadout.row("str", {"str": float(total)}, {"str": placed})
			assert_int(int(row["from_play"])).is_greater_equal(0)
			assert_int(int(row["from_play"]) + int(row["placed"])).is_greater_equal(total)


func test_every_string_is_pinned() -> void:
	assert_str(AttributeReadout.HEADER_TEXT).is_equal("Attribute points to place: %d")
	assert_str(AttributeReadout.HEADER_COUNT_TEXT).is_equal("%d attribute point(s)")
	assert_str(AttributeReadout.NAME_TEXT).is_equal("%s: %d")
	assert_str(AttributeReadout.PARTS_TEXT).is_equal("from play %d, placed %d")
	assert_str(AttributeReadout.PLACE_TEXT).is_equal("Place")
	assert_str(AttributeReadout.LIMIT_BUTTON_TEXT).is_equal("At limit")
	assert_str(AttributeReadout.WAITING_TEXT).is_equal(
		"Placing a point. Waiting for the game server."
	)
	assert_str(AttributeReadout.NOT_PLACED_TEXT).is_equal("The point was not placed.")
	assert_str(AttributeReadout.NO_REPLY_TEXT).is_equal(
		"No answer yet. The numbers update if the point lands."
	)


func test_the_heading_and_the_header_suffix() -> void:
	assert_str(AttributeReadout.heading(3)).is_equal("Attribute points to place: 3")
	assert_str(AttributeReadout.header_suffix(0)).is_empty()
	assert_str(AttributeReadout.header_suffix(-1)).is_empty()
	assert_str(AttributeReadout.header_suffix(3)).is_equal("   •   3 attribute point(s)")
