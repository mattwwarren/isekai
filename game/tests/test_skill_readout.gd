extends GdUnitTestSuite

# `SkillReadout` (#782) is pure: the displayed percent, the step a percent sits
# in, the Build row texts, the fire line and the notices a ledger change earns.
# Every string is asserted exactly, so a template edit fails here first. The
# watcher that floats the notices is `test_skill_notices.gd`; the fire line on
# screen is `test_skill_fire_notice.gd`.

const ACTOR := "player:readout"
const PARENT := "skill:test"
const CHILD := "skill:child"


func before_test() -> void:
	SkillLedger.clear()


func after_test() -> void:
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_percent_rounds_half_away_from_zero() -> void:
	assert_int(SkillReadout.percent(_tide(24.6))).is_equal(25)
	assert_int(SkillReadout.percent(_tide(74.5))).is_equal(75)
	assert_int(SkillReadout.percent(_tide(0.4))).is_equal(0)
	assert_str(SkillReadout.percent_text(_tide(24.6))).is_equal("25%")
	assert_str(SkillReadout.percent_text(_tide(0.4))).is_equal("0%")


func test_step_of_counts_whole_quarters_and_clamps_at_four() -> void:
	var expected := {24: 0, 25: 1, 49: 1, 50: 2, 74: 2, 75: 3, 100: 4, 130: 4}
	for percent: int in expected:
		(
			assert_int(SkillReadout.step_of(percent))
			. override_failure_message("step_of(%d)" % percent)
			. is_equal(int(expected[percent]))
		)


func test_the_constants_and_templates_are_pinned() -> void:
	assert_int(SkillReadout.EVOLVE_READY_PERCENT % SkillReadout.STEP_PERCENT).is_equal(0)
	assert_int(SkillReadout.STEP_PERCENT).is_equal(25)
	assert_int(SkillReadout.MAX_STEP).is_equal(4)
	assert_int(SkillReadout.EVOLVE_READY_PERCENT).is_equal(75)
	assert_str(SkillReadout.STEP_NOTICE).is_equal("%s reached %d%%")
	assert_str(SkillReadout.EVOLVE_READY_NOTICE).is_equal("%s reached %d%% and can now evolve")
	assert_str(SkillReadout.EVOLVED_NOTICE).is_equal("%s evolved into %s")
	assert_str(SkillReadout.FUSED_NOTICE).is_equal("%s and %s fused into %s")
	assert_str(SkillReadout.FIRE_LINE).is_equal("%s: %s")
	assert_str(SkillReadout.NO_EFFECTS).is_equal("no readable effects")


func test_crossing_into_the_first_step_names_twenty_five() -> void:
	assert_array(_step(24.4, 24.6)).is_equal(["Tide Step reached 25%"])


func test_a_move_inside_one_step_says_nothing() -> void:
	assert_array(_step(25.0, 25.4)).is_empty()
	assert_array(_step(24.6, 25.4)).is_empty()


func test_each_step_names_its_band_boundary() -> void:
	assert_array(_step(10.0, 60.0)).is_equal(["Tide Step reached 50%"])
	assert_array(_step(60.0, 80.0)).is_equal(["Tide Step reached 75% and can now evolve"])
	assert_array(_step(80.0, 100.0)).is_equal(["Tide Step reached 100%"])
	assert_array(_step(74.4, 74.6)).is_equal(["Tide Step reached 75% and can now evolve"])


func test_a_jump_over_several_steps_names_only_the_highest() -> void:
	assert_array(_step(0.0, 100.0)).is_equal(["Tide Step reached 100%"])


func test_a_fall_says_nothing_and_the_re_rise_notifies_again() -> void:
	assert_array(_step(80.0, 60.0)).is_empty()
	assert_array(_step(60.0, 80.0)).is_equal(["Tide Step reached 75% and can now evolve"])


## The oracle evolves a skill once (`skill_service.py`, `evolved_at`), so a
## skill whose child is already held says plain "reached 75%" when it climbs
## back there after a drain: "can now evolve" would be a promise the oracle
## will not keep.
func test_an_already_evolved_skill_reaching_seventy_five_does_not_promise_again() -> void:
	var child := _child({"lineage": [PARENT]})
	var lines := SkillReadout.notices_between(
		[_tide(60.0), child], [_tide(80.0), child], {PARENT: true, CHILD: true}
	)

	assert_array(lines).is_equal(["Tide Step reached 75%"])


func test_a_skill_that_was_not_held_before_or_has_not_settled_says_nothing() -> void:
	assert_array(SkillReadout.notices_between([], [_tide(80.0)], {PARENT: true})).is_empty()
	assert_array(SkillReadout.notices_between([_tide(10.0)], [_tide(80.0)], {})).is_empty()
	(
		assert_array(
			SkillReadout.notices_between([_tide(10.0)], [_tide(80.0)], {"skill:other": true})
		)
		. is_empty()
	)


func test_a_child_of_a_held_settled_parent_is_an_evolution() -> void:
	var lines := SkillReadout.notices_between(
		[_tide(80.0)], [_tide(80.0), _child({"lineage": [PARENT]})], {PARENT: true}
	)

	assert_array(lines).is_equal(["Tide Step evolved into Riptide"])


func test_a_new_skill_is_an_evolution_only_off_a_held_settled_parent() -> void:
	var held := [_tide(80.0)]
	var settled := {PARENT: true}
	# The parent was never held.
	(
		assert_array(SkillReadout.notices_between([], [_child({"lineage": [PARENT]})], settled))
		. is_empty()
	)
	# A grandchild whose last lineage id is not held.
	(
		assert_array(
			SkillReadout.notices_between(
				held, held + [_child({"lineage": [PARENT, "skill:missing"]})], settled
			)
		)
		. is_empty()
	)
	# A first-generation skill.
	(
		assert_array(SkillReadout.notices_between(held, held + [_child({"lineage": []})], settled))
		. is_empty()
	)
	# The parent has not settled.
	(
		assert_array(SkillReadout.notices_between(held, held + [_child({"lineage": [PARENT]})], {}))
		. is_empty()
	)


func test_steps_come_first_then_evolutions_each_in_ledger_order() -> void:
	var a := TestSupport.make_skill({"id": "skill:a", "name": "A", "proficiency": 20.0})
	var b := TestSupport.make_skill({"id": "skill:b", "name": "B", "proficiency": 40.0})
	var p := TestSupport.make_skill({"id": "skill:p", "name": "P", "proficiency": 80.0})
	var a_later := TestSupport.make_skill({"id": "skill:a", "name": "A", "proficiency": 30.0})
	var c := TestSupport.make_skill({"id": "skill:c", "name": "C", "lineage": ["skill:p"]})
	var settled := {"skill:a": true, "skill:b": true, "skill:p": true}

	var lines := SkillReadout.notices_between([a, b, p], [a_later, b, p, c], settled)

	assert_array(lines).is_equal(["A reached 25%", "P evolved into C"])


func test_notices_between_returns_a_typed_string_array() -> void:
	var lines := SkillReadout.notices_between([_tide(10.0)], [_tide(30.0)], {PARENT: true})

	assert_int(lines.get_typed_builtin()).is_equal(TYPE_STRING)


func test_rows_for_reads_one_actors_ledger_in_order() -> void:
	var granted := LedgerSupport.grant_many(self, ACTOR, 3)
	LedgerSupport.grant_skill(self, "player:other", "skill:elsewhere", 50.0)

	var rows := SkillReadout.rows_for(ACTOR)

	assert_int(rows.size()).is_equal(3)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		assert_str(str(row["id"])).is_equal(str(granted[index]["id"]))
		assert_str(str(row["name"])).is_equal("Skill %02d" % index)
		assert_str(str(row["percent_text"])).is_equal(SkillReadout.percent_text(granted[index]))
		assert_str(str(row["effects_text"])).is_equal("Increases dodge reach by %d" % (index + 1))


## No contract-valid skill reads as no effects (`effects` has `minItems: 1`), so
## the fallback is pinned on a hand-built entry: an unknown form reads as "".
func test_an_unreadable_skill_gets_the_fallback_text_and_a_bare_fire_line() -> void:
	var blank := _tide(10.0)
	blank["effects"] = []

	assert_str(SkillReadout.effects_text(blank)).is_equal(SkillReadout.NO_EFFECTS)
	assert_str(SkillReadout.fire_line(blank)).is_equal("Tide Step")


func test_the_fire_line_is_the_name_and_the_card_effects_line() -> void:
	assert_str(SkillReadout.fire_line(_tide(100.0))).is_equal(
		"Tide Step: Increases dodge cooldown by 1 turn"
	)


func test_find_skill_returns_empty_when_absent() -> void:
	assert_dict(SkillReadout.find_skill([_tide(10.0)], "skill:none")).is_empty()
	assert_str(str(SkillReadout.find_skill([_tide(10.0)], PARENT)["name"])).is_equal("Tide Step")


func _tide(proficiency: float) -> Dictionary:
	return TestSupport.make_skill({"proficiency": proficiency})


func _child(overrides: Dictionary) -> Dictionary:
	var base := {"id": CHILD, "name": "Riptide", "proficiency": 0.0}
	for key in overrides:
		base[key] = overrides[key]
	return TestSupport.make_skill(base)


func _step(from: float, to: float) -> Array[String]:
	return SkillReadout.notices_between([_tide(from)], [_tide(to)], {PARENT: true})


## RFC 0015 B6: a fused child's lineage ends in both parents, and both are gone
## from `after`. It reads as the pair fused, never as the younger parent evolving.
func test_a_fused_child_reads_as_a_fusion_of_both_parents() -> void:
	var tide := TestSupport.make_skill({"id": LedgerSupport.FUSE_ELDER_ID, "name": "Tide Step"})
	var answer := TestSupport.make_skill(
		{"id": LedgerSupport.FUSE_YOUNGER_ID, "name": "Answering Cut"}
	)
	var undertow := (
		TestSupport
		. make_skill(
			{
				"id": "skill:undertow",
				"name": "Undertow",
				"lineage":
				["skill:wave-sense", LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID],
			}
		)
	)
	var lines := SkillReadout.notices_between(
		[tide, answer],
		[undertow],
		{LedgerSupport.FUSE_ELDER_ID: true, LedgerSupport.FUSE_YOUNGER_ID: true}
	)
	assert_array(lines).is_equal(["Tide Step and Answering Cut fused into Undertow"])


## The evolve notice is unchanged when only the last parent is in play: a parent
## that is still held after the grant is an evolution, not a fusion.
func test_an_evolution_still_reads_as_evolved_into() -> void:
	var tide := TestSupport.make_skill({"id": "skill:tide-step", "name": "Tide Step"})
	var riptide := (
		TestSupport
		. make_skill(
			{
				"id": "skill:riptide",
				"name": "Riptide",
				"lineage": ["skill:tide-step"],
			}
		)
	)
	var lines := SkillReadout.notices_between([tide], [tide, riptide], {"skill:tide-step": true})
	assert_array(lines).is_equal(["Tide Step evolved into Riptide"])


## RFC 0015 B6 leftover: a fuse with only one parent settled, or only the younger
## held, must not read "Younger evolved into ..." -- the younger was retired.
func test_a_fuse_with_the_elder_unsettled_is_silent_not_evolved() -> void:
	var elder := TestSupport.make_skill({"id": LedgerSupport.FUSE_ELDER_ID, "name": "Tide Step"})
	var younger := TestSupport.make_skill(
		{"id": LedgerSupport.FUSE_YOUNGER_ID, "name": "Answering Cut"}
	)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	var settled := {LedgerSupport.FUSE_YOUNGER_ID: true}
	var lines := SkillReadout.notices_between([elder, younger], [child], settled)
	assert_array(lines).is_empty()


func test_a_fuse_with_only_the_younger_held_is_silent() -> void:
	var younger := TestSupport.make_skill(
		{"id": LedgerSupport.FUSE_YOUNGER_ID, "name": "Answering Cut"}
	)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	var lines := SkillReadout.notices_between(
		[younger], [child], {LedgerSupport.FUSE_YOUNGER_ID: true}
	)
	assert_array(lines).is_empty()


func test_a_fuse_whose_parents_are_absent_from_before_is_silent() -> void:
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	assert_array(SkillReadout.notices_between([], [child], {})).is_empty()


func test_a_fuse_with_both_parents_unsettled_is_silent() -> void:
	var elder := TestSupport.make_skill({"id": LedgerSupport.FUSE_ELDER_ID, "name": "Tide Step"})
	var younger := TestSupport.make_skill(
		{"id": LedgerSupport.FUSE_YOUNGER_ID, "name": "Answering Cut"}
	)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	assert_array(SkillReadout.notices_between([elder, younger], [child], {})).is_empty()


func test_a_step_line_from_another_skill_precedes_the_fuse_line() -> void:
	var elder := TestSupport.make_skill({"id": LedgerSupport.FUSE_ELDER_ID, "name": "Tide Step"})
	var younger := TestSupport.make_skill(
		{"id": LedgerSupport.FUSE_YOUNGER_ID, "name": "Answering Cut"}
	)
	var third := TestSupport.make_skill(
		{"id": "skill:riptide", "name": "Riptide", "proficiency": 30.0}
	)
	var rising := TestSupport.make_skill(
		{"id": "skill:riptide", "name": "Riptide", "proficiency": 60.0}
	)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	var settled := {
		LedgerSupport.FUSE_ELDER_ID: true,
		LedgerSupport.FUSE_YOUNGER_ID: true,
		"skill:riptide": true,
	}
	var lines := SkillReadout.notices_between([elder, younger, third], [rising, child], settled)
	assert_array(lines).is_equal(
		["Riptide reached 50%", "Tide Step and Answering Cut fused into Undertow"]
	)


## The evolve notice needs the parent still held in `after`: a parent that left
## in the same scan is a retire, not an evolution, so nothing reads.
func test_a_single_parent_that_left_the_ledger_is_not_an_evolution() -> void:
	var tide := TestSupport.make_skill({"id": "skill:tide-step", "name": "Tide Step"})
	var child := TestSupport.make_skill(
		{"id": "skill:riptide", "name": "Riptide", "lineage": ["skill:tide-step"]}
	)
	(
		assert_array(SkillReadout.notices_between([tide], [child], {"skill:tide-step": true}))
		. is_empty()
	)
