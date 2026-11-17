extends GdUnitTestSuite

# RFC 0015 B5 (#984), acceptance 2a: the convert form. `LiveForms.fold` carries a
# skill's `{form: convert, from, to, ratio}` on the effective spec's meta;
# `LiveForms.convert` moves `ratio` of the landed loss from `from` to `to`.
# `to == will` is floored at `LiveForms.WILL_FLOOR` (Decision 4); `to == hp` uses
# the damage door (`StrikeSwing.deal`) with no rider.

const EPSILON := 0.0001
const SKILL_ID := "skill:convert"

var _attacker: PlayerActor
var _target: EnemySquare


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_attacker = auto_free(TestSupport.make_player("player:convert"))
	add_child(_attacker)
	_target = auto_free(TestSupport.make_enemy("enemy:convert"))
	add_child(_target)
	_target.global_position = Vector2(40.0, 0.0)
	_target.hp_max = 100.0
	_target.hp = 100.0
	_target.will_max = 100.0
	_target.will = 50.0


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A spec carrying the converts `effects` fold to on `attacker` for a strike.
func _folded_spec(effects: Array, proficiency := 100.0) -> VerbSpec:
	(
		assert_bool(
			SkillLedger.apply_grant(
				_attacker.actor_id,
				TestSupport.make_effect_skill(effects, {"id": SKILL_ID, "proficiency": proficiency})
			)
		)
		. is_true()
	)
	var spec := _attacker.verb_controller.verb_params.get_spec(VerbParams.STRIKE).duplicate()
	LiveForms.fold(_attacker, spec, VerbParams.STRIKE, [SKILL_ID])
	return spec


func test_convert_hp_to_will_at_half_removes_half_the_strike_hp_damage_from_will() -> void:
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 0.5)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_HP, 10.0)

	assert_float(_target.will).is_equal_approx(45.0, EPSILON)
	assert_float(_target.hp).is_equal_approx(100.0, EPSILON)


## `deal` records the killer and takes the HP; it adds no exhaustion (D-EXHAUST);
## no blow verb is on record.
func test_convert_will_to_hp_uses_the_damage_door_and_adds_no_exhaustion() -> void:
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_WILL, LiveForms.POOL_HP, 1.0)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_WILL, 20.0)

	assert_float(_target.hp).is_equal_approx(80.0, EPSILON)
	assert_float(_target.exhaustion_component.percent()).is_equal(0.0)


## The lethal variant records the killer, which is what the damage door does.
func test_convert_will_to_hp_lethal_records_the_killer() -> void:
	_target.hp = 10.0
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_WILL, LiveForms.POOL_HP, 1.0)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_WILL, 20.0)

	assert_float(_target.hp).is_equal_approx(0.0, EPSILON)
	assert_str(_target.last_killer_id).is_equal(_attacker.actor_id)


func test_convert_ignores_a_same_pool_convert() -> void:
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_HP, 1.0)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_HP, 10.0)

	assert_float(_target.hp).is_equal_approx(100.0, EPSILON)
	assert_float(_target.will).is_equal_approx(50.0, EPSILON)


func test_two_converts_sum_and_floor_at_will_floor() -> void:
	_target.will = 3.0
	var spec := _folded_spec(
		[
			EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 1.0),
			EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 1.0),
		]
	)

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_HP, 5.0)

	assert_float(_target.will).is_equal_approx(LiveForms.WILL_FLOOR, EPSILON)


## Decision 4: a convert into will never empties it and starts no break.
func test_convert_to_will_floors_at_will_floor_and_starts_no_break() -> void:
	_target.will = 10.0
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 1.0)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_HP, 50.0)

	assert_float(_target.will).is_equal_approx(LiveForms.WILL_FLOOR, EPSILON)
	assert_bool(_target.is_will_broken()).is_false()
	assert_str(_target.will_break_state).is_empty()


func test_convert_to_will_never_raises_a_will_already_under_the_floor() -> void:
	_target.will = 0.5
	var spec := _folded_spec([EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 1.0)])

	LiveForms.convert(_attacker, spec, _target, LiveForms.POOL_HP, 1.0)

	assert_float(_target.will).is_equal_approx(0.5, EPSILON)


## Decision 8: the ratio scales by proficiency like every numeric effect.
func test_convert_ratio_scales_with_proficiency() -> void:
	var spec := _folded_spec(
		[EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 0.5)], 50.0
	)
	var scaled := 0.5 * EffectInterpreter.effect_scale_for_proficiency(50.0)
	var entries: Array = spec.get_meta(LiveForms.META_KEY, [])
	assert_float(float(entries[0]["ratio"])).is_equal_approx(scaled, EPSILON)
