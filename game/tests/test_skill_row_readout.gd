extends GdUnitTestSuite

# RFC 0018 H3 (#1087): the pure readout behind the skill row. Which skills show, their cost
# text, whether the body can carry each one, the reason line, and the header. No scene, no model
# (D-LLM).


func _skill(cost: float, skill_name := "Tide Step") -> Dictionary:
	return TestSupport.make_skill({"name": skill_name, "costs": {"mana": cost}})


func test_entries_are_empty_for_a_body_the_interpreter_never_applies_skills_to() -> void:
	var enemy := TestSupport.make_enemy("enemy:row-readout")
	auto_free(enemy)
	assert_array(SkillRowReadout.entries(enemy)).is_empty()
	assert_array(SkillRowReadout.entries(null)).is_empty()


func test_cost_text_is_the_number_or_free() -> void:
	assert_str(SkillRowReadout.cost_text(_skill(12.0))).is_equal("12")
	assert_str(SkillRowReadout.cost_text(_skill(2.5))).is_equal("2.50")
	assert_str(SkillRowReadout.cost_text(_skill(0.0))).is_equal("free")


func test_affordable_is_at_least_the_cost_and_a_free_skill_is_always_carried() -> void:
	assert_bool(SkillRowReadout.affordable(12.0, 20.0)).is_true()
	assert_bool(SkillRowReadout.affordable(12.0, 7.0)).is_false()
	assert_bool(SkillRowReadout.affordable(12.0, 12.0)).is_true()
	assert_bool(SkillRowReadout.affordable(0.0, -5.0)).is_true()


func test_reason_names_the_skill_its_cost_and_the_mana_the_body_has() -> void:
	assert_str(SkillRowReadout.reason(_skill(12.0), 7.0)).is_equal(
		"Tide Step needs 12 mana and you have 7."
	)
	assert_str(SkillRowReadout.reason(_skill(12.0), -5.0)).is_equal(
		"Tide Step needs 12 mana and you have -5."
	)


func test_fresh_ids_are_the_tail_of_the_ring_clamped_to_its_size() -> void:
	var ring := PackedStringArray(["skill:a", "skill:b", "skill:c"])
	assert_array(SkillRowReadout.fresh_ids(ring, 1)).is_equal(["skill:c"])
	assert_array(SkillRowReadout.fresh_ids(ring, 2)).is_equal(["skill:b", "skill:c"])
	assert_array(SkillRowReadout.fresh_ids(ring, 9)).is_equal(["skill:a", "skill:b", "skill:c"])
	assert_array(SkillRowReadout.fresh_ids(ring, 0)).is_empty()


func test_header_is_the_caption_and_counts_past_the_cap() -> void:
	assert_str(SkillRowReadout.header_text(0)).is_equal("Skills")
	assert_str(SkillRowReadout.header_text(UITokens.SKILL_ROW_MAX_SHOWN)).is_equal("Skills")
	assert_str(SkillRowReadout.header_text(UITokens.SKILL_ROW_MAX_SHOWN + 2)).is_equal("Skills +2")
