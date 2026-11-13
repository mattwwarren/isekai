extends GdUnitTestSuite

## `SkillLedger.apply_grant(..., retires)` (RFC 0015 B6, fuse): the child is
## added and its listed parents leave in one reassignment, for that actor only.
## No arena, no model (D-LLM).

const TIDE := "skill:tide-step"
const ANSWER := "skill:answering-cut"
const UNDERTOW := "skill:undertow"


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()


func after_test() -> void:
	SkillLedger.clear()


func _child(skill_id: String = UNDERTOW) -> Dictionary:
	return (
		TestSupport
		. make_skill(
			{
				"id": skill_id,
				"name": "Undertow",
				"lineage": [TIDE, ANSWER],
			}
		)
	)


func test_retires_remove_the_parents_for_that_actor_only() -> void:
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	LedgerSupport.grant_skill(self, "player:1", ANSWER, 50.0, "Answering Cut")
	LedgerSupport.grant_skill(self, "player:2", TIDE, 50.0, "Tide Step")
	assert_bool(SkillLedger.apply_grant("player:1", _child(), [TIDE, ANSWER])).is_true()
	assert_bool(SkillLedger.has_skill_for("player:1", TIDE)).is_false()
	assert_bool(SkillLedger.has_skill_for("player:1", ANSWER)).is_false()
	assert_bool(SkillLedger.has_skill_for("player:1", UNDERTOW)).is_true()
	assert_bool(SkillLedger.has_skill_for("player:2", TIDE)).is_true()


func test_a_resend_of_a_held_child_still_retires_its_parents() -> void:
	SkillLedger.apply_grant("player:1", _child())
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	assert_bool(SkillLedger.apply_grant("player:1", _child(), [TIDE])).is_false()
	assert_bool(SkillLedger.has_skill_for("player:1", TIDE)).is_false()
	assert_bool(SkillLedger.has_skill_for("player:1", UNDERTOW)).is_true()


func test_an_id_the_actor_does_not_hold_is_ignored() -> void:
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	assert_bool(SkillLedger.apply_grant("player:1", _child(), [TIDE, ANSWER])).is_true()
	assert_bool(SkillLedger.has_skill_for("player:1", TIDE)).is_false()
	assert_int(SkillLedger.skills_for("player:1").size()).is_equal(1)


func test_the_grant_never_retires_its_own_child() -> void:
	SkillLedger.apply_grant("player:1", _child())
	SkillLedger.apply_grant("player:1", _child(), [UNDERTOW])
	assert_bool(SkillLedger.has_skill_for("player:1", UNDERTOW)).is_true()


func test_an_invalid_child_retires_nothing() -> void:
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	assert_bool(SkillLedger.apply_grant("player:1", {"id": "skill:bad"}, [TIDE])).is_false()
	assert_bool(SkillLedger.has_skill_for("player:1", TIDE)).is_true()


func test_skill_granted_fires_after_the_parents_are_gone() -> void:
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	var seen: Array = []
	var record := func(actor: String, _skill: Dictionary) -> void:
		seen.append(SkillLedger.has_skill_for(actor, TIDE))
	SkillLedger.skill_granted.connect(record)
	SkillLedger.apply_grant("player:1", _child(), [TIDE])
	SkillLedger.skill_granted.disconnect(record)
	assert_array(seen).is_equal([false])


func test_retire_log_line_names_one_or_two_parents() -> void:
	assert_str(SkillLedger.retire_log_line(["Tide Step", "Answering Cut"], "Undertow")).is_equal(
		"retire: Tide Step and Answering Cut retired by fuse into Undertow"
	)
	assert_str(SkillLedger.retire_log_line(["Tide Step"], "Undertow")).is_equal(
		"retire: Tide Step retired by fuse into Undertow"
	)


func test_the_retire_line_is_printed_beside_the_grant_line() -> void:
	LedgerSupport.grant_skill(self, "player:1", TIDE, 50.0, "Tide Step")
	LedgerSupport.grant_skill(self, "player:1", ANSWER, 50.0, "Answering Cut")
	var capture := TestSupport.start_log_capture()
	SkillLedger.apply_grant("player:1", _child(), [TIDE, ANSWER])
	TestSupport.stop_log_capture(capture)
	(
		assert_bool(
			capture.lines.has("retire: Tide Step and Answering Cut retired by fuse into Undertow")
		)
		. is_true()
	)
