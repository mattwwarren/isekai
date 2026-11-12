extends GdUnitTestSuite

# RFC 0015 B3 (AC2): an infused verb resolves through the one verb path, pays the
# infused unit, and carries its type into the strike's damage, resistance and rider, or
# into the social verb's rider. Rows 1, 2 and 4 of the truth table: body affordable and
# mana affordable for the infusion. Row 8 is in test_infusion_red.gd.
#
# The held type comes from a SHAPE skill (`make_shape_effect`), which types no strike,
# so on a plain press there is no damage_type, no resistance and no rider. Those can only
# appear because the infusion carried the type.

const CHILL := "chill"
const HEAT := "heat"
const INFUSED := "infused_type"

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


func _strike(infusion: String) -> Dictionary:
	var aim := {"target": _enemy, "shape": "swing"}
	if not infusion.is_empty():
		aim["infusion"] = infusion
	return _player.verb_controller.resolve("strike", aim)


func _authored_cost(verb: String) -> float:
	return _player.verb_controller.verb_params.get_spec(verb).cost


# --- Rows 1, 2 and 4 -----------------------------------------------------------------


func test_an_infused_strike_pays_body_the_cost_and_mana_the_infusion() -> void:
	var body_before := _player.body_component.current
	var mana_before := _player.mana_component.current
	var event := _strike(HEAT)
	assert_str(event["outcome"]).is_equal("success")
	assert_float(_player.body_component.current).is_equal_approx(
		body_before - _authored_cost("strike"), 0.001
	)
	assert_float(_player.mana_component.current).is_equal_approx(
		mana_before - _authored_cost("strike") * 0.5, 0.001
	)


func test_a_short_but_affordable_mana_pool_still_pays_the_infusion_in_full() -> void:
	_player.mana_component.current = 40.0
	var event := _strike(HEAT)
	assert_str(event["outcome"]).is_equal("success")
	assert_float(_player.mana_component.current).is_equal_approx(40.0 - 7.5, 0.001)
	assert_bool(event["ctx"].has("red")).is_false()


func test_a_mana_pool_that_only_covers_the_infusion_still_stays_infused() -> void:
	_player.mana_component.current = 20.0
	var event := _strike(HEAT)
	assert_str(event["outcome"]).is_equal("success")
	assert_str(str(event["damage_type"])).is_equal(HEAT)
	assert_float(_player.mana_component.current).is_equal_approx(20.0 - 7.5, 0.001)


func test_an_infused_strike_stamps_its_type_and_carries_resistance_and_the_rider() -> void:
	_enemy.resist = {HEAT: 0.5}
	var event := _strike(HEAT)
	assert_str(event["outcome"]).is_equal("success")
	assert_str(str(event["damage_type"])).is_equal(HEAT)
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
	assert_float(float(event["resist_applied"])).is_equal_approx(0.5, 0.001)
	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_plain_strike_with_the_same_held_type_carries_none_of_it() -> void:
	_enemy.resist = {HEAT: 0.5}
	var event := _strike("")
	assert_bool(event.has("damage_type")).is_false()
	assert_bool(event.has("resist_applied")).is_false()
	assert_bool(event["ctx"].has(INFUSED)).is_false()
	assert_array(_enemy.stat_modifiers).is_empty()


func test_an_unheld_type_resolves_plain_with_no_infusion_keys_and_no_rider() -> void:
	SkillLedger.clear()
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": CHILL})])
	var body_before := _player.body_component.current
	var event := _strike(HEAT)
	assert_bool(event["ctx"].has(INFUSED)).is_false()
	assert_bool(event.has("damage_type")).is_false()
	assert_array(_enemy.stat_modifiers).is_empty()
	assert_float(_player.body_component.current).is_equal_approx(
		body_before - _authored_cost("strike"), 0.001
	)


func test_a_plain_verb_context_has_none_of_the_infusion_keys() -> void:
	var event := _player.verb_controller.resolve("observe", {})
	for key in [INFUSED, "fallback"]:
		assert_bool(event["ctx"].has(key)).is_false()
	assert_int(event["ctx"][ContractConditionChecks.EVENT_CTX_STREAK_FIELD]).is_equal(0)


# --- Social verbs --------------------------------------------------------------------


func test_an_infused_intimidate_attaches_the_rider_and_adds_no_top_level_type() -> void:
	var event := _player.verb_controller.resolve("intimidate", {"target": _enemy, "infusion": HEAT})
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
	assert_bool(event.has("damage_type")).is_false()
	assert_array(ContractLoader.validate("event", event)).is_empty()
	if event["outcome"] == "success":
		assert_array(_enemy.stat_modifiers).has_size(1)


func test_an_infused_soothe_that_reaches_apply_attaches_its_rider() -> void:
	var event := _player.verb_controller.resolve("soothe", {"target": _enemy, "infusion": HEAT})
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
	assert_array(ContractLoader.validate("event", event)).is_empty()


# --- Out of combat, refused, and override --------------------------------------------


func test_out_of_combat_an_infused_verb_is_free_and_still_stamps_its_type() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var lone: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(lone, true)
	TestSupport.grant_to(lone, [TestSupport.make_shape_effect()], "skill:lone")
	var body_before := lone.body_component.current
	var mana_before := lone.mana_component.current
	var event := lone.verb_controller.resolve("strike", {"infusion": HEAT})
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
	assert_float(lone.body_component.current).is_equal_approx(body_before, 0.001)
	assert_float(lone.mana_component.current).is_equal_approx(mana_before, 0.001)


func test_a_range_refused_infused_press_charges_nothing_and_no_fallback() -> void:
	_enemy.global_position = Vector2(5000.0, 0.0)
	var body_before := _player.body_component.current
	var mana_before := _player.mana_component.current
	var event := _strike(HEAT)
	assert_str(event["outcome"]).is_equal("fail")
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
	assert_bool(event["ctx"].has("fallback")).is_false()
	assert_float(_player.body_component.current).is_equal_approx(body_before, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(mana_before, 0.001)


func test_an_infused_strike_overrides_a_skill_typed_strike() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect(CHILL)], "skill:chill")
	var event := _strike(HEAT)
	assert_str(str(event["damage_type"])).is_equal(HEAT)
	assert_str(str(event["ctx"][INFUSED])).is_equal(HEAT)
