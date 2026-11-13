extends GdUnitTestSuite

# RFC 0015 B5 (#984), acceptance 2b: the aura form. `AuraForm.pulse` shifts every
# non-player targetable body within `radius` px by `disposition_delta` (additive,
# clamped; Decision 1: positive is friendlier). The pulse fires only on a resolve
# where the skill fired, `_apply` was reached, the verb is a pulse verb, and the
# body is in combat (Decision 2). It records no defeat (Decision 3).

const EPSILON := 0.0001
const SKILL_ID := "skill:aura"

var _player: PlayerActor
var _hostile: EnemySquare


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:aura"))
	add_child(_player)
	_hostile = auto_free(TestSupport.make_enemy("enemy:aura"))
	add_child(_hostile)
	_player.global_position = Vector2.ZERO
	_hostile.global_position = Vector2(40.0, 0.0)
	_hostile.disposition = -0.5


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _grant(effects: Array) -> void:
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id, TestSupport.make_effect_skill(effects, {"id": SKILL_ID})
			)
		)
		. is_true()
	)


## Calls `AuraForm.pulse` directly for `verb`, with the read the gate would hand it.
func _pulse(verb: String) -> void:
	AuraForm.pulse(_player, [SKILL_ID], verb, TestSupport.make_ctx(), {})


func test_aura_positive_delta_moves_an_in_radius_hostile_toward_non_hostile() -> void:
	_grant([EffectSupport.aura(120.0, 0.4)])
	_hostile.disposition = -0.5
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(-0.1, EPSILON)


func test_aura_negative_delta_moves_an_in_radius_hostile_toward_more_hostile() -> void:
	_grant([EffectSupport.aura(120.0, -0.3)])
	_hostile.disposition = -0.5
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(-0.8, EPSILON)


func test_aura_skips_out_of_radius_bodies_and_players() -> void:
	_grant([EffectSupport.aura(120.0, 0.4)])
	_hostile.global_position = Vector2(400.0, 0.0)
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(-0.5, EPSILON)
	assert_float(_player.disposition).is_equal_approx(0.0, EPSILON)


## A `when` on target_kind is read per body: only the hostile shifts, not a neutral beside it.
func test_aura_when_is_read_per_body() -> void:
	var neutral: EnemySquare = auto_free(TestSupport.make_enemy("enemy:aura:neutral"))
	add_child(neutral)
	neutral.global_position = Vector2(-40.0, 0.0)
	neutral.disposition = 0.0
	_grant([EffectSupport.aura(120.0, 0.4, ContractFixtures.leaf("target_kind", "eq", "hostile"))])
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(-0.1, EPSILON)
	assert_float(neutral.disposition).is_equal_approx(0.0, EPSILON)


func test_aura_clamps_disposition_to_minus_one_and_one() -> void:
	_grant([EffectSupport.aura(120.0, 5.0)])
	_hostile.disposition = -0.5
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(1.0, EPSILON)


## The pulse calls no defeat hook: no XP, no D-DEFEATPAY refund.
func test_aura_records_no_defeat() -> void:
	var source := FileAccess.get_file_as_string("res://combat/aura_form.gd")
	for line: String in source.split("\n"):
		var code: String = SourceSweep.split_comment(line)[0]
		for forbidden: String in ["_record_hostile_defeat", "record_defeat", "run_state"]:
			assert_bool(code.contains(forbidden)).is_false()


## The pulse verbs are the turn actions less block and jump.
func test_aura_pulses_only_on_turn_action_verbs() -> void:
	_grant([EffectSupport.aura(120.0, 0.4)])
	for verb: String in VerbParams.VERB_IDS:
		_hostile.disposition = -0.5
		var combat_before := _player.verb_controller.is_in_combat()
		_pulse(verb)
		var shifted := absf(_hostile.disposition + 0.5) > EPSILON
		assert_bool(shifted).is_equal(AuraForm.pulse_verbs().has(verb) and combat_before)


## A pulse with no opponent in reach spends nothing and shifts nothing.
func test_aura_pulses_only_in_combat() -> void:
	_grant([EffectSupport.aura(120.0, 0.4)])
	_hostile.hp = 0.0
	_pulse(VerbParams.STRIKE)
	assert_float(_hostile.disposition).is_equal_approx(-0.5, EPSILON)


## Decision 8: the delta scales with proficiency.
func test_aura_delta_scales_with_proficiency() -> void:
	SkillLedger.apply_grant(
		_player.actor_id,
		TestSupport.make_effect_skill(
			[EffectSupport.aura(120.0, 0.4)], {"id": SKILL_ID, "proficiency": 50.0}
		)
	)
	_hostile.disposition = -0.5
	_pulse(VerbParams.STRIKE)
	var scale := EffectInterpreter.effect_scale_for_proficiency(50.0)
	assert_float(_hostile.disposition).is_equal_approx(-0.5 + 0.4 * scale, EPSILON)
