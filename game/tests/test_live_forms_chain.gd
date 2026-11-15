extends GdUnitTestSuite

# RFC 0015 B5 (#984), acceptance 1: the chain form. A fired skill's
# `{form: chain, from, to, window_turns}` discounts the `to` decision by
# `LiveForms.CHAIN_SHARE` while an own `from` event (not `fail`) is at most
# `window_turns` of the body's own turns old. Bare bodies: `TimelineClock.advance`
# runs by hand, as in `test_stat_modifiers.gd`. Everything goes through
# `EffectInterpreter.effective_spec`, the path the gate and apply both read.

const EPSILON := 0.0001
const WINDOW_SKILL := "skill:chain"

var _player: PlayerActor
var _enemy: EnemySquare
var _clock: TimelineClock
var _base_cost := 0.0


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_fresh_body()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- helpers -------------------------------------------------------------------


## A new player and enemy, replacing any earlier pair in this case.
func _fresh_body() -> void:
	EventSink.clear()
	SkillLedger.clear()
	if _player != null:
		_player.queue_free()
	if _enemy != null:
		_enemy.queue_free()
	_player = auto_free(TestSupport.make_player("player:chain"))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:chain"))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(40.0, 0.0)
	_clock = TimelineClock.new()


## The interpreted strike read: spec, fired ids and the rest.
func _read(verb: String) -> Dictionary:
	var spec := _player.verb_controller.verb_params.get_spec(verb)
	return EffectInterpreter.effective_spec(_player, verb, spec, TestSupport.make_ctx())


func _strike_cost() -> float:
	return float(_read(VerbParams.STRIKE)["spec"].cost)


func _chain_skill(window: int, from := VerbParams.DODGE, to := VerbParams.STRIKE) -> Array:
	return [EffectSupport.chain(from, to, window)]


## Grants a chain after priming three dodges, so the dodge pattern is in history.
func _prime_chain(window: int) -> void:
	(
		assert_bool(
			EffectSupport.prime_and_grant(_player, _chain_skill(window), {"id": WINDOW_SKILL})
		)
		. is_true()
	)


## One flag per turn offset 1..count: true when the strike read is discounted.
func _discount_flags(count: int) -> Array:
	var base := _base_cost
	var flags: Array = []
	for offset in range(1, count + 1):
		_clock.advance(_player)
		flags.append(absf(_strike_cost() - base * (1.0 - LiveForms.CHAIN_SHARE)) < EPSILON)
	return flags


## Primes a fresh body, grants a chain of `window`, and reads the offsets.
func _boundary_flags(window: int, count: int) -> Array:
	_fresh_body()
	_base_cost = _strike_cost()
	_prime_chain(window)
	return _discount_flags(count)


# --- cases ---------------------------------------------------------------------


## Acceptance 1: a chain with window 2 discounts strike 1 and 2 turns after a dodge
## and not 3 turns after; the skill still fires at 3, so the lost discount is the window.
func test_chain_dodge_to_strike_discounts_one_and_two_turns_after_and_not_three() -> void:
	_fresh_body()
	_base_cost = _strike_cost()
	_prime_chain(2)

	var flags := _discount_flags(3)

	assert_array(flags).is_equal([true, true, false])
	assert_array(_read(VerbParams.STRIKE)["fired_skill_ids"]).contains([WINDOW_SKILL])


## The discount boundary follows `window_turns`: window 1 ends after offset 1, window 3 after 3.
func test_chain_window_boundary_follows_window_turns() -> void:
	assert_array(_boundary_flags(1, 2)).is_equal([true, false])
	assert_array(_boundary_flags(3, 4)).is_equal([true, true, true, false])


## Only `to` is discounted: observing right after the same dodge costs its base.
func test_chain_discounts_only_the_to_verb() -> void:
	_fresh_body()
	TestSupport.prime_dodge_burst(_player)
	var dodge_base := float(_read(VerbParams.DODGE)["spec"].cost)
	var observe_base := float(_read(VerbParams.OBSERVE)["spec"].cost)
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)

	assert_float(float(_read(VerbParams.OBSERVE)["spec"].cost)).is_equal_approx(
		observe_base, EPSILON
	)
	assert_float(float(_read(VerbParams.DODGE)["spec"].cost)).is_equal_approx(dodge_base, EPSILON)


## Predicate: a `fail` from-event and another body's from-event do not open it;
## a `partial` one does. Driven through `LiveForms.fold` with the events the ring holds.
func test_chain_needs_a_non_fail_from_event_of_the_same_body() -> void:
	var spec := _spec_for_fold()
	var base := spec.cost
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)

	EventSink.clear()
	EventSink.submit(_dodge_event(_player.actor_id, "fail"))
	EventSink.submit(_dodge_event("enemy:other", "success"))
	assert_float(_fold_cost(base)).is_equal_approx(base, EPSILON)

	EventSink.submit(_dodge_event(_player.actor_id, "partial"))
	assert_float(_fold_cost(base)).is_equal_approx(base * (1.0 - LiveForms.CHAIN_SHARE), EPSILON)


## Momentum composes first; the chain multiplies the cost momentum left.
func test_chain_composes_after_momentum_multiplicatively() -> void:
	var spec := _spec_for_fold()
	var after_momentum := spec.cost * 0.8
	spec.cost = after_momentum
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)
	EventSink.clear()
	EventSink.submit(_dodge_event(_player.actor_id, "success"))

	LiveForms.fold(_player, spec, VerbParams.STRIKE, [WINDOW_SKILL])

	assert_float(spec.cost).is_equal_approx(after_momentum * (1.0 - LiveForms.CHAIN_SHARE), EPSILON)


## The chain discounts `spec.cost` only, never the undiscounted meta or mana.
func test_chain_never_discounts_mana_or_the_fallback_unit() -> void:
	var spec := _spec_for_fold()
	spec.set_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META, spec.cost)
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)
	EventSink.clear()
	EventSink.submit(_dodge_event(_player.actor_id, "success"))

	LiveForms.fold(_player, spec, VerbParams.STRIKE, [WINDOW_SKILL])

	(
		assert_float(float(spec.get_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)))
		. is_equal_approx(_base_fold_cost(), EPSILON)
	)


## A chain whose `to` is not a decision verb is refused, not discounted.
func test_chain_to_a_non_decision_verb_is_refused_not_discounted() -> void:
	for verb: String in VerbParams.VERB_IDS:
		if TurnBasedCombat.TURN_ACTIONS.has(verb):
			continue
		var spec := _spec_for_fold()
		var base := spec.cost
		(
			assert_bool(
				SkillLedger.apply_grant(
					_player.actor_id,
					TestSupport.make_effect_skill(
						[EffectSupport.chain(VerbParams.DODGE, verb, 2)], {"id": WINDOW_SKILL}
					)
				)
			)
			. is_true()
		)
		EventSink.clear()
		EventSink.submit(_dodge_event(_player.actor_id, "success"))
		LiveForms.fold(_player, spec, verb, [WINDOW_SKILL])
		assert_float(spec.cost).is_equal_approx(base, EPSILON)
		assert_bool(spec.has_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META)).is_false()
		SkillLedger.clear()


## The chain share is not scaled by proficiency: a 50% skill still discounts by exactly CHAIN_SHARE.
func test_chain_is_not_scaled_by_proficiency() -> void:
	var spec := _spec_for_fold()
	var base := spec.cost
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(
					_chain_skill(2), {"id": WINDOW_SKILL, "proficiency": 50.0}
				)
			)
		)
		. is_true()
	)
	EventSink.clear()
	EventSink.submit(_dodge_event(_player.actor_id, "success"))
	LiveForms.fold(_player, spec, VerbParams.STRIKE, [WINDOW_SKILL])
	assert_float(spec.cost).is_equal_approx(base * (1.0 - LiveForms.CHAIN_SHARE), EPSILON)


# --- open_chains (RFC 0018 H2, #1085) -------------------------------------------


func test_open_chains_is_empty_with_no_chain_skill() -> void:
	_fresh_body()
	TestSupport.prime_dodge_burst(_player)
	assert_array(LiveForms.open_chains(_player)).is_empty()


## A chain whose trigger has not matched is not in the fired set, so it is not open.
func test_open_chains_is_empty_when_the_chain_skill_does_not_fire() -> void:
	_fresh_body()
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)
	EventSink.submit(_dodge_event(_player.actor_id, "success"))
	assert_array(EffectInterpreter.select_fired(_player)["ids"]).not_contains([WINDOW_SKILL])
	assert_array(LiveForms.open_chains(_player)).is_empty()


## An unarmed chain skill does not fire, so it does not show.
func test_open_chains_is_empty_for_an_unarmed_chain() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var body: PlayerActor = auto_free(TestSupport.make_player("player:unarmed"))
	arena.actors.add_child(body, true)
	assert_bool(EffectSupport.prime_and_seed(arena, body, 1)).is_true()
	(
		assert_bool(
			SkillLedger.apply_grant(
				body.actor_id, TestSupport.make_effect_skill(_chain_skill(2), {"id": WINDOW_SKILL})
			)
		)
		. is_true()
	)
	arena.run_state.armed_hands[body.actor_id] = []
	assert_array(EffectInterpreter.select_fired(body)["ids"]).not_contains([WINDOW_SKILL])
	assert_array(LiveForms.open_chains(body)).is_empty()


func test_open_chains_counts_the_discounted_decisions_left_then_closes() -> void:
	_fresh_body()
	_prime_chain(2)
	var reads: Array = []
	for _offset: int in 4:
		var rows := LiveForms.open_chains(_player)
		reads.append(-1 if rows.is_empty() else int(rows[0]["turns_left"]))
		_clock.advance(_player)
	assert_array(reads).is_equal([3, 2, 1, -1])
	_fresh_body()
	_prime_chain(2)
	assert_array(LiveForms.open_chains(_player)).is_equal(
		[{"from": VerbParams.DODGE, "to": VerbParams.STRIKE, "turns_left": 3}]
	)


## Offset 0 reads `window + 1`: `fold` already discounts there, so it is not clamped.
func test_open_chains_at_offset_zero_reads_window_plus_one() -> void:
	for window: int in [1, 2, 3]:
		_fresh_body()
		_prime_chain(window)
		assert_int(_player.turns_taken).is_equal(0)
		assert_int(int(LiveForms.open_chains(_player)[0]["turns_left"])).is_equal(window + 1)


func test_open_chains_is_empty_past_the_window() -> void:
	_fresh_body()
	_prime_chain(1)
	_clock.advance(_player)
	_clock.advance(_player)
	assert_array(LiveForms.open_chains(_player)).is_empty()


func test_two_chains_to_one_verb_give_one_row_with_the_larger_turns_left() -> void:
	_fresh_body()
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				_player,
				[
					EffectSupport.chain("dodge", "strike", 1),
					EffectSupport.chain("dodge", "strike", 3)
				],
				{"id": WINDOW_SKILL}
			)
		)
		. is_true()
	)
	assert_array(LiveForms.open_chains(_player)).is_equal(
		[{"from": VerbParams.DODGE, "to": VerbParams.STRIKE, "turns_left": 4}]
	)


# --- fold helpers -------------------------------------------------------------


func _spec_for_fold() -> VerbSpec:
	return _player.verb_controller.verb_params.get_spec(VerbParams.STRIKE).duplicate()


func _base_fold_cost() -> float:
	return _spec_for_fold().cost


func _fold_cost(_base: float) -> float:
	var spec := _spec_for_fold()
	LiveForms.fold(_player, spec, VerbParams.STRIKE, [WINDOW_SKILL])
	return spec.cost


func _dodge_event(actor_id: String, outcome: String) -> Dictionary:
	return (
		TestSupport
		. make_event(
			{
				ContractVocabulary.EVENT_ID_FIELD: "chain-%s-%s" % [actor_id, outcome],
				ContractVocabulary.EVENT_ACTOR_FIELD: actor_id,
				ContractVocabulary.EVENT_VERB_FIELD: VerbParams.DODGE,
				ContractVocabulary.EVENT_OUTCOME_FIELD: outcome,
				ContractVocabulary.EVENT_ACTOR_TURN_FIELD: 0,
			}
		)
	)
