extends GdUnitTestSuite

## The big blow (RFC 0021 B2, D-BIGBLOW): a body that bought it strikes once a fight at
## double power, on its second prepared strike, behind its own tell, then stumbles.
## `test_networking_big_blow.gd` covers a client's copy of the tell.

const ROOMY_HP := ClashSupport.ROOMY_HP
const POINTS_FIXTURE := "%s/fixtures/floor/valid/20_point_pool_full.json"
const HEAVY_IDS := ["enemy:room:1:0:0", "enemy:room:1:0:1"]
const UNIQUE_ID := "enemy:room:3:1:0"
const SPEND := "big_blow"
## Inside a player's combat reach and outside the hostile's strike reach.
const OUT_OF_STRIKE_GAP := 100.0
const BESIDE := Vector2(40.0, 0.0)

var _arena: Arena = null
var _turns: TurnBasedCombat
var _player: PlayerActor
var _other: PlayerActor
var _enemy: EnemySquare
## HP the player lost to each turn, in order.
var _lost: Array[float] = []


func before_test() -> void:
	_stand_up([SPEND])


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


# --- The blow -------------------------------------------------------------------


func test_the_second_strike_of_a_fight_is_doubled_once_and_costs_one_action() -> void:
	var power := _power()
	_turns.begin_battle(_player)
	_move(5)
	assert_array(_lost).is_equal([power, power * 2.0, 0.0, power, power])
	assert_float(_power()).is_equal(power)
	assert_int(_enemy.turns_taken).is_equal(5)


func test_the_tell_is_up_only_while_the_blow_is_the_next_strike() -> void:
	_turns.begin_battle(_player)
	assert_bool(_enemy.has_pending_turn_attack()).is_true()
	assert_bool(_enemy.big_blow_tell).is_false()
	_move()
	assert_bool(_player.turn_input_allowed).is_true()
	assert_bool(_enemy.big_blow_tell).is_true()
	for _beat: int in 3:
		_move()
		assert_bool(_enemy.big_blow_tell).is_false()


func test_every_defense_spends_the_blow_and_the_body_loses_one_action() -> void:
	var power := _power()
	var softened := (
		power * 2.0 * _player.verb_controller.modified_spec(VerbParams.BLOCK).power as float
	)
	var cases := [
		["move", power * 2.0], ["dodge", 0.0], ["block", 0.0], ["unaffordable block", softened]
	]
	for case: Array in cases:
		_stand_up([SPEND])
		_turns.begin_battle(_player)
		_move()
		var answer: String = case[0]
		match answer:
			"move":
				_move()
			"unaffordable block":
				_player.verb_controller.verb_params.parry.cost = ROOMY_HP
				_press("block")
			_:
				_press(answer)
		assert_float(_lost[1]).override_failure_message(answer).is_equal_approx(case[1], 0.001)
		assert_bool(_enemy.big_blow.spent).override_failure_message(answer).is_true()
		assert_bool(_enemy.is_staggered()).override_failure_message(answer).is_true()
		_move(2)
		assert_array(_lost.slice(2)).override_failure_message(answer).is_equal([0.0, power])


## The stumble stands in for the parry's fixed stagger; the rest of a parry is kept.
func test_a_parried_blow_opens_the_body_without_the_fixed_stagger() -> void:
	_turns.begin_battle(_player)
	_move()
	_press("block")
	assert_int(_events_of("parry").size()).is_equal(1)
	assert_int(_enemy.stagger_until_tick).is_equal(0)
	assert_array(_player.opening_component.open_rows()).has_size(1)
	assert_bool(_enemy.is_staggered()).is_true()


func test_an_ordinary_parry_keeps_its_stagger() -> void:
	_turns.begin_battle(_player)
	_press("block")
	assert_int(_events_of("parry").size()).is_equal(1)
	assert_int(_enemy.stagger_until_tick).is_equal(
		_player.verb_controller.verb_params.parry_stagger_ms
	)
	assert_int(_enemy.stumbled_until_turn).is_equal(0)


func test_a_stumbling_body_draws_no_reaction() -> void:
	_arena.clash_enabled = true
	_enemy.archetype = "the-warden"
	_turns.begin_battle(_player)
	_move(2)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.assert_no_reaction(self, _player, _enemy)
	_move()
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


# --- A fast body ----------------------------------------------------------------


func test_a_fast_body_shows_the_tell_before_the_first_input() -> void:
	var power := _power()
	var powers := _record_powers()
	_enemy.speed = 2.0
	_turns.begin_battle(_player)
	assert_int(_turns.pending_attack_count(_player)).is_equal(2)
	assert_bool(_enemy.big_blow_tell).is_true()
	_move()
	assert_array(powers).is_equal([power, power * 2.0])
	assert_bool(_enemy.big_blow_tell).is_false()
	EventSink.clear()
	_move()
	assert_array(_strike_outcomes()).is_equal(["fail", "success"])
	assert_array(powers).is_equal([power, power * 2.0, power])


func test_a_blow_first_in_a_double_beat_loses_that_beats_second_action() -> void:
	var power := _power()
	_enemy.speed = 2.0
	_enemy.big_blow.strikes = 1
	_turns.begin_battle(_player)
	_move()
	assert_array(_strike_outcomes()).is_equal(["success", "fail"])
	assert_float(_lost[0]).is_equal(power * 2.0)
	assert_int(_enemy.turns_taken).is_equal(2)
	assert_bool(_enemy.is_staggered()).is_false()


func test_a_strike_refused_after_a_parry_leaves_the_blow_unspent() -> void:
	var power := _power()
	_enemy.speed = 2.0
	_turns.begin_battle(_player)
	_press("block")
	assert_array(_strike_outcomes()).is_equal(["fail", "fail"])
	assert_int(_enemy.big_blow.strikes).is_equal(1)
	assert_bool(_enemy.big_blow.spent).is_false()
	assert_bool(_enemy.big_blow_tell).is_true()
	_move()
	assert_float(_lost[1]).is_equal(power * 2.0)


# --- Cancels, refusals and misses -----------------------------------------------


func test_a_cancel_clears_the_tell_and_keeps_the_blow() -> void:
	_turns.begin_battle(_player)
	_move()
	_turns._cancel_pending_attacks()
	assert_bool(_enemy.big_blow_tell).is_false()
	_assert_progress(1, false)
	_turns._prepare_attacks(_player)
	assert_bool(_enemy.big_blow_tell).is_true()


func test_a_front_player_leaving_rearms_the_tell_for_the_next() -> void:
	_two_players()
	_move()
	_move_as(_other)
	assert_bool(_enemy.big_blow_tell).is_true()
	_turns._remove_from_queue(_player)
	assert_object(_enemy._telegraph_target).is_same(_other)
	assert_bool(_enemy.big_blow_tell).is_true()
	_assert_progress(1, false)


func test_a_target_out_of_reach_makes_the_blow_miss() -> void:
	_turns.begin_battle(_player)
	_move()
	_step_away()
	_move()
	assert_float(_lost[1]).is_equal(0.0)
	_assert_progress(2, true)
	assert_bool(_enemy.is_staggered()).is_true()
	assert_int(_enemy.owed_blow_until_turn).is_equal(3)
	assert_bool(_enemy.big_blow_tell).is_false()


func test_a_strike_refused_for_more_than_range_spends_nothing() -> void:
	for refusal: String in ["cooldown", "staggered"]:
		_stand_up([SPEND])
		_turns.begin_battle(_player)
		_move()
		if refusal == "cooldown":
			_enemy.cooldowns[VerbParams.STRIKE] = _enemy.turn_count + 5
		else:
			_enemy.stagger(10 * TimelineClock.BASE_INTERVAL_TICKS)
		_step_away()
		_move()
		assert_array(_strike_outcomes()).override_failure_message(refusal).is_equal(
			["success", "fail"]
		)
		_assert_progress(1, false)
		assert_int(_enemy.stumbled_until_turn).is_equal(0)
		assert_int(_enemy.owed_blow_until_turn).is_equal(0)


func test_an_untold_strike_is_never_the_blow() -> void:
	var power := _power()
	_turns.begin_battle(_player)
	_enemy.big_blow.strikes = 1
	assert_bool(_enemy.big_blow_tell).is_false()
	_move()
	assert_float(_lost[0]).is_equal(power)
	_assert_progress(2, false)


## A backlash can turn the strike into another verb: that is no swing.
func test_another_verb_out_of_range_is_not_a_swing() -> void:
	_player.global_position = Vector2(-1000.0, 0.0)
	_enemy.big_blow.open(true)
	var event := _enemy.verb_controller.resolve("intimidate", {"target": _player})
	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(_enemy.big_blow.close()).is_false()
	_enemy.big_blow.open(true)
	event = _enemy.verb_controller.resolve("strike", {"target": _player})
	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(_enemy.big_blow.close()).is_true()


func test_a_players_strike_out_of_reach_is_an_ordinary_miss() -> void:
	_turns.begin_battle(_player)
	_step_away()
	_press("strike", {"target": _enemy})
	assert_array(_strike_outcomes()).contains(["fail"])
	_assert_progress(1, false)


func test_a_player_parried_by_another_keeps_the_fixed_stagger() -> void:
	_two_players()
	_other.blocking = true
	_other.block_press_is_fresh = true
	var spec := _player.verb_controller.modified_spec(VerbParams.STRIKE)
	var outcome := StrikeSwing.resolve(_player, spec, _other, Attack.SHAPE_SWEEP, "")
	assert_str(outcome).is_equal("fail")
	assert_int(_player.stagger_remaining_ms()).is_equal(
		_other.verb_controller.verb_params.parry_stagger_ms
	)


# --- The fight's edge -----------------------------------------------------------


func test_a_fight_that_ends_on_a_release_rearms_the_blow() -> void:
	var power := _power()
	for release: Callable in [_expire_idle, _hold_for_pick]:
		for beats: int in [1, 2]:
			_stand_up([SPEND])
			_turns.begin_battle(_player)
			_move(beats)
			_assert_progress(beats, beats == 2)
			release.call(_player)
			assert_bool(_turns._battle_started).is_false()
			_assert_progress(0, false)
			_rejoin(_player)
			_lost.clear()
			_move(3)
			var expected := [power, power * 2.0, 0.0] if beats == 1 else [0.0, power, power * 2.0]
			assert_array(_lost).is_equal(expected)


func test_a_release_with_another_player_queued_keeps_the_progress() -> void:
	for release: Callable in [_expire_idle, _hold_for_pick]:
		for spent: bool in [false, true]:
			_stand_up([SPEND])
			_two_players()
			_move()
			_move_as(_other)
			if spent:
				_move()
			release.call(_turns._turn_player)
			assert_bool(_turns._battle_started).is_true()
			_assert_progress(2 if spent else 1, spent)


# --- The lost action ------------------------------------------------------------


func test_the_lost_action_outlives_the_fight_and_is_spent_out_of_reach() -> void:
	_turns.begin_battle(_player)
	_move(2)
	_turns._end_battle()
	_assert_progress(0, false)
	assert_int(_enemy.owed_blow_until_turn).is_equal(3)
	_step_away()
	_turns.begin_battle(_player)
	assert_bool(_enemy.has_pending_turn_attack()).is_false()
	_move()
	assert_int(_enemy.turns_taken).is_equal(3)
	assert_bool(_enemy.is_staggered()).is_false()
	_move()
	assert_int(_enemy.turns_taken).is_equal(3)
	assert_int(_turns.turn_index).is_equal(3)


## Fast enough to be due twice in the beat, so the second action is spent with no tell.
func test_a_double_beat_out_of_reach_spends_both_owed_and_missed_actions() -> void:
	_enemy.speed = 2.0
	_enemy.big_blow.strikes = 1
	_turns.begin_battle(_player)
	_step_away()
	_move()
	assert_bool(_enemy.big_blow.spent).is_true()
	assert_int(_enemy.turns_taken).is_equal(2)
	assert_bool(_enemy.is_staggered()).is_false()


## Due twice out of reach with one action owed: the second due action is not forced.
func test_only_the_one_owed_action_is_forced() -> void:
	_turns.begin_battle(_player)
	_move(2)
	_step_away()
	_enemy.speed = 2.0
	_turns._cancel_pending_attacks()
	_turns._prepare_attacks(_player)
	assert_array(_turns._owed_turns).has_size(2)
	_move()
	assert_int(_enemy.turns_taken).is_equal(3)


func test_a_cancelled_beat_forgets_the_turns_it_owed() -> void:
	_turns.begin_battle(_player)
	_move(2)
	_step_away()
	_turns._cancel_pending_attacks()
	_turns._prepare_attacks(_player)
	assert_array(_turns._owed_turns).contains_exactly([_enemy])
	_turns._prepare_attacks(_player)
	assert_array(_turns._owed_turns).contains_exactly([_enemy])
	_turns._cancel_pending_attacks()
	assert_array(_turns._owed_turns).is_empty()


func test_a_dead_or_freed_body_owes_nothing() -> void:
	for gone: String in ["dead", "freed"]:
		_stand_up([SPEND])
		_turns.begin_battle(_player)
		_move(2)
		_step_away()
		_turns._cancel_pending_attacks()
		_turns._prepare_attacks(_player)
		assert_array(_turns._owed_turns).has_size(1)
		if gone == "dead":
			_enemy.hp = 0.0
			_move()
			assert_int(_enemy.turns_taken).is_equal(2)
		else:
			_enemy.free()
			_move()
		assert_bool(_turns._battle_started).is_false()


func test_an_unrelated_stumble_commits_no_turn_out_of_reach() -> void:
	_turns.begin_battle(_player)
	_move(3)
	assert_bool(_enemy.is_staggered()).is_false()
	_step_away()
	_turns._cancel_pending_attacks()
	_turns._prepare_attacks(_player)
	Clash.land_rung(_enemy, _player, Clash.STUMBLE_PRESSURE)
	_move(3)
	assert_int(_enemy.turns_taken).is_equal(3)
	assert_bool(_enemy.is_staggered()).is_true()


func test_a_blow_from_a_body_soothed_in_that_decision_costs_run_clock_time() -> void:
	var power := _power()
	var powers := _record_powers()
	_enemy.disposition = -0.4
	_turns.begin_battle(_player)
	_move()
	_press("soothe", {"target": _enemy})
	assert_array(powers).is_equal([power, power * 2.0])
	assert_int(_enemy.turns_taken).is_equal(2)
	_assert_on_the_run_clock()
	_assert_a_new_stumble_forces_nothing()


## The second player's beat does not hold the striker, so the lost action is still owed
## when the soothe lands (#1274).
func test_a_lost_action_still_owed_at_the_soothe_moves_to_the_run_clock() -> void:
	_enemy.disposition = -0.4
	_two_players()
	_move()
	_move_as(_other)
	_move()
	assert_int(_enemy.owed_blow_until_turn).is_equal(3)
	assert_int(_turns.pending_attack_count(_other)).is_equal(0)
	_press_as(_other, "soothe", {"target": _enemy})
	assert_int(_enemy.turns_taken).is_equal(2)
	assert_int(_enemy.stumbled_until_turn).is_equal(0)
	assert_int(_enemy.owed_blow_until_turn).is_equal(0)
	_assert_on_the_run_clock()
	_assert_a_new_stumble_forces_nothing()


func test_a_solo_soothe_after_the_blow_has_nothing_left_to_move() -> void:
	_enemy.disposition = -0.4
	_turns.begin_battle(_player)
	_move(2)
	_press("soothe", {"target": _enemy})
	assert_array(_strike_outcomes()).is_equal(["success", "success", "fail"])
	assert_str(_enemy.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)
	assert_int(_enemy.turns_taken).is_equal(3)
	assert_int(_enemy.stagger_until_tick).is_equal(0)
	assert_bool(_enemy.is_staggered()).is_false()
	assert_bool(_turns._owes_blow_turn(_enemy)).is_false()


# --- What it does not touch -----------------------------------------------------


func test_the_blow_lands_no_rung_and_marks_nobody() -> void:
	var rungs := []
	_turns.clash_rung_landed.connect(
		func(striker_id: String, rung: String) -> void: rungs.append([striker_id, rung])
	)
	_turns.begin_battle(_player)
	_move(3)
	assert_bool(_enemy.big_blow.spent).is_true()
	assert_array(rungs).is_empty()
	assert_vector(_enemy.clash_mark).is_equal(Vector2i.ZERO)


func test_the_blow_reports_an_ordinary_strike() -> void:
	_turns.begin_battle(_player)
	_move(2)
	var events := TestSupport.strike_events()
	assert_array(events).has_size(2)
	assert_array(events[1].keys()).is_equal(events[0].keys())
	assert_array(events[1]["ctx"].keys()).is_equal(events[0]["ctx"].keys())
	assert_array(events[1]["skills_fired"]).is_empty()
	assert_str(events[1]["outcome"]).is_equal("success")


func test_a_body_that_did_not_buy_it_fights_as_before() -> void:
	var fights := []
	for spends: Array in [[], ["might"]]:
		_stand_up(spends)
		_turns.begin_battle(_player)
		for _beat: int in 4:
			assert_bool(_enemy.big_blow_tell).is_false()
			_move()
		assert_array(_lost).is_equal([_power(), _power(), _power(), _power()])
		assert_int(_enemy.stumbled_until_turn).is_equal(0)
		fights.append(_rows())
	assert_array(fights[0]).is_equal(fights[1])


func test_the_same_seed_replays_the_same_fight() -> void:
	var first := _scripted_fight()
	assert_array(first).is_not_empty()
	assert_array(_scripted_fight()).is_equal(first)


func test_a_real_time_strike_is_never_the_blow() -> void:
	var powers := _record_powers()
	for _cycle: int in 4:
		TestSupport.run_one_attack_cycle(_enemy, _player)
		_enemy.body_component.reset()
	assert_array(powers).is_equal([_power(), _power(), _power(), _power()])
	_assert_progress(0, false)
	assert_bool(_enemy.is_staggered()).is_false()


func test_a_spawned_body_arms_only_what_it_bought() -> void:
	_player.free()
	_enemy.free()
	_arena.build_floor(TestSupport.make_floor_doc(POINTS_FIXTURE % ContractLoader.contract_dir()))
	assert_bool(_due(UNIQUE_ID)).is_true()
	for actor_id: String in HEAVY_IDS:
		assert_bool(_due(actor_id)).override_failure_message(actor_id).is_false()


func test_the_tell_draws_a_diamond_of_its_own_colour() -> void:
	var preview: WindupPreview = _enemy.get_node("WindupPreview")
	assert_array(preview.big_blow_points()).is_empty()
	_enemy.big_blow_tell = true
	var points := preview.big_blow_points()
	assert_array(points).has_size(5)
	assert_vector(points[0]).is_equal(points[4])
	var center := preview.to_local(_enemy.global_position)
	var radius := 2.0 * _enemy.half_extent()
	var axes: Array[Vector2] = [Vector2.UP, Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT]
	for index in axes.size():
		var vertex := center + axes[index] * radius
		assert_vector(points[index]).is_equal_approx(vertex, Vector2(0.01, 0.01))
	var ordinary := _enemy.feedback_params.windup_outline_color
	assert_bool(WindupPreview.BIG_BLOW_COLOR.is_equal_approx(ordinary)).is_false()
	_enemy.hp = 0.0
	assert_array(preview.big_blow_points()).is_empty()
	var ownerless: WindupPreview = auto_free(WindupPreview.new())
	assert_array(ownerless.big_blow_points()).is_empty()


# --- Fixtures -------------------------------------------------------------------


func _stand_up(spends: Array) -> void:
	if is_instance_valid(_arena):
		_arena.free()
	EventSink.clear()
	_lost.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_turns = _arena.turn_controller
	_turns.enabled = true
	_other = null
	_player = TestSupport.make_player()
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_enemy = TestSupport.add_enemy_to_arena(_arena, "enemy:blow", BESIDE)
	_enemy.set_physics_process(false)
	_enemy.archetype = "husk"
	_enemy.spends.assign(spends)
	for body: Actor in [_player, _enemy]:
		body.hp_max = ROOMY_HP
		body.hp = ROOMY_HP


func _two_players() -> void:
	_other = TestSupport.add_player_to_arena(self, _arena, "player:other")
	_other.global_position = Vector2(0.0, 40.0)
	_other.hp_max = ROOMY_HP
	_other.hp = ROOMY_HP
	_turns.begin_battle(_player)
	_turns._begin_or_join_battle(_other)


func _power() -> float:
	return _enemy.verb_controller.verb_params.strike.power


func _move(count := 1) -> void:
	for _turn: int in count:
		_spend(func() -> void: _turns.player_move_resolved(_player))


func _move_as(player: PlayerActor) -> void:
	assert_object(_turns._turn_player).is_same(player)
	_turns.player_move_resolved(player)


func _press(verb: String, aim := {}) -> void:
	_spend(func() -> void: _press_as(_player, verb, aim))


func _press_as(player: PlayerActor, verb: String, aim := {}) -> void:
	assert_bool(_turns.can_player_act(player)).is_true()
	player.verb_controller.request_verb(verb, aim)


## One turn of the first player's, recording what it lost to the beat.
func _spend(act: Callable) -> void:
	assert_object(_turns._turn_player).is_same(_player)
	var before := _player.hp
	act.call()
	_lost.append(before - _player.hp)


## The player steps out of the hostile's strike reach, still in the fight.
func _step_away() -> void:
	TestSupport.place_at_edge_gap(_player, _enemy, OUT_OF_STRIKE_GAP)


func _expire_idle(_front: PlayerActor) -> void:
	TestSupport.expire_idle_turn(_arena)


func _hold_for_pick(front: PlayerActor) -> void:
	TestSupport.owe_level_up(_arena, front)
	_turns._hold_for_pick(front)


func _rejoin(player: PlayerActor) -> void:
	assert_bool(player.turn_idle_protected).is_true()
	TestSupport.owe_level_up(_arena, player, 0)
	_turns._begin_or_join_battle(player, true)
	assert_bool(_turns._battle_started).is_true()


func _record_powers() -> Array:
	var powers := []
	_enemy.strike_dealt.connect(
		func(_target: Actor, _damage: float, power: float, _blocked: bool, _type: String) -> void:
			powers.append(power)
	)
	return powers


func _events_of(verb: String) -> Array:
	return EventSink.events().filter(func(event: Dictionary) -> bool: return event["verb"] == verb)


func _strike_outcomes() -> Array:
	return TestSupport.strike_events().map(
		func(event: Dictionary) -> String: return event["outcome"]
	)


func _rows() -> Array:
	return EventSink.events().map(
		func(event: Dictionary) -> Array:
			return [
				event[ContractVocabulary.EVENT_TICKS_FIELD],
				event["actor"],
				event["verb"],
				event["outcome"],
				event["target"]
			]
	)


func _scripted_fight() -> Array:
	_stand_up([SPEND])
	_arena.clash_enabled = true
	_enemy.archetype = "the-warden"
	_enemy.speed = 1.5
	_arena.run_state.run_seed = 7
	_turns.begin_battle(_player)
	for verb: String in ["strike", "dodge", "block", "strike", "dodge", "strike"]:
		_player.body_component.reset()
		_press(verb, {"target": _enemy} if verb == "strike" else {})
	return [_rows(), _lost.duplicate()]


func _due(actor_id: String) -> bool:
	var body := _arena.actor_for_id(actor_id) as EnemySquare
	return body.big_blow.due(body.spends, 2)


func _assert_progress(strikes: int, spent: bool) -> void:
	assert_int(_enemy.big_blow.strikes).is_equal(strikes)
	assert_bool(_enemy.big_blow.spent).is_equal(spent)


func _assert_on_the_run_clock() -> void:
	assert_str(_enemy.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)
	assert_int(_enemy.stagger_remaining_ms()).is_equal(TimelineClock.interval(_enemy))
	assert_bool(_turns._owes_blow_turn(_enemy)).is_false()


## The blow's debt is gone, so a later stumble waits for the body's own next strike.
func _assert_a_new_stumble_forces_nothing() -> void:
	var taken := _enemy.turns_taken
	_turns._end_battle()
	_enemy.disposition = -1.0
	_step_away()
	_turns.begin_battle(_player)
	Clash.land_rung(_enemy, _player, Clash.STUMBLE_PRESSURE)
	_move()
	assert_int(_enemy.turns_taken).is_equal(taken)
	assert_int(_enemy.stumbled_until_turn).is_equal(taken + 2)
