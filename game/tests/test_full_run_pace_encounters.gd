extends GdUnitTestSuite

## What a fight met and how hard each counter pressed, as `FullRunPace` reports it
## (RFC 0021 T3, #1288). Counters go through `Clash.answer_counter`, so every
## measurement is the battle's own. A fight is opened by hand.

## The keys that exist only where a ranked body was met, then the two only a counter adds.
const RANK_KEYS: Array[String] = ["points", "ranks", "spends", "encounters", "builds"]
const COUNTER_KEYS: Array[String] = ["counters", "peak_pressure"]

var _arena: Arena = null
var _player: PlayerActor = null
var _pace: FullRunPace = null


func before_test() -> void:
	_stand_up()


func after_test() -> void:
	_pace.detach()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A fresh arena and pace, replacing the last pair: the player at the origin, no hostiles.
func _stand_up() -> void:
	if _pace != null:
		_pace.detach()
	if is_instance_valid(_arena):
		_arena.free()
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.clash_enabled = false
	_player = TestSupport.make_player()
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_player.hp_max = ClashSupport.ROOMY_HP
	_player.hp = ClashSupport.ROOMY_HP
	_pace = FullRunPace.new()
	_pace.attach(_arena.turn_controller, func() -> int: return 0, _player)


## A still husk `at`. Between equals it presses 0.5 unranked and 0.5 a point ranked.
func _husk(
	id: String, at: Vector2, rank := "", encounter := "", spends: Array[String] = []
) -> EnemySquare:
	var husk := TestSupport.add_enemy_to_arena(_arena, id, at)
	husk.set_physics_process(false)
	husk.archetype = "husk"
	husk.attributes = {ActorAttributes.STR: 50}
	husk.rank = rank
	husk.encounter = encounter
	husk.spends.assign(spends)
	return husk


## One PLAYER phase of the open fight, which samples the hostiles in reach.
func _sample() -> void:
	_arena.turn_controller.phase_changed.emit(TurnBasedCombat.Phase.PLAYER, 2)


## The strike Event alone, as for a blow that was dodged or countered.
func _struck(target: Actor, outcome := "fail") -> void:
	var event := (
		TestSupport
		. make_event(
			{
				ContractVocabulary.EVENT_ACTOR_FIELD: _player.actor_id,
				ContractVocabulary.EVENT_VERB_FIELD: VerbParams.STRIKE,
				ContractVocabulary.EVENT_OUTCOME_FIELD: outcome,
				ContractVocabulary.EVENT_TARGET_FIELD: target.actor_id,
			}
		)
	)
	_pace.note_event(_player.actor_id, event)


func _counter(by: EnemySquare) -> void:
	Clash.answer_counter(_player, by)


func _close() -> Dictionary:
	_pace.end_fight(0.0, 0.0)
	return _pace.report()["0"]


func _last_end() -> Dictionary:
	return (_close()["ends"] as Array).back()


func _build(husk: EnemySquare, points: int, spends: Array) -> Dictionary:
	return {
		"actor": husk.actor_id,
		"encounter": husk.encounter,
		"archetype": "husk",
		"rank": husk.rank,
		"points": points,
		"spends": spends,
	}


func _assert_absent(row: Dictionary, keys: Array) -> void:
	for key: String in keys:
		assert_bool(row.has(key)).override_failure_message(key).is_false()


func test_a_mixed_fight_reports_every_ranked_body_once() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a", ["speed", "speed"])
	var grunt := _husk("enemy:grunt", Vector2(-40.0, 0.0), "grunt", "enc:b", ["might"])
	_husk("enemy:plain", Vector2(0.0, 40.0))
	_pace.begin_fight(0)
	_sample()
	_sample()
	_struck(rare)
	_struck(rare, "success")

	var floor_report := _close()
	for row: Dictionary in [floor_report, floor_report["ends"][0]]:
		assert_int(row["points"]).is_equal(4)
		assert_dict(row["ranks"]).is_equal({"rare": 1, "grunt": 1})
		assert_dict(row["spends"]).is_equal({"speed": 2, "might": 1})
		assert_array(row["encounters"]).is_equal(["enc:a", "enc:b"])
		assert_array(row["builds"]).is_equal(
			[_build(rare, 3, ["speed", "speed"]), _build(grunt, 1, ["might"])]
		)
		_assert_absent(row, COUNTER_KEYS)


func test_ranked_bodies_that_bought_nothing_report_empty_spends() -> void:
	_husk("enemy:a", Vector2(40.0, 0.0), "grunt", "enc:a")
	_pace.begin_fight(0)
	_sample()
	assert_dict(_close()["spends"]).is_equal({})


func test_each_counter_keeps_its_own_reach_and_the_peak_is_the_highest() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a")
	var grunt := _husk("enemy:grunt", Vector2(-40.0, 0.0), "grunt", "enc:a")
	_pace.begin_fight(0)
	_counter(rare)
	TestSupport.place_at_edge_gap(grunt, _player, grunt.strike_reach_px() + 1.0)
	_counter(rare)

	var floor_report := _close()
	var expected := [
		{
			"rung": Clash.CHIP,
			"pressure": 2.0,
			"contributors": [rare.actor_id, grunt.actor_id],
			"points_in_reach": 4,
		},
		{
			"rung": Clash.STUMBLE,
			"pressure": 1.5,
			"contributors": [rare.actor_id],
			"points_in_reach": 3,
		},
	]
	for row: Dictionary in [floor_report, floor_report["ends"][0]]:
		assert_array(row["counters"]).is_equal(expected)
		assert_float(row["peak_pressure"]).is_equal(2.0)


func test_unranked_and_boss_weights_press_without_adding_points() -> void:
	var boss := _husk(FloorSpawner.BOSS_ACTOR_ID, Vector2(40.0, 0.0))
	var plain := _husk("enemy:plain", Vector2(-40.0, 0.0))
	_pace.begin_fight(0)
	_counter(plain)
	var heavy := _husk("enemy:heavy", Vector2(0.0, 40.0), "heavy", "enc:a")
	_counter(plain)

	var counters: Array = _last_end()["counters"]
	assert_float(counters[0]["pressure"]).is_equal_approx(3.0, 0.0001)
	assert_array(counters[0]["contributors"]).is_equal([plain.actor_id, boss.actor_id])
	_assert_absent(counters[0], ["points_in_reach"])
	assert_float(counters[1]["pressure"]).is_equal_approx(4.0, 0.0001)
	assert_array(counters[1]["contributors"]).contains([heavy.actor_id])
	assert_int(counters[1]["points_in_reach"]).is_equal(2)


## Both bodies are gone before their Event is read, so only the blow itself saw them.
## No PLAYER phase sampled either, and the blocked blow is not a plain strike.
func test_a_struck_body_is_read_as_the_blow_lands() -> void:
	var doomed := _husk("enemy:doomed", Vector2(40.0, 0.0), "grunt", "enc:a")
	var guarded := _husk("enemy:guarded", Vector2(-40.0, 0.0), "heavy", "enc:b")
	doomed.hp = 0.5
	_pace.begin_fight(0)

	var event := _player.verb_controller.resolve(
		"strike", {"target": doomed, "shape": Attack.SHAPE_SWEEP}
	)
	assert_float(doomed.hp).is_equal(0.0)
	var builds := [_build(doomed, 1, []), _build(guarded, 2, [])]
	_arena.actors.remove_child(auto_free(doomed))
	_pace.note_event(_player.actor_id, event)
	var power := _player.verb_controller.modified_spec(VerbParams.STRIKE).power
	_player.strike_dealt.emit(guarded, 1.0, power, true, "")
	_arena.actors.remove_child(auto_free(guarded))
	_struck(guarded, "success")

	var end := _last_end()
	assert_array(end["builds"]).is_equal(builds)
	assert_array(end["plain_strikes"]).has_size(1)


func test_a_dodged_or_countered_target_is_read_off_its_event() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a")
	_pace.begin_fight(0)
	_struck(rare)
	assert_array(_last_end()["builds"]).is_equal([_build(rare, 3, [])])


func test_a_body_is_read_once_a_fight_and_again_in_the_next() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a", ["guard"])
	_pace.begin_fight(0)
	_sample()
	rare.spends.append("might")
	_sample()
	_struck(rare)
	assert_array(_last_end()["builds"]).is_equal([_build(rare, 3, ["guard"])])
	_pace.begin_fight(0)
	_sample()
	assert_array(_last_end()["builds"]).is_equal([_build(rare, 3, ["guard", "might"])])


func test_a_player_outside_any_arena_meets_no_build() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a")
	_arena.actors.remove_child(auto_free(_player))
	_pace.begin_fight(0)
	_struck(rare)
	var floor_report := _close()
	assert_int(floor_report["hostiles"]).is_equal(1)
	_assert_absent(floor_report, RANK_KEYS)


func test_a_counter_keeps_its_own_list_of_contributors() -> void:
	var contributors: Array[String] = ["enemy:a"]
	_pace.begin_fight(0)
	_arena.turn_controller.clash_rung_landed.emit(
		_player.actor_id, Clash.TURNED, {"pressure": 0.5, "contributors": contributors, "points": 0}
	)
	contributors.append("enemy:late")
	assert_array(_last_end()["counters"][0]["contributors"]).is_equal(["enemy:a"])


func test_a_legacy_fight_has_no_rank_keys_and_counter_keys_only_after_a_counter() -> void:
	var plain := _husk("enemy:plain", Vector2(40.0, 0.0))
	_pace.begin_fight(0)
	_sample()
	_struck(plain)
	var quiet := _close()
	for row: Dictionary in [quiet, quiet["ends"][0]]:
		_assert_absent(row, RANK_KEYS + COUNTER_KEYS)

	_pace.begin_fight(0)
	_counter(plain)
	var countered := _close()
	for row: Dictionary in [countered, countered["ends"][1]]:
		_assert_absent(row, RANK_KEYS)
		assert_array(row["counters"]).is_equal(
			[{"rung": Clash.TURNED, "pressure": 0.5, "contributors": [plain.actor_id]}]
		)
		assert_float(row["peak_pressure"]).is_equal(0.5)


func test_a_floor_adds_up_its_fights_and_hands_out_copies() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a", ["guard"])
	var grunt := _husk("enemy:grunt", Vector2(400.0, 0.0), "grunt", "enc:a", ["guard"])
	_pace.begin_fight(0)
	_sample()
	_counter(rare)
	_pace.end_fight(0.0, 0.0)
	_pace.begin_fight(0)
	_sample()
	_struck(grunt)
	_counter(rare)
	var floor_report := _close()

	assert_int(floor_report["points"]).is_equal(7)
	assert_dict(floor_report["ranks"]).is_equal({"rare": 2, "grunt": 1})
	assert_dict(floor_report["spends"]).is_equal({"guard": 3})
	assert_array(floor_report["encounters"]).is_equal(["enc:a"])
	assert_array(floor_report["builds"]).is_equal(
		[_build(rare, 3, ["guard"]), _build(rare, 3, ["guard"]), _build(grunt, 1, ["guard"])]
	)
	assert_array(floor_report["counters"]).has_size(2)
	assert_float(floor_report["peak_pressure"]).is_equal(1.5)

	var before := JSON.stringify(_pace.report())
	for row: Dictionary in [floor_report, floor_report["ends"][0]]:
		row["builds"][0]["spends"].append("might")
		row["counters"][0]["contributors"].append("enemy:forged")
	assert_str(JSON.stringify(_pace.report())).is_equal(before)


func test_nothing_carries_over_a_restart_and_only_the_open_fight_counts() -> void:
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a")
	_counter(rare)
	_pace.begin_fight(0)
	_sample()
	_counter(rare)
	# The restart: the body leaves before the second fight samples.
	rare.global_position = Vector2(2000.0, 0.0)
	var plain := _husk("enemy:plain", Vector2(-40.0, 0.0))
	_pace.begin_fight(0)
	_sample()
	_arena.turn_controller.clash_rung_landed.emit(
		"enemy:betrayer", Clash.CHIP, {"pressure": 9.0, "contributors": ["x"], "points": 3}
	)
	_pace.end_fight(0.0, 0.0)
	_pace.begin_fight(0)
	_counter(plain)
	_pace.end_fight(0.0, 0.0)
	_pace.begin_fight(0)
	_pace.detach()
	_counter(rare)

	var floor_report := _close()
	var ends: Array = floor_report["ends"]
	assert_array(ends[0]["counters"]).has_size(1)
	assert_int(ends[0]["points"]).is_equal(3)
	_assert_absent(ends[1], RANK_KEYS + COUNTER_KEYS)
	_assert_absent(ends[2], RANK_KEYS)
	assert_array(ends[2]["counters"]).has_size(1)
	_assert_absent(ends[3], RANK_KEYS + COUNTER_KEYS)
	assert_array(floor_report["counters"]).has_size(2)


## Two encounters, three counters across changing reach, one lethal strike.
func _scripted_report() -> Dictionary:
	_stand_up()
	var rare := _husk("enemy:rare", Vector2(40.0, 0.0), "rare", "enc:a", ["speed"])
	var grunt := _husk("enemy:grunt", Vector2(-40.0, 0.0), "grunt", "enc:b")
	_pace.begin_fight(0)
	_sample()
	_counter(rare)
	_counter(grunt)
	_struck(rare)
	rare.global_position = Vector2(400.0, 0.0)
	_counter(grunt)
	_pace.end_fight(0.0, 0.0)
	return _pace.report()


func test_the_same_fight_reports_byte_for_byte_the_same() -> void:
	var first := JSON.stringify(_scripted_report())
	assert_str(JSON.stringify(_scripted_report())).is_equal(first)


func test_rung_counts_split_by_points_from_the_report_alone() -> void:
	var report: Dictionary = JSON.parse_string(JSON.stringify(_scripted_report()))
	var split := {}
	for row: Dictionary in report["0"]["counters"]:
		var key := "%s/%d" % [row["rung"], int(row.get("points_in_reach", 0))]
		split[key] = int(split.get(key, 0)) + 1
	assert_dict(split).is_equal({"chip/4": 2, "turned/1": 1})
	var counted := 0
	for rung: String in Clash.RUNGS:
		counted += int(report["0"]["rung_%s" % rung])
	assert_int(counted).is_equal((report["0"]["counters"] as Array).size())
