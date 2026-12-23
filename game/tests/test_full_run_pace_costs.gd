extends GdUnitTestSuite

## What a fight costs the player, as `FullRunPace` reports it (RFC 0021 T1, #1282),
## measured off a real arena at the doors the costs go through. Gross figures: a spend
## and a refund in one turn are both seen. A fight is opened by hand here, so nothing
## but the case's own calls can cost anything.

const _SHARES := {"body": 0.25, "mana": 0.0}

var _arena: Arena = null
var _player: PlayerActor = null
var _pace: FullRunPace = null
var _floor := [0]


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_floor = [0]
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	if _pace != null:
		_pace.detach()
	_pace = null
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Stands the player on a floor healing `heal` of max HP a kill, with 100 HP at most,
## and opens a fight on it.
func _open_fight(heal := 1.0) -> void:
	_player = RefundSupport.stand_player(
		self, _arena, RefundSupport.floor_doc(_SHARES.duplicate(), heal)
	)
	_player.hp_max = 100.0
	_player.hp = 100.0
	_pace = FullRunPace.new()
	_pace.attach(_arena.turn_controller, func() -> int: return _floor[0], _player, _arena.run_state)
	_pace.begin_fight(_floor[0])


func _close() -> Dictionary:
	_pace.end_fight(0.0, 0.0)
	return _pace.report()[str(_floor[0])]


## `[hp_lost, hp_healed, heal_wasted, body_spent, body_refunded]` of one row.
func _costs(row: Dictionary) -> Array:
	return [
		row["hp_lost"],
		row["hp_healed"],
		row["heal_wasted"],
		row["body_spent"],
		row["body_refunded"],
	]


func test_a_blow_past_zero_loses_only_the_hp_there_was() -> void:
	_open_fight()
	_player.hp = 7.25
	_player.take_damage(50.0, "enemy:x")
	assert_array(_costs(_close())).is_equal([7.25, 0.0, 0.0, 0.0, 0.0])


func test_a_blow_that_takes_nothing_is_not_announced() -> void:
	_open_fight()
	var seen := [0]
	_player.hp_lost.connect(func(_amount: float, _emptied: bool) -> void: seen[0] += 1)
	_player.take_damage(0.0, "enemy:x")
	assert_int(seen[0]).is_equal(0)


func test_a_kill_at_full_hp_wastes_the_whole_heal() -> void:
	_open_fight(0.25)
	await RefundSupport.credited_kill(self, _arena, _player)
	var row := _close()
	assert_float(row["hp_healed"]).is_equal(0.0)
	assert_float(row["heal_wasted"]).is_equal(25.0)


func test_a_heal_that_overflows_is_split_into_healed_and_wasted() -> void:
	_open_fight(0.25)
	_player.hp = 90.5
	await RefundSupport.credited_kill(self, _arena, _player)
	var row := _close()
	assert_float(row["hp_healed"]).is_equal(9.5)
	assert_float(row["heal_wasted"]).is_equal(15.5)


## A temporary excess over the ceiling is not a negative heal.
func test_a_kill_above_the_ceiling_heals_nothing() -> void:
	_open_fight(0.25)
	_player.hp = 110.0
	await RefundSupport.credited_kill(self, _arena, _player)
	var row := _close()
	assert_float(row["hp_healed"]).is_equal(0.0)
	assert_float(row["heal_wasted"]).is_equal(25.0)


func test_another_players_kill_heal_is_not_the_bots() -> void:
	_open_fight()
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	_arena.run_state.kill_healed.emit(other, 3.0, 4.0)
	assert_array(_costs(_close())).is_equal([0.0, 0.0, 0.0, 0.0, 0.0])


## The net of this turn is a player at full HP with more body than it spent. Each
## gross figure is still there.
func test_costs_that_cancel_out_in_one_turn_are_all_reported() -> void:
	_open_fight()
	var body := _player.body_component
	var refund := body.body_params.max_body * 0.25
	_player.take_damage(30.5, "enemy:x")
	body.spend(40.25)
	await RefundSupport.credited_kill(self, _arena, _player)

	assert_float(_player.hp).is_equal(100.0)
	assert_array(_costs(_close())).is_equal(
		[30.5, 30.5, 69.5, 40.25, snappedf(minf(refund, 40.25), 0.001)]
	)


func test_a_spend_past_the_floor_and_a_refund_past_the_cap_count_what_moved() -> void:
	_open_fight()
	var body := _player.body_component
	var full := body.body_params.max_body
	body.current = -full + 4.5
	body.spend(20.0)
	body.spend(20.0)
	body.current = full - 1.75
	body.refund(20.0)
	body.refund(20.0)
	assert_array(_costs(_close())).is_equal([0.0, 0.0, 0.0, 4.5, 1.75])


func test_a_pool_that_does_not_move_announces_nothing() -> void:
	_open_fight()
	var body := _player.body_component
	var seen := [0]
	var count := func(_amount: float) -> void: seen[0] += 1
	body.spent.connect(count)
	body.refunded.connect(count)
	body.refund(5.0)
	body.spend(0.0)
	assert_int(seen[0]).is_equal(0)


func test_regeneration_and_restores_are_not_costs() -> void:
	_open_fight()
	var body := _player.body_component
	body.current = 0.0
	_player.hp = 10.0
	body.recharge_in_combat(1000)
	body.recharge_out_of_combat(1000)
	body.reset()
	StatModifiers.set_timed(_player, "skill:regen", 0, StatModifiers.HP_REGEN_TARGET, 5.0, 3)
	RegenTick.apply(_player)
	assert_float(_player.hp).is_equal(15.0)
	_arena.run_state._restore(_player)
	assert_float(_player.hp).is_equal(100.0)
	assert_array(_costs(_close())).is_equal([0.0, 0.0, 0.0, 0.0, 0.0])


func test_one_downing_is_counted_once() -> void:
	_open_fight()
	_player.take_damage(1.0, "enemy:x")
	assert_int(_pace._open_counts["downings"]).is_equal(0)
	_player.take_damage(500.0, "enemy:x")
	assert_bool(_player.is_downed).is_true()
	_player.take_damage(500.0, "enemy:x")
	var row := _close()
	assert_int(row["downings"]).is_equal(1)
	assert_int(row["ends"][0]["downings"]).is_equal(1)


## Floor totals add the raw figures: three thirds of a thousandth round to nothing one
## fight at a time and to a thousandth together.
func test_fights_and_floors_keep_independent_fractional_totals() -> void:
	_open_fight()
	for _fight: int in 3:
		_pace.begin_fight(0)
		_player.hp_lost.emit(0.0004, false)
	_pace.end_fight(0.0, 0.0)
	_floor[0] = 1
	_pace.begin_fight(1)
	_player.take_damage(0.5, "enemy:x")
	_player.body_component.spend(1.5)
	_pace.begin_fight(1)
	_player.take_damage(0.25, "enemy:x")
	var second := _close()

	var first: Dictionary = _pace.report()["0"]
	assert_float(first["hp_lost"]).is_equal(0.001)
	assert_float(first["ends"][1]["hp_lost"]).is_equal(0.0)
	assert_array(_costs(second)).is_equal([0.75, 0.0, 0.0, 1.5, 0.0])
	assert_array(_costs(second["ends"][0])).is_equal([0.5, 0.0, 0.0, 1.5, 0.0])
	assert_array(_costs(second["ends"][1])).is_equal([0.25, 0.0, 0.0, 0.0, 0.0])


func test_a_cost_with_no_fight_open_or_after_detach_is_not_recorded() -> void:
	_open_fight()
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:late"))
	_arena.actors.add_child(enemy, true)
	_pace.end_fight(0.0, 0.0)
	_player.take_damage(1.0, "enemy:x")
	_player.body_component.spend(1.0)
	_player.strike_dealt.emit(enemy, 1.0, 12.0, false, "")
	_player.hp_lost.emit(1.0, true)
	assert_int(_pace._open_counts["downings"]).is_equal(0)
	assert_float(_pace._open_costs["hp_lost"]).is_equal(0.0)
	assert_float(_pace._open_costs["body_spent"]).is_equal(0.0)
	assert_dict(_pace._pending_strike).is_empty()

	_pace.begin_fight(0)
	_pace.detach()
	_player.take_damage(1.0, "enemy:x")
	_player.body_component.spend(1.0)
	_player.body_component.refund(1.0)
	_player.strike_dealt.emit(enemy, 1.0, 12.0, false, "")
	_arena.run_state.kill_healed.emit(_player, 1.0, 1.0)
	assert_dict(_pace._pending_strike).is_empty()
	assert_array(_costs(_close())).is_equal([0.0, 0.0, 0.0, 0.0, 0.0])


## A bot can leave the tree after the body it drove was freed.
func test_detach_survives_a_freed_player() -> void:
	_open_fight()
	var player := _player
	_player = null
	player.free()
	await assert_error(func() -> void: _pace.detach()).is_success()


func test_a_real_strike_on_a_nearly_dead_body_samples_the_unclamped_damage() -> void:
	_open_fight()
	var enemy := TestSupport.add_enemy_to_arena(
		_arena, "enemy:frail", _player.global_position + Vector2(40.0, 0.0)
	)
	auto_free(enemy)
	enemy.set_physics_process(false)
	enemy.hp = 1.0
	_player.attributes = {"str": 70.0}
	var power := _player.verb_controller.modified_spec(VerbParams.STRIKE).power
	var gap := StrikeSwing.opposition_multiplier(_player, enemy)

	_player.verb_controller.resolve(VerbParams.STRIKE, {"target": enemy})
	_pace.note_event(_player.actor_id, TestSupport.strike_events().back())

	assert_float(enemy.hp).is_equal(0.0)
	var samples: Array = _close()["plain_strikes"]
	assert_int(samples.size()).is_equal(1)
	assert_float(samples[0]["damage"]).is_equal_approx(power * gap, 0.0001)
	assert_float(samples[0]["damage"]).is_greater(1.0)


## `StrikeSwing` says whether a guard softened the blow, and announces a blow only once
## it has reached the body.
func test_the_swing_announces_a_blocked_blow_as_blocked_and_a_dodged_one_never() -> void:
	_open_fight()
	var enemy := TestSupport.add_enemy_to_arena(
		_arena, "enemy:guard", _player.global_position + Vector2(40.0, 0.0)
	)
	auto_free(enemy)
	enemy.set_physics_process(false)
	var blows: Array = []
	_player.strike_dealt.connect(
		func(target: Actor, _d: float, power: float, blocked: bool, type: String) -> void:
			blows.append([target.actor_id, power, blocked, type])
	)
	var spec := _player.verb_controller.modified_spec(VerbParams.STRIKE)

	StrikeSwing.resolve(_player, spec.duplicate(), enemy, "", "heat")
	enemy.blocking = true
	StrikeSwing.resolve(_player, spec.duplicate(), enemy, "", "")
	enemy.blocking = false
	enemy.open_iframes()
	StrikeSwing.resolve(_player, spec.duplicate(), enemy, "", "")

	assert_array(blows).is_equal(
		[["enemy:guard", spec.power, false, "heat"], ["enemy:guard", spec.power, true, ""]]
	)
