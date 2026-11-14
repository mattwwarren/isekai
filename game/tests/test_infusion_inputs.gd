extends GdUnitTestSuite

# RFC 0015 B3 (#1012, D-INPUT): every battle surface reaches the authority through one shared
# request path (`InfusionRequest`). The panel's infused button, its number keys, and the touch
# strike button send the same infused strike for the same state. The hotkey and the touch
# infuse circle cycle one armed type, and no surface sends a request the authority would
# silently demote or refuse. The scaffolding follows `test_infusion_red.gd`'s `before_test`
# and `test_battle_infusion_buttons.gd`'s menu wiring.

const HEAT := "heat"
const CHILL := "chill"
const SHOCK := "shock"
## The authored strike costs 15, so an infused strike takes 7.5 mana and 15 body.
const AFFORDABLE_BODY := 150.0
const AFFORDABLE_MANA := 100.0

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _menu: BattleActionMenu


func before_test() -> void:
	_fight()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A fresh combat fight with the battle panel over it and the body holding heat.
func _fight() -> void:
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
	_grant_types([HEAT])


## One shape-effect skill per damage type, as the sibling suites grant them.
func _grant_types(types: Array) -> void:
	for damage_type: String in types:
		TestSupport.grant_to(
			_player,
			[TestSupport.make_shape_effect({"damage_type": damage_type})],
			"skill:%s" % damage_type
		)


func _show() -> void:
	_menu._process(0.0)


func _first_event() -> Dictionary:
	var events := EventSink.events()
	return {} if events.is_empty() else events[0]


func _ctx(event: Dictionary) -> Dictionary:
	return event.get("ctx", {})


func _strike_press_by(path: String) -> void:
	_show()
	match path:
		"panel":
			_menu._choose_infused(VerbParams.STRIKE, HEAT)
		"hotkey":
			_menu._unhandled_input(TestSupport.key_event(BattleActionMenu.CYCLE_INFUSION_KEY, true))
			_menu._unhandled_input(TestSupport.key_event(KEY_1, true))
		"touch":
			var controls := auto_free(TouchControls.new()) as TouchControls
			add_child(controls)
			controls.player = _player
			controls.size = Vector2(1152.0, 648.0)
			controls._press_button(1, TouchInfusion.ACTION)
			controls._press_button(2, VerbParams.STRIKE)


## Parity (acceptance 1), affordable: each surface sends the same infused strike and the
## authority spends the same pools.
func _assert_affordable_infused_strike(path: String) -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, AFFORDABLE_MANA)
	_strike_press_by(path)
	var event := _first_event()
	assert_str(event["verb"]).is_equal(VerbParams.STRIKE)
	assert_str(str(_ctx(event)["infused_type"])).is_equal(HEAT)
	assert_float(_player.body_component.current).is_equal_approx(AFFORDABLE_BODY - 15.0, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(AFFORDABLE_MANA - 7.5, 0.001)


func test_the_panel_infused_press_resolves_infused_when_affordable() -> void:
	_assert_affordable_infused_strike("panel")


func test_the_hotkey_resolves_the_same_infused_strike() -> void:
	_assert_affordable_infused_strike("hotkey")


func test_the_touch_strike_resolves_the_same_infused_strike() -> void:
	_assert_affordable_infused_strike("touch")


## A mana-short infused press is sent, not refused: the authority rolls red against mana.
func test_a_mana_short_infused_press_is_sent_and_rolls_red() -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, 5.0)
	_strike_press_by("hotkey")
	var ctx := _ctx(_first_event())
	assert_str(str(ctx["infused_type"])).is_equal(HEAT)
	assert_bool(ctx.has("red")).is_true()
	assert_str(str(ctx["red"]["pool"])).is_equal("mana")


func test_an_unheld_type_is_not_sent() -> void:
	assert_bool(InfusionRequest.press(_player, VerbParams.STRIKE, CHILL)).is_false()
	assert_array(EventSink.events()).is_empty()


func test_a_type_on_a_non_infusable_verb_is_not_sent() -> void:
	assert_bool(InfusionRequest.press(_player, VerbParams.DODGE, HEAT)).is_false()
	assert_array(EventSink.events()).is_empty()


func test_an_empty_type_sends_a_plain_request() -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, AFFORDABLE_MANA)
	_show()
	assert_bool(InfusionRequest.press(_player, VerbParams.STRIKE, "")).is_true()
	assert_bool(_ctx(_first_event()).has("infused_type")).is_false()


func test_a_dead_downed_or_game_over_body_sends_nothing() -> void:
	_player.is_dead = true
	assert_bool(InfusionRequest.press(_player, VerbParams.STRIKE, HEAT)).is_false()
	_player.is_dead = false
	_player.is_downed = true
	assert_bool(InfusionRequest.press(_player, VerbParams.STRIKE, HEAT)).is_false()
	_player.is_downed = false
	_player.is_game_over = true
	assert_bool(InfusionRequest.press(_player, VerbParams.STRIKE, HEAT)).is_false()
	_player.is_game_over = false
	assert_array(EventSink.events()).is_empty()


## Press and consume (R6): an infusable press that dispatches consumes the armed type; a
## non-infusable one goes plain and leaves it armed.
func test_press_armed_consumes_the_type_on_an_infusable_press() -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, AFFORDABLE_MANA)
	var selector := InfusionSelector.new()
	selector.cycle([HEAT])
	assert_bool(InfusionRequest.press_armed(_player, VerbParams.STRIKE, selector)).is_true()
	assert_str(selector.armed([HEAT])).is_empty()


func test_press_armed_keeps_the_type_on_a_non_infusable_press() -> void:
	var selector := InfusionSelector.new()
	selector.cycle([HEAT])
	InfusionRequest.press_armed(_player, VerbParams.DODGE, selector)
	assert_str(selector.armed([HEAT])).is_equal(HEAT)


func test_selector_cycles_plain_then_each_held_type_then_plain() -> void:
	var held := [HEAT, CHILL, SHOCK]
	var selector := InfusionSelector.new()
	var seen: Array = []
	for step in range(4):
		selector.cycle(held)
		seen.append(selector.armed(held))
	assert_array(seen).is_equal(["heat", "chill", "shock", ""])
	assert_bool(selector.cycle([])).is_false()


func test_a_type_no_longer_held_is_dropped_and_does_not_re_arm() -> void:
	var selector := InfusionSelector.new()
	selector.cycle([HEAT])
	assert_str(selector.armed([])).is_empty()
	assert_str(selector.armed([HEAT])).is_empty()


## The hotkey (R7): arms the type and marks the event handled only when it cycled.
func test_the_cycle_key_arms_and_consumes_the_event() -> void:
	_show()
	_menu._unhandled_input(TestSupport.key_event(BattleActionMenu.CYCLE_INFUSION_KEY, true))
	assert_str(_menu._selector.armed([HEAT])).is_equal(HEAT)
	assert_bool(get_viewport().is_input_handled()).is_true()


func test_the_cycle_key_echo_does_nothing_and_is_not_handled() -> void:
	_show()
	var key := TestSupport.key_event(BattleActionMenu.CYCLE_INFUSION_KEY, true)
	key.echo = true
	_menu._unhandled_input(key)
	assert_str(_menu._selector.armed([HEAT])).is_empty()
	assert_bool(get_viewport().is_input_handled()).is_false()


func test_the_cycle_key_with_no_held_type_is_not_handled() -> void:
	SkillLedger.clear()
	_show()
	_menu._unhandled_input(TestSupport.key_event(BattleActionMenu.CYCLE_INFUSION_KEY, true))
	assert_bool(get_viewport().is_input_handled()).is_false()


## Cycle key and the downed panel (R1): a downed body refuses the cycle and leaves the event
## for the downed panel's handler.
func test_the_combat_cycle_key_is_refused_for_a_downed_body() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_menu.visible = true
	_menu._unhandled_input(TestSupport.key_event(BattleActionMenu.CYCLE_INFUSION_KEY, true))
	assert_str(_menu._selector.armed([HEAT])).is_empty()
	assert_bool(get_viewport().is_input_handled()).is_false()


func test_a_number_key_with_a_type_armed_resolves_infused() -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, AFFORDABLE_MANA)
	_show()
	_menu._selector.cycle([HEAT])
	_menu._unhandled_input(TestSupport.key_event(KEY_1, true))
	assert_str(str(_ctx(_first_event())["infused_type"])).is_equal(HEAT)


func test_the_panel_clears_the_armed_type_when_it_hides() -> void:
	_show()
	_menu._selector.cycle([HEAT])
	_menu.touch_controls_active = true
	_show()
	assert_str(_menu._selector.armed([HEAT])).is_empty()


func test_the_status_line_shows_the_armed_type() -> void:
	_show()
	_menu._selector.cycle([HEAT])
	_show()
	assert_str(_menu._status.text).contains("infusing: heat")


## Touch layout (R3): the infuse circle takes the first free slot after the six combat
## buttons, and only while the body holds a type.
func test_the_infuse_circle_follows_the_combat_buttons_while_a_type_is_held() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	var expected: Array = TouchControls.COMBAT_BUTTON_ACTIONS.duplicate()
	expected.append(TouchInfusion.ACTION)
	expected.append(TouchHold.ACTION)
	assert_array(controls.visible_button_actions()).is_equal(expected)


func test_the_infuse_circle_is_absent_without_a_held_type() -> void:
	SkillLedger.clear()
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	assert_array(controls.visible_button_actions()).is_equal(TouchControls.COMBAT_BUTTON_ACTIONS)


func test_the_infuse_circle_arms_and_the_next_strike_carries_the_type() -> void:
	TestSupport.set_pools(_player, AFFORDABLE_BODY, AFFORDABLE_MANA)
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	_arena.turn_controller.begin_battle(_player)
	controls._press_button(1, TouchInfusion.ACTION)
	assert_str(TouchInfusion.armed(controls._infusion, _player)).is_equal(HEAT)
	controls._press_button(2, VerbParams.STRIKE)
	assert_str(str(_ctx(_first_event())["infused_type"])).is_equal(HEAT)


func test_reset_inputs_clears_the_touch_selector() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls._infusion.cycle([HEAT])
	controls.reset_inputs()
	assert_str(TouchInfusion.armed(controls._infusion, _player)).is_empty()


func test_the_tag_shows_only_on_strike_social_and_the_infuse_circle() -> void:
	assert_str(TouchInfusion.tag(HEAT, VerbParams.STRIKE)).is_equal("+heat")
	assert_str(TouchInfusion.tag(HEAT, TouchInfusion.ACTION)).is_equal("+heat")
	assert_str(TouchInfusion.tag(HEAT, VerbParams.INTIMIDATE)).is_equal("+heat")
	assert_str(TouchInfusion.tag(HEAT, VerbParams.OBSERVE)).is_empty()
	assert_str(TouchInfusion.tag("", VerbParams.STRIKE)).is_empty()
