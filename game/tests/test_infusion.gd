extends GdUnitTestSuite

# RFC 0015 B3 (D-INFUSE, D-TYPE): which types a body holds, and which of a client's named
# infusions the authority honours. The client names a type in `aim`; the authority never
# trusts the name and re-derives the held types from its own SkillLedger.

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	_player = auto_free(TestSupport.make_player())
	_enemy = auto_free(TestSupport.make_enemy())


func after_test() -> void:
	SkillLedger.clear()


# --- held_types ---------------------------------------------------------------------


func test_a_heat_strike_power_skill_holds_heat() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("heat")])
	assert_array(Infusion.held_types(_player.actor_id)).is_equal(["heat"])


func test_a_heat_shape_skill_holds_heat() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	assert_array(Infusion.held_types(_player.actor_id)).is_equal(["heat"])


func test_a_body_with_no_typed_skill_holds_nothing() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("")])
	assert_array(Infusion.held_types(_player.actor_id)).is_empty()


func test_dark_and_light_are_not_held() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": "dark"})])
	assert_array(Infusion.held_types(_player.actor_id)).is_empty()
	SkillLedger.clear()
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("light")])
	assert_array(Infusion.held_types(_player.actor_id)).is_empty()


func test_types_dedupe_and_come_back_in_contract_order() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("shock")], "skill:a")
	TestSupport.grant_to(
		_player, [TestSupport.make_shape_effect({"damage_type": "heat"})], "skill:b"
	)
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("chill")], "skill:c")
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("heat")], "skill:d")
	assert_array(Infusion.held_types(_player.actor_id)).is_equal(["heat", "chill", "shock"])


func test_a_non_player_body_holds_nothing_even_with_a_typed_skill() -> void:
	TestSupport.grant_to(_enemy, [EffectSupport.strike_effect("heat")])
	assert_array(Infusion.held_types(_enemy.actor_id)).is_empty()


# --- chosen_type ---------------------------------------------------------------------


func test_a_held_type_on_an_infusable_verb_is_honoured() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	assert_str(Infusion.chosen_type(_player, "strike", {"infusion": "heat"})).is_equal("heat")
	assert_str(Infusion.chosen_type(_player, "intimidate", {"infusion": "heat"})).is_equal("heat")


func test_an_unheld_type_is_ignored() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": "chill"})])
	assert_str(Infusion.chosen_type(_player, "strike", {"infusion": "heat"})).is_empty()


func test_dark_is_ignored_even_when_named() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": "dark"})])
	assert_str(Infusion.chosen_type(_player, "strike", {"infusion": "dark"})).is_empty()


func test_a_non_infusable_verb_is_ignored() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	assert_str(Infusion.chosen_type(_player, "dodge", {"infusion": "heat"})).is_empty()
	assert_str(Infusion.chosen_type(_player, "block", {"infusion": "heat"})).is_empty()


func test_an_empty_or_garbage_name_is_ignored() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	assert_str(Infusion.chosen_type(_player, "strike", {})).is_empty()
	assert_str(Infusion.chosen_type(_player, "strike", {"infusion": ""})).is_empty()
	assert_str(Infusion.chosen_type(_player, "strike", {"infusion": 5})).is_empty()


# --- aim_for, keys, labels --------------------------------------------------------------


func test_aim_for_an_infusable_verb_names_the_type() -> void:
	assert_dict(Infusion.aim_for("strike", "heat")).is_equal({"infusion": "heat"})


func test_aim_for_a_non_infusable_verb_or_no_type_is_empty() -> void:
	assert_dict(Infusion.aim_for("dodge", "heat")).is_empty()
	assert_dict(Infusion.aim_for("strike", "")).is_empty()


func test_button_key_and_label_read_verb_then_type() -> void:
	assert_str(Infusion.button_key("strike", "heat")).is_equal("strike+heat")
	assert_str(Infusion.label("intimidate", "heat")).is_equal("intimidate + heat")
