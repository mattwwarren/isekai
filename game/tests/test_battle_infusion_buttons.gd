extends GdUnitTestSuite

# RFC 0015 B3 (AC1): the battle panel offers an infused button per held type. With Talk
# closed the row shows each held type's strike; with Talk open, each held type's four social
# verbs. A press goes through the one resolver (`PlayerActor.request_battle_action`), and the
# frame keeps one fixed size whatever the body holds.
#
# The menu setup copies `test_turn_based_battle.gd`'s pattern; `_button_text` is a local copy
# of that suite's private helper, kept here rather than promoted (see the plan, 1b).

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _menu: BattleActionMenu


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_menu = auto_free(BattleActionMenu.new()) as BattleActionMenu
	_menu.arena = _arena
	_menu.player = _player
	add_child(_menu)
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Reads a button by its full `_buttons` key, so `intimidate+heat` is not `intimidate`.
func _button_text(key: String) -> String:
	var button := _menu._buttons.get(key) as Button
	return "" if button == null else button.text


func _infused_keys() -> Array:
	var keys: Array = []
	for key: String in _menu._buttons.keys():
		if "+" in key:
			keys.append(key)
	return keys


func _show() -> void:
	_menu._process(0.0)


func test_a_held_heat_strike_shows_a_strike_plus_heat_button() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("heat")])
	_show()
	assert_bool(_menu._buttons.has("strike+heat")).is_true()
	assert_str(_button_text("strike+heat")).is_equal("strike + heat")


func test_with_talk_open_each_social_verb_shows_its_plus_heat_button() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_show()
	_menu._toggle_social()
	_show()
	for verb in ["persuade", "intimidate", "deceive", "soothe"]:
		assert_bool(_menu._buttons.has("%s+heat" % verb)).is_true()
	assert_str(_button_text("intimidate+heat")).is_equal("intimidate + heat")


func test_a_body_with_no_typed_skill_shows_no_infused_button() -> void:
	_show()
	assert_array(_infused_keys()).is_empty()


func test_a_skill_granted_mid_fight_appears_on_the_next_refresh() -> void:
	_show()
	assert_array(_infused_keys()).is_empty()
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("heat")])
	_show()
	assert_bool(_menu._buttons.has("strike+heat")).is_true()


func test_dark_gives_no_infused_button() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": "dark"})])
	_show()
	assert_array(_infused_keys()).is_empty()


func test_clicking_an_infused_strike_resolves_with_the_type() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_show()
	_menu._choose_infused("strike", "heat")
	# The player's strike, then the enemy's answer on its own turn: the first is the press.
	assert_bool(EventSink.events().size() >= 1).is_true()
	var event: Dictionary = EventSink.events()[0]
	assert_str(event["verb"]).is_equal("strike")
	assert_str(str(event["ctx"]["infused_type"])).is_equal("heat")


func test_three_held_types_show_three_strikes_and_twelve_social_buttons() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()], "skill:heat")
	TestSupport.grant_to(
		_player, [TestSupport.make_shape_effect({"damage_type": "chill"})], "skill:chill"
	)
	TestSupport.grant_to(
		_player, [TestSupport.make_shape_effect({"damage_type": "shock"})], "skill:shock"
	)
	_show()
	assert_int(_infused_keys().size()).is_equal(3)
	_menu._toggle_social()
	_show()
	assert_int(_infused_keys().size()).is_equal(12)
	assert_int(_infused_keys().size()).is_less_equal(BattleInfusionButtons.MAX_BUTTONS)


func test_the_frame_keeps_one_size_and_its_rows_survive_a_type_change() -> void:
	_menu._fit_to(Vector2(1152.0, 648.0))
	var size_before := _menu._panel.size
	var rows_before := _menu._main_row.get_child_count()
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_show()
	assert_vector(_menu._panel.size).is_equal_approx(size_before, Vector2.ONE * 0.001)
	assert_int(_menu._main_row.get_child_count()).is_equal(rows_before)
	assert_object(_menu._status).is_not_null()
