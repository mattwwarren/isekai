extends GdUnitTestSuite

## The hold surfaces (RFC 0016 B3, D-HOLD, R2 one-shot): the selector's flag, the panel's H key
## and Hold button, the one-shot consume after a dispatched press, and the touch hold circle.
## Scaffolding follows `test_battle_infusion_buttons.gd`.

const ACTOR := "player:holdin"
const A := "skill:ha"

var _arena: Arena
var _player: PlayerActor
var _menu: BattleActionMenu


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_menu = TestSupport.make_battle_menu(_arena, _player)
	add_child(_menu)
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _grant_one() -> void:
	assert_bool(EffectSupport.prime_and_seed(_arena, _player, 6)).is_true()
	(
		assert_bool(EffectSupport.grant_costed(_player, A, [EffectSupport.range_effect(1.0)], 10.0))
		. is_true()
	)
	TestSupport.set_pools(_player, 100.0, 100.0)


func _h_key() -> InputEventKey:
	var key := InputEventKey.new()
	key.physical_keycode = BattleActionMenu.HOLD_KEY
	key.keycode = BattleActionMenu.HOLD_KEY
	key.pressed = true
	return key


## Selector: the hold flag is its own; consume_hold resets only it, consume leaves it alone,
## and clear resets both.
func test_selector_hold_flag_is_independent_of_the_armed_type() -> void:
	var selector := InfusionSelector.new()
	selector.toggle_hold()
	assert_bool(selector.is_holding()).is_true()
	selector.consume()
	assert_bool(selector.is_holding()).is_true()
	selector.consume_hold()
	assert_bool(selector.is_holding()).is_false()
	selector.toggle_hold()
	selector.clear()
	assert_bool(selector.is_holding()).is_false()


func test_the_hold_button_is_not_a_verb_button() -> void:
	assert_bool(_menu._buttons.has("hold")).is_false()
	assert_object(_menu.find_child("Hold", true, false)).is_not_null()


func test_h_toggles_the_hold_and_echo_is_ignored() -> void:
	_grant_one()
	_menu.visible = true
	var echo := _h_key()
	echo.echo = true
	assert_bool(_menu._toggle_hold(echo)).is_false()
	assert_bool(_menu._selector.is_holding()).is_false()
	assert_bool(_menu._toggle_hold(_h_key())).is_true()
	assert_bool(_menu._selector.is_holding()).is_true()


## One-shot (R2): a dispatched held press clears the flag, so the next press is unheld.
func test_a_dispatched_held_press_clears_the_hold_one_shot() -> void:
	_grant_one()
	_menu._selector.toggle_hold()
	_menu._choose(VerbParams.DODGE)
	assert_bool(_menu._selector.is_holding()).is_false()


## A press that is not dispatched (off-turn) keeps the hold for the next real press.
func test_an_undispatched_press_keeps_the_hold() -> void:
	_grant_one()
	_arena.turn_controller._end_battle()
	_menu._selector.toggle_hold()
	_menu._choose(VerbParams.DODGE)
	assert_bool(_menu._selector.is_holding()).is_true()


## The hold is surface-local: a direct InputMap-style request sends no hold and leaves the
## selector flag set (`_poll_verbs` form, hardware keys).
func test_a_direct_request_action_sends_no_hold_and_keeps_the_flag() -> void:
	_grant_one()
	_menu._selector.toggle_hold()
	_player.request_battle_action(VerbParams.DODGE)
	assert_bool(_menu._selector.is_holding()).is_true()


func test_the_touch_hold_circle_shows_in_a_fight_for_a_skill_holder() -> void:
	_grant_one()
	assert_bool(TouchHold.visible_for(_player, 0)).is_true()


func test_the_touch_hold_circle_yields_at_eight_circles() -> void:
	_grant_one()
	assert_bool(TouchHold.visible_for(_player, TouchHold.MAX_CIRCLES)).is_false()


func test_the_touch_hold_circle_is_absent_without_a_skill() -> void:
	assert_bool(TouchHold.visible_for(_player, 0)).is_false()


func test_the_touch_toggle_is_refused_when_it_cannot_act() -> void:
	_grant_one()
	var selector := InfusionSelector.new()
	assert_str(TouchHold.press(selector, _player, false)).is_empty()
	assert_bool(selector.is_holding()).is_false()
	assert_str(TouchHold.press(selector, _player, true)).is_equal("HOLD: ON")
