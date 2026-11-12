extends GdUnitTestSuite

# The aggress death-stand (RFC 0015 D1, D-STAND). A landed aggress that kills the
# body's downer stands the body back up with a seeded chance, at a share of its
# ceiling. The roll has its own rng key, `"<actor>|aggress_stand|<attempt>"`, so
# it never shifts the panel's `"<actor>|downed|<n>"` stream, and a stand records
# no downing and pays no XP of its own.
#
# Every kill here uses `TestSupport.down_beside_one_hp_downer`, which sets the
# downer to 1 hp so the aggress blow kills it.

const _KILLING_BLOW := 1.0e6
const _STAND_SEED_CHANCE := 0.5

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _recorder: LedgerSupport.PanelRecorder
var _kills := 0


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	_recorder = LedgerSupport.PanelRecorder.new(_panel_frames)
	_recorder.attach()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:stand"))
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	# Repeated downings are orthogonal here, so the will-cost roll never fires.
	_player.downed_panel_params.downing_will_cost_base = 0.0
	_player.downed_panel_params.downing_will_cost_step = 0.0


func after_test() -> void:
	_recorder.detach()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _stamped() -> Dictionary:
	return DownedResultComponent.current(_player)


func _add_downer(downer_id: String) -> EnemySquare:
	return auto_free(TestSupport.add_enemy_to_arena(_arena, downer_id, Vector2(30.0, 0.0)))


## Downs the body beside a fresh one-hp downer and returns whether the next
## landed aggress leaves the body standing. Resets the attempt counter so the
## aggress draws `aggress_stand|1`.
func _stood_after_kill(stand_chance: float, seed_value: int) -> bool:
	_kills += 1
	_arena.run_state.run_seed = seed_value
	_player._downed_panel_attempts = 0
	TestSupport.down_beside_one_hp_downer(
		self, _arena, _player, "enemy:downer:%d" % _kills, stand_chance
	)
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")
	return not _player.is_downed


## The first seed whose aggress stand draw (`aggress_stand|1`) equals `stands`,
## found by scanning as `TestSupport.pin_failed_red_roll` does. -1 if none.
func _first_seed_where(stands: bool) -> int:
	var key := DownedResolver.aggress_stand_rng_key(_player.actor_id, 1)
	for candidate in range(1, 5000):
		_arena.run_state.run_seed = candidate
		var roll := DownedResolver.rolls_aggress_stand(
			_arena.run_state.rng_for(key), _player.downed_panel_params
		)
		if roll == stands:
			return candidate
	return -1


func test_the_resolver_stand_roll_is_against_the_stand_chance_alone() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	_player.downed_panel_params.aggress_stand_chance = 1.0
	assert_bool(DownedResolver.rolls_aggress_stand(rng, _player.downed_panel_params)).is_true()
	_player.downed_panel_params.aggress_stand_chance = 0.0
	assert_bool(DownedResolver.rolls_aggress_stand(rng, _player.downed_panel_params)).is_false()


func test_the_stand_hp_is_the_share_of_the_ceiling_and_never_past_it() -> void:
	var params := _player.downed_panel_params
	params.aggress_stand_share = 0.25
	assert_float(DownedResolver.aggress_stand_hp_for(80.0, params)).is_equal(20.0)
	params.aggress_stand_share = 2.0
	assert_float(DownedResolver.aggress_stand_hp_for(80.0, params)).is_equal(80.0)
	params.aggress_stand_share = 0.0
	assert_float(DownedResolver.aggress_stand_hp_for(80.0, params)).is_equal(0.0)


func test_a_landed_aggress_that_does_not_kill_never_stands_the_body() -> void:
	_player.downed_panel_params.aggress_chance = 1.0
	_player.downed_panel_params.aggress_stand_chance = 1.0
	var downer := _add_downer("enemy:downer")
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, "enemy:downer")

	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")

	assert_float(downer.hp).is_equal(90.0)
	assert_bool(_player.is_downed).is_true()
	assert_str(_player.downed_by).is_equal("enemy:downer")
	assert_float(_player.hp).is_equal(0.0)


func test_a_failed_aggress_never_stands_the_body() -> void:
	var downer := TestSupport.down_beside_one_hp_downer(self, _arena, _player, "enemy:downer", 1.0)
	_player.downed_panel_params.aggress_chance = 0.0

	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")

	assert_str(str(_stamped()["outcome"])).is_equal(DownedResolver.FAIL)
	assert_float(downer.hp).is_equal(1.0)
	assert_bool(_player.is_downed).is_true()
	assert_int(_panel_frames.size()).is_equal(1)


func test_the_stand_roll_is_deterministic_for_the_seed() -> void:
	_player.downed_panel_params.aggress_stand_chance = _STAND_SEED_CHANCE
	var stand_seed := _first_seed_where(true)
	var miss_seed := _first_seed_where(false)
	assert_int(stand_seed).is_not_equal(-1)
	assert_int(miss_seed).is_not_equal(-1)
	if stand_seed == -1 or miss_seed == -1:
		return
	assert_bool(_stood_after_kill(_STAND_SEED_CHANCE, stand_seed)).is_true()
	assert_bool(_stood_after_kill(_STAND_SEED_CHANCE, stand_seed)).is_true()
	assert_bool(_stood_after_kill(_STAND_SEED_CHANCE, miss_seed)).is_false()
	assert_bool(_stood_after_kill(_STAND_SEED_CHANCE, miss_seed)).is_false()


func test_the_stand_draw_does_not_shift_the_panels_own_roll() -> void:
	var params := _player.downed_panel_params
	# A seed where the struggle outcome from `downed|1` differs from `downed|0`,
	# so the pin below cannot pass by coincidence.
	var seed_value := -1
	for candidate in range(1, 5000):
		_arena.run_state.run_seed = candidate
		var first := DownedResolver.resolve(
			"struggle",
			100.0,
			params,
			_arena.run_state.rng_for("%s|downed|0" % _player.actor_id),
			false,
			ContractLinkChecks.PAID_WITH_DEFAULT,
			1
		)
		var second := DownedResolver.resolve(
			"struggle",
			100.0,
			params,
			_arena.run_state.rng_for("%s|downed|1" % _player.actor_id),
			false,
			ContractLinkChecks.PAID_WITH_DEFAULT,
			1
		)
		if first["outcome"] != second["outcome"]:
			seed_value = candidate
			break
	assert_int(seed_value).is_not_equal(-1)
	if seed_value == -1:
		return
	_arena.run_state.run_seed = seed_value

	# Stand chance 0.0 so the aggress kill leaves the body downed. It draws
	# `downed|0` (counter read before the increment), then the stand draw
	# `aggress_stand|1` (after it), and the body stays downed.
	_kills += 1
	_player._downed_panel_attempts = 0
	TestSupport.down_beside_one_hp_downer(self, _arena, _player, "enemy:downer:%d" % _kills, 0.0)
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")
	assert_bool(_player.is_downed).is_true()

	var hp_max := _player.hp_max
	var ordinal := _arena.run_state.downing_count(_player.actor_id)
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")

	# The struggle reads `downed|1`: the counter is 1 here, read before its own increment.
	var expected := DownedResolver.resolve(
		"struggle",
		hp_max,
		params,
		_arena.run_state.rng_for("%s|downed|1" % _player.actor_id),
		false,
		ContractLinkChecks.PAID_WITH_DEFAULT,
		ordinal
	)
	assert_str(str(_stamped()["outcome"])).is_equal(str(expected["outcome"]))


func test_the_ratchet_count_and_xp_are_unchanged_by_the_stand_up() -> void:
	var xp_before := _arena.run_state.total_experience
	var downing_before := _arena.run_state.downing_count(_player.actor_id)
	_kills += 1
	_player._downed_panel_attempts = 0
	TestSupport.down_beside_one_hp_downer(self, _arena, _player, "enemy:downer:%d" % _kills, 0.0)
	var xp_on_miss_before := _arena.run_state.total_experience
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")
	var xp_miss := _arena.run_state.total_experience - xp_on_miss_before

	_kills += 1
	_player._downed_panel_attempts = 0
	TestSupport.down_beside_one_hp_downer(self, _arena, _player, "enemy:downer:%d" % _kills, 1.0)
	var downing_mid := _arena.run_state.downing_count(_player.actor_id)
	var xp_on_stand_before := _arena.run_state.total_experience
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")
	var xp_stand := _arena.run_state.total_experience - xp_on_stand_before

	assert_int(xp_miss).is_greater(0)
	assert_int(xp_stand).is_equal(xp_miss)
	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(downing_mid)
	assert_int(downing_mid).is_equal(downing_before + 2)


func test_a_ceiling_spent_to_zero_cannot_stand_the_body() -> void:
	_player.downed_panel_params.aggress_cost = TestSupport.ROOMY_CEILING
	_kills += 1
	_player._downed_panel_attempts = 0
	TestSupport.down_beside_one_hp_downer(self, _arena, _player, "enemy:downer:%d" % _kills, 1.0)

	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")

	assert_bool(_player.is_dead).is_true()
	assert_bool(_player.is_downed).is_false()
