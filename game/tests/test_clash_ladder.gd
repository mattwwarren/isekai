extends GdUnitTestSuite

## What a drawn counter costs its striker (RFC 0020 B2; D-PRESSURE and D-LADDER). The
## draw is never stubbed: a case that needs a counter searches run seeds for a stream
## that draws one (`ClashSupport.seed_for`).

const ROOMY_HP := ClashSupport.ROOMY_HP
## The most `str` a floor-zero husk is generated with: base 50, bias 3, jitter 4.
const HUSK_STR_MAX := 57
## Three bodies at this `str` against a neutral `con` land between the chip and the
## backlash thresholds.
const CHIP_STR := 72
const HUSK_SPOTS: Array[Vector2] = [Vector2(40.0, 0.0), Vector2(-40.0, 0.0), Vector2(0.0, 40.0)]

var _arena: Arena
var _player: PlayerActor
var _husks: Array[EnemySquare] = []
## `[striker id, rung]` for each rung the arena announced.
var _rungs: Array = []
## The measurement each of those carried (RFC 0021 T3).
var _measures: Array[Dictionary] = []


func before_test() -> void:
	_stand_up(3)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_one_floor_zero_husk_only_turns_the_blow() -> void:
	for strength: int in [50, HUSK_STR_MAX]:
		_stand_up(1, strength)
		assert_str(_countered_strike()["outcome"]).is_equal("fail")
		assert_array(_rungs).is_equal([[_player.actor_id, Clash.TURNED]])
		_assert_cost(_player, false, 0.0, false)


func test_three_husks_in_reach_stumble_and_no_higher() -> void:
	for strength: int in [50, HUSK_STR_MAX]:
		_stand_up(3, strength)
		assert_str(_countered_strike()["outcome"]).is_equal("fail")
		assert_array(_rungs).is_equal([[_player.actor_id, Clash.STUMBLE]])
		_assert_cost(_player, true, 0.0, false)


func test_a_boss_alone_reaches_backlash() -> void:
	var strength := LocalFloorGenerator.boss_attribute_base(10)
	_stand_up(1, strength, FloorSpawner.BOSS_ACTOR_ID)
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.BACKLASH]])
	_assert_cost(_player, false, 0.0, true)

	_stand_up(1, strength)
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.TURNED]])


## Between equals each point presses 0.5, so the rungs count points and not bodies
## (RFC 0021 B1): 3 stumble, 4 chip and 6 draw a backlash. The first rank counters.
func test_ranked_bodies_press_by_their_points() -> void:
	# [ranks in reach, pressure, rung, stumbles, hp lost, takes a backlash]
	var cases := [
		[["grunt"], 0.5, Clash.TURNED, false, 0.0, false],
		[["heavy"], 1.0, Clash.TURNED, false, 0.0, false],
		[["rare"], 1.5, Clash.STUMBLE, true, 0.0, false],
		[["unique"], 1.5, Clash.STUMBLE, true, 0.0, false],
		[["grunt", "heavy"], 1.5, Clash.STUMBLE, true, 0.0, false],
		[["rare", "grunt"], 2.0, Clash.CHIP, true, 4.0, false],
		[["rare", "rare"], 3.0, Clash.BACKLASH, false, 0.0, true],
	]
	for case: Array in cases:
		var ranks: Array = case[0]
		_stand_up(ranks.size(), 50)
		for index: int in ranks.size():
			_husks[index].rank = ranks[index]
		(
			assert_float(Clash.pressure(_player, _husks[0]))
			. override_failure_message(str(ranks))
			. is_equal_approx(case[1], 0.0001)
		)
		assert_str(_countered_strike()["outcome"]).is_equal("fail")
		assert_array(_rungs).is_equal([[_player.actor_id, case[2]]])
		_assert_cost(_player, case[3], case[4], case[5])


func test_a_ranked_peer_out_of_reach_adds_nothing() -> void:
	_stand_up(2, 50)
	_husks[0].rank = "rare"
	_husks[1].rank = "rare"
	_husks[1].global_position = Vector2(400.0, 0.0)
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(1.5, 0.0001)
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.STUMBLE]])


func test_a_counter_is_measured_with_who_pressed_and_their_points() -> void:
	_stand_up(3, 50)
	_husks[0].rank = "rare"
	_husks[2].rank = "rare"
	_husks[2].global_position = Vector2(400.0, 0.0)
	Clash.answer_counter(_player, _husks[0])
	assert_array(_measures).is_equal(
		[{"pressure": 2.0, "contributors": [_husks[0].actor_id, _husks[1].actor_id], "points": 3}]
	)


func test_a_countered_strike_is_measured_as_pressure_reads_it_before_the_rung_costs() -> void:
	_stand_up(3, CHIP_STR)
	var expected := Clash.pressure(_player, _husks[0])
	var at_emit: Array = []
	_arena.turn_controller.clash_rung_landed.connect(
		func(_striker: String, _rung: String, _measure: Dictionary) -> void:
			at_emit.append_array([_player.hp, _player.is_staggered()])
	)
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.CHIP]])
	assert_float(_measures[0]["pressure"]).is_equal(expected)
	assert_array(_measures[0]["contributors"]).is_equal(
		[_husks[0].actor_id, _husks[1].actor_id, _husks[2].actor_id]
	)
	assert_int(_measures[0]["points"]).is_equal(0)
	assert_array(at_emit).is_equal([ROOMY_HP, false])


## The weights a legacy floor has always had. The boss keeps its own even if it were
## given a rank.
func test_unranked_bodies_and_the_boss_keep_their_weights_on_every_floor() -> void:
	for floor: int in range(0, 11):
		var strength := LocalFloorGenerator.boss_attribute_base(floor)
		var gap := GapCurve.gap(float(strength), ActorAttributes.NEUTRAL)
		_stand_up(1, strength)
		assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(gap, 0.0001)
		_husks[0].archetype = ContractVocabulary.BRAVEST_ARCHETYPE
		assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(gap, 0.0001)
		_stand_up(1, strength, FloorSpawner.BOSS_ACTOR_ID)
		assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(5.0 * gap, 0.0001)
		_husks[0].rank = "rare"
		assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(5.0 * gap, 0.0001)


## The pair is `str` against `con`, read live on both sides.
func test_pressure_weighs_strength_against_the_strikers_constitution() -> void:
	_stand_up(1, HUSK_STR_MAX)
	_player.attributes = {ActorAttributes.CON: 40}
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(
		GapCurve.gap(float(HUSK_STR_MAX), 40.0), 0.0001
	)


func test_each_rung_is_reachable_by_setting_pressure() -> void:
	assert_float(Clash.STUMBLE_PRESSURE).is_equal(1.2)
	assert_float(Clash.CHIP_PRESSURE).is_equal(2.0)
	assert_float(Clash.BACKLASH_PRESSURE).is_equal(2.6)
	# [pressure, rung, stumbles, hp lost, takes a backlash]
	var cases := [
		[0.0, Clash.TURNED, false, 0.0, false],
		[Clash.STUMBLE_PRESSURE - 0.001, Clash.TURNED, false, 0.0, false],
		[Clash.STUMBLE_PRESSURE, Clash.STUMBLE, true, 0.0, false],
		[Clash.CHIP_PRESSURE - 0.001, Clash.STUMBLE, true, 0.0, false],
		[Clash.CHIP_PRESSURE, Clash.CHIP, true, Clash.CHIP_DAMAGE, false],
		[Clash.BACKLASH_PRESSURE - 0.001, Clash.CHIP, true, Clash.CHIP_DAMAGE, false],
		[Clash.BACKLASH_PRESSURE, Clash.BACKLASH, false, 0.0, true],
	]
	for case: Array in cases:
		_stand_up(1)
		assert_str(Clash.land_rung(_player, _husks[0], case[0])).is_equal(case[1])
		assert_array(_rungs).is_equal([[_player.actor_id, case[1]]])
		_assert_cost(_player, case[2], case[3], case[4])


func test_chip_is_four_hp_and_a_stumble() -> void:
	_stand_up(3, CHIP_STR)
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.CHIP]])
	_assert_cost(_player, true, 4.0, false)
	assert_vector(_player.last_hit_from_position).is_equal(_husks[0].global_position)
	assert_array(_player.stat_modifiers).is_empty()


## The mark every peer names the rung from (RFC 0020 B4).
func test_each_rung_marks_the_striker() -> void:
	var cases := {
		0.0: Clash.TURNED,
		Clash.STUMBLE_PRESSURE: Clash.STUMBLE,
		Clash.CHIP_PRESSURE: Clash.CHIP,
		Clash.BACKLASH_PRESSURE: Clash.BACKLASH,
	}
	for total: float in cases:
		_stand_up(1)
		Clash.land_rung(_player, _husks[0], total)
		var expected := Vector2i(1, Clash.MARKS.find(cases[total]))
		assert_vector(_player.clash_mark).override_failure_message(cases[total]).is_equal(expected)
		assert_vector(_husks[0].clash_mark).is_equal(Vector2i.ZERO)


func test_a_chip_that_downs_the_striker_is_still_marked() -> void:
	_player.hp = Clash.CHIP_DAMAGE
	Clash.land_rung(_player, _husks[0], Clash.CHIP_PRESSURE)
	assert_bool(_player.is_downed).is_true()
	assert_vector(_player.clash_mark).is_equal(Vector2i(1, Clash.MARKS.find(Clash.CHIP)))


## A counter names both bodies: the reaction on the one that drew it, the rung on
## the one it cost.
func test_a_counter_marks_both_bodies() -> void:
	_countered_strike()
	assert_vector(_husks[0].clash_mark).is_equal(Vector2i(1, Clash.MARKS.find(Clash.COUNTER)))
	assert_vector(_player.clash_mark).is_equal(Vector2i(1, Clash.MARKS.find(Clash.STUMBLE)))
	for joiner: EnemySquare in _husks.slice(1):
		assert_vector(joiner.clash_mark).is_equal(Vector2i.ZERO)


## Joining is presence, not an action: the strike moves nothing on the joiners.
func test_a_joining_body_pays_nothing_and_emits_nothing() -> void:
	var before := _joiner_state()
	_countered_strike()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.STUMBLE]])
	assert_array(_joiner_state()).is_equal(before)
	var lines := EventSink.events().map(
		func(event: Dictionary) -> Array: return [event["actor"], event["verb"]]
	)
	assert_array(lines).is_equal([[_husks[0].actor_id, "parry"], [_player.actor_id, "strike"]])


func test_horde_grouping_does_not_change_pressure() -> void:
	var grouped := Clash.pressure(_player, _husks[0])
	assert_float(grouped).is_equal_approx(1.5, 0.0001)
	_husks[1].archetype = "pikeman"
	_husks[2].archetype = "kennel-hound"
	_husks[2].speed = 2.0
	assert_float(Clash.pressure(_player, _husks[0])).is_equal(grouped)


func test_only_standing_hostiles_with_the_striker_in_reach_join() -> void:
	_stand_up(2)
	var joiner := _husks[1]
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(1.0, 0.0001)

	joiner.disposition = 1.0
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(0.5, 0.0001)
	joiner.disposition = -1.0
	joiner.hp = 0.0
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(0.5, 0.0001)
	joiner.hp = ROOMY_HP

	# Its own reach, edge to edge, and inclusive.
	var reach := joiner.strike_reach_px()
	TestSupport.place_at_edge_gap(joiner, _player, reach)
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(1.0, 0.0001)
	TestSupport.place_at_edge_gap(joiner, _player, reach + 1.0)
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(0.5, 0.0001)
	joiner.verb_controller.verb_params.strike.range = reach + 2.0
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(1.0, 0.0001)
	joiner.global_position = Vector2(400.0, 0.0)

	var npc := _npc()
	npc.disposition = -1.0
	assert_float(Clash.pressure(_player, _husks[0])).is_equal_approx(0.5, 0.0001)


## The countering body counts wherever it stands and whatever it is; the striker
## never presses on itself.
func test_the_countering_body_always_counts_and_the_striker_never_does() -> void:
	_stand_up(2)
	_husks[1].global_position = Vector2(400.0, 0.0)
	assert_float(Clash.pressure(_player, _husks[1])).is_equal_approx(1.0, 0.0001)
	_husks[0].global_position = Vector2(-400.0, 0.0)
	assert_float(Clash.pressure(_player, _npc())).is_equal_approx(0.5, 0.0001)
	assert_float(Clash.pressure(_husks[0], _npc())).is_equal_approx(0.5, 0.0001)


func test_a_chosen_parry_still_staggers_for_parry_stagger_ms() -> void:
	_player.verb_controller.resolve("block", {})
	var event := _husks[0].verb_controller.resolve(
		"strike", {"target": _player, "shape": Attack.SHAPE_SWEEP}
	)
	assert_str(event["outcome"]).is_equal("fail")
	assert_int(_husks[0].stagger_remaining_ms()).is_equal(
		_player.verb_controller.verb_params.parry_stagger_ms
	)
	assert_int(_husks[0].stumbled_until_turn).is_equal(0)
	assert_array(_rungs).is_empty()


func test_a_stumbled_player_loses_exactly_the_next_turn() -> void:
	_start_battle()
	_countered_press()
	_assert_the_next_turn_is_lost()
	_assert_the_turn_after_lands()


## The hostiles commit nothing in the beats around the counter, so the run clock is
## behind the player's own due tick: a tick deadline would already have passed.
func test_a_stumbled_player_loses_the_next_turn_when_the_clock_lags() -> void:
	for husk: EnemySquare in _husks:
		husk.global_position += Vector2(150.0, 0.0)
	_start_battle()
	_press("observe", _husks[0])
	for index: int in _husks.size():
		_husks[index].global_position = HUSK_SPOTS[index]
	assert_int(_arena.turn_controller.current_tick).is_less(_player.next_at)

	_countered_press()
	_assert_the_next_turn_is_lost()
	_assert_the_turn_after_lands()


## A second player's beat moves the shared clock and not the striker's own turns.
func test_a_stumbled_player_loses_the_next_turn_with_two_players_queued() -> void:
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	other.global_position = Vector2(0.0, -40.0)
	other.hp_max = ROOMY_HP
	other.hp = ROOMY_HP
	_start_battle()
	_arena.turn_controller._begin_or_join_battle(other)

	_countered_press()
	assert_bool(_arena.turn_controller.can_player_act(other)).is_true()
	other.verb_controller.request_verb("observe", {"target": _husks[0]})
	assert_int(other.turns_taken).is_equal(1)
	_assert_the_next_turn_is_lost()


func test_a_stumbled_body_neither_dodges_nor_blocks() -> void:
	for verb: String in ["dodge", "block"]:
		_stand_up(3)
		_start_battle()
		_countered_press()
		EventSink.clear()
		_press(verb)
		assert_str(_events_of(_player, verb)[0]["outcome"]).is_equal("fail")
		assert_array(_events_of(_player, "parry")).is_empty()
		var answers := _strikes_by_hostiles()
		assert_array(answers).is_not_empty()
		for answer: Dictionary in answers:
			assert_str(answer["outcome"]).override_failure_message(verb).is_equal("success")
		assert_bool(_player.blocking).is_false()
		assert_bool(_player.is_iframe_active()).is_false()
		assert_bool(_player.is_staggered()).is_false()


## A board step is a decision too, so it spends the stumble.
func test_a_board_step_spends_the_stumble() -> void:
	_start_battle()
	_countered_press()
	assert_bool(_player.is_staggered()).is_true()
	_arena.turn_controller.request_player_move_step(_player, Vector2.UP)
	assert_int(_player.turns_taken).is_equal(2)
	assert_bool(_player.is_staggered()).is_false()


## Out of a fight the player's own decisions still count its turns.
func test_a_player_countered_out_of_a_fight_loses_one_action() -> void:
	_stand_up(0)
	_arena.turn_controller.enabled = true
	var npc := _npc()
	Clash.land_rung(_player, npc, Clash.STUMBLE_PRESSURE)
	# The first press stands for the countered strike, the second is the lost one.
	for _decision: int in 2:
		assert_bool(_player.is_staggered()).is_true()
		_press("strike", npc)
	assert_bool(_player.is_staggered()).is_false()


func test_a_stumbled_hostile_striker_loses_one_strike() -> void:
	_stand_up(2)
	var striker := _husks[0]
	var landed := [false]
	# The rung lands inside the strike's own resolution, before its beat commits it.
	var counter := func(event: Dictionary) -> void:
		if not landed[0] and event["actor"] == striker.actor_id:
			landed[0] = true
			Clash.land_rung(striker, _husks[1], Clash.STUMBLE_PRESSURE)
	EventSink.event_submitted.connect(counter)
	_start_battle()
	for _beat: int in 4:
		_player.cooldowns.clear()
		_press("observe", _husks[1])
	EventSink.event_submitted.disconnect(counter)

	assert_array(_rungs).is_equal([[striker.actor_id, Clash.STUMBLE]])
	var outcomes := _events_of(striker, "strike").map(
		func(event: Dictionary) -> String: return event["outcome"]
	)
	assert_array(outcomes).is_equal(["success", "fail", "success", "success"])
	assert_int(striker.stumbled_until_turn).is_equal(2)
	assert_bool(striker.is_staggered()).is_false()


## A soothed body strikes from the real-time state machine, so no beat ever counts
## its turns. It stumbles on the run clock instead, or it would never recover.
func test_an_off_clock_striker_recovers_with_the_run_clock() -> void:
	var striker := _husks[0]
	striker.disposition = 1.0
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.should_pause_enemy(striker)).is_false()
	Clash.land_rung(striker, _npc(), Clash.STUMBLE_PRESSURE)
	assert_bool(striker.is_staggered()).is_true()
	assert_int(striker.stagger_remaining_ms()).is_equal(TimelineClock.interval(striker))

	TestSupport.set_tick(_arena, TimelineClock.interval(striker))
	assert_int(striker.turns_taken).is_equal(0)
	assert_bool(striker.is_staggered()).is_false()


## Its strikes come from the real-time state machine, so they are what spend the
## backlash (D-BACKLASH). The loop is written out here: the driver in
## `test_backlash_remap.gd` is private to that suite and `TestSupport` is full.
func test_an_off_clock_strikers_backlash_expires_on_its_own_strikes() -> void:
	var striker := _husks[0]
	striker.disposition = 1.0
	striker._has_intimidated = true
	_arena.turn_controller.enabled = true
	Clash.land_rung(striker, _npc(), Clash.BACKLASH_PRESSURE)
	var turns := int(striker.active_backlash_data["duration_turns"])
	EventSink.clear()

	var actions := 0
	for _step: int in 10 * turns:
		striker.tick(1.0)
		var taken := EventSink.events().filter(
			func(event: Dictionary) -> bool: return event["actor"] == striker.actor_id
		)
		if taken.size() == actions:
			continue
		actions = taken.size()
		if actions >= turns:
			break
		assert_str(striker.active_backlash_id).is_not_empty()

	assert_int(actions).is_equal(turns)
	assert_str(striker.active_backlash_id).is_empty()
	assert_int(striker.turns_taken).is_equal(0)


func test_lethal_chip_downs_the_player_and_the_battle_ends_cleanly() -> void:
	_stand_up(3, CHIP_STR)
	_player.hp = Clash.CHIP_DAMAGE
	_start_battle()
	_countered_press()
	assert_array(_rungs).is_equal([[_player.actor_id, Clash.CHIP]])
	assert_bool(_player.is_downed).is_true()
	assert_str(_player.downed_by).is_equal(_husks[0].actor_id)
	assert_str(_player.killing_blow.verb).is_equal(VerbParams.PARRY)
	assert_int(_player.stumbled_until_turn).is_equal(0)
	assert_int(_arena.turn_controller.turn_index).is_equal(0)
	assert_array(_strikes_by_hostiles()).is_empty()


func test_the_backlash_pick_replays_from_the_seed() -> void:
	var first := _backlash_from_seed(11)
	assert_array(_backlash_from_seed(11)).is_equal(first)
	var ids := {}
	for run_seed: int in range(1, 30):
		ids[_backlash_from_seed(run_seed)[0]] = true
	assert_int(ids.size()).is_greater(1)

	var clock := TimelineClock.new()
	for _turn: int in int(_player.active_backlash_data["duration_turns"]):
		assert_str(_player.active_backlash_id).is_not_empty()
		clock.advance(_player)
		BacklashRemap.expire_if_due(_player)
	assert_str(_player.active_backlash_id).is_empty()


## The striker's own stream under its own tag, so the reaction's and the red roll's
## draws do not move.
func test_the_backlash_reads_its_own_stream() -> void:
	_arena.run_state.run_seed = 7
	var rng := _arena.run_state.rng_for("player:test|clash_backlash|0|enemy:0")
	var expected := str(BacklashCatalog.pick(rng)["id"])
	Clash.land_rung(_player, _husks[0], Clash.BACKLASH_PRESSURE)
	assert_str(_player.active_backlash_id).is_equal(expected)


## A fresh arena, replacing the last one: the player at the origin and `count`
## hostile husks of `strength` around it. `first_id` names the first of them.
func _stand_up(count: int, strength := 50, first_id := "enemy:0") -> void:
	if is_instance_valid(_arena):
		_arena.free()
	EventSink.clear()
	_rungs = []
	_measures = []
	_husks = []
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.clash_enabled = true
	_arena.turn_controller.clash_rung_landed.connect(
		func(striker_id: String, rung: String, measure: Dictionary) -> void:
			_rungs.append([striker_id, rung])
			_measures.append(measure)
	)
	_player = TestSupport.make_player()
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	for index: int in count:
		var id := first_id if index == 0 else "enemy:%d" % index
		var husk := TestSupport.add_enemy_to_arena(_arena, id, HUSK_SPOTS[index])
		husk.set_physics_process(false)
		husk.archetype = "husk"
		husk.attributes = {ActorAttributes.STR: strength}
		_husks.append(husk)
	for body: Actor in [_player] + _husks:
		body.hp_max = ROOMY_HP
		body.hp = ROOMY_HP


func _npc() -> NPCSquare:
	return TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, -40.0))


## The player's strike on the first husk, countered, with no turn clock running.
func _countered_strike() -> Dictionary:
	assert_bool(ClashSupport.seed_for(_arena, _player, _husks[0], Clash.COUNTER)).is_true()
	return _player.verb_controller.resolve(
		"strike", {"target": _husks[0], "shape": Attack.SHAPE_SWEEP}
	)


func _start_battle() -> void:
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)


## One press through the entry point a real one takes.
func _press(verb: String, target: Actor = null) -> void:
	var aim := {} if target == null else {"target": target, "shape": Attack.SHAPE_SWEEP}
	_player.verb_controller.request_verb(verb, aim)


## The player's strike on the first husk, countered, as one live beat.
func _countered_press() -> void:
	assert_bool(ClashSupport.seed_for(_arena, _player, _husks[0], Clash.COUNTER)).is_true()
	EventSink.clear()
	_press("strike", _husks[0])
	assert_str(_events_of(_player, "strike")[0]["outcome"]).is_equal("fail")
	assert_array(_events_of(_husks[0], "parry")).has_size(1)


## The player holds the turn, its strike on a second husk is refused as staggered
## rather than answered, and the turn is spent all the same (D-TURN).
func _assert_the_next_turn_is_lost() -> void:
	var turns := _arena.turn_controller
	var controller := _player.verb_controller
	var second := _husks[1]
	var before := [second.hp, _player.turns_taken, turns.turn_index]
	assert_bool(turns.can_player_act(_player)).is_true()
	var spec := controller.modified_spec("strike")
	assert_str(controller._gate_fail_reason("strike", spec, second)).is_equal("staggered")
	EventSink.clear()
	_press("strike", second)
	assert_str(_events_of(_player, "strike")[0]["outcome"]).is_equal("fail")
	assert_array(_events_of(second, "dodge")).is_empty()
	assert_array(_events_of(second, "block")).is_empty()
	assert_array(_events_of(second, "parry")).is_empty()
	assert_array([second.hp, _player.turns_taken, turns.turn_index]).is_equal(
		[before[0], before[1] + 1, before[2] + 1]
	)


func _assert_the_turn_after_lands() -> void:
	assert_bool(_arena.turn_controller.can_player_act(_player)).is_true()
	assert_bool(_player.is_staggered()).is_false()
	# No reaction may answer this one, so it lands for certain.
	_arena.clash_enabled = false
	EventSink.clear()
	_press("strike", _husks[1])
	assert_str(_events_of(_player, "strike")[0]["outcome"]).is_equal("success")


func _assert_cost(body: Actor, stumbles: bool, hp_lost: float, takes_backlash: bool) -> void:
	assert_bool(body.is_staggered()).is_equal(stumbles)
	assert_float(ROOMY_HP - body.hp).is_equal_approx(hp_lost, 0.001)
	assert_bool(body.active_backlash_id.is_empty()).is_equal(not takes_backlash)


## Everything a cost or a decision would have moved on the two joiners.
func _joiner_state() -> Array:
	return _husks.slice(1).map(
		func(husk: EnemySquare) -> Array:
			return [
				husk.body_component.current,
				husk.mana_component.current,
				husk.reacted_at_turn,
				husk.turns_taken,
				husk.turn_count,
				husk.last_parry_at_ms,
			]
	)


func _backlash_from_seed(run_seed: int) -> Array:
	_stand_up(1)
	_arena.run_state.run_seed = run_seed
	Clash.land_rung(_player, _husks[0], Clash.BACKLASH_PRESSURE)
	return [_player.active_backlash_id, _player.active_backlash_data]


func _events_of(actor: Actor, verb: String) -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool:
			return event["actor"] == actor.actor_id and event["verb"] == verb
	)


func _strikes_by_hostiles() -> Array:
	return TestSupport.strike_events().filter(
		func(event: Dictionary) -> bool: return event["actor"] != _player.actor_id
	)
