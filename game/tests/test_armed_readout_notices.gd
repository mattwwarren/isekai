extends GdUnitTestSuite

## The Armed screen's readout and the unarmed-grant notice (RFC 0016 B2): a
## trigger in plain words off its motif document, a cost line, the armed rows in
## fire order, and "held unarmed" floated once a new skill has settled and is not
## in the body's armed list. Kept beside `test_armed_screen.gd` as one B2 group.

const ACTOR := "player:readout-armed"
const SEED := 20261116
const UNRESOLVED := "skill:no-such-motif"

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)


func after_test() -> void:
	await get_tree().process_frame
	SkillLedger.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func _with_trigger(trigger: String) -> Dictionary:
	return TestSupport.make_skill({"trigger": trigger})


func test_a_sequence_trigger_joins_its_verbs_with_then() -> void:
	assert_str(SkillReadout.trigger_text(_with_trigger("dodge_then_strike"))).is_equal(
		"Trigger: dodge then strike"
	)


func test_a_social_trigger_reads_its_steps_in_order() -> void:
	assert_str(SkillReadout.trigger_text(_with_trigger("deceive_after_soothe"))).is_equal(
		"Trigger: soothe then deceive"
	)


func test_a_frequency_trigger_reads_verb_and_count() -> void:
	assert_str(SkillReadout.trigger_text(_with_trigger("dodge_burst"))).is_equal(
		"Trigger: dodge x3"
	)


func test_a_context_trigger_reads_as_under_a_condition() -> void:
	assert_str(SkillReadout.trigger_text(_with_trigger("dodge_low_hp"))).is_equal(
		"Trigger: dodge, under a condition"
	)


func test_an_unresolvable_trigger_reads_as_none_it_can_match() -> void:
	assert_str(SkillReadout.trigger_text(_with_trigger(UNRESOLVED))).is_equal(
		"Trigger: none it can match"
	)


func test_a_skill_with_no_mana_cost_reads_no_mana_cost() -> void:
	assert_str(SkillReadout.cost_text(TestSupport.make_skill())).is_equal(SkillReadout.NO_COST_TEXT)


func test_armed_rows_list_armed_first_in_order_then_the_rest() -> void:
	_arena.run_state._seed_armed_for(_player)
	for skill_id: String in ["skill:a", "skill:b", "skill:c"]:
		LedgerSupport.grant_skill(self, ACTOR, skill_id, 0.0)
	var rows := SkillReadout.armed_rows(ACTOR, ["skill:b", "skill:a"])
	var ids: Array = []
	for row: Dictionary in rows:
		ids.append(str(row["id"]))
	assert_array(ids).is_equal(["skill:b", "skill:a", "skill:c"])
	assert_bool(bool(rows[0]["armed"])).is_true()
	assert_int(int(rows[0]["order"])).is_equal(1)
	assert_int(int(rows[1]["order"])).is_equal(2)
	assert_bool(bool(rows[2]["armed"])).is_false()
	assert_int(int(rows[2]["order"])).is_equal(0)
	(
		assert_array(rows[0].keys())
		. contains_exactly_in_any_order(
			[
				"id",
				"name",
				"percent_text",
				"trigger_text",
				"effects_text",
				"cost_text",
				"armed",
				"order",
			]
		)
	)


func test_held_unarmed_is_false_for_a_body_with_no_hand() -> void:
	assert_bool(SkillReadout.held_unarmed(null, "skill:c")).is_false()
	assert_bool(SkillReadout.held_unarmed(["skill:a"], "skill:c")).is_true()
	assert_bool(SkillReadout.held_unarmed(["skill:c"], "skill:c")).is_false()


## A new skill past the cap floats once it has settled, and only then.
func test_a_new_unarmed_skill_floats_held_unarmed_after_it_settles() -> void:
	_arena.run_state._seed_armed_for(_player)
	LedgerSupport.grant_skill(self, ACTOR, "skill:a", 0.0, "Tide Step")
	LedgerSupport.grant_skill(self, ACTOR, "skill:b", 0.0, "Ember Step")
	var notices: SkillNotices = auto_free(SkillNotices.new())
	notices.owner_actor = _player
	notices.scan(0)
	LedgerSupport.grant_skill(self, ACTOR, "skill:c", 0.0, "Reed Step")
	notices.scan(1000)
	notices.scan(1000 + SkillNotices.SETTLE_MS - 1)
	assert_array(LedgerSupport.floating_texts()).is_empty()
	notices.scan(1000 + SkillNotices.SETTLE_MS)
	assert_array(LedgerSupport.floating_texts()).is_equal(
		[SkillReadout.UNARMED_NOTICE % "Reed Step"]
	)
	notices.scan(1000 + SkillNotices.SETTLE_MS * 2)
	assert_array(LedgerSupport.floating_texts()).is_equal(
		[SkillReadout.UNARMED_NOTICE % "Reed Step"]
	)


func test_a_body_with_no_hand_floats_nothing_unarmed() -> void:
	LedgerSupport.grant_skill(self, ACTOR, "skill:a", 0.0, "Tide Step")
	var notices: SkillNotices = auto_free(SkillNotices.new())
	notices.owner_actor = _player
	notices.scan(0)
	LedgerSupport.grant_skill(self, ACTOR, "skill:b", 0.0, "Ember Step")
	notices.scan(1000)
	notices.scan(1000 + SkillNotices.SETTLE_MS)
	assert_array(LedgerSupport.floating_texts()).is_empty()
