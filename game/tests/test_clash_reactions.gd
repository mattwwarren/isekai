extends GdUnitTestSuite

## A driven body reacts to a strike (RFC 0020 B1; D-CLASH and D-REACT are that
## RFC's proposals). The draw is never stubbed: a case that needs one reaction
## searches run seeds for a stream that draws it, the way
## `TestSupport.pin_failed_red_roll` pins a red roll.

const SEED_LIMIT := 5000
const REACTION_EVENT_VERBS := ["dodge", "block", "parry"]
const ROOMY_HP := 1.0e6

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	_stand_up(true)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_drawn_dodge_makes_the_strike_miss() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_player.last_strike_landed = true
	var before := _enemy.hp
	var event := _strike()
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(before)
	assert_bool(_enemy.is_iframe_active()).is_false()
	assert_bool(_player.last_strike_landed).is_false()
	assert_int(_enemy.last_dodge_at_ms).is_greater(0)
	assert_int(_enemy.last_parry_at_ms).is_equal(0)


func test_a_drawn_block_softens_the_strike() -> void:
	assert_bool(_seed_for(Clash.BLOCK)).is_true()
	var before := _enemy.hp
	var event := _strike()
	assert_str(event["outcome"]).is_equal("success")
	var power := _player.verb_controller.verb_params.strike.power
	var softened := power * _enemy.verb_controller.verb_params.block.power
	assert_float(softened).is_less(power)
	assert_float(before - _enemy.hp).is_equal_approx(softened, 0.001)
	assert_bool(_enemy.is_blocking()).is_false()
	assert_int(_enemy.last_dodge_at_ms).is_equal(0)
	assert_int(_enemy.last_parry_at_ms).is_equal(0)


func test_a_drawn_counter_turns_the_strike_and_staggers_nobody() -> void:
	assert_bool(_seed_for(Clash.COUNTER)).is_true()
	_player.last_strike_landed = true
	var before := _enemy.hp
	var event := _strike()
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(before)
	assert_int(_player.stagger_remaining_ms()).is_equal(0)
	assert_bool(_player.last_strike_landed).is_false()
	assert_int(_enemy.last_parry_at_ms).is_greater(0)
	assert_int(_enemy.last_dodge_at_ms).is_equal(0)


func test_no_reaction_is_the_strike_as_it_was() -> void:
	assert_bool(_seed_for(Clash.NONE)).is_true()
	var seed_used := _arena.run_state.run_seed
	var drawn := _strike_record()

	_stand_up(false)
	_arena.run_state.run_seed = seed_used
	assert_array(drawn).is_equal(_strike_record())


func test_a_reaction_emits_one_event_before_the_strikes_own() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		assert_bool(_seed_for(reaction)).is_true()
		_strike()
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
		assert_bool(_seed_for(reaction)).is_true()
		var body := _enemy.body_component
		var before := body.current
		_strike()
		assert_float(before - body.current).override_failure_message(reaction).is_equal_approx(
			costs[reaction], 0.001
		)
		assert_float(EventSink.events()[0]["ctx"]["body_pct"]).is_equal(100.0)


## The cost is the body's own column, its proficiency layer included.
func test_a_reaction_pays_the_modified_cost() -> void:
	_enemy.verb_controller.apply_verb_modifiers({"dodge": {"cost": -2.0}})
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	var expected := _enemy.verb_controller.modified_spec(VerbParams.DODGE).cost
	assert_float(expected).is_less(22.0)
	var before := _enemy.body_component.current
	_strike()
	assert_float(before - _enemy.body_component.current).is_equal_approx(expected, 0.001)


## Asked of `Clash.react` directly: a landed block also deals damage, and damage
## taken moves momentum by its own rule.
func test_a_reaction_is_not_a_decision() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up(true)
		_enemy.verb_controller.resolve("strike", {"target": _player, "shape": Attack.SHAPE_SWEEP})
		assert_bool(_seed_for(reaction)).is_true()
		var before := _decision_state()
		assert_str(Clash.react(_player, _enemy)).is_equal(reaction)
		assert_array(_decision_state()).override_failure_message(reaction).is_equal(before)


func test_a_body_that_cannot_pay_does_not_react() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.body_component.current = 0.0
	_assert_no_reaction()


func test_an_unaffordable_reaction_is_neither_paid_nor_reported() -> void:
	_enemy.body_component.current = 21.0
	assert_bool(_enemy.verb_controller.can_afford_reaction(VerbParams.DODGE)).is_false()
	assert_dict(_enemy.verb_controller.resolve_reaction(VerbParams.DODGE, _player)).is_empty()
	assert_float(_enemy.body_component.current).is_equal(21.0)
	assert_array(EventSink.events()).is_empty()


func test_a_staggered_body_does_not_react() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.stagger(700)
	_assert_no_reaction()


func test_a_broken_body_does_not_react() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.enter_break_state("yield", 1000)
	assert_bool(_enemy.is_will_broken()).is_true()
	_assert_no_reaction()


func test_a_body_that_has_not_noticed_the_striker_does_not_react() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.global_position = Vector2(400.0, 0.0)
	_assert_no_reaction()


## D-NOTICE: the aggro radius, scaled by the striker's own quiet.
func test_a_sneaking_striker_is_noticed_from_nearer() -> void:
	_enemy.global_position = Vector2(250.0, 0.0)
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_player.movement_component.mode = MovementComponent.Mode.SNEAK
	_assert_no_reaction()
	_player.movement_component.mode = MovementComponent.Mode.WALK
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


func test_a_hostile_notices_by_its_aggro_radius() -> void:
	_enemy.global_position = Vector2(250.0, 0.0)
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.enemy_params.aggro_range = 100.0
	_assert_no_reaction()


func test_an_npc_notices_by_its_perception_range() -> void:
	var npc := _npc()
	assert_bool(_seed_for(Clash.DODGE, npc)).is_true()
	npc.movement_component.movement_params.perception_range = 1.0
	assert_str(Clash.react(_player, npc)).is_equal(Clash.NONE)
	npc.movement_component.movement_params.perception_range = 320.0
	assert_str(Clash.react(_player, npc)).is_equal(Clash.DODGE)


func test_a_body_reacts_once_between_its_own_actions() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)
	EventSink.clear()
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_assert_no_reaction()

	_enemy.verb_controller.resolve("strike", {"target": _player, "shape": Attack.SHAPE_SWEEP})
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


## A draw that came up `none` leaves the body its one reaction.
func test_a_none_draw_does_not_use_up_the_reaction() -> void:
	assert_bool(_seed_for(Clash.NONE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.NONE)
	assert_array(EventSink.events()).is_empty()
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


func test_the_draw_is_off_until_the_arena_turns_it_on() -> void:
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_arena.clash_enabled = false
	_assert_no_reaction()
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
		var sample := _stream(_enemy).randf()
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
		var expected := Clash.pick(Clash.DEFAULT_BASE_RATES, _stream(npc).randf())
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
	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.open_iframes()
	assert_str(_strike()["outcome"]).is_equal("fail")
	assert_array(_reaction_events()).is_empty()
	_enemy.close_iframes()

	assert_bool(_seed_for(Clash.DODGE)).is_true()
	_enemy.height_layer = HeightLayer.AIRBORNE
	assert_str(_strike()["outcome"]).is_equal("fail")
	assert_array(_reaction_events()).is_empty()


## A body that already reacted does not also convert the blow into a parry.
func test_a_drawn_block_is_not_also_a_parry() -> void:
	assert_bool(_seed_for(Clash.BLOCK)).is_true()
	_enemy.blocking = true
	_enemy.block_press_is_fresh = true
	assert_str(_strike()["outcome"]).is_equal("success")
	var reactions := _reaction_events()
	assert_array(reactions).has_size(1)
	assert_str(reactions[0]["verb"]).is_equal("block")
	assert_int(_player.stagger_remaining_ms()).is_equal(0)


func test_a_player_body_is_never_drawn_for() -> void:
	for run_seed: int in range(1, 101):
		_arena.run_state.run_seed = run_seed
		_refill()
		var body := _player.body_component.current
		var event := _enemy_strike()
		assert_str(event["outcome"]).is_equal("success")
		assert_float(_player.body_component.current).is_equal(body)
	assert_array(_reaction_events(_player)).is_empty()


func test_a_player_still_dodges_and_parries_by_decision() -> void:
	_player.verb_controller.resolve("dodge", {})
	assert_str(_enemy_strike()["outcome"]).is_equal("fail")
	assert_array(_reaction_events(_player)).has_size(1)

	EventSink.clear()
	_refill()
	_player.verb_controller.resolve("block", {})
	assert_str(_enemy_strike()["outcome"]).is_equal("fail")
	var answers := _reaction_events(_player)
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
			return line[0] == "enemy:near" and line[1] in REACTION_EVENT_VERBS
	)
	assert_array(reacted).is_not_empty()


## A fresh arena and fight, replacing the last one. The Warden has the highest
## odds, so a seed for any reaction is found at once.
func _stand_up(clash_enabled: bool) -> void:
	if is_instance_valid(_arena):
		_arena.free()
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.clash_enabled = clash_enabled
	var bodies := TestSupport.make_combat_arena(_arena)
	_player = bodies["player"]
	_enemy = bodies["enemy"]
	_enemy.archetype = "the-warden"
	for body: Actor in [_player, _enemy]:
		body.hp_max = ROOMY_HP
		body.hp = ROOMY_HP


func _npc() -> NPCSquare:
	return TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, 40.0))


func _stream(target: Actor) -> RandomNumberGenerator:
	return _player.verb_controller.resolution_rng("clash", target.actor_id)


## Sets the first run seed whose next draw for `target` is `wanted`. False when
## none in range is, which a caller asserts on.
func _seed_for(wanted: String, target: Actor = _enemy) -> bool:
	var archetype := (target as EnemySquare).archetype if target is EnemySquare else ""
	var odds := Clash.chances(archetype, target, _player)
	for candidate: int in range(1, SEED_LIMIT):
		_arena.run_state.run_seed = candidate
		if Clash.draw(odds, _stream(target)) == wanted:
			return true
	return false


func _strike() -> Dictionary:
	return _player.verb_controller.resolve(
		"strike", {"target": _enemy, "shape": Attack.SHAPE_SWEEP}
	)


func _enemy_strike() -> Dictionary:
	return _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": Attack.SHAPE_SWEEP}
	)


## The defender's reactions; `actor` defaults to the hostile.
func _reaction_events(actor: Actor = _enemy) -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool:
			return event["actor"] == actor.actor_id and event["verb"] in REACTION_EVENT_VERBS
	)


func _refill() -> void:
	for body: Actor in [_player, _enemy]:
		body.body_component.reset()
		body.mana_component.reset()
		body.hp = ROOMY_HP


## Asks for a reaction and asserts that none was drawn, paid for or reported.
func _assert_no_reaction() -> void:
	var before := _enemy.body_component.current
	var mark := _enemy.reacted_at_turn
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.NONE)
	assert_array(_reaction_events()).is_empty()
	assert_float(_enemy.body_component.current).is_equal(before)
	assert_int(_enemy.reacted_at_turn).is_equal(mark)


## One strike's damage and Events. The Event id carries the run epoch, which
## differs between any two arenas, so it is left out.
func _strike_record() -> Array:
	var before := _enemy.hp
	_strike()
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
		_strike()
		_enemy_strike()
	return EventSink.events().map(
		func(event: Dictionary) -> Array: return [event["actor"], event["verb"], event["outcome"]]
	)
