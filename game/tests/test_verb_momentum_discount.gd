extends GdUnitTestSuite

# Acceptance 1 of RFC 0015 B4 (proposal D-MOMENTUM): repeating one decision verb
# discounts its body cost by min(0.4, 0.1 x streak), applied after D-VERBMOD and
# the skill fold. Mana is never discounted.

const STRIKE_COST := 15.0
const DODGE_COST := 22.0
const RATES := [1.0, 0.9, 0.8, 0.7, 0.6, 0.6, 0.6]

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	MomentumSupport.toughen(_enemy)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _strike(aim: Dictionary = {}) -> Dictionary:
	var full := {"target": _enemy}
	for key in aim:
		full[key] = aim[key]
	return MomentumSupport.press(_player, VerbParams.STRIKE, full)


func _build_run(count: int) -> void:
	for _index in count:
		_strike()


## `count` back-to-back dodges, so the next one stands at streak `count` with
## `dodge_burst` (three dodges in three turns) matched behind it. A skill granted
## on that trigger fires on the next dodge, not on a strike.
func _dodge_run(count: int) -> void:
	for _index in count:
		_player.verb_controller.resolve(VerbParams.DODGE, {})


func _cost_effect(op: String, value: float) -> Dictionary:
	return _fold_effect("verb.dodge.cost", op, value)


func _fold_effect(target: String, op: String, value: float) -> Dictionary:
	return {
		"target": target,
		"op": op,
		"value": value,
		"when": null,
		"duration": "instant",
	}


func test_five_strikes_charge_full_then_ninety_eighty_seventy_sixty_percent() -> void:
	var expected := [15.0, 13.5, 12.0, 10.5, 9.0]
	for index in expected.size():
		var pressed := _strike()
		assert_str(str(pressed["event"]["outcome"])).is_equal("success")
		(
			assert_float(pressed["body_delta"])
			. override_failure_message("strike %d" % (index + 1))
			. is_equal_approx(expected[index], 0.001)
		)


func test_the_discount_caps_at_forty_percent_on_the_sixth_and_seventh_strike() -> void:
	for index in RATES.size():
		var pressed := _strike()
		(
			assert_float(pressed["body_delta"])
			. override_failure_message("strike %d" % (index + 1))
			. is_equal_approx(STRIKE_COST * RATES[index], 0.001)
		)


func test_the_discount_table_is_capped_on_the_discount_not_the_streak() -> void:
	assert_float(VerbMomentumComponent.discount_for(0)).is_equal_approx(0.0, 0.0001)
	assert_float(VerbMomentumComponent.discount_for(1)).is_equal_approx(0.1, 0.0001)
	assert_float(VerbMomentumComponent.discount_for(4)).is_equal_approx(0.4, 0.0001)
	assert_float(VerbMomentumComponent.discount_for(5)).is_equal_approx(0.4, 0.0001)
	assert_float(VerbMomentumComponent.discount_for(50)).is_equal_approx(0.4, 0.0001)


func test_a_plain_strike_at_streak_four_leaves_mana_untouched() -> void:
	_build_run(4)
	var pressed := _strike()
	(
		assert_int(int(pressed["event"]["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD]))
		. is_equal(4)
	)
	assert_float(pressed["mana_delta"]).is_equal_approx(0.0, 0.001)


func test_an_infused_strike_at_streak_four_still_charges_half_the_authored_cost() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_build_run(4)
	var pressed := _strike({"infusion": "heat"})
	assert_str(str(pressed["event"]["ctx"]["infused_type"])).is_equal("heat")
	assert_float(pressed["body_delta"]).is_equal_approx(STRIKE_COST * 0.6, 0.001)
	assert_float(pressed["mana_delta"]).is_equal_approx(
		VerbPayment.INFUSION_MANA_SHARE * STRIKE_COST, 0.001
	)


func test_a_fired_skills_mana_cost_is_unchanged_at_streak_four() -> void:
	# A fold rather than a `shape`: a shape lays heat terrain under its caster, and
	# the HP damage that deals would reset the run for another reason.
	var reach := _fold_effect("verb.dodge.range", "add", 1.0)
	var skill := TestSupport.make_effect_skill(
		[reach], {"id": "skill:paid", "costs": {"mana": 10.0}}
	)
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	_dodge_run(4)
	_player.mana_component.reset()
	var pressed := MomentumSupport.press(_player, VerbParams.DODGE, {})
	assert_array(pressed["event"]["skills_fired"]).contains(["skill:paid"])
	(
		assert_int(int(pressed["event"]["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD]))
		. is_equal(4)
	)
	assert_float(pressed["mana_delta"]).is_equal_approx(10.0, 0.001)
	assert_float(pressed["body_delta"]).is_equal_approx(DODGE_COST * 0.6, 0.001)


func test_the_discount_lands_after_the_verb_modifier_offset() -> void:
	_player.verb_controller.verb_modifiers = {VerbParams.STRIKE: {"cost": 5.0}}
	var base := MomentumSupport.cost(_player, VerbParams.STRIKE)
	assert_float(base).is_equal_approx(STRIKE_COST + 5.0, 0.001)
	_build_run(2)
	var pressed := _strike()
	assert_float(pressed["body_delta"]).is_equal_approx((STRIKE_COST + 5.0) * 0.8, 0.001)


func test_a_skill_mul_on_the_verb_cost_is_applied_before_the_discount() -> void:
	assert_bool(TestSupport.grant_to(_player, [_cost_effect("mul", 0.5)], "skill:halve")).is_true()
	_dodge_run(4)
	var pressed := MomentumSupport.press(_player, VerbParams.DODGE, {})
	assert_array(pressed["event"]["skills_fired"]).contains(["skill:halve"])
	assert_float(pressed["body_delta"]).is_equal_approx(DODGE_COST * 0.5 * 0.6, 0.001)


func test_a_skill_set_on_the_verb_cost_is_applied_before_the_discount() -> void:
	assert_bool(TestSupport.grant_to(_player, [_cost_effect("set", 10.0)], "skill:fixed")).is_true()
	_dodge_run(4)
	var pressed := MomentumSupport.press(_player, VerbParams.DODGE, {})
	assert_array(pressed["event"]["skills_fired"]).contains(["skill:fixed"])
	assert_float(pressed["body_delta"]).is_equal_approx(10.0 * 0.6, 0.001)


func test_effective_spec_on_a_run_of_four_is_sixty_percent_and_carries_the_full_cost() -> void:
	_build_run(4)
	var spec := _player.verb_controller.verb_params.get_spec(VerbParams.STRIKE)
	var interpreted := EffectInterpreter.effective_spec(
		_player, VerbParams.STRIKE, spec, TestSupport.make_ctx()
	)
	var folded: VerbSpec = interpreted["spec"]
	assert_float(folded.cost).is_equal_approx(STRIKE_COST * 0.6, 0.001)
	(
		assert_float(float(folded.get_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)))
		. is_equal_approx(STRIKE_COST, 0.001)
	)


func test_effective_spec_on_a_non_decision_verb_is_undiscounted_and_carries_no_meta() -> void:
	for verb: String in [VerbParams.SPRINT, VerbParams.SNEAK]:
		var spec := _player.verb_controller.verb_params.get_spec(verb)
		var interpreted := EffectInterpreter.effective_spec(
			_player, verb, spec, TestSupport.make_ctx()
		)
		var folded: VerbSpec = interpreted["spec"]
		assert_float(folded.cost).is_equal_approx(spec.cost, 0.001)
		assert_bool(folded.has_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)).is_false()


## RFC 0018 H4: `preview_cost` is the pure twin of the discount the next press will take, so a chip
## can read it without touching the run. Same table as the charges above.
func test_preview_cost_equals_the_cost_the_next_decision_is_charged() -> void:
	var expected := [15.0, 13.5, 12.0, 10.5, 9.0]
	var momentum := _player.verb_momentum_component
	for index in expected.size():
		(
			assert_float(momentum.preview_cost(VerbParams.STRIKE, STRIKE_COST))
			. override_failure_message("preview at streak %d" % index)
			. is_equal_approx(expected[index], 0.001)
		)
		_strike()
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(5)


func test_preview_cost_matches_effective_spec_at_each_streak() -> void:
	for streak in range(1, 5):
		_strike()
		var previewed := _player.verb_momentum_component.preview_cost(
			VerbParams.STRIKE, STRIKE_COST
		)
		var spec := _player.verb_controller.verb_params.get_spec(VerbParams.STRIKE).duplicate()
		_player.verb_momentum_component.discount(spec, VerbParams.STRIKE)
		assert_float(previewed).override_failure_message("streak %d" % streak).is_equal_approx(
			spec.cost, 0.0001
		)


func test_preview_cost_writes_no_meta_and_leaves_the_epoch_alone() -> void:
	_build_run(2)
	var momentum := _player.verb_momentum_component
	var epoch_before: int = momentum._begun_epoch
	var streak_before: int = momentum._begun_streak
	momentum.preview_cost(VerbParams.STRIKE, STRIKE_COST)
	assert_int(momentum._begun_epoch).is_equal(epoch_before)
	assert_int(momentum._begun_streak).is_equal(streak_before)
	var spec := _player.verb_controller.verb_params.get_spec(VerbParams.STRIKE)
	assert_bool(spec.has_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)).is_false()


func test_preview_cost_leaves_a_non_decision_verb_unchanged() -> void:
	# A run recorded against sprint (never reached through `settle`, which skips it) would
	# discount it if the guard were missing.
	var momentum := _player.verb_momentum_component
	momentum._last_verb = VerbParams.SPRINT
	momentum._run = 3
	assert_int(momentum.streak_for(VerbParams.SPRINT)).is_equal(3)
	assert_float(momentum.preview_cost(VerbParams.SPRINT, 7.0)).is_equal(7.0)
