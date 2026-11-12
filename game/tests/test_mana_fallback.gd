extends GdUnitTestSuite

# RFC 0015 B3 (AC3, D-FALLBACK): a verb the body cannot pay is paid wholly in mana at the
# markup, instead of rolling red, when the mana pool can cover it. Markup 2.0 at a mana
# pool no bigger than the body pool, 1.25 at twice the body pool, linear between.

const STRIKE_COST := 15.0

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _strike(actor: Actor, aim: Dictionary = {}) -> Dictionary:
	var full := {"target": _enemy, "shape": "swing"}
	for key in aim:
		full[key] = aim[key]
	return actor.verb_controller.resolve("strike", full)


func _set_mana_max(actor: Actor, max_mana: float) -> void:
	actor.mana_component.mana_params.max_mana = max_mana
	actor.mana_component.current = max_mana


# --- The plain fallback, at the two ends and between --------------------------------


func test_equal_pools_pay_the_body_price_at_the_top_markup_in_mana() -> void:
	_set_mana_max(_player, 150.0)
	_player.body_component.current = 10.0
	var event := _strike(_player)
	assert_bool(event["ctx"]["fallback"]).is_true()
	assert_float(_player.body_component.current).is_equal_approx(10.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(150.0 - 2.0 * STRIKE_COST, 0.001)
	assert_bool(event["ctx"].has("red")).is_false()


func test_a_mana_pool_twice_the_body_pool_pays_the_bottom_markup() -> void:
	_set_mana_max(_player, 300.0)
	_player.body_component.current = 10.0
	var event := _strike(_player)
	assert_bool(event["ctx"]["fallback"]).is_true()
	assert_float(_player.mana_component.current).is_equal_approx(300.0 - 1.25 * STRIKE_COST, 0.001)
	assert_bool(event["ctx"].has("red")).is_false()


# --- Infused fallback (row 9) ---------------------------------------------------------


func test_an_infused_strike_short_in_body_pays_the_infused_unit_in_mana() -> void:
	_player.body_component.current = 10.0
	var event := _strike(_player, {"infusion": "heat"})
	assert_str(str(event["ctx"]["infused_type"])).is_equal("heat")
	assert_bool(event["ctx"]["fallback"]).is_true()
	# markup 2.0 * (15 + 7.5) = 45 in mana, body untouched.
	assert_float(_player.body_component.current).is_equal_approx(10.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(100.0 - 45.0, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()


# --- Neither pool pays --------------------------------------------------------------


func test_a_verb_neither_pool_covers_rolls_red_against_body_and_names_no_fallback() -> void:
	_player.body_component.current = 10.0
	_player.mana_component.current = 5.0
	var event := _strike(_player)
	assert_str(event["ctx"]["red"]["pool"]).is_equal("body")
	assert_bool(event["ctx"].has("fallback")).is_false()


# --- Plain mana in the red does not roll for a full-body press -----------------------


func test_a_plain_press_with_body_full_never_rolls_on_a_mana_red() -> void:
	_player.mana_component.current = -50.0
	var event := _strike(_player)
	assert_bool(event["ctx"].has("red")).is_false()
	assert_bool(event["ctx"].has("fallback")).is_false()


# --- Stances stay out of the fallback ----------------------------------------------


func test_a_held_stance_with_an_empty_body_still_rolls_red_with_full_mana() -> void:
	_player.body_component.current = 0.0
	var event: Dictionary = _player.verb_controller.resolve("block", {})
	assert_bool(event["ctx"].has("red")).is_true()
	assert_bool(event["ctx"].has("fallback")).is_false()


# --- Hostile bodies ----------------------------------------------------------------


func test_a_hostile_body_short_in_body_falls_back_the_same_way() -> void:
	_enemy.body_component.current = 10.0
	_enemy.mana_component.current = 100.0
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": "swing"}
	)
	assert_bool(event["ctx"]["fallback"]).is_true()
	assert_float(_enemy.body_component.current).is_equal_approx(10.0, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()
