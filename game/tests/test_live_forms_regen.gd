extends GdUnitTestSuite

# RFC 0015 B5 (#984), acceptance 2c: per-turn regeneration. `resource.hp.regen` and
# `resource.will.regen` are timed `add` entries in `Actor.stat_modifiers`; each
# own `TimelineClock.advance` restores `delta`, capped at max, only while hp > 0
# (`RegenTick`). The entry list is capped at `StatModifiers.MAX_ENTRIES`.

const EPSILON := 0.0001
const SKILL_ID := "skill:regen"

var _body: PlayerActor
var _clock: TimelineClock


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_body = auto_free(TestSupport.make_player("player:regen"))
	add_child(_body)
	_body.global_position = Vector2.ZERO
	_body.hp_max = 100.0
	_body.hp = 40.0
	_body.will_max = 100.0
	_body.will = 40.0
	_clock = TimelineClock.new()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Applies `effects` at `scale` the way `VerbController` would on a fire.
func _apply_effects(effects: Array, scale := 1.0) -> void:
	EffectSupport.apply_effects(_body, SKILL_ID, effects, scale)


# --- running_regens (RFC 0018 H2, #1085) ----------------------------------------


func test_running_regens_is_empty_with_no_regen_entry() -> void:
	assert_array(LiveForms.running_regens(_body)).is_empty()


func test_running_regens_counts_the_restores_left_then_drops_at_expiry() -> void:
	_apply_effects([EffectSupport.regen("hp", 5.0, 3)])
	assert_array(LiveForms.running_regens(_body)).is_equal([{"pool": "hp", "turns_left": 3}])
	_clock.advance(_body)
	assert_array(LiveForms.running_regens(_body)).is_equal([{"pool": "hp", "turns_left": 2}])
	_clock.advance(_body)
	assert_array(LiveForms.running_regens(_body)).is_equal([{"pool": "hp", "turns_left": 1}])
	_clock.advance(_body)
	assert_array(LiveForms.running_regens(_body)).is_empty()


func test_running_regens_names_the_will_pool() -> void:
	_apply_effects([EffectSupport.regen("will", 5.0, 2)])
	assert_array(LiveForms.running_regens(_body)).is_equal([{"pool": "will", "turns_left": 2}])


func test_two_regens_on_one_pool_give_one_row_with_the_larger_remaining() -> void:
	EffectSupport.apply_effects(_body, "skill:a", [EffectSupport.regen("hp", 5.0, 2)])
	EffectSupport.apply_effects(_body, "skill:b", [EffectSupport.regen("hp", 5.0, 5)])
	assert_array(LiveForms.running_regens(_body)).is_equal([{"pool": "hp", "turns_left": 5}])


func test_running_regens_never_returns_an_attribute_or_a_rider_entry() -> void:
	_apply_effects([EffectSupport.timed("attr.str", "add", 2.0, 3)])
	StatModifiers.set_timed(_body, "rider:heat", 0, "attr.con", -3.0, 3)
	assert_int(_body.stat_modifiers.size()).is_equal(2)
	assert_array(LiveForms.running_regens(_body)).is_empty()


## Built by hand: no clock advanced this body, so a live entry is always ahead of it.
func test_running_regens_skips_an_entry_at_or_below_the_turn_count() -> void:
	_body.turns_taken = 4
	_body.stat_modifiers = [
		{
			StatModifiers.ENTRY_SKILL_KEY: SKILL_ID,
			StatModifiers.ENTRY_EFFECT_KEY: 0,
			StatModifiers.ENTRY_TARGET_KEY: StatModifiers.HP_REGEN_TARGET,
			StatModifiers.ENTRY_DELTA_KEY: 5.0,
			StatModifiers.ENTRY_UNTIL_TURN_KEY: 4,
		}
	]
	assert_array(LiveForms.running_regens(_body)).is_empty()


func test_hp_regen_five_for_three_turns_restores_fifteen_over_three_own_turns() -> void:
	_apply_effects([EffectSupport.regen("hp", 5.0, 3)])

	_clock.advance(_body)
	assert_float(_body.hp).is_equal_approx(45.0, EPSILON)
	_clock.advance(_body)
	assert_float(_body.hp).is_equal_approx(50.0, EPSILON)
	_clock.advance(_body)
	assert_float(_body.hp).is_equal_approx(55.0, EPSILON)
	_clock.advance(_body)
	assert_float(_body.hp).is_equal_approx(55.0, EPSILON)
	assert_array(_body.stat_modifiers).is_empty()


func test_will_regen_restores_will() -> void:
	_apply_effects([EffectSupport.regen("will", 5.0, 2)])

	_clock.advance(_body)

	assert_float(_body.will).is_equal_approx(45.0, EPSILON)


func test_regen_is_capped_at_the_maximum() -> void:
	_body.hp = 98.0
	_apply_effects([EffectSupport.regen("hp", 5.0, 3)])

	_clock.advance(_body)

	assert_float(_body.hp).is_equal_approx(100.0, EPSILON)


func test_regen_never_raises_a_downed_body_from_zero_hp() -> void:
	_body.hp = 0.0
	_apply_effects([EffectSupport.regen("hp", 5.0, 3)])

	_clock.advance(_body)

	assert_float(_body.hp).is_equal_approx(0.0, EPSILON)


func test_will_regen_never_raises_a_downed_body() -> void:
	_body.hp = 0.0
	_body.will = 40.0
	_apply_effects([EffectSupport.regen("will", 5.0, 3)])

	_clock.advance(_body)

	assert_float(_body.will).is_equal_approx(40.0, EPSILON)


func test_regen_refire_refreshes_and_does_not_stack() -> void:
	_apply_effects([EffectSupport.regen("hp", 5.0, 2)])
	_apply_effects([EffectSupport.regen("hp", 5.0, 2)])

	assert_array(_body.stat_modifiers).has_size(1)


## Decision 8: regen scales with proficiency through `prepare`.
func test_regen_scales_with_proficiency() -> void:
	var scale := EffectInterpreter.effect_scale_for_proficiency(50.0)
	_apply_effects([EffectSupport.regen("hp", 5.0, 2)], scale)

	_clock.advance(_body)

	assert_float(_body.hp).is_equal_approx(40.0 + 5.0 * scale, EPSILON)


func test_regen_mul_set_negative_and_non_turn_durations_are_inert() -> void:
	var inert := [
		EffectSupport.timed("resource.hp.regen", "mul", 2.0, 3),
		EffectSupport.timed("resource.hp.regen", "set", 9.0, 3),
		EffectSupport.regen("hp", -5.0, 3),
		EffectSupport.timed("resource.hp.regen", "add", 5.0, 0),
	]
	for effect: Dictionary in inert:
		assert_dict(StatModifiers.prepare(SKILL_ID, 0, effect, 1.0, {}, {})).is_empty()


func test_regen_is_cleared_with_stat_modifiers_on_death() -> void:
	_apply_effects([EffectSupport.regen("hp", 5.0, 3)])

	StatModifiers.clear(_body)

	assert_array(_body.stat_modifiers).is_empty()


## Decision 13: the list is bounded at MAX_ENTRIES and the oldest is dropped.
func test_stat_modifier_entries_are_capped_at_the_budget_dropping_the_oldest() -> void:
	var cap := StatModifiers.MAX_ENTRIES
	for index: int in cap + 3:
		var prepared := StatModifiers.prepare(
			"skill:cap:%d" % index, 0, EffectSupport.regen("hp", 1.0, 5), 1.0, {}, {}
		)
		StatModifiers.apply(_body, [prepared])

	assert_array(_body.stat_modifiers).has_size(cap)
	assert_str(str(_body.stat_modifiers[0]["skill"])).is_equal("skill:cap:3")


## A dropped `resource.hp.max` entry gives its delta back.
func test_a_dropped_maximum_entry_is_reversed() -> void:
	var before := _body.hp_max
	_apply_effects([EffectSupport.timed("resource.hp.max", "add", 20.0, 9)])
	assert_float(_body.hp_max).is_equal_approx(before + 20.0, EPSILON)
	for index: int in StatModifiers.MAX_ENTRIES:
		var prepared := StatModifiers.prepare(
			"skill:fill:%d" % index, 0, EffectSupport.regen("hp", 1.0, 5), 1.0, {}, {}
		)
		StatModifiers.apply(_body, [prepared])

	assert_float(_body.hp_max).is_equal_approx(before, EPSILON)
