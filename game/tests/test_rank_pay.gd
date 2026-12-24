extends GdUnitTestSuite

## What a ranked body's defeat pays (RFC 0021 B1, D-HEAL): its points over three of the
## floor's heal, of both refund shares and of the whole defeat XP. The numbers are
## literals, not read off the constants, so a retune fails here on purpose.

const SHARES := {"body": 0.25, "mana": 0.15}
const HEAL := 0.6
const HP_MAX := 100.0
const HP_LEFT := 10.0
const RANKS := ["grunt", "heavy", "rare", "unique"]
const UNRANKED := ""

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	_stand_up()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## Three constants, so the heal can be lowered alone.
func test_each_payment_has_its_own_third() -> void:
	assert_float(RunState.POINT_XP_SHARE).is_equal(1.0 / 3.0)
	assert_float(RunState.POINT_HEAL_SHARE).is_equal(1.0 / 3.0)
	assert_float(DefeatRefund.POINT_REFUND_SHARE).is_equal(1.0 / 3.0)


## [floor, tier, points, XP]. A ranked body skips the division floors zero to four
## make, so from floor five a grunt and a heavy pay less than an unranked body.
func test_defeat_xp_by_points_across_the_fodder_boundary() -> void:
	var cases := [
		[0, 0, 0, 17],
		[0, 0, 1, 17],
		[0, 0, 2, 33],
		[0, 0, 3, 50],
		[4, 0, 0, 30],
		[4, 0, 1, 30],
		[4, 0, 2, 60],
		[4, 0, 3, 90],
		[5, 0, 0, 100],
		[5, 0, 1, 33],
		[5, 0, 2, 67],
		[5, 0, 3, 100],
		[0, 1, 1, 20],
		[0, 1, 2, 40],
		[0, 1, 3, 60],
	]
	for index: int in cases.size():
		var case: Array = cases[index]
		var paid := _arena.run_state.record_defeat("enemy:%d" % index, case[0], case[1], case[2])
		assert_int(paid).override_failure_message("%s paid %d" % [case, paid]).is_equal(case[3])


func test_the_kill_heal_scales_with_points() -> void:
	var expected := {"grunt": 30.0, "heavy": 50.0, "rare": 70.0, "unique": 70.0, UNRANKED: 70.0}
	for rank: String in expected:
		_stand_up()
		_defeat(rank)
		assert_float(_player.hp).override_failure_message("'%s'" % rank).is_equal_approx(
			expected[rank], 0.001
		)


## The scaled offer is what the bot report's signal carries.
func test_the_heal_signal_reports_the_scaled_offer() -> void:
	var heals: Array = []
	_arena.run_state.kill_healed.connect(
		func(_victor: Actor, healed: float, wasted: float) -> void: heals.append([healed, wasted])
	)
	_player.hp = 95.0
	_defeat("grunt")
	assert_array(heals).has_size(1)
	assert_float(heals[0][0]).is_equal_approx(5.0, 0.001)
	assert_float(heals[0][1]).is_equal_approx(15.0, 0.001)


func test_a_scaled_heal_still_stops_at_the_ceiling() -> void:
	_player.hp = 90.0
	_defeat("rare")
	assert_float(_player.hp).is_equal(HP_MAX)


func test_both_refund_shares_scale_with_points() -> void:
	var thirds := {"grunt": 1.0, "heavy": 2.0, "rare": 3.0, "unique": 3.0, UNRANKED: 3.0}
	for rank: String in thirds:
		_stand_up()
		_defeat(rank)
		_assert_refunded(thirds[rank] / 3.0, "'%s'" % rank)


func test_a_scaled_refund_still_stops_at_the_pool_maximum() -> void:
	_player.body_component.current = _body_max() - 1.0
	_player.mana_component.current = _mana_max() - 1.0
	_defeat("grunt")
	assert_float(_player.body_component.current).is_equal(_body_max())
	assert_float(_player.mana_component.current).is_equal(_mana_max())


func test_a_second_report_of_a_ranked_defeat_pays_nothing() -> void:
	for rank: String in RANKS:
		_stand_up()
		var enemy := _ranked(rank)
		assert_int(_report(enemy)).is_greater(0)
		RefundSupport.drain_pools(_player)
		_player.hp = HP_LEFT
		var experience := _arena.run_state.total_experience
		assert_int(_report(enemy)).is_equal(0)
		assert_int(_arena.run_state.total_experience).is_equal(experience)
		assert_float(_player.hp).is_equal(HP_LEFT)
		_assert_refunded(0.0, rank)


## Through the blow and `GameOverFlow.handle_death`, as in play.
func test_a_real_kill_pays_by_rank() -> void:
	var enemy := _ranked("heavy")
	enemy.take_damage(enemy.hp_max * 2.0, _player.actor_id)
	await get_tree().process_frame
	# It was the only hostile, so the floor's clear is paid on top.
	assert_int(_arena.run_state.total_experience).is_equal(33 + RunState.FLOOR_CLEAR_XP_BASE)
	assert_float(_player.hp).is_equal_approx(50.0, 0.001)
	_assert_refunded(2.0 / 3.0, "kill")


func test_a_social_neutralisation_pays_by_rank() -> void:
	var enemy := _ranked("heavy")
	enemy.disposition = 1.0
	assert_int(_arena.run_state._record_hostile_defeat(enemy, 0, true, _player)).is_equal(33)
	assert_float(_player.hp).is_equal_approx(50.0, 0.001)
	_assert_refunded(2.0 / 3.0, "social")


## [actor id, archetype]: an ordinary body, the boss and a bravest, none ranked.
func test_the_unranked_pay_as_before_on_both_sides_of_the_boundary() -> void:
	var bodies := [
		["enemy:plain", "husk"],
		[FloorSpawner.BOSS_ACTOR_ID, "the-warden"],
		[FloorSpawner.miniboss_actor_id("event:0"), ContractVocabulary.BRAVEST_ARCHETYPE],
	]
	var paid := {4: 30, 5: 100}
	for body: Array in bodies:
		for floor: int in paid:
			_stand_up()
			var enemy := _ranked(UNRANKED, body[0])
			enemy.archetype = body[1]
			assert_int(_report(enemy, floor)).is_equal(paid[floor])
			assert_float(_player.hp).is_equal_approx(70.0, 0.001)
			_assert_refunded(1.0, "%s on %d" % [body[0], floor])


## A fresh arena, replacing the last one, so no case starts from another's level: a
## player at `HP_LEFT` with both pools empty.
func _stand_up() -> void:
	if is_instance_valid(_arena):
		_arena.free()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_player = RefundSupport.stand_player(
		self, _arena, RefundSupport.floor_doc(SHARES.duplicate(), HEAL)
	)
	_player.hp_max = HP_MAX
	_player.hp = HP_LEFT
	RefundSupport.drain_pools(_player)


func _ranked(rank: String, actor_id := "enemy:ranked") -> EnemySquare:
	var enemy := TestSupport.add_enemy_to_arena(_arena, actor_id, Vector2.ZERO)
	enemy.rank = rank
	return enemy


func _report(enemy: EnemySquare, floor := 0) -> int:
	return _arena.run_state._record_hostile_defeat(enemy, floor, false, _player)


func _defeat(rank: String) -> void:
	_report(_ranked(rank))


func _body_max() -> float:
	return _player.body_component.body_params.max_body


func _mana_max() -> float:
	return _player.mana_component.mana_params.max_mana


## Both drained pools hold `portion` of the floor's whole share.
func _assert_refunded(portion: float, label: String) -> void:
	(
		assert_float(_player.body_component.current)
		. override_failure_message("%s body %.3f" % [label, _player.body_component.current])
		. is_equal_approx(_body_max() * SHARES["body"] * portion, 0.001)
	)
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("%s mana %.3f" % [label, _player.mana_component.current])
		. is_equal_approx(_mana_max() * SHARES["mana"] * portion, 0.001)
	)
