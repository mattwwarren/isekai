extends GdUnitTestSuite

## Pure `FullRunPace` (RFC 0016 T1, #1025): the aggregator the full-run bot feeds
## from the battle's own signals. No scene and no link. The battle controller is
## a bare signal source that is never added to the tree.

var _turns: TurnBasedCombat = null


func before_test() -> void:
	_turns = auto_free(TurnBasedCombat.new())


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_one_fight_reports_its_exact_counts_and_end() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(2)
	pace.note_turn()
	pace.note_turn()
	pace.note_turn()
	pace.note_press(1)
	pace.note_press(3)
	pace.end_fight(12.5, -4.0)

	var floor_report: Dictionary = pace.report()["2"]
	assert_int(floor_report["fights"]).is_equal(1)
	assert_int(floor_report["turns"]).is_equal(3)
	assert_int(floor_report["presses"]).is_equal(2)
	assert_int(floor_report["skills_fired"]).is_equal(4)
	(
		assert_array(floor_report["ends"])
		. is_equal(
			[
				{
					"turns": 3,
					"presses": 2,
					"skills_fired": 4,
					"not_fired": {},
					"mana": 12.5,
					"body": -4.0,
				}
			]
		)
	)


func test_a_zero_press_fight_still_counts_with_no_divide_by_zero() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_turn()
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_int(floor_report["fights"]).is_equal(1)
	assert_float(floor_report["fires_per_press"]).is_equal(0.0)
	assert_float(floor_report["turns_per_fight"]).is_equal(1.0)


func test_two_floors_keep_separate_buckets_in_first_seen_order() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(3)
	pace.end_fight(0.0, 0.0)
	pace.begin_fight(1)
	pace.end_fight(0.0, 0.0)

	var out := pace.report()
	assert_array(out.keys()).is_equal(["3", "1"])
	assert_int(out["3"]["fights"]).is_equal(1)
	assert_int(out["1"]["fights"]).is_equal(1)


func test_a_press_with_no_open_fight_is_not_counted() -> void:
	var pace := FullRunPace.new()
	pace.note_press(2)
	pace.note_turn()
	assert_dict(pace.report()).is_empty()


func test_a_second_start_while_open_closes_the_first_as_a_restart() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_turn()
	pace.begin_fight(0)
	pace.note_turn()
	pace.note_turn()
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_int(floor_report["fights"]).is_equal(2)
	assert_int(floor_report["turns"]).is_equal(3)


func test_ratios_are_rounded_to_three_decimals() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_turn()
	pace.note_turn()
	pace.note_turn()
	pace.note_turn()
	pace.note_turn()
	pace.note_press(0)
	pace.note_press(0)
	pace.note_press(0)
	pace.note_press(2)
	pace.note_press(0)
	pace.end_fight(33.33333, 66.66666)
	pace.begin_fight(0)
	pace.note_turn()
	pace.note_turn()
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_float(floor_report["turns_per_fight"]).is_equal(3.5)
	assert_float(floor_report["fires_per_press"]).is_equal(0.4)
	assert_float(floor_report["ends"][0]["mana"]).is_equal(33.333)
	assert_float(floor_report["ends"][0]["body"]).is_equal(66.667)


func test_a_fight_still_open_at_report_time_is_dropped() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_turn()
	assert_dict(pace.report()).is_empty()


func test_signals_open_count_and_close_a_fight_through_poll() -> void:
	var pace := FullRunPace.new()
	var floor := [4]
	pace.attach(_turns, func() -> int: return floor[0])

	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	_turns.phase_changed.emit(TurnBasedCombat.Phase.ENEMY, 1)
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 2)
	_turns.phase_changed.emit(TurnBasedCombat.Phase.ENEMY, 2)
	pace.note_press(1)
	_turns.turn_index = 2
	pace.poll(2, 5.0, 6.0)
	assert_dict(pace.report()).is_empty()

	_turns.turn_index = 0
	pace.poll(0, 7.0, 8.0)
	var floor_report: Dictionary = pace.report()["4"]
	assert_int(floor_report["fights"]).is_equal(1)
	assert_int(floor_report["turns"]).is_equal(2)
	assert_int(floor_report["presses"]).is_equal(1)
	(
		assert_array(floor_report["ends"])
		. is_equal(
			[
				{
					"turns": 2,
					"presses": 1,
					"skills_fired": 1,
					"not_fired": {},
					"mana": 7.0,
					"body": 8.0,
				}
			]
		)
	)
	pace.detach()


func test_detach_stops_counting() -> void:
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0)
	pace.detach()
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	_turns.phase_changed.emit(TurnBasedCombat.Phase.ENEMY, 1)
	pace.poll(0, 0.0, 0.0)
	assert_dict(pace.report()).is_empty()


## #1172: at each PLAYER phase the pace snapshots the player's reasons, and the next press
## tallies every row whose skill did not fire, once. A fired id is left out.
func test_a_press_tallies_each_skill_that_did_not_fire_by_reason() -> void:
	EventSink.clear()
	SkillLedger.clear()
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	var player: PlayerActor = auto_free(fight["player"])
	assert_bool(EffectSupport.seed_hand(arena, player, 1)).is_true()
	for skill_id: String in ["skill:pa", "skill:pb", "skill:pc"]:
		(
			assert_bool(
				EffectSupport.grant_costed(player, skill_id, [EffectSupport.range_effect(1.0)])
			)
			. is_true()
		)
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)

	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	pace.note_press(0, [])
	pace.note_press(0, [])
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 2)
	pace.note_press(1, ["skill:pa"])
	pace.end_fight(0.0, 0.0)

	var ends: Array = pace.report()["0"]["ends"]
	(
		assert_dict(ends[0]["not_fired"])
		. is_equal(
			{
				"skill:pa": {"not_yet": 1},
				"skill:pb": {"not_yet": 2},
				"skill:pc": {"not_armed": 2},
			}
		)
	)
	pace.detach()
	EventSink.clear()
	SkillLedger.clear()


func test_a_player_less_attach_takes_no_snapshot() -> void:
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0)

	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	pace.note_press(0, [])
	pace.end_fight(0.0, 0.0)

	assert_dict(pace.report()["0"]["ends"][0]["not_fired"]).is_empty()
	pace.detach()
