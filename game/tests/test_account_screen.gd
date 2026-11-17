extends GdUnitTestSuite

## The account screen (RFC 0010 B2, #535): one paragraph, from the people above,
## on the body's own screen. Plain UI in the run-event screen's style (D-CARD: the
## game speaks on the screen); the paragraph itself is lore and gates nothing
## (D-LORE). It decides nothing: whether it is open is read off the replicated
## `RunState.account_screens` entry every frame, and it waits out every other
## modal, the origin flow, the taunt card and a loading floor. Any press, click or
## touch dismisses it from its first frame and is consumed.
##
## A bare authority arena on floor zero, the body standing in the hub. The remote
## (NetLoopback) cases live in `test_run_account.gd`, the single owner of those
## helpers.

const ACTOR := "player:reader"
const SEED := 20261011
const TICK := 1.0 / 60.0
const TEXT := "The stair went on without them."

var _arena: Arena
var _player: PlayerActor
var _screen: AccountScreen


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)
	_player.global_position = _arena.floor_state.entry_room_center()
	_screen = _player.screens.account_screen()
	assert_object(_screen).is_not_null()


## The screen rebuilds its children in place and hands the old ones to
## `queue_free`, which runs only on an idle frame — `test_taunt_card.gd`'s reason.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_the_screen_shows_its_title_and_the_paragraph() -> void:
	_offer()

	_screen.reconcile()

	assert_bool(_screen.is_open()).is_true()
	assert_str(_label_text("Title")).is_equal(AccountScreen.TITLE)
	assert_str(_label_text("Paragraph")).is_equal(TEXT)
	assert_str(_label_text("Hint")).is_equal(AccountScreen.HINT_TEXT)
	assert_object(_screen.get_node_or_null("Panel/Choice_%s" % AccountScreen.DISMISS)).is_not_null()


## Referenced, not copied: the run-event screen's look cannot drift from this one.
func test_the_style_is_the_run_event_screens() -> void:
	assert_vector(AccountScreen.PANEL_SIZE).is_equal(RunEventScreen.PANEL_SIZE)
	assert_bool(_screen._backdrop_color().is_equal_approx(UITokens.BACKDROP)).is_true()
	assert_bool(_screen._panel_color().is_equal_approx(UITokens.GROUND_PANEL)).is_true()
	assert_int(AccountScreen.REPLY_TICKS).is_equal(BottomScreen.ANSWER_REPLY_TICKS)


func test_the_screen_waits_out_every_hold_and_opens_on_the_first_frame_none_is_left() -> void:
	_offer()
	var screens := _player.screens
	_assert_held_then_open(
		"level-up",
		func() -> void: TestSupport.open_level_up(_arena, _player),
		func() -> void: _player._level_up_screen().close()
	)
	_assert_held_then_open(
		"run event",
		func() -> void: screens.run_event_screen().open_event({"id": "event:hold"}, [], _player),
		func() -> void: screens.run_event_screen().close()
	)
	_assert_held_then_open(
		"taunt card",
		func() -> void: _arena.run_taunt.show_taunt_for(ACTOR, "Ossery", "Down here."),
		func() -> void: _player._taunt_card().skip()
	)
	_assert_held_then_open(
		"downed",
		func() -> void: _player.is_downed = true,
		func() -> void: _player.is_downed = false
	)
	_assert_held_then_open(
		"death beat",
		func() -> void: _player._death_beat_holding = true,
		func() -> void: _player._death_beat_holding = false
	)
	_assert_held_then_open(
		"floor not loaded",
		func() -> void: _arena._floor_loaded = false,
		func() -> void: _arena._floor_loaded = true
	)


## The origin flow, both its surfaces, and the loan still owed after them: a body
## still owed its First Loan is not shown the account first.
func test_the_screen_waits_out_the_origin_flow_and_a_pending_loan() -> void:
	_arena.run_state.start_run(SEED, true)
	_arena.run_state._arm_origin_for(_player)
	_player.local_surfaces.ensure_origin_flow()
	_offer()
	var intro := _player._intro_sequence()
	assert_bool(intro != null and intro.is_playing()).is_true()
	if intro == null:
		return

	_screen.reconcile()
	assert_bool(_screen.is_open()).override_failure_message("over the intro").is_false()
	intro.advance()
	intro.advance()
	var origin := _player._origin_screen()
	assert_bool(origin.is_open()).is_true()
	_screen.reconcile()
	assert_bool(_screen.is_open()).override_failure_message("over the origin").is_false()
	origin.close()
	_screen.reconcile()
	assert_bool(_screen.is_open()).override_failure_message("loan still owed").is_false()

	_arena.run_state._forget_origin_for(_player)
	_screen.reconcile()
	assert_bool(_screen.is_open()).is_true()


func test_a_key_press_on_the_first_frame_dismisses_and_is_consumed() -> void:
	_open()

	TestSupport.press(self, KEY_SPACE)

	_assert_dismissed_and_consumed()
	TestSupport.release(self, KEY_SPACE)


func test_a_mouse_press_on_the_first_frame_dismisses_and_is_consumed() -> void:
	_open()
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = Vector2(8.0, 8.0)
	click.global_position = click.position
	click.pressed = true

	_push(click)

	_assert_dismissed_and_consumed()
	var release := click.duplicate() as InputEventMouseButton
	release.pressed = false
	_push(release)


func test_a_screen_touch_on_the_first_frame_dismisses_and_is_consumed() -> void:
	_open()
	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.position = Vector2(8.0, 8.0)
	touch.pressed = true

	_push(touch)

	_assert_dismissed_and_consumed()
	var lift := touch.duplicate() as InputEventScreenTouch
	lift.pressed = false
	_push(lift)


## An auto-repeat echo is not a press, and neither is a release: a held key must
## not eat the paragraph before it is seen.
func test_an_echo_or_a_release_does_not_dismiss() -> void:
	_open()
	var echo := TestSupport.key_event(KEY_SPACE, true)
	echo.echo = true

	_push(echo)
	assert_bool(_screen.is_open()).override_failure_message("an echo dismissed it").is_true()
	assert_bool(get_viewport().is_input_handled()).is_false()
	TestSupport.release(self, KEY_SPACE)

	assert_bool(_screen.is_open()).override_failure_message("a release dismissed it").is_true()
	assert_bool(get_viewport().is_input_handled()).is_false()


## The predicate moved here from `IntroSequence` (#1170) and is unchanged: a
## non-echo key, a click or a screen touch is a press; an echo or a release is not.
func test_is_any_press_accepts_a_key_click_or_touch_and_rejects_echoes_and_releases() -> void:
	var echo := TestSupport.key_event(KEY_W, true)
	echo.echo = true
	var click := InputEventMouseButton.new()
	click.pressed = true
	var unclick := InputEventMouseButton.new()
	var touch := InputEventScreenTouch.new()
	touch.pressed = true

	assert_bool(AccountScreen.is_any_press(TestSupport.key_event(KEY_W, true))).is_true()
	assert_bool(AccountScreen.is_any_press(click)).is_true()
	assert_bool(AccountScreen.is_any_press(touch)).is_true()
	assert_bool(AccountScreen.is_any_press(echo)).is_false()
	assert_bool(AccountScreen.is_any_press(TestSupport.key_event(KEY_W, false))).is_false()
	assert_bool(AccountScreen.is_any_press(unclick)).is_false()
	assert_bool(AccountScreen.is_any_press(InputEventScreenTouch.new())).is_false()


func test_an_unhandled_w_press_still_dismisses_the_open_screen() -> void:
	_open()

	_screen._unhandled_input(TestSupport.key_event(KEY_W, true))

	_assert_dismissed_and_consumed()


func test_choose_takes_only_the_dismissal() -> void:
	_open()

	assert_bool(_screen.choose("anything else")).is_false()
	assert_bool(_screen.is_open()).is_true()
	assert_bool(_screen.choose(AccountScreen.DISMISS)).is_true()

	assert_bool(_screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	assert_bool(_screen.choose(AccountScreen.DISMISS)).is_false()


func test_the_open_screen_freezes_movement_and_counts_as_a_modal() -> void:
	_open()
	_player.movement_component.input_direction = Vector2.RIGHT

	_player._physics_process(TICK)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_vector(_player.velocity).is_equal(Vector2.ZERO)
	assert_bool(_player.is_other_modal_open()).is_true()
	assert_bool(_player.screens.is_account_screen_open()).is_true()


## D-TAUNT: the card never opens over another modal, and this is one.
func test_the_taunt_card_waits_behind_the_open_screen() -> void:
	_open()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, "Ossery", "Down here.")).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()

	assert_bool(_screen.choose(AccountScreen.DISMISS)).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_true()
	_player._taunt_card().skip()


func test_a_tap_anywhere_dismisses_it_through_the_touch_layer() -> void:
	_open()
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player

	assert_object(_player.screens.active_touch_surface()).is_same(_screen)
	assert_bool(controls._handle_modal_touch(_screen, Vector2(8.0, 8.0))).is_true()

	assert_bool(_screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


func test_the_screen_closes_itself_if_the_body_dies_mid_display() -> void:
	_open()

	_player.is_dead = true
	_screen.reconcile()

	assert_bool(_screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)
	_player.is_dead = false


## Pattern 6: no explicit layer. It waits out the taunt card and game over in
## turn, so attach order only has to keep it under them and over the bottom screen.
func test_the_account_layer_sits_after_the_bottom_layer_and_before_the_taunt_and_game_over(
) -> void:
	var layer := _player.get_node_or_null("AccountLayer") as CanvasLayer
	assert_object(layer).is_not_null()
	if layer == null:
		return
	var index := layer.get_index()
	assert_int(index).is_greater(_player.get_node("BottomLayer").get_index())
	assert_int(index).is_less(_player.get_node("TauntLayer").get_index())
	assert_int(index).is_less(_player.get_node("GameOverLayer").get_index())


## On the authority, a body whose own launch auto-dismisses has its open entry
## closed without a screen ever showing.
func test_auto_dismiss_on_the_authority_closes_the_entry_without_a_screen() -> void:
	_offer()
	_arena.run_account.auto_dismiss = true

	_screen.reconcile()

	assert_bool(_screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


## The paragraph held and offered to the body: an `OPEN` entry, the screen still
## closed until something reconciles it.
func _offer() -> void:
	_arena.run_account.hold_account(1, TEXT)
	assert_bool(_arena.run_account._offer_to(_player)).is_true()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)


func _open() -> void:
	_offer()
	_screen.reconcile()
	assert_bool(_screen.is_open()).is_true()


## Closes the screen, opens `label`'s hold, asserts the screen waits behind it,
## releases it, and asserts the screen opens on the next reconcile.
func _assert_held_then_open(label: String, hold: Callable, release: Callable) -> void:
	_screen.close()
	hold.call()
	_screen.reconcile()
	assert_bool(_screen.is_open()).override_failure_message("%s: opened over it" % label).is_false()
	release.call()
	_screen.reconcile()
	(
		assert_bool(_screen.is_open())
		. override_failure_message("%s: did not open once it ended" % label)
		. is_true()
	)


func _assert_dismissed_and_consumed() -> void:
	assert_bool(_screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.assert_input_flag_clear(self)
	assert_bool(get_viewport().is_input_handled()).is_false()


func _label_text(label_name: String) -> String:
	var label := _screen.get_node_or_null("Panel/%s" % label_name) as Label
	assert_object(label).override_failure_message("no %s label" % label_name).is_not_null()
	return label.text if label != null else ""


func _push(event: InputEvent) -> void:
	get_viewport().push_input(event)
