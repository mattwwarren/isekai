extends GdUnitTestSuite

# Acceptance 2 of RFC 0015 B4 (proposal D-MOMENTUM): every decision Event stamps
# `ctx.streak`, the count of prior consecutive same-verb decisions. A different
# verb, a miss (`outcome` `fail`, and only that) or HP damage taken resets the run;
# a board step, a pass, will damage and a non-decision press neither count nor
# reset. A reset applies to the next decision.

const STREAK := ContractConditionChecks.EVENT_CTX_STREAK_FIELD
const RED := "red"
const OUTCOME_SUCCESS := "success"
const OUTCOME_PARTIAL := "partial"
const STRIKE_COST := 15.0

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


func _hit() -> Dictionary:
	return MomentumSupport.press(_player, VerbParams.STRIKE, {"target": _enemy})


func _miss() -> Dictionary:
	return MomentumSupport.press(_player, VerbParams.STRIKE, {"target": null})


func _streak_of(pressed: Dictionary) -> Variant:
	return pressed["event"][ContractVocabulary.EVENT_CTX_FIELD].get(STREAK)


func _assert_fresh(pressed: Dictionary, why: String) -> void:
	assert_int(int(_streak_of(pressed))).override_failure_message(why).is_equal(0)
	(
		assert_float(pressed["body_delta"])
		. override_failure_message("%s: full price" % why)
		. is_equal_approx(STRIKE_COST, 0.001)
	)


## How many Events the player's own body has emitted so far.
func _own_events() -> int:
	var count := 0
	for event: Dictionary in EventSink.events():
		if str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, "")) == _player.actor_id:
			count += 1
	return count


func _momentum() -> VerbMomentumComponent:
	return _player.verb_momentum_component


# --- The stamp ---------------------------------------------------------------------


func test_seven_strikes_stamp_zero_through_six_as_valid_ints() -> void:
	for expected in 7:
		var pressed := _hit()
		var event: Dictionary = pressed["event"]
		var stamp: Variant = _streak_of(pressed)
		assert_int(typeof(stamp)).is_equal(TYPE_INT)
		assert_int(int(stamp)).is_equal(expected)
		assert_array(ContractLoader.validate("event", event)).is_empty()


# --- The outcome rule --------------------------------------------------------------


func test_a_success_advances_the_run() -> void:
	_hit()
	assert_int(int(_streak_of(_hit()))).is_equal(1)


func test_partial_advances_the_run_like_success() -> void:
	var momentum := _momentum()
	var spec := VerbSpec.new()
	momentum.discount(spec, VerbParams.STRIKE)
	(
		momentum
		. settle(
			VerbParams.STRIKE,
			{
				ContractVocabulary.EVENT_OUTCOME_FIELD: OUTCOME_SUCCESS,
				ContractVocabulary.EVENT_CTX_FIELD: {},
			}
		)
	)
	momentum.discount(spec, VerbParams.STRIKE)
	var partial := {
		ContractVocabulary.EVENT_OUTCOME_FIELD: OUTCOME_PARTIAL,
		ContractVocabulary.EVENT_CTX_FIELD: {},
	}
	momentum.settle(VerbParams.STRIKE, partial)
	assert_int(int(partial[ContractVocabulary.EVENT_CTX_FIELD][STREAK])).is_equal(1)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(2)
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_fail_is_the_value_that_resets_the_run() -> void:
	var momentum := _momentum()
	var spec := VerbSpec.new()
	momentum.discount(spec, VerbParams.STRIKE)
	(
		momentum
		. settle(
			VerbParams.STRIKE,
			{
				ContractVocabulary.EVENT_OUTCOME_FIELD: OUTCOME_SUCCESS,
				ContractVocabulary.EVENT_CTX_FIELD: {},
			}
		)
	)
	momentum.discount(spec, VerbParams.STRIKE)
	(
		momentum
		. settle(
			VerbParams.STRIKE,
			{
				ContractVocabulary.EVENT_OUTCOME_FIELD: VerbMomentumComponent.OUTCOME_FAIL,
				ContractVocabulary.EVENT_CTX_FIELD: {},
			}
		)
	)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(0)
	_assert_fresh(_hit(), "after a fail")


# --- Resets ------------------------------------------------------------------------


func test_a_different_verb_resets_the_run() -> void:
	_hit()
	_hit()
	var dodge := MomentumSupport.press(_player, VerbParams.DODGE, {})
	assert_int(int(_streak_of(dodge))).is_equal(0)
	_assert_fresh(_hit(), "the strike after a dodge")


func test_a_strike_with_no_target_is_a_miss_and_resets_the_run() -> void:
	_hit()
	_hit()
	var missed := _miss()
	assert_str(str(missed["event"][ContractVocabulary.EVENT_OUTCOME_FIELD])).is_equal(
		VerbMomentumComponent.OUTCOME_FAIL
	)
	_assert_fresh(_hit(), "the strike after a miss")


func test_a_strike_into_iframes_is_a_miss_and_resets_the_run() -> void:
	_hit()
	_hit()
	_enemy.open_iframes()
	var missed := _hit()
	assert_str(str(missed["event"][ContractVocabulary.EVENT_OUTCOME_FIELD])).is_equal(
		VerbMomentumComponent.OUTCOME_FAIL
	)
	_enemy.close_iframes()
	_assert_fresh(_hit(), "the strike after a dodged one")


func test_a_cooldown_refusal_is_a_fail_and_resets_the_run() -> void:
	_hit()
	_hit()
	_player.cooldowns[VerbParams.STRIKE] = _player.turn_count + 5
	var refused := _hit()
	assert_str(str(refused["event"][ContractVocabulary.EVENT_OUTCOME_FIELD])).is_equal(
		VerbMomentumComponent.OUTCOME_FAIL
	)
	_player.cooldowns.clear()
	_assert_fresh(_hit(), "the strike after a refusal")


func test_a_failed_red_roll_resets_the_run() -> void:
	_hit()
	_hit()
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	var rolled := _hit()
	assert_str(str(rolled["event"][ContractVocabulary.EVENT_OUTCOME_FIELD])).is_equal(
		VerbMomentumComponent.OUTCOME_FAIL
	)
	assert_bool(rolled["event"][ContractVocabulary.EVENT_CTX_FIELD].has(RED)).is_true()
	assert_int(_momentum().streak_for(VerbParams.STRIKE)).is_equal(0)


func test_hp_damage_resets_the_run() -> void:
	_hit()
	_hit()
	_player.take_damage(5.0, "enemy:test")
	_assert_fresh(_hit(), "the strike after a hit taken")


func test_a_reset_applies_to_the_next_decision_not_the_missed_one() -> void:
	_hit()
	_hit()
	var missed := _miss()
	assert_int(int(_streak_of(missed))).is_equal(2)
	_assert_fresh(_hit(), "the strike after the miss")


# --- Non-resets --------------------------------------------------------------------


func test_zero_damage_does_not_reset_the_run() -> void:
	_hit()
	_hit()
	_player.take_damage(0.0, "enemy:test")
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_an_incoming_social_verb_does_not_reset_the_run() -> void:
	_hit()
	_hit()
	var hp_before := _player.hp
	var social: Dictionary = _enemy.verb_controller.resolve(
		VerbParams.INTIMIDATE, {"target": _player}
	)
	assert_bool(social.is_empty()).is_false()
	assert_float(_player.hp).is_equal_approx(hp_before, 0.001)
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_a_board_step_and_a_pass_neither_count_nor_reset() -> void:
	_hit()
	_hit()
	# Enabling the controller opens a battle whose first tells are prepared at once,
	# so the beat each step or pass ends does land. Its strike is zeroed through
	# the hostile's own D-VERBMOD offset, so the beat is real but deals nothing.
	_enemy.verb_controller.verb_modifiers = {VerbParams.STRIKE: {"power": -100.0}}
	_arena.turn_controller.enabled = true
	var hp_before := _player.hp
	var own_before := _own_events()
	_arena.turn_controller.request_player_move_step(_player, Vector2.UP)
	_arena.turn_controller.pass_player_turn(_player)
	(
		assert_float(_player.hp)
		. override_failure_message("a landed hostile blow would reset the run for another reason")
		. is_equal_approx(hp_before, 0.001)
	)
	assert_int(_own_events()).override_failure_message("a step or pass reached _resolve").is_equal(
		own_before
	)
	assert_int(_momentum().streak_for(VerbParams.STRIKE)).is_equal(2)
	_arena.turn_controller.enabled = false
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_a_refused_resolve_leaves_the_run_untouched() -> void:
	_hit()
	_hit()
	_arena.turn_controller.enabled = true
	# The battle opens first: `resolve` would otherwise open it, and opening one
	# sets the phase back to the player's.
	_arena.turn_controller.begin_battle(_player)
	_arena.turn_controller.phase = TurnBasedCombat.Phase.ENEMY
	var momentum := _momentum()
	var begun := momentum._begun_streak
	var events_before := EventSink.events().size()
	var refused := _player.verb_controller.resolve(VerbParams.STRIKE, {"target": _enemy})
	assert_bool(refused.is_empty()).is_true()
	assert_int(EventSink.events().size()).is_equal(events_before)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(2)
	assert_int(momentum._begun_streak).is_equal(begun)
	_arena.turn_controller.enabled = false
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_non_decision_presses_neither_count_nor_reset_and_carry_no_stamp() -> void:
	_hit()
	_hit()
	for verb: String in [VerbParams.SPRINT, VerbParams.SNEAK, VerbParams.CROUCH]:
		var event := _player.verb_controller.resolve(verb, {})
		if not event.is_empty():
			assert_bool(event[ContractVocabulary.EVENT_CTX_FIELD].has(STREAK)).is_false()
	assert_int(int(_streak_of(_hit()))).is_equal(2)


func test_a_parry_carries_no_streak() -> void:
	_hit()
	var parry := _player.verb_controller.resolve_parry(_enemy)
	if not parry.is_empty():
		assert_bool(parry[ContractVocabulary.EVENT_CTX_FIELD].has(STREAK)).is_false()
	assert_int(_momentum().streak_for(VerbParams.STRIKE)).is_equal(1)


# --- Isolation and the epoch guard -------------------------------------------------


func test_each_body_keeps_its_own_run_and_a_blow_resets_only_the_victims() -> void:
	_hit()
	_hit()
	for expected in 2:
		_enemy.cooldowns.clear()
		var social: Dictionary = _enemy.verb_controller.resolve(
			VerbParams.INTIMIDATE, {"target": _player}
		)
		assert_int(int(social[ContractVocabulary.EVENT_CTX_FIELD][STREAK])).is_equal(expected)
	assert_int(_enemy.verb_momentum_component.streak_for(VerbParams.INTIMIDATE)).is_equal(2)
	assert_int(int(_streak_of(_hit()))).is_equal(2)
	assert_int(_enemy.verb_momentum_component.streak_for(VerbParams.INTIMIDATE)).is_equal(0)


func test_a_reset_between_discount_and_settle_does_not_advance_the_run() -> void:
	var momentum := _momentum()
	var spec := VerbSpec.new()
	momentum.discount(spec, VerbParams.STRIKE)
	(
		momentum
		. settle(
			VerbParams.STRIKE,
			{
				ContractVocabulary.EVENT_OUTCOME_FIELD: OUTCOME_SUCCESS,
				ContractVocabulary.EVENT_CTX_FIELD: {},
			}
		)
	)
	momentum.discount(spec, VerbParams.STRIKE)
	momentum.note_damage(5.0)
	(
		momentum
		. settle(
			VerbParams.STRIKE,
			{
				ContractVocabulary.EVENT_OUTCOME_FIELD: OUTCOME_SUCCESS,
				ContractVocabulary.EVENT_CTX_FIELD: {},
			}
		)
	)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(0)
