extends GdUnitTestSuite

# RFC 0015 B3 (D-RED, rows 6, 8, 10, 12, 14 and 16 of the truth table): an infused verb
# short in mana or in body rolls red against the pool it was short in, stays infused on
# every outcome, and charges the whole unit as a success would (each pool floors at -max).
#
# The red roll's pool is read off `ctx.red.pool`. A failed roll is pinned through the shared
# `TestSupport.pin_failed_red_roll`, with a `pool` argument where the mana pool is the one in
# the red.

const POINT_RAMP := 0.001
const HEAT := "heat"

var _arena: Arena
var _player: PlayerActor
var _params: ExhaustionParams


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	_params = _player.exhaustion_component.exhaustion_params
	_params.onset_ramp = POINT_RAMP
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## The enemy the strike reaches, found through the player's peers.
func _target() -> EnemySquare:
	for peer in _player.peers():
		if peer is EnemySquare:
			return peer
	return null


func _strike_at_target() -> Dictionary:
	return _player.verb_controller.resolve(
		"strike", {"target": _target(), "shape": "swing", "infusion": HEAT}
	)


func _set_pools(body: float, mana: float) -> void:
	_player.body_component.current = body
	_player.mana_component.current = mana


## A D-VERBMOD offset that lowers the strike's effective cost from 15 to 3, while the
## infusion stays half the authored 15 (7.5). Row 6 and row 14 need exactly this split.
func _discount_strike() -> void:
	_player.verb_controller.apply_verb_modifiers({"strike": {"cost": -12.0}})


# --- Row 8: mana short, body full ----------------------------------------------------


func test_row_8_short_mana_rolls_against_mana_and_stays_infused() -> void:
	_set_pools(150.0, 5.0)
	var event := _strike_at_target()
	var red: Dictionary = event["ctx"]["red"]
	assert_str(red["pool"]).is_equal("mana")
	assert_float(red["deficit_pct"]).is_equal_approx(0.0, 0.0001)
	assert_float(red["chance"]).is_equal_approx(1.0, 0.0001)
	assert_bool(red["success"]).is_true()
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)
	assert_float(_player.body_component.current).is_equal_approx(150.0 - 15.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(5.0 - 7.5, 0.001)


func test_row_8_failed_mana_roll_charges_nothing_and_stamps_the_infusion() -> void:
	(
		assert_bool(TestSupport.pin_failed_red_roll(_arena, _player, 5000, ManaComponent.POOL))
		. is_true()
	)
	var body_before := _player.body_component.current
	var mana_before := _player.mana_component.current
	var gain := _params.gain_per_failure
	var event := _strike_at_target()
	var red: Dictionary = event["ctx"]["red"]
	assert_str(red["pool"]).is_equal("mana")
	assert_float(red["deficit_pct"]).is_equal_approx(100.0, 0.0001)
	assert_float(red["chance"]).is_equal_approx(0.2, 0.0001)
	assert_bool(red["success"]).is_false()
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_player.body_component.current).is_equal_approx(body_before, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(mana_before, 0.001)
	assert_float(_player.exhaustion_component.current).is_equal_approx(gain, 0.001)
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_row_8_bodily_harm_is_the_mana_deficit() -> void:
	_params.steeper_odds_delta = -1.0
	_params.steeper_odds_floor = 0.0
	_player.exhaustion_component.current = _params.bodily_harm_at + 1.0
	_player.hp = 150.0
	_player.body_component.current = 150.0
	_player.mana_component.current = -100.0
	var hp_before := _player.hp
	var event := _strike_at_target()
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(hp_before - _player.hp).is_equal_approx(100.0, 0.001)


# --- Rows 10, 12, 16: body short, neither pool fallbacks ------------------------------


func test_row_10_body_short_with_mana_for_the_infusion_rolls_against_body() -> void:
	_set_pools(10.0, 40.0)
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)
	assert_float(_player.body_component.current).is_equal_approx(10.0 - 15.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(40.0 - 7.5, 0.001)


func test_row_12_body_short_with_a_small_mana_pool_rolls_against_body() -> void:
	_set_pools(10.0, 20.0)
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_float(_player.body_component.current).is_equal_approx(-5.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(20.0 - 7.5, 0.001)


func test_row_16_body_and_mana_both_short_floors_mana_at_minus_max() -> void:
	_set_pools(10.0, 5.0)
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_float(_player.body_component.current).is_equal_approx(-5.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(5.0 - 7.5, 0.001)


func test_a_failed_body_roll_leaves_both_pools_unchanged_and_stamps_the_infusion() -> void:
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	_player.mana_component.current = 40.0
	var body_before := _player.body_component.current
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_bool(event["ctx"]["red"]["success"]).is_false()
	assert_float(_player.body_component.current).is_equal_approx(body_before, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(40.0, 0.001)
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)


# --- Rows 6 and 14: effective cost folded below the authored cost --------------------


func test_row_6_discounted_cost_short_in_mana_rolls_against_mana() -> void:
	_discount_strike()
	_set_pools(150.0, 6.5)
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("mana")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)
	assert_float(_player.body_component.current).is_equal_approx(150.0 - 3.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(-1.0, 0.001)


func test_row_14_discounted_cost_short_in_both_rolls_against_body() -> void:
	_discount_strike()
	_set_pools(2.0, 6.5)
	var event := _strike_at_target()
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_str(str(event["ctx"]["infused_type"])).is_equal(HEAT)
	assert_float(_player.body_component.current).is_equal_approx(-1.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(-1.0, 0.001)


# --- A plain verb with mana in the red makes no roll ---------------------------------


func test_a_plain_verb_with_mana_in_the_red_and_body_full_makes_no_roll() -> void:
	_set_pools(150.0, -20.0)
	var event: Dictionary = _player.verb_controller.resolve(
		"strike", {"target": _target(), "shape": "swing"}
	)
	assert_bool(event["ctx"].has("red")).is_false()


# --- Contract ---------------------------------------------------------------------


func test_every_red_row_event_validates_against_the_contract() -> void:
	_set_pools(10.0, 40.0)
	assert_array(ContractLoader.validate("event", _strike_at_target())).is_empty()
	_set_pools(150.0, 5.0)
	assert_array(ContractLoader.validate("event", _strike_at_target())).is_empty()
