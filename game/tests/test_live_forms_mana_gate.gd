extends GdUnitTestSuite

# RFC 0015 B5 (#984), acceptance 3: every form inherits the skill's `costs.mana`
# gate in `EffectInterpreter.effective_spec`. An unpayable skill is not in
# `fired_skill_ids`, so no form folds, converts, pulses or regenerates. A payable
# control applies. Forms charge their mana once, on the existing gate.

const SKILL_ID := "skill:mana"
const MANA_COST := 50.0

var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:mana"))
	add_child(_player)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Grants `effects` as a skill costing `MANA_COST` mana, with the pool at `mana`.
func _grant_costed(effects: Array, mana: float) -> void:
	# The trigger (`dodge_burst`) must match, or the skill never fires and a
	# "not fired" case passes for the wrong reason. Prime first, then set the pool.
	TestSupport.prime_dodge_burst(_player)
	TestSupport.set_pools(_player, 100.0, mana)
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(
					effects, {"id": SKILL_ID, "costs": {"mana": MANA_COST}}
				)
			)
		)
		. is_true()
	)


func _read(verb: String) -> Dictionary:
	var spec := _player.verb_controller.verb_params.get_spec(verb)
	return EffectInterpreter.effective_spec(_player, verb, spec, TestSupport.make_ctx())


func test_chain_does_not_fold_when_mana_cannot_be_paid() -> void:
	_grant_costed([EffectSupport.chain(VerbParams.DODGE, VerbParams.STRIKE, 2)], 0.0)
	var read := _read(VerbParams.STRIKE)
	assert_array(read["fired_skill_ids"]).is_empty()
	assert_bool(read["spec"].has_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)).is_true()


func test_convert_carries_nothing_when_mana_cannot_be_paid() -> void:
	_grant_costed([EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 0.5)], 0.0)
	var read := _read(VerbParams.STRIKE)
	assert_array(read["fired_skill_ids"]).is_empty()
	assert_bool(read["spec"].has_meta(LiveForms.META_KEY)).is_false()


func test_aura_and_regen_do_not_fire_when_mana_cannot_be_paid() -> void:
	_grant_costed([EffectSupport.aura(120.0, 0.4), EffectSupport.regen("hp", 5.0, 3)], 0.0)
	var read := _read(VerbParams.STRIKE)
	assert_array(read["fired_skill_ids"]).is_empty()
	assert_array(read["timed_modifiers"]).is_empty()


## The payable control: the same forms, with the pool able to carry the cost.
func test_forms_apply_when_mana_is_payable() -> void:
	_grant_costed(
		[
			EffectSupport.convert(LiveForms.POOL_HP, LiveForms.POOL_WILL, 0.5),
			EffectSupport.regen("hp", 5.0, 3),
		],
		100.0
	)
	var read := _read(VerbParams.STRIKE)
	assert_array(read["fired_skill_ids"]).contains([SKILL_ID])
	assert_bool(read["spec"].has_meta(LiveForms.META_KEY)).is_true()
	assert_array(read["timed_modifiers"]).has_size(1)


## A simple-effect fold is what it was before B5, and the key order is unchanged.
func test_simple_effect_behaviour_is_unchanged() -> void:
	TestSupport.prime_dodge_burst(_player)
	TestSupport.set_pools(_player, 100.0, 100.0)
	var plain := TestSupport.make_effect_skill(
		[
			{
				"target": "verb.dodge.range",
				"op": "add",
				"value": 40,
				"when": null,
				"duration": "instant"
			}
		],
		{"id": SKILL_ID}
	)
	SkillLedger.apply_grant(_player.actor_id, plain)
	var spec := _player.verb_controller.verb_params.get_spec(VerbParams.DODGE)
	var read := EffectInterpreter.effective_spec(
		_player, VerbParams.DODGE, spec, TestSupport.make_ctx()
	)

	(
		assert_array(read.keys())
		. is_equal(
			[
				"spec",
				"skill_mana_cost",
				"fired_skill_ids",
				"strike_damage_type",
				"shapes",
				"timed_modifiers",
			]
		)
	)
	assert_float(read["spec"].range).is_equal_approx(spec.range + 40.0, 0.0001)
