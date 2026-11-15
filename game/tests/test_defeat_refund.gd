extends GdUnitTestSuite

# RFC 0015 B2 (proposal D-DEFEATPAY): a defeat refunds the victor a share of
# each pool, read from the floor's `pool_on_defeat`. Paid once per defeat from
# the `record_defeat` ledger, for a kill and for a social neutralisation alike.
# A level-up refunds no pool.

const FLOOR_INDEX := 0
const SHARES := {"body": 0.25, "mana": 0.15}

var _arena: Arena


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _body_max(player: PlayerActor) -> float:
	return player.body_component.body_params.max_body


func _mana_max(player: PlayerActor) -> float:
	return player.mana_component.mana_params.max_mana


func _standard_doc() -> Dictionary:
	return RefundSupport.floor_doc(SHARES.duplicate())


## 1. A real kill refunds both pools by their shares.
func test_a_real_kill_refunds_both_pools() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	RefundSupport.drain_pools(player)

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player) * 0.15, 0.001)


## 1b. Once per defeat: a second report of the same defeat pays nothing.
func test_a_repeated_defeat_report_pays_once() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	RefundSupport.drain_pools(player)
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:once", Vector2.ZERO)

	_arena.run_state._record_hostile_defeat(enemy, FLOOR_INDEX, false, player)
	var body_after_first := player.body_component.current
	var mana_after_first := player.mana_component.current
	RefundSupport.drain_pools(player)
	_arena.run_state._record_hostile_defeat(enemy, FLOOR_INDEX, false, player)

	assert_float(body_after_first).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(mana_after_first).is_equal_approx(_mana_max(player) * 0.15, 0.001)
	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(0.0, 0.001)


## 2. A social neutralisation refunds both pools once.
func test_a_social_neutralisation_refunds_both_pools_once() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	RefundSupport.drain_pools(player)
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:social", Vector2.ZERO)

	_arena.run_state._record_hostile_defeat(enemy, FLOOR_INDEX, true, player)
	var body := player.body_component.current
	var mana := player.mana_component.current
	RefundSupport.drain_pools(player)
	_arena.run_state._record_hostile_defeat(enemy, FLOOR_INDEX, true, player)

	assert_float(body).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(mana).is_equal_approx(_mana_max(player) * 0.15, 0.001)
	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)


## 3. A floor without the field refunds nothing; the HP heal still happens.
func test_a_floor_without_the_field_refunds_nothing_and_still_heals() -> void:
	var player := RefundSupport.stand_player(self, _arena, RefundSupport.floor_doc(null))
	player.hp_max = 100.0
	player.hp = 10.0
	RefundSupport.drain_pools(player)

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.hp).is_equal_approx(100.0, 0.001)


## 4. The refund caps at max.
func test_the_refund_caps_at_max() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	player.body_component.current = _body_max(player) - 1.0
	player.mana_component.current = _mana_max(player) - 1.0

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(_body_max(player), 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player), 0.001)


## 5. A refund lifts a pool out of the red.
func test_a_refund_lifts_a_pool_out_of_the_red() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	player.body_component.current = -20.0
	player.mana_component.current = -20.0

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(
		-20.0 + _body_max(player) * 0.25, 0.001
	)
	assert_float(player.mana_component.current).is_equal_approx(
		-20.0 + _mana_max(player) * 0.15, 0.001
	)


## 6. A zero share pays nothing for that pool, and a partial object (no body key)
## pays mana and does not error. The partial object is outside the contract (the
## validator requires both keys), so it is passed straight to the reader and never
## run through `ContractLoader.validate` or a validated path.
func test_a_zero_share_and_a_partial_object_pay_only_what_they_name() -> void:
	var zero_body := RefundSupport.floor_doc({"body": 0.0, "mana": 0.15})
	var player := RefundSupport.stand_player(self, _arena, zero_body, "zero")
	RefundSupport.drain_pools(player)
	await RefundSupport.credited_kill(self, _arena, player, "zero")

	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player) * 0.15, 0.001)

	var partial := RefundSupport.floor_doc({"mana": 0.15})
	var second := RefundSupport.stand_player(self, _arena, partial, "partial")
	RefundSupport.drain_pools(second)
	await RefundSupport.credited_kill(self, _arena, second, "partial")

	assert_float(second.body_component.current).is_equal_approx(0.0, 0.001)
	assert_float(second.mana_component.current).is_equal_approx(_mana_max(second) * 0.15, 0.001)


## 7. No refund for a non-player victor or a null victor, mirroring `_heal_victor`.
func test_a_non_player_or_null_victor_gets_no_refund() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	RefundSupport.drain_pools(player)
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:victim", Vector2.ZERO)
	var victor := TestSupport.add_enemy_to_arena(_arena, "enemy:victor", Vector2.ONE)

	_arena.run_state._record_hostile_defeat(enemy, FLOOR_INDEX, false, victor)
	_arena.run_state._record_hostile_defeat(
		TestSupport.add_enemy_to_arena(_arena, "enemy:hazard", Vector2(2, 2)),
		FLOOR_INDEX,
		false,
		null
	)

	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(0.0, 0.001)


## 8. The refund is independent of the heal's early return: a victor at full HP
## on a floor whose `heal_on_kill` is 1.0 still gets its pools refunded.
func test_the_refund_does_not_depend_on_the_heal() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	player.hp_max = 100.0
	player.hp = 100.0
	RefundSupport.drain_pools(player)

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player) * 0.15, 0.001)


## 9. A level-up pays no refund. Pre-load 90 XP, let a floor-0 kill (50 XP) cross
## level 2, then take a canned pick: HP is full and both pools hold exactly the
## refund amounts, not full. The restore runs only on the pick, so the pick is
## made here.
func test_a_level_up_pays_no_refund() -> void:
	var player := RefundSupport.stand_player(self, _arena, _standard_doc())
	player.hp_max = 100.0
	player.hp = 10.0
	_arena.run_state.add_experience(90)
	RefundSupport.drain_pools(player)

	await RefundSupport.credited_kill(self, _arena, player)
	assert_int(_arena.run_state.level).is_equal(2)

	# The level-up awards points; the pick it once raised is owed here by hand.
	TestSupport.owe_level_up(_arena, player)
	var choice_id := String(RunUpgrades.level_up_choices(_arena.run_state)[0]["id"])
	assert_bool(_arena.run_level_up.choose_level_up(choice_id, player)).is_true()

	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.body_component.current).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player) * 0.15, 0.001)


## 10. A bundled floor pays through its own shares end to end: bundled floor 0,
## unmodified (it carries the R5 shares), real kill.
func test_a_bundled_floor_pays_through_its_own_shares() -> void:
	var player := RefundSupport.stand_player(self, _arena, RefundSupport.bundled_floor_doc(0))
	RefundSupport.drain_pools(player)

	await RefundSupport.credited_kill(self, _arena, player)

	assert_float(player.body_component.current).is_equal_approx(_body_max(player) * 0.25, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(_mana_max(player) * 0.15, 0.001)


## 11. The shared defeat-share keys are the validator's authoritative keys.
func test_the_defeat_share_keys_are_the_validator_keys() -> void:
	assert_array(ContractFloorChecks.POOL_ON_DEFEAT_KEYS).is_equal(["body", "mana"])
