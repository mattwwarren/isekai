extends GdUnitTestSuite

## Pure `FullRunPace` (RFC 0016 T1, #1025): the aggregator the full-run bot feeds
## from the battle's own signals. No scene and no link. The battle controller is
## a bare signal source that is never added to the tree.

const _ME := "player:p"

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
					"strikes_landed": 0,
					"strikes_softened": 0,
					"strikes_missed": 0,
					"strikes_turned": 0,
					"rung_turned": 0,
					"rung_stumble": 0,
					"rung_chip": 0,
					"rung_backlash": 0,
					"hostiles": 0,
					"downings": 0,
					"dodges": 0,
					"blocks": 0,
					"openings_spent": 0,
					"hp_lost": 0.0,
					"hp_healed": 0.0,
					"heal_wasted": 0.0,
					"body_spent": 0.0,
					"body_refunded": 0.0,
					"plain_strikes": [],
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
					"strikes_landed": 0,
					"strikes_softened": 0,
					"strikes_missed": 0,
					"strikes_turned": 0,
					"rung_turned": 0,
					"rung_stumble": 0,
					"rung_chip": 0,
					"rung_backlash": 0,
					"hostiles": 0,
					"downings": 0,
					"dodges": 0,
					"blocks": 0,
					"openings_spent": 0,
					"hp_lost": 0.0,
					"hp_healed": 0.0,
					"heal_wasted": 0.0,
					"body_spent": 0.0,
					"body_refunded": 0.0,
					"plain_strikes": [],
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


func _event(actor: String, verb: String, outcome: String, target: Variant) -> Dictionary:
	return (
		TestSupport
		. make_event(
			{
				ContractVocabulary.EVENT_ACTOR_FIELD: actor,
				ContractVocabulary.EVENT_VERB_FIELD: verb,
				ContractVocabulary.EVENT_OUTCOME_FIELD: outcome,
				ContractVocabulary.EVENT_TARGET_FIELD: target,
			}
		)
	)


## The player's strike on `target`, fed straight into `pace`.
func _strike(pace: FullRunPace, target: Variant, outcome := "success") -> void:
	pace.note_event(_ME, _event(_ME, VerbParams.STRIKE, outcome, target))


## `body`'s reaction Event to the player's strike.
func _react(pace: FullRunPace, body: String, verb: String) -> void:
	pace.note_event(_ME, _event(body, verb, "success", _ME))


## `[landed, softened, missed, turned]` of one floor bucket or `ends` entry.
func _strikes(row: Dictionary) -> Array:
	return [
		row["strikes_landed"],
		row["strikes_softened"],
		row["strikes_missed"],
		row["strikes_turned"],
	]


## #1216: before any body reacts, every successful strike on a hostile is landed.
func test_a_successful_strike_with_no_reaction_is_landed() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_strikes(floor_report)).is_equal([1, 0, 0, 0])
	assert_array(_strikes(floor_report["ends"][0])).is_equal([1, 0, 0, 0])
	assert_int(floor_report["presses"]).is_equal(1)


func test_the_targets_reaction_decides_the_bucket() -> void:
	var cases := [
		[VerbParams.DODGE, "fail", [0, 0, 1, 0]],
		[VerbParams.BLOCK, "success", [0, 1, 0, 0]],
		[VerbParams.PARRY, "fail", [0, 0, 0, 1]],
	]
	for case: Array in cases:
		var pace := FullRunPace.new()
		pace.begin_fight(0)
		_react(pace, "e:1", case[0])
		_strike(pace, "e:1", case[1])
		pace.end_fight(0.0, 0.0)

		assert_array(_strikes(pace.report()["0"])).is_equal(case[2])


func test_a_refused_strike_is_a_press_in_no_bucket() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_strike(pace, "e:1", "fail")
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_strikes(floor_report)).is_equal([0, 0, 0, 0])
	assert_int(floor_report["presses"]).is_equal(1)


func test_a_reaction_is_consumed_by_one_strike() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_react(pace, "e:1", VerbParams.BLOCK)
	_strike(pace, "e:1")
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	assert_array(_strikes(pace.report()["0"])).is_equal([1, 1, 0, 0])


func test_a_reaction_from_a_body_other_than_the_target_is_ignored() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_react(pace, "e:2", VerbParams.DODGE)
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	assert_array(_strikes(pace.report()["0"])).is_equal([1, 0, 0, 0])


func test_the_players_own_reactions_and_a_hostiles_strike_are_not_read_as_reactions() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_event(_ME, _event(_ME, VerbParams.DODGE, "success", "e:1"))
	pace.note_event(_ME, _event(_ME, VerbParams.PARRY, "success", "e:1"))
	pace.note_event(_ME, _event("e:1", VerbParams.STRIKE, "success", _ME))
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_strikes(floor_report)).is_equal([1, 0, 0, 0])
	# Parry is not a turn action, so only the dodge and the strike are presses.
	assert_int(floor_report["presses"]).is_equal(2)
	assert_int(floor_report["hostiles"]).is_equal(1)


## Only a turn action is a press, and only a strike is a clash: a social verb on a
## hostile is in no bucket and adds no hostile.
func test_only_a_strike_is_bucketed_and_only_a_turn_action_is_a_press() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_event(_ME, _event(_ME, "examine", "success", "e:1"))
	pace.note_event(_ME, _event(_ME, "persuade", "success", "e:1"))
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_strikes(floor_report)).is_equal([0, 0, 0, 0])
	assert_int(floor_report["presses"]).is_equal(1)
	assert_int(floor_report["hostiles"]).is_equal(0)


func test_a_strike_with_no_target_is_in_no_bucket_and_adds_no_hostile() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_strike(pace, null)
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_strikes(floor_report)).is_equal([0, 0, 0, 0])
	assert_int(floor_report["hostiles"]).is_equal(0)


func test_hostiles_are_distinct_per_fight_and_summed_per_floor() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_strike(pace, "e:1")
	_strike(pace, "e:1")
	_strike(pace, "e:2")
	pace.end_fight(0.0, 0.0)
	pace.begin_fight(0)
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_int(floor_report["ends"][0]["hostiles"]).is_equal(2)
	assert_int(floor_report["ends"][1]["hostiles"]).is_equal(1)
	assert_int(floor_report["hostiles"]).is_equal(3)
	assert_float(floor_report["hostiles_per_fight"]).is_equal(1.5)
	assert_array(_strikes(floor_report)).is_equal([4, 0, 0, 0])


func test_a_restart_carries_no_reaction_strike_or_hostile_into_the_next_fight() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	_strike(pace, "e:2")
	_react(pace, "e:1", VerbParams.DODGE)
	pace.begin_fight(0)
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	var ends: Array = pace.report()["0"]["ends"]
	assert_array(_strikes(ends[1])).is_equal([1, 0, 0, 0])
	assert_int(ends[1]["hostiles"]).is_equal(1)


func test_with_no_fight_open_an_event_and_a_player_phase_record_nothing() -> void:
	EventSink.clear()
	SkillLedger.clear()
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	var player: PlayerActor = auto_free(fight["player"])
	auto_free(fight["enemy"])
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)

	_react(pace, "e:1", VerbParams.DODGE)
	_strike(pace, "e:1")
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 2)

	assert_dict(pace._reactions).is_empty()
	assert_dict(pace._open_hostiles).is_empty()
	assert_array(_strikes(pace._open_strikes)).is_equal([0, 0, 0, 0])
	pace.detach()
	EventSink.clear()
	SkillLedger.clear()


## Hostiles are sampled at each PLAYER phase by the engine's own fight reach, and a
## sampled body stays counted after it dies.
func test_each_player_phase_samples_the_hostiles_in_fight_reach() -> void:
	EventSink.clear()
	SkillLedger.clear()
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	var player: PlayerActor = auto_free(fight["player"])
	var near: EnemySquare = auto_free(fight["enemy"])
	for spot: Array in [["enemy:also", Vector2(-40.0, 0.0)], ["enemy:far", Vector2(2000.0, 0.0)]]:
		var enemy: EnemySquare = auto_free(TestSupport.add_enemy_to_arena(arena, spot[0], spot[1]))
		enemy.set_physics_process(false)
	# A body in reach that is not the player's opponent is not a hostile.
	var ally: PlayerActor = auto_free(TestSupport.make_player("player:ally"))
	arena.actors.add_child(ally, true)
	ally.global_position = Vector2(0.0, 40.0)
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)

	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	near.hp = 0.0
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 2)
	pace.end_fight(0.0, 0.0)

	assert_int(pace.report()["0"]["hostiles"]).is_equal(2)
	pace.detach()
	EventSink.clear()
	SkillLedger.clear()


## `[turned, stumble, chip, backlash]` of one floor bucket or `ends` entry.
func _rungs(row: Dictionary) -> Array:
	return [row["rung_turned"], row["rung_stumble"], row["rung_chip"], row["rung_backlash"]]


## One rung announced, with a measurement of the battle's shape.
func _land(striker: String, rung: String) -> void:
	_turns.clash_rung_landed.emit(
		striker, rung, {"pressure": 0.5, "contributors": ["e:1"], "points": 0}
	)


## #1220: the battle announces each rung, and the pace counts it per floor and fight.
func test_rungs_are_counted_per_floor_and_fight() -> void:
	var pace := FullRunPace.new()
	var floor := [0]
	pace.attach(_turns, func() -> int: return floor[0])
	# With no fight open, a rung is in no count.
	_land(_ME, Clash.CHIP)
	assert_array(_rungs(pace._open_rungs)).is_equal([0, 0, 0, 0])

	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	for rung: String in [Clash.TURNED, Clash.TURNED, Clash.STUMBLE]:
		_land(_ME, rung)
	# A second start while open is a restart: nothing carries into the next fight.
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	_land(_ME, Clash.CHIP)
	pace.poll(0, 0.0, 0.0)
	floor[0] = 1
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)
	_land(_ME, Clash.BACKLASH)
	pace.poll(0, 0.0, 0.0)

	var out := pace.report()
	assert_array(_rungs(out["0"])).is_equal([2, 1, 1, 0])
	assert_array(_rungs(out["0"]["ends"][0])).is_equal([2, 1, 0, 0])
	assert_array(_rungs(out["0"]["ends"][1])).is_equal([0, 0, 1, 0])
	assert_array(_rungs(out["1"])).is_equal([0, 0, 0, 1])

	pace.begin_fight(2)
	pace.detach()
	_land(_ME, Clash.CHIP)
	pace.end_fight(0.0, 0.0)
	assert_array(_rungs(pace.report()["2"])).is_equal([0, 0, 0, 0])


## The strike buckets are the player's own, so the rungs beside them are too: a
## countered body that is not the player is left out.
func test_only_the_players_own_rungs_are_counted() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player(_ME))
	add_child(player)
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)
	pace.begin_fight(0)
	_land("enemy:betrayer", Clash.STUMBLE)
	_land(_ME, Clash.TURNED)
	pace.end_fight(0.0, 0.0)

	assert_array(_rungs(pace.report()["0"])).is_equal([1, 0, 0, 0])
	pace.detach()


## `[dodges, blocks, openings_spent]` of one floor bucket or `ends` entry.
func _answers(row: Dictionary) -> Array:
	return [row["dodges"], row["blocks"], row["openings_spent"]]


## A strike Event by `striker` whose `ctx` says it spent an opening.
func _opening_strike(striker: String, target: String) -> Dictionary:
	var event := _event(striker, VerbParams.STRIKE, "success", target)
	event[ContractVocabulary.EVENT_CTX_FIELD][ContractConditionChecks.EVENT_CTX_OPENING_FIELD] = true
	return event


## #1282: a chosen dodge or block is counted whatever came of it. A parry is what a
## block turned into, and a hostile's dodge or block is a reaction: neither is chosen.
func test_only_the_players_own_dodges_and_blocks_are_counted() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_event(_ME, _event(_ME, VerbParams.DODGE, "success", null))
	pace.note_event(_ME, _event(_ME, VerbParams.DODGE, "fail", null))
	pace.note_event(_ME, _event(_ME, VerbParams.BLOCK, "success", null))
	pace.note_event(_ME, _event(_ME, VerbParams.PARRY, "success", "e:1"))
	_react(pace, "e:1", VerbParams.DODGE)
	_react(pace, "e:1", VerbParams.BLOCK)
	pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = pace.report()["0"]
	assert_array(_answers(floor_report)).is_equal([2, 1, 0])
	assert_array(_answers(floor_report["ends"][0])).is_equal([2, 1, 0])


func test_only_the_players_own_strikes_spend_a_counted_opening() -> void:
	var pace := FullRunPace.new()
	pace.begin_fight(0)
	pace.note_event(_ME, _opening_strike(_ME, "e:1"))
	pace.note_event(_ME, _opening_strike("e:1", _ME))
	_strike(pace, "e:1")
	pace.end_fight(0.0, 0.0)

	assert_array(_answers(pace.report()["0"])).is_equal([0, 0, 1])


## A fight with a player and one hostile, for the plain-strike samples.
func _stand_fight() -> Dictionary:
	EventSink.clear()
	SkillLedger.clear()
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	auto_free(fight["player"])
	auto_free(fight["enemy"])
	return fight


## Announces a blow of `player`'s on `target`, then reports its Event.
func _plain(
	pace: FullRunPace, player: PlayerActor, target: Actor, damage: float, overrides := {}
) -> void:
	player.strike_dealt.emit(
		target,
		damage,
		float(overrides.get("power", player.verb_controller.modified_spec("strike").power)),
		bool(overrides.get("blocked", false)),
		str(overrides.get("damage_type", ""))
	)
	var event := _event(
		player.actor_id,
		VerbParams.STRIKE,
		str(overrides.get("outcome", "success")),
		target.actor_id
	)
	event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD] = overrides.get("skills_fired", [])
	if overrides.has("opening"):
		event[ContractVocabulary.EVENT_CTX_FIELD][ContractConditionChecks.EVENT_CTX_OPENING_FIELD] = true
	pace.note_event(player.actor_id, event)


## The damages of the samples in one floor bucket or `ends` entry, in order.
func _damages(row: Dictionary) -> Array:
	return (row["plain_strikes"] as Array).map(
		func(sample: Dictionary) -> float: return sample["damage"]
	)


## #1282: a sample carries what T2 needs to split the damage into progression
## (`strike_power`), the proficiency layer (`power`) and the attributes.
func test_a_plain_strike_is_sampled_with_its_context() -> void:
	var fight := _stand_fight()
	var player: PlayerActor = fight["player"]
	var enemy: EnemySquare = fight["enemy"]
	enemy.archetype = "husk"
	enemy.attributes = {"con": 41.0}
	player.attributes = {"str": 63.5}
	player.verb_controller.verb_modifiers = {"strike": {"power": 2.5}}
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 7, player)
	_turns.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 1)

	_plain(pace, player, enemy, 14.625)
	_plain(pace, player, enemy, 3.0, {"opening": true})
	pace.end_fight(0.0, 0.0)

	var base := player.verb_controller.verb_params.strike.power
	var expected := {
		"floor": 7,
		"target": "enemy:near",
		"archetype": "husk",
		"special": false,
		"damage": 14.625,
		"str": 63.5,
		"str_base": 63.5,
		"target_con": 41.0,
		"target_con_base": 41.0,
		"strike_power": base,
		"power": base + 2.5,
		"opening": false,
	}
	var bucket: Dictionary = pace.report()["7"]
	assert_dict(bucket["plain_strikes"][0]).is_equal(expected)
	assert_bool(bucket["plain_strikes"][1]["opening"]).is_true()
	assert_array(_damages(bucket)).is_equal([14.625, 3.0])
	assert_array(_damages(bucket["ends"][0])).is_equal([14.625, 3.0])
	pace.detach()


func test_a_strike_that_is_not_plain_is_not_sampled() -> void:
	var fight := _stand_fight()
	var player: PlayerActor = fight["player"]
	var enemy: EnemySquare = fight["enemy"]
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)
	pace.begin_fight(0)

	_plain(pace, player, enemy, 1.0, {"outcome": "fail"})
	_plain(pace, player, enemy, 2.0, {"blocked": true})
	_plain(pace, player, enemy, 3.0, {"damage_type": "heat"})
	_plain(pace, player, enemy, 4.0, {"skills_fired": ["skill:a"]})
	_plain(pace, player, enemy, 5.0, {"power": 99.0})
	StatModifiers.set_timed(enemy, "rider:heat", 0, "attr.con", -3.0, 3)
	_plain(pace, player, enemy, 6.0)
	StatModifiers.clear(enemy)
	StatModifiers.set_timed(player, "rider:heat", 0, "attr.con", -3.0, 3)
	_plain(pace, player, enemy, 7.0)
	StatModifiers.clear(player)
	_plain(pace, player, enemy, 8.0)
	# A strike Event no blow was announced for samples nothing, and never the last blow again.
	pace.note_event(
		player.actor_id, _event(player.actor_id, VerbParams.STRIKE, "success", enemy.actor_id)
	)
	pace.end_fight(0.0, 0.0)

	assert_array(_damages(pace.report()["0"])).is_equal([8.0])
	pace.detach()


func test_a_boss_a_bravest_a_persona_and_an_npc_are_special_targets() -> void:
	var fight := _stand_fight()
	var player: PlayerActor = fight["player"]
	var arena := Arena.containing(player)
	var plain: EnemySquare = fight["enemy"]
	plain.archetype = "husk"
	var boss: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, FloorSpawner.BOSS_ACTOR_ID, Vector2(0.0, 40.0))
	)
	var bravest: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:brave", Vector2(0.0, -40.0))
	)
	bravest.archetype = ContractVocabulary.BRAVEST_ARCHETYPE
	var persona: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:persona", Vector2(-40.0, 0.0))
	)
	persona.persona_id = "persona:1"
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(arena, "npc:test", Vector2(-40.0, 40.0))
	)
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)
	pace.begin_fight(0)
	for target: Actor in [plain, boss, bravest, persona, npc]:
		_plain(pace, player, target, 1.0)
	pace.end_fight(0.0, 0.0)

	var samples: Array = pace.report()["0"]["plain_strikes"]
	(
		assert_array(samples.map(func(row: Dictionary) -> bool: return row["special"]))
		. is_equal([false, true, true, true, true])
	)
	assert_str(samples[2]["archetype"]).is_equal(ContractVocabulary.BRAVEST_ARCHETYPE)
	assert_str(samples[4]["archetype"]).is_empty()
	pace.detach()


func test_a_restart_carries_no_answer_cost_or_sample_into_the_next_fight() -> void:
	var fight := _stand_fight()
	var player: PlayerActor = fight["player"]
	var enemy: EnemySquare = fight["enemy"]
	var pace := FullRunPace.new()
	pace.attach(_turns, func() -> int: return 0, player)
	pace.begin_fight(0)
	pace.note_event(player.actor_id, _event(player.actor_id, VerbParams.DODGE, "success", null))
	player.hp_lost.emit(2.5, true)
	_plain(pace, player, enemy, 9.0)
	# Announced, and the fight restarts before its Event: the next strike must not claim it.
	player.strike_dealt.emit(
		enemy, 9.0, player.verb_controller.modified_spec("strike").power, false, ""
	)
	pace.begin_fight(0)
	pace.note_event(
		player.actor_id, _event(player.actor_id, VerbParams.STRIKE, "success", enemy.actor_id)
	)
	pace.end_fight(0.0, 0.0)

	var ends: Array = pace.report()["0"]["ends"]
	assert_array(_answers(ends[0])).is_equal([1, 0, 0])
	assert_float(ends[0]["hp_lost"]).is_equal(2.5)
	assert_int(ends[0]["downings"]).is_equal(1)
	assert_array(_damages(ends[0])).is_equal([9.0])
	assert_array(_answers(ends[1])).is_equal([0, 0, 0])
	assert_float(ends[1]["hp_lost"]).is_equal(0.0)
	assert_int(ends[1]["downings"]).is_equal(0)
	assert_array(_damages(ends[1])).is_empty()
	pace.detach()
