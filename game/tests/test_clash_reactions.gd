extends GdUnitTestSuite

## A driven body reacts to a strike (RFC 0020 B1; D-CLASH and D-REACT are that
## RFC's proposals). The draw is never stubbed: `ClashSupport.seed_for` searches
## run seeds for a stream that draws the reaction a case needs.

const ROOMY_HP := ClashSupport.ROOMY_HP

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	_stand_up(true)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_drawn_dodge_makes_the_strike_miss() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_player.last_strike_landed = true
	var before := _enemy.hp
	var event := ClashSupport.strike(_player, _enemy)
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(before)
	assert_bool(_enemy.is_iframe_active()).is_false()
	assert_bool(_player.last_strike_landed).is_false()
	assert_int(_enemy.last_dodge_at_ms).is_greater(0)
	assert_int(_enemy.last_parry_at_ms).is_equal(0)


func test_a_drawn_block_softens_the_strike() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.BLOCK)).is_true()
	var before := _enemy.hp
	var event := ClashSupport.strike(_player, _enemy)
	assert_str(event["outcome"]).is_equal("success")
	var power := _player.verb_controller.verb_params.strike.power
	var softened := power * _enemy.verb_controller.verb_params.block.power
	assert_float(softened).is_less(power)
	assert_float(before - _enemy.hp).is_equal_approx(softened, 0.001)
	assert_bool(_enemy.is_blocking()).is_false()
	assert_int(_enemy.last_dodge_at_ms).is_equal(0)
	assert_int(_enemy.last_parry_at_ms).is_equal(0)


func test_a_drawn_counter_turns_the_strike_and_staggers_nobody() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.COUNTER)).is_true()
	_player.last_strike_landed = true
	var before := _enemy.hp
	var event := ClashSupport.strike(_player, _enemy)
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(before)
	assert_int(_player.stagger_remaining_ms()).is_equal(0)
	assert_bool(_player.last_strike_landed).is_false()
	assert_int(_enemy.last_parry_at_ms).is_greater(0)
	assert_int(_enemy.last_dodge_at_ms).is_equal(0)


## Apart from the `none` it names (B5).
func test_no_reaction_is_the_strike_as_it_was() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.NONE)).is_true()
	var seed_used := _arena.run_state.run_seed
	var drawn := _strike_record()
	var ctx: Dictionary = drawn[2][0]["ctx"]
	assert_str(ctx[ContractConditionChecks.EVENT_CTX_MET_BY_FIELD]).is_equal(Clash.NONE)
	ctx.erase(ContractConditionChecks.EVENT_CTX_MET_BY_FIELD)

	_stand_up(false)
	_arena.run_state.run_seed = seed_used
	assert_array(drawn).is_equal(_strike_record())


func test_a_reaction_emits_one_event_before_the_strikes_own() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, reaction)).is_true()
		ClashSupport.strike(_player, _enemy)
		var events := EventSink.events()
		assert_array(events).override_failure_message(reaction).has_size(2)
		var event: Dictionary = events[0]
		assert_str(event["verb"]).is_equal(Clash.REACTION_VERBS[reaction])
		assert_str(event["actor"]).is_equal(_enemy.actor_id)
		assert_str(event["target"]).is_equal(_player.actor_id)
		assert_str(event["outcome"]).is_equal("success")
		assert_array(event["skills_fired"]).is_empty()
		assert_array(ContractLoader.validate("event", event)).is_empty()
		assert_str(events[1]["verb"]).is_equal("strike")
		assert_str(events[1]["actor"]).is_equal(_player.actor_id)


func test_a_reaction_pays_its_verbs_cost_once() -> void:
	var costs := {Clash.DODGE: 22.0, Clash.BLOCK: 6.0, Clash.COUNTER: 10.0}
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, reaction)).is_true()
		var body := _enemy.body_component
		var before := body.current
		ClashSupport.strike(_player, _enemy)
		assert_float(before - body.current).override_failure_message(reaction).is_equal_approx(
			costs[reaction], 0.001
		)
		assert_float(EventSink.events()[0]["ctx"]["body_pct"]).is_equal(100.0)


## The cost is the body's own column, its proficiency layer included.
func test_a_reaction_pays_the_modified_cost() -> void:
	_enemy.verb_controller.apply_verb_modifiers({"dodge": {"cost": -2.0}})
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	var expected := _enemy.verb_controller.modified_spec(VerbParams.DODGE).cost
	assert_float(expected).is_less(22.0)
	var before := _enemy.body_component.current
	ClashSupport.strike(_player, _enemy)
	assert_float(before - _enemy.body_component.current).is_equal_approx(expected, 0.001)


## Asked of `Clash.react` directly: a landed block also deals damage, and damage
## taken moves momentum by its own rule.
func test_a_reaction_is_not_a_decision() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		_enemy.verb_controller.resolve("strike", {"target": _player, "shape": Attack.SHAPE_SWEEP})
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, reaction)).is_true()
		var before := _decision_state()
		assert_str(Clash.react(_player, _enemy)).is_equal(reaction)
		assert_array(_decision_state()).override_failure_message(reaction).is_equal(before)


func test_a_body_that_cannot_pay_does_not_react() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.body_component.current = 0.0
	ClashSupport.assert_no_reaction(self, _player, _enemy)


func test_an_unaffordable_reaction_is_neither_paid_nor_reported() -> void:
	_enemy.body_component.current = 21.0
	assert_bool(_enemy.verb_controller.can_afford_reaction(VerbParams.DODGE)).is_false()
	assert_dict(_enemy.verb_controller.resolve_reaction(VerbParams.DODGE, _player)).is_empty()
	assert_float(_enemy.body_component.current).is_equal(21.0)
	assert_array(EventSink.events()).is_empty()


func test_a_staggered_body_does_not_react() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.stagger(700)
	ClashSupport.assert_no_reaction(self, _player, _enemy)


func test_a_broken_body_does_not_react() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.enter_break_state("yield", 1000)
	assert_bool(_enemy.is_will_broken()).is_true()
	ClashSupport.assert_no_reaction(self, _player, _enemy)


func test_a_body_that_has_not_noticed_the_striker_does_not_react() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.global_position = Vector2(400.0, 0.0)
	ClashSupport.assert_no_reaction(self, _player, _enemy)


## D-NOTICE: the aggro radius, scaled by the striker's own quiet.
func test_a_sneaking_striker_is_noticed_from_nearer() -> void:
	_enemy.global_position = Vector2(250.0, 0.0)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_player.movement_component.mode = MovementComponent.Mode.SNEAK
	ClashSupport.assert_no_reaction(self, _player, _enemy)
	_player.movement_component.mode = MovementComponent.Mode.WALK
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


func test_a_hostile_notices_by_its_aggro_radius() -> void:
	_enemy.global_position = Vector2(250.0, 0.0)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.enemy_params.aggro_range = 100.0
	ClashSupport.assert_no_reaction(self, _player, _enemy)


func test_an_npc_notices_by_its_perception_range() -> void:
	var npc := _npc()
	assert_bool(ClashSupport.seed_for(_arena, _player, npc, Clash.DODGE)).is_true()
	npc.movement_component.movement_params.perception_range = 1.0
	assert_str(Clash.react(_player, npc)).is_equal(Clash.NONE)
	npc.movement_component.movement_params.perception_range = 320.0
	assert_str(Clash.react(_player, npc)).is_equal(Clash.DODGE)


func test_a_body_reacts_once_between_its_own_actions() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)
	EventSink.clear()
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.assert_no_reaction(self, _player, _enemy)

	_enemy.verb_controller.resolve("strike", {"target": _player, "shape": Attack.SHAPE_SWEEP})
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


## A draw that came up `none` leaves the body its one reaction.
func test_a_none_draw_does_not_use_up_the_reaction() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.NONE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.NONE)
	assert_array(EventSink.events()).is_empty()
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


func test_the_draw_is_off_until_the_arena_turns_it_on() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_arena.clash_enabled = false
	Clash.note_chosen_dodge(_enemy, _player)
	ClashSupport.assert_no_reaction(self, _player, _enemy)
	# No draw to skip, so nothing is spent.
	assert_array(_rows()).has_size(1)
	var fresh: Arena = auto_free(TestSupport.make_arena())
	assert_bool(fresh.clash_enabled).is_false()


## With no run there is no run seed to draw from, so nothing is drawn. Many
## sequences, because one alone could come up `none` by luck.
func test_nothing_is_drawn_without_a_run() -> void:
	var run_state := _arena.run_state
	_arena.run_state = null
	var drawn := {}
	for sequence: int in 40:
		_player.verb_controller._sequence = sequence
		_enemy.reacted_at_turn = -1
		drawn[Clash.react(_player, _enemy)] = true
	_arena.run_state = run_state
	assert_array(drawn.keys()).is_equal([Clash.NONE])


func test_nothing_is_drawn_outside_an_arena() -> void:
	var striker: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(striker)
	var target: EnemySquare = auto_free(TestSupport.make_enemy("enemy:bare"))
	add_child(target)
	assert_str(Clash.react(striker, target)).is_equal(Clash.NONE)


## A body that can pay for a block alone blocks or does nothing: the share of
## what it cannot pay goes to `none`, never to the block.
func test_a_nearly_spent_body_can_only_block() -> void:
	var seen := {}
	for run_seed: int in range(1, 301):
		_arena.run_state.run_seed = run_seed
		_enemy.reacted_at_turn = -1
		_enemy.body_component.current = 8.0
		var odds := Clash.chances(_enemy.archetype, _enemy, _player)
		var sample := ClashSupport.stream(_player, _enemy).randf()
		var reaction := Clash.react(_player, _enemy)
		seen[reaction] = true
		var expected := Clash.BLOCK if sample < float(odds[Clash.BLOCK]) else Clash.NONE
		assert_str(reaction).is_equal(expected)
	assert_array(seen.keys()).contains_exactly_in_any_order([Clash.BLOCK, Clash.NONE])


func test_an_npc_reacts_by_the_default_rates() -> void:
	var npc := _npc()
	var counts := {}
	for run_seed: int in range(1, 201):
		_arena.run_state.run_seed = run_seed
		npc.reacted_at_turn = -1
		npc.body_component.reset()
		var expected := Clash.pick(
			Clash.DEFAULT_BASE_RATES, ClashSupport.stream(_player, npc).randf()
		)
		var reaction := Clash.react(_player, npc)
		assert_str(reaction).is_equal(expected)
		counts[reaction] = true
	assert_int(counts.size()).is_greater(1)


## The stream every reaction draws from, spelled out: a changed key silently
## changes every replay.
func test_the_draw_reads_its_own_stream() -> void:
	var run_state := _arena.run_state
	run_state.run_seed = 7
	var controller := _player.verb_controller
	assert_float(controller.resolution_rng("clash", "enemy:near").randf()).is_equal(
		run_state.rng_for("player:test|clash|0|enemy:near").randf()
	)
	assert_float(controller.resolution_rng("red").randf()).is_equal(
		run_state.rng_for("player:test|red|0").randf()
	)
	assert_float(controller._red_rng("pre").randf()).is_equal(
		run_state.rng_for("player:test|red|0|pre").randf()
	)


## I-frames and height are asked before the draw, so a blow that never reached
## the body costs it nothing.
func test_a_blow_that_never_arrives_draws_nothing() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.open_iframes()
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(_enemy)).is_empty()
	_enemy.close_iframes()

	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	_enemy.height_layer = HeightLayer.AIRBORNE
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(_enemy)).is_empty()


## A body that already reacted does not also convert the blow into a parry.
func test_a_drawn_block_is_not_also_a_parry() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.BLOCK)).is_true()
	_enemy.blocking = true
	_enemy.block_press_is_fresh = true
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("success")
	var reactions := ClashSupport.reaction_events(_enemy)
	assert_array(reactions).has_size(1)
	assert_str(reactions[0]["verb"]).is_equal("block")
	assert_int(_player.stagger_remaining_ms()).is_equal(0)


func test_a_player_body_is_never_drawn_for() -> void:
	for run_seed: int in range(1, 101):
		_arena.run_state.run_seed = run_seed
		_refill()
		var body := _player.body_component.current
		var event := ClashSupport.strike(_enemy, _player)
		assert_str(event["outcome"]).is_equal("success")
		assert_float(_player.body_component.current).is_equal(body)
	assert_array(ClashSupport.reaction_events(_player)).is_empty()


func test_a_player_still_dodges_and_parries_by_decision() -> void:
	_player.verb_controller.resolve("dodge", {})
	assert_str(ClashSupport.strike(_enemy, _player)["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(_player)).has_size(1)

	EventSink.clear()
	_refill()
	_player.verb_controller.resolve("block", {})
	assert_str(ClashSupport.strike(_enemy, _player)["outcome"]).is_equal("fail")
	var answers := ClashSupport.reaction_events(_player)
	assert_array(answers).has_size(2)
	assert_str(answers[1]["verb"]).is_equal("parry")
	assert_int(_enemy.stagger_remaining_ms()).is_equal(
		_player.verb_controller.verb_params.parry_stagger_ms
	)


## Chill lowers `dex`, and the odds read it live. Both arms see the same samples,
## so the comparison is exact rather than statistical.
func test_a_chilled_body_dodges_less() -> void:
	_enemy.archetype = "the-kennel-master"
	var warm := _dodges_over_seeds()
	BlowRider.attach(_enemy, "chill", 1.0)
	var chilled := _dodges_over_seeds()
	assert_int(chilled).is_greater(0)
	assert_int(chilled).is_less(warm)


func test_a_run_replays_its_reactions() -> void:
	var first := _scripted_fight(1)
	assert_array(_scripted_fight(1)).is_equal(first)
	assert_array(_scripted_fight(2)).is_not_equal(first)
	var reacted := first.filter(
		func(line: Array) -> bool:
			return line[0] == "enemy:near" and line[1] in ClashSupport.REACTION_EVENT_VERBS
	)
	assert_array(reacted).is_not_empty()


# --- The mark every peer draws from (RFC 0020 B4) -------------------------------


func test_a_drawn_reaction_marks_the_body_that_drew_it() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		_enemy.clash_mark = Vector2i(4, 0)
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, reaction)).is_true()
		assert_str(Clash.react(_player, _enemy)).is_equal(reaction)
		var expected := Vector2i(5, Clash.MARKS.find(reaction))
		assert_vector(_enemy.clash_mark).override_failure_message(reaction).is_equal(expected)
		assert_vector(_player.clash_mark).override_failure_message(reaction).is_equal(Vector2i.ZERO)


func test_a_strike_with_no_reaction_marks_nobody() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.NONE)).is_true()
	ClashSupport.strike(_player, _enemy)
	_assert_unmarked("none")

	Clash.note_chosen_dodge(_enemy, _player)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.strike(_player, _enemy)
	assert_array(_rows()).is_empty()
	_assert_unmarked("a spent opening")

	_arena.clash_enabled = false
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.strike(_player, _enemy)
	_assert_unmarked("clash off")


## Only a drawn reaction is named: a player's own answer has its own telegraph.
func test_a_chosen_dodge_or_parry_marks_nobody() -> void:
	for verb: String in ["dodge", "block"]:
		_stand_up(true)
		_player.verb_controller.resolve(verb, {})
		assert_str(ClashSupport.strike(_enemy, _player)["outcome"]).is_equal("fail")
		assert_array(_rows()).has_size(1)
		_assert_unmarked(verb)


# --- The opening (RFC 0020 B3) --------------------------------------------------


## Through the real beat: the dodge's own turn is counted before the hostile's
## blow lands, so the opening still has both of its turns.
func test_a_chosen_dodge_opens_the_attacker() -> void:
	_arena.turn_controller.enabled = true
	_player.verb_controller.resolve("dodge", {})
	assert_array(_strike_outcomes(_enemy)).is_equal(["fail"])
	assert_array(_rows()).is_equal([_row(_enemy, 2)])
	assert_array(_rows(_enemy)).is_empty()


## The opening is earned through the beat. The clock is off for the strike that
## spends it, so the hostile's own answer does not move the pool asserted here.
func test_an_opened_attacker_is_not_drawn_for() -> void:
	_arena.turn_controller.enabled = true
	_player.verb_controller.resolve("dodge", {})
	assert_array(_rows()).has_size(1)
	_arena.turn_controller.enabled = false
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	var hp := _enemy.hp
	var body := _enemy.body_component.current
	var mark := _enemy.reacted_at_turn
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("success")
	var power := _player.verb_controller.verb_params.strike.power
	assert_float(hp - _enemy.hp).is_equal_approx(power, 0.001)
	assert_array(ClashSupport.reaction_events(_enemy)).is_empty()
	assert_float(_enemy.body_component.current).is_equal(body)
	assert_int(_enemy.reacted_at_turn).is_equal(mark)
	assert_array(_rows()).is_empty()


func test_a_chosen_parry_opens_the_attacker() -> void:
	_arena.turn_controller.enabled = true
	_player.verb_controller.resolve("block", {})
	assert_array(_strike_outcomes(_enemy)).is_equal(["fail"])
	assert_array(_rows()).is_equal([_row(_enemy, 2)])


func test_a_block_that_cannot_pay_for_a_parry_opens_nothing() -> void:
	_player.verb_controller.resolve("block", {})
	_player.body_component.current = 1.0
	assert_bool(_player.verb_controller.can_afford_parry()).is_false()
	assert_str(ClashSupport.strike(_enemy, _player)["outcome"]).is_equal("success")
	assert_array(_rows()).is_empty()


func test_an_opening_lasts_two_own_turns() -> void:
	var clock := TimelineClock.new()
	Clash.note_chosen_dodge(_enemy, _player)
	assert_array(_rows()).is_equal([_row(_enemy, 2)])
	# The attacker's own turns do not count it down.
	clock.advance(_enemy)
	assert_array(_rows()).is_equal([_row(_enemy, 2)])
	clock.advance(_player)
	assert_array(_rows()).is_equal([_row(_enemy, 1)])
	clock.advance(_player)
	assert_array(_rows()).is_empty()
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(_enemy)).has_size(1)


func test_the_first_strike_spends_the_opening() -> void:
	Clash.note_chosen_dodge(_enemy, _player)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("success")
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(_enemy)).has_size(1)


func test_a_strike_on_a_staggered_body_still_spends() -> void:
	Clash.note_chosen_block(_enemy, _player)
	_enemy.stagger(700)
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("success")
	assert_array(_rows()).is_empty()


## A player body is never drawn for, but a strike on it spends all the same.
func test_a_strike_on_a_player_body_still_spends() -> void:
	var other: PlayerActor = TestSupport.make_player("player:other")
	_arena.actors.add_child(other, true)
	Clash.note_chosen_dodge(other, _player)
	assert_array(_rows()).has_size(1)
	assert_str(Clash.react(_player, other)).is_equal(Clash.NONE)
	assert_array(_rows()).is_empty()


func test_a_strike_that_never_arrives_keeps_the_opening() -> void:
	Clash.note_chosen_dodge(_enemy, _player)
	_enemy.height_layer = HeightLayer.AIRBORNE
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(_rows()).has_size(1)

	_stand_up(true)
	Clash.note_chosen_dodge(_enemy, _player)
	_enemy.open_iframes()
	assert_str(ClashSupport.strike(_player, _enemy)["outcome"]).is_equal("fail")
	assert_array(_rows()).has_size(1)
	# The hostile avoided that blow, and earns nothing for it.
	assert_array(_rows(_enemy)).is_empty()


func test_a_fresh_answer_refreshes_rather_than_stacks() -> void:
	Clash.note_chosen_dodge(_enemy, _player)
	TimelineClock.new().advance(_player)
	Clash.note_chosen_block(_enemy, _player)
	assert_array(_rows()).is_equal([_row(_enemy, 2)])


func test_an_opening_on_one_attacker_opens_no_other() -> void:
	var second := _second_hostile()
	Clash.note_chosen_dodge(_enemy, _player)
	assert_bool(ClashSupport.seed_for(_arena, _player, second, Clash.DODGE)).is_true()
	var event := _player.verb_controller.resolve(
		"strike", {"target": second, "shape": Attack.SHAPE_SWEEP}
	)
	assert_str(event["outcome"]).is_equal("fail")
	assert_array(ClashSupport.reaction_events(second)).has_size(1)
	var rows := _rows()
	assert_array(rows).has_size(1)
	assert_str(rows[0]["actor_id"]).is_equal(_enemy.actor_id)


func test_drawn_reactions_open_nothing() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, reaction)).is_true()
		ClashSupport.strike(_player, _enemy)
		(
			assert_array(ClashSupport.reaction_events(_enemy))
			. override_failure_message(reaction)
			. has_size(1)
		)
		assert_array(_rows()).override_failure_message(reaction).is_empty()
		assert_array(_rows(_enemy)).override_failure_message(reaction).is_empty()


func test_a_dead_or_freed_attacker_holds_no_opening() -> void:
	var second := _second_hostile()
	Clash.note_chosen_dodge(_enemy, _player)
	Clash.note_chosen_dodge(second, _player)
	assert_array(_rows()).has_size(2)

	_enemy.hp = 0.0
	assert_array(_rows()).is_equal([_row(second, 2)])
	assert_bool(_player.opening_component.spend(_enemy)).is_false()

	# Retired with its floor: still alive, but on its way out of the tree.
	second.queue_free()
	assert_array(_rows()).is_empty()
	second.free()
	assert_array(_rows()).is_empty()

	# Recording sweeps out what no longer counts, so the store stays bounded.
	_enemy.hp = ROOMY_HP
	Clash.note_chosen_dodge(_enemy, _player)
	assert_int(_player.opening_component._open.size()).is_equal(1)


func test_a_respawn_clears_openings() -> void:
	Clash.note_chosen_dodge(_enemy, _player)
	_player.is_dead = true
	_arena.game_over._respawn_player_after_death(_player)
	assert_array(_rows()).is_empty()


## D-AUTH: a replica's copy of the arena writes nothing.
func test_openings_are_written_only_on_the_authority() -> void:
	var openings := _player.opening_component
	_arena.set_multiplayer_authority(2)
	openings.record(_enemy)
	_arena.set_multiplayer_authority(1)
	assert_array(_rows()).is_empty()

	openings.record(_enemy)
	_arena.set_multiplayer_authority(2)
	var spent := openings.spend(_enemy)
	openings.reset()
	_arena.set_multiplayer_authority(1)
	assert_bool(spent).is_false()
	assert_array(_rows()).is_equal([_row(_enemy, 2)])


## Outside an arena there is no replica to refuse, as for verb momentum.
func test_a_bare_body_records_and_spends() -> void:
	var striker: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(striker)
	var target: EnemySquare = auto_free(TestSupport.make_enemy("enemy:bare"))
	add_child(target)
	striker.opening_component.record(target)
	assert_array(_rows(striker)).is_equal([_row(target, 2)])
	assert_bool(striker.opening_component.spend(target)).is_true()
	assert_bool(striker.opening_component.spend(target)).is_false()


## D-AUTH and D-WALL: no RPC, no clock and no rng of its own.
func test_the_opening_component_declares_no_rpc() -> void:
	var text := FileAccess.get_file_as_string("res://actors/opening_component.gd")
	assert_str(text).is_not_empty()
	for banned: String in ["@rpc", "randf", "randi", "Time.", "OS."]:
		assert_bool(text.contains(banned)).override_failure_message(banned).is_false()


## A fresh arena and fight, replacing the last one.
func _stand_up(clash_enabled: bool) -> void:
	var fight := ClashSupport.stand_up(self, _arena, clash_enabled)
	_arena = fight["arena"]
	_player = fight["player"]
	_enemy = fight["enemy"]


func _npc() -> NPCSquare:
	return TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, 40.0))


## Every strike `actor` threw, as its outcome.
func _strike_outcomes(actor: Actor) -> Array:
	var outcomes: Array = []
	for event: Dictionary in TestSupport.strike_events():
		if event["actor"] == actor.actor_id:
			outcomes.append(event["outcome"])
	return outcomes


## The openings `actor` holds; defaults to the player's.
func _rows(actor: Actor = _player) -> Array:
	return actor.opening_component.open_rows()


func _row(attacker: Actor, turns_left: int) -> Dictionary:
	return {"actor_id": attacker.actor_id, "turns_left": turns_left}


func _second_hostile() -> EnemySquare:
	var second := TestSupport.add_enemy_to_arena(_arena, "enemy:second", Vector2(0.0, 40.0))
	second.set_physics_process(false)
	second.archetype = "the-warden"
	second.hp_max = ROOMY_HP
	second.hp = ROOMY_HP
	return second


func _refill() -> void:
	for body: Actor in [_player, _enemy]:
		body.body_component.reset()
		body.mana_component.reset()
		body.hp = ROOMY_HP


func _assert_unmarked(label: String) -> void:
	for body: Actor in [_player, _enemy]:
		assert_vector(body.clash_mark).override_failure_message(label).is_equal(Vector2i.ZERO)


## One strike's damage and Events. The Event id carries the run epoch, which
## differs between any two arenas, so it is left out.
func _strike_record() -> Array:
	var before := _enemy.hp
	ClashSupport.strike(_player, _enemy)
	var events := EventSink.events().map(
		func(event: Dictionary) -> Dictionary:
			var kept := event.duplicate(true)
			kept.erase(ContractVocabulary.EVENT_ID_FIELD)
			return kept
	)
	return [before - _enemy.hp, _enemy.body_component.current, events]


## Everything a decision would have moved on the reacting body.
func _decision_state() -> Array:
	var momentum := _enemy.verb_momentum_component
	return [
		_enemy.turn_count,
		_enemy.turns_taken,
		_enemy.next_at,
		_enemy.cooldowns.duplicate(),
		momentum.run_verb(),
		momentum.run_length(),
		_enemy.mana_component.current,
	]


func _dodges_over_seeds() -> int:
	var dodges := 0
	for run_seed: int in range(1, 2001):
		_arena.run_state.run_seed = run_seed
		_enemy.reacted_at_turn = -1
		_enemy.body_component.reset()
		if Clash.react(_player, _enemy) == Clash.DODGE:
			dodges += 1
	return dodges


## Twelve exchanged blows on a fresh arena, as `[actor, verb, outcome]` lines.
func _scripted_fight(run_seed: int) -> Array:
	_stand_up(true)
	_arena.run_state.run_seed = run_seed
	for _round: int in 12:
		_refill()
		ClashSupport.strike(_player, _enemy)
		ClashSupport.strike(_enemy, _player)
	return EventSink.events().map(
		func(event: Dictionary) -> Array: return [event["actor"], event["verb"], event["outcome"]]
	)
