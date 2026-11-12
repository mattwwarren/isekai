extends GdUnitTestSuite

# D-AUTH: a verb resolves on the authority or it does not resolve. Every
# resolution — including a refused one — emits a contract Event, because a
# silently dropped verb is a gap in the record the oracle mines.

var _player: PlayerActor
var _enemy: EnemySquare
var _second_enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy("enemy:near"))
	_arena.actors.add_child(_enemy, true)
	_second_enemy = auto_free(TestSupport.make_enemy("enemy:far"))
	_arena.actors.add_child(_second_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(40.0, 0.0)
	_second_enemy.global_position = Vector2(100.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_non_authority_request_is_a_no_op() -> void:
	_player.set_multiplayer_authority(2)
	_player.verb_controller.request_verb("dodge", {})
	(
		assert_array(EventSink.events())
		. override_failure_message("a non-authority peer must not resolve a verb")
		. is_empty()
	)


func test_an_authority_request_resolves() -> void:
	_player.verb_controller.request_verb("dodge", {})
	assert_array(EventSink.events()).has_size(1)
	assert_str(EventSink.events()[0]["verb"]).is_equal("dodge")


func test_event_ids_are_retryable_within_a_run_but_change_between_runs() -> void:
	var first: Dictionary = _player.verb_controller._event("observe", "success", null, {}, [])
	var equivalent: PlayerActor = auto_free(TestSupport.make_player(_player.actor_id))
	_arena.actors.add_child(equivalent, true)
	var second: Dictionary = equivalent.verb_controller._event("observe", "success", null, {}, [])

	assert_str(first["id"]).is_equal(second["id"])
	_arena.run_state.start_run(987654)
	var next_run: Dictionary = equivalent.verb_controller._event("observe", "success", null, {}, [])
	assert_str(next_run["id"]).is_not_equal(first["id"])


func test_every_verb_emits_a_contract_event() -> void:
	for verb in ContractLoader.verbs():
		EventSink.clear()
		var event: Dictionary = _player.verb_controller.resolve(verb, {"target": _enemy})
		(
			assert_array(ContractLoader.validate("event", event))
			. override_failure_message("%s emitted an off-contract event" % verb)
			. is_empty()
		)
		assert_str(event["verb"]).is_equal(verb)
		(
			assert_array(EventSink.events())
			. override_failure_message("%s did not reach the sink" % verb)
			. has_size(1)
		)


## Since B4 an empty pool in combat buys a roll rather than a refusal, so the
## failure this case is about is a roll that *missed* — pinned by seeding the
## run, not by stubbing the roll out.
func test_a_failed_red_roll_still_emits_a_failure() -> void:
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_bool(event["ctx"]["red"]["success"])
		. override_failure_message("the Event has to record the roll the press bought")
		. is_false()
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_array(EventSink.events()).has_size(1)


## The other half of the same mechanic: a pool that cannot pay but carries no
## deficit yet rolls at a literal certainty, so the verb resolves and the cost
## joins the deficit.
func test_a_successful_red_roll_resolves_the_verb() -> void:
	_player.body_component.current = 5.0
	TestSupport.drain_mana(_player)
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("success")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_float(_player.body_component.current).is_less(0.0)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## `_gate()` answers whether a verb may run; `_gate_fail_reason()` answers why it
## may not. They are two readings of one decision, so the only way they can be
## trusted together is if they consult the same predicates in the same order —
## which is what these four sub-cases actually pin. A reason that disagreed with
## the outcome would arm the wrong feedback for a refusal that happened for some
## other reason entirely.
func test_gate_fail_reason_matches_gate_outcome_for_every_gate_condition() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("persuade")
	for reason: String in ["staggered", "cooldown", "mana", "range"]:
		_clear_every_gate_condition()
		_arm_gate_condition(reason)
		(
			assert_str(_player.verb_controller._gate("persuade", spec, _enemy))
			. override_failure_message("a %s caster must not pass the gate" % reason)
			. is_equal("fail")
		)
		(
			assert_str(_player.verb_controller._gate_fail_reason("persuade", spec, _enemy))
			. override_failure_message(
				"the gate refused on %s, so the reason query has to say so too" % reason
			)
			. is_equal(reason)
		)


## The canonical copy of the R5 case; `test_social_rings.gd` keeps a thin
## visual-layer re-check of the same press. `Event.outcome` is a strict contract
## enum, so a refusal that now carries a *reason* still has to emit exactly the
## `fail` this suite's `test_a_failed_red_roll_still_emits_a_failure` already
## pins — the reason is a sibling query, never a widening of the outcome.
func test_a_mana_gated_social_press_reports_mana_and_keeps_the_fail_outcome() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("persuade")
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()

	(
		assert_str(_player.verb_controller._gate_fail_reason("persuade", spec, _enemy))
		. override_failure_message("an in-range, off-cooldown, unstaggered caster fails on mana")
		. is_equal("mana")
	)

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_array(ContractLoader.validate("event", event))
		. override_failure_message("a refused social verb still owes the record a valid Event")
		. is_empty()
	)
	(
		assert_array(EventSink.events())
		. override_failure_message("one press is one Event, refused or not")
		. has_size(1)
	)
	(
		assert_int(_enemy.last_social_at_ms)
		. override_failure_message("the breadcrumb is stamped past the gate or not at all")
		. is_equal(0)
	)
	(
		assert_object(_enemy.verb_telegraph_component.active_social_ring())
		. override_failure_message("a verb the gate refused must draw nothing (R4)")
		. is_null()
	)


## Every condition off, so each sub-case above arms exactly the one it names and
## the ordering `_gate_fail_reason()` walks is what decides the answer.
func _clear_every_gate_condition() -> void:
	_player.stagger_until_tick = 0
	_player.cooldowns.clear()
	_player.mana_component.reset()
	_player.body_component.reset()
	_enemy.global_position = Vector2(40.0, 0.0)


func _arm_gate_condition(reason: String) -> void:
	match reason:
		"staggered":
			_player.stagger(5000)
		"cooldown":
			_player.cooldowns["persuade"] = _player.turn_count + 5
		"mana":
			_player.body_component.spend(_player.body_component.body_params.max_body)
			TestSupport.drain_mana(_player)
		"range":
			_enemy.global_position = Vector2(5000.0, 0.0)


func test_out_of_range_still_emits_a_failure() -> void:
	_enemy.global_position = Vector2(5000.0, 0.0)
	var event: Dictionary = _player.verb_controller.resolve("strike", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal_approx(_enemy.hp_max, 0.001)


## B1 pinned these four as no-ops; B2 is the ticket whose whole job is to
## invalidate that premise. The formulas themselves live in
## `test_social_verbs.gd` — this only asserts the numbers now move at all.
func test_social_verbs_now_mutate_will_and_disposition_in_b2() -> void:
	for verb: String in ["persuade", "intimidate", "deceive"]:
		_player.mana_component.reset()
		_player.cooldowns.clear()
		_enemy.hp = 80.0
		_enemy.will = 55.0
		_enemy.disposition = 0.0
		var event: Dictionary = _player.verb_controller.resolve(verb, {"target": _enemy})
		assert_str(event["outcome"]).override_failure_message("%s should resolve" % verb).is_equal(
			"success"
		)
		(
			assert_float(_enemy.hp)
			. override_failure_message("%s is not a strike" % verb)
			. is_equal_approx(80.0, 0.001)
		)
		(
			assert_float(_enemy.will)
			. override_failure_message("%s should damage will in B2" % verb)
			. is_less(55.0)
		)


func test_soothe_moves_disposition_and_leaves_will_alone() -> void:
	_enemy.will = 55.0
	_enemy.disposition = 0.0
	_player.verb_controller.resolve("soothe", {"target": _enemy})
	(
		assert_float(_enemy.will)
		. override_failure_message("soothe is the one social verb that never spends will")
		. is_equal_approx(55.0, 0.001)
	)
	assert_float(_enemy.disposition).is_greater(0.0)


## Observe stays out of it: it marks and reveals, but moves no number the way
## the other four do.
func test_observe_reveals_without_moving_any_number() -> void:
	_enemy.hp = 80.0
	_enemy.will = 55.0
	_enemy.disposition = -1.0
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_float(_enemy.hp).is_equal_approx(80.0, 0.001)
	assert_float(_enemy.will).is_equal_approx(55.0, 0.001)
	assert_float(_enemy.disposition).is_equal_approx(-1.0, 0.001)
	assert_bool(_enemy.is_observed_by(_player.actor_id)).is_true()


func test_every_ctx_field_reports_its_named_source() -> void:
	_player.hp = 75.0
	_player.hp_max = 100.0
	_player.mana_component.current = 60.0
	_enemy.will = 50.0
	_enemy.will_max = 100.0
	_enemy.disposition = -1.0
	_second_enemy.disposition = -1.0
	_enemy.begin_telegraph(1, _player)

	var ctx: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})["ctx"]

	assert_float(ctx["hp_pct"]).override_failure_message("hp_pct is hp/hp_max").is_equal_approx(
		75.0, 0.001
	)
	(
		assert_float(ctx["mana_pct"])
		. override_failure_message("mana_pct is the component's current/max")
		. is_equal_approx(60.0, 0.001)
	)
	(
		assert_str(ctx["target_kind"])
		. override_failure_message("a negative disposition is hostile")
		. is_equal("hostile")
	)
	assert_float(ctx["target_will_pct"]).is_equal_approx(50.0, 0.001)
	(
		assert_float(ctx["distance"])
		. override_failure_message("distance is the gap between two edges, in pixels")
		. is_equal_approx(40.0 - _player.half_extent() - _enemy.half_extent(), 0.001)
	)
	(
		assert_int(ctx["enemies_in_range"])
		. override_failure_message("both hostiles sit inside perception_range")
		. is_equal(2)
	)
	assert_int(ctx["ms_since_last_verb"]).is_equal(0)
	assert_array(ctx["last_verbs"]).is_equal([null, null, null])
	(
		assert_int(ctx["telegraph_tier"])
		. override_failure_message("the tier of whoever is telegraphing at this actor")
		. is_equal(1)
	)
	assert_int(ctx["floor"]).is_equal(_arena.floor_index)


func test_target_kind_reads_the_targets_disposition() -> void:
	var cases := {-1.0: "hostile", 0.0: "neutral", 1.0: "friendly"}
	for disposition in cases:
		_player.mana_component.reset()
		_enemy.disposition = disposition
		var event: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})
		(
			assert_str(event["ctx"]["target_kind"])
			. override_failure_message(
				"disposition %f should read as %s" % [disposition, cases[disposition]]
			)
			. is_equal(cases[disposition])
		)


func test_an_untargeted_verb_reports_no_target() -> void:
	var event: Dictionary = _player.verb_controller.resolve("jump", {})
	assert_str(event["ctx"]["target_kind"]).is_equal("none")
	assert_that(event["ctx"]["target_will_pct"]).is_null()
	assert_float(event["ctx"]["distance"]).is_equal_approx(0.0, 0.001)
	assert_that(event["target"]).is_null()


func test_the_verb_history_is_three_slots_most_recent_first() -> void:
	_player.verb_controller.resolve("observe", {"target": _enemy})
	_player.verb_controller.resolve("jump", {})
	_player.verb_controller.resolve("crouch", {})
	var event: Dictionary = _player.verb_controller.resolve("sneak", {})
	(
		assert_array(event["ctx"]["last_verbs"])
		. override_failure_message("last_verbs is most recent first, the in-flight verb excluded")
		. is_equal(["crouch", "jump", "observe"])
	)


## D-WALL: the gap is read off the run clock, so it is exactly the ticks the
## clock moved between two resolutions — never wall time, which a headless run
## can spend in any amount between the same two decisions.
func test_ms_since_last_verb_measures_the_gap() -> void:
	# Stances spend no turn, so nothing but the injected ticks moves the clock
	# between the two resolutions (a `jump` would add its own interval, #443).
	_player.verb_controller.resolve("sneak", {})
	_arena.turn_controller.current_tick += 3 * TimelineClock.BASE_INTERVAL_TICKS
	var event: Dictionary = _player.verb_controller.resolve("crouch", {})
	(
		assert_int(event["ctx"]["ms_since_last_verb"])
		. override_failure_message("the gap since the previous resolution, in clock ticks")
		. is_equal(3 * TimelineClock.BASE_INTERVAL_TICKS)
	)


func test_ms_since_last_verb_is_zero_on_a_bodys_first_resolution() -> void:
	_arena.turn_controller.current_tick += 5 * TimelineClock.BASE_INTERVAL_TICKS
	var event: Dictionary = _player.verb_controller.resolve("crouch", {})
	assert_int(event["ctx"]["ms_since_last_verb"]).is_equal(0)


## `actor_turn` is the acting body's own turn count at resolution
## (`Actor.turns_taken`), which is what a motif's gap and span count. In a fight
## each decision spends one of the body's turns, so two in a row are one apart.
func test_actor_turn_advances_by_one_across_consecutive_decisions() -> void:
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	var first: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})
	var second: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})

	assert_int(first["actor_turn"]).is_equal(_player.turns_taken - 2)
	(
		assert_int(second["actor_turn"] - first["actor_turn"])
		. override_failure_message("two consecutive decisions are one of the body's turns apart")
		. is_equal(1)
	)
	assert_bool(second.has("t_ms")).is_false()


func test_sneak_and_crouch_shrink_the_perceived_range_to_that_actor() -> void:
	_enemy.global_position = Vector2(250.0, 0.0)
	_second_enemy.global_position = Vector2(5000.0, 0.0)
	var full_ctx: Dictionary = _player.verb_controller.resolve("observe", {"target": _enemy})["ctx"]
	(
		assert_int(full_ctx["enemies_in_range"])
		. override_failure_message("an upright enemy at 250px sits inside the unhalved range")
		. is_equal(1)
	)
	_enemy.movement_component.mode = MovementComponent.Mode.SNEAK
	var sneak_ctx: Dictionary = (
		_player.verb_controller.resolve("observe", {"target": _enemy})["ctx"]
	)
	(
		assert_int(sneak_ctx["enemies_in_range"])
		. override_failure_message(
			"a sneaking enemy should halve the range at which it is perceived"
		)
		. is_equal(0)
	)
	_enemy.movement_component.mode = MovementComponent.Mode.WALK
	_enemy.height_layer = HeightLayer.CROUCHED
	var crouch_ctx: Dictionary = (
		_player.verb_controller.resolve("observe", {"target": _enemy})["ctx"]
	)
	(
		assert_int(crouch_ctx["enemies_in_range"])
		. override_failure_message(
			"a crouching enemy should halve the range at which it is perceived"
		)
		. is_equal(0)
	)


func test_movement_verbs_change_the_actors_stance() -> void:
	_player.verb_controller.resolve("crouch", {})
	assert_int(_player.height_layer).is_equal(HeightLayer.CROUCHED)
	_player.verb_controller.resolve("jump", {})
	assert_int(_player.height_layer).is_equal(HeightLayer.AIRBORNE)
	_player.verb_controller.resolve("sprint", {})
	assert_int(_player.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)
	_player.verb_controller.resolve("sneak", {})
	assert_int(_player.movement_component.mode).is_equal(MovementComponent.Mode.SNEAK)


# #443 (D-CLOCK): a verb decision taken out of a fight spends the body's own
# turn exactly as an out-of-fight step does, so `actor_turn` counts the body's
# decisions and a motif's `max_gap_turns` can read them.


func _move_enemies_out_of_reach() -> void:
	_enemy.global_position = Vector2(5000.0, 0.0)
	_second_enemy.global_position = Vector2(5000.0, 200.0)
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()


func test_out_of_fight_verbs_one_decision_apart_have_actor_turn_gap_of_one() -> void:
	_move_enemies_out_of_reach()

	var first: Dictionary = _player.verb_controller.resolve(VerbParams.OBSERVE, {})
	var second: Dictionary = _player.verb_controller.resolve(VerbParams.OBSERVE, {})

	assert_int(second["actor_turn"] - first["actor_turn"]).is_equal(1)
	assert_int(_player.turns_taken).is_equal(2)


func test_an_out_of_fight_verb_spends_the_bodys_interval_on_the_run_clock() -> void:
	_move_enemies_out_of_reach()
	var turns := _arena.turn_controller
	var interval := TimelineClock.interval(_player)

	_player.verb_controller.resolve(VerbParams.OBSERVE, {})
	var after_first := turns.current_tick
	assert_int(_player.next_at).is_equal(after_first + interval)
	_player.verb_controller.resolve(VerbParams.OBSERVE, {})

	assert_int(turns.current_tick).is_equal(after_first + interval)
	assert_int(_player.next_at).is_equal(turns.current_tick + interval)


func test_a_step_and_a_verb_are_each_one_turn_and_never_double_count() -> void:
	_move_enemies_out_of_reach()
	var turns := _arena.turn_controller
	var interval := TimelineClock.interval(_player)
	# The first step depenetrates the fixture body off its spawn, a jump longer
	# than a board step that `_count_turn_distance` reads as a warp and skips.
	# Take it before the baseline so every counted step below is a clean one.
	turns.request_player_move_step(_player, Vector2.DOWN)
	var turns_before := _player.turns_taken
	var tick_before := turns.current_tick

	assert_bool(turns.request_player_move_step(_player, Vector2.DOWN)).is_true()
	_player.verb_controller.resolve(VerbParams.OBSERVE, {})
	assert_bool(turns.request_player_move_step(_player, Vector2.DOWN)).is_true()

	assert_int(_player.turns_taken).is_equal(turns_before + 3)
	assert_int(turns.current_tick).is_equal(tick_before + 3 * interval)


func test_an_in_fight_verb_still_advances_turns_taken_exactly_once() -> void:
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()
	var before := _player.turns_taken

	_player.verb_controller.resolve(VerbParams.OBSERVE, {})

	assert_int(_player.turns_taken).is_equal(before + 1)


func test_a_verb_that_is_not_a_turn_action_does_not_advance_turns_taken() -> void:
	_move_enemies_out_of_reach()
	assert_bool(TurnBasedCombat.TURN_ACTIONS.has(VerbParams.CROUCH)).is_false()

	_player.verb_controller.resolve(VerbParams.CROUCH, {})

	assert_int(_player.turns_taken).is_equal(0)


func test_dodge_then_strike_out_of_fight_is_one_turn_apart_and_matches() -> void:
	_move_enemies_out_of_reach()
	var motif := TestSupport.make_dodge_then_strike_motif()

	var window: Array = []
	window.append(_player.verb_controller.resolve(VerbParams.DODGE, {}))
	window.append(_player.verb_controller.resolve(VerbParams.STRIKE, {}))

	assert_array(MotifMatcher.evaluate(motif, window)).has_size(2)


func test_dodge_observe_strike_out_of_fight_is_two_turns_apart_and_does_not_match() -> void:
	_move_enemies_out_of_reach()
	var motif := TestSupport.make_dodge_then_strike_motif()

	var window: Array = []
	window.append(_player.verb_controller.resolve(VerbParams.DODGE, {}))
	window.append(_player.verb_controller.resolve(VerbParams.OBSERVE, {}))
	window.append(_player.verb_controller.resolve(VerbParams.STRIKE, {}))

	assert_array(MotifMatcher.evaluate(motif, window)).is_empty()
