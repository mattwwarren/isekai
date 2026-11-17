extends GdUnitTestSuite

## Cutscene skip (#1170): a card is left only by a deliberate input. Esc held for
## `CutsceneControls.SKIP_HOLD_S` skips the whole sequence (D-TAUNT: skippable from
## its first frame), Enter or the Next button moves one card on, and every other
## key, click and tap is swallowed so it never reaches a modal under the card. The
## touch layout swaps the Esc hint for a Skip button held by a screen touch.
##
## The hold is presentation time accumulated in `tick(delta)` (D-WALL), so a suite
## plays it in a few calls rather than waiting out real seconds.

const ACTOR := "player:skipper"
const BOSS := "Ossery"
const LINE := "So the bravest fell to you. Keep walking down."
const SEED := 20261117
## The headless runner's window is 64 px square, so a card is given the desktop playtest size.
const VIEW := Vector2(1152.0, 648.0)

var _intro: IntroSequence
var _finished_count := 0
var _arena: Arena = null
var _player: PlayerActor = null
var _touch_controls: TouchControls = null


func before_test() -> void:
	_finished_count = 0
	_arena = null
	_player = null
	_touch_controls = null
	_intro = auto_free(IntroSequence.new())
	add_child(_intro)
	_intro.size = VIEW
	_intro.finished.connect(_on_finished)
	_intro.play()


## The card frees its rebuilt children on an idle frame, so two are spent here.
## A touch layer left over a card would swallow the flag-clearing action
## `assert_input_flag_clear` pushes, so it is hidden first.
func after_test() -> void:
	if _touch_controls != null and is_instance_valid(_touch_controls):
		_touch_controls.visible = false
	await get_tree().process_frame
	await get_tree().process_frame
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func _on_finished() -> void:
	_finished_count += 1


func _controls() -> CutsceneControls:
	return _intro.get_node("CutsceneControls") as CutsceneControls


func _touch(index: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	get_viewport().push_input(event)


func _click(at: Vector2, pressed: bool) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = at
	event.global_position = at
	event.pressed = pressed
	return event


func _echo(key: Key) -> InputEventKey:
	var event := TestSupport.key_event(key, true)
	event.echo = true
	return event


func _rect_of(card: IntroSequence, node_name: String) -> Rect2:
	var button := card.get_node("CutsceneControls/%s" % node_name) as Control
	return button.get_global_rect()


## An arena and a body with a `TouchControls` over it, the taunt card on the
## touch layout and open. Cases using it end the card themselves.
func _open_touch_taunt() -> IntroSequence:
	GameBootstrap.suppress_intro = false
	SkillLedger.clear()
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)
	_touch_controls = auto_free(TouchControls.new())
	add_child(_touch_controls)
	_touch_controls.player = _player
	_touch_controls.size = Vector2(1152.0, 648.0)
	var card := _player._taunt_card()
	card.size = VIEW
	card.use_touch_environment(true, PackedStringArray())
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	return card


func test_stray_keys_leave_the_card_up() -> void:
	for key: Key in [KEY_W, KEY_SPACE, KEY_1, KEY_ESCAPE]:
		TestSupport.press(self, key)

		assert_bool(_intro.is_playing()).is_true()
		assert_int(_intro.card_index).is_equal(0)
		TestSupport.release(self, key)
		assert_bool(_intro.is_playing()).is_true()


func test_stray_keys_and_clicks_are_swallowed() -> void:
	for key: Key in [KEY_W, KEY_SPACE, KEY_1, KEY_ESCAPE]:
		TestSupport.press(self, key)

		assert_bool(get_viewport().is_input_handled()).is_true()
		TestSupport.release(self, key)

	get_viewport().push_input(_click(Vector2(5.0, 5.0), true))

	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(_intro.is_playing()).is_true()
	assert_int(_intro.card_index).is_equal(0)
	get_viewport().push_input(_click(Vector2(5.0, 5.0), false))


func test_enter_advances_one_card_and_the_last_ends_the_sequence() -> void:
	TestSupport.press(self, KEY_ENTER)

	assert_int(_intro.card_index).is_equal(1)
	assert_bool(_intro.is_playing()).is_true()
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.release(self, KEY_ENTER)

	TestSupport.press(self, KEY_ENTER)

	assert_bool(_intro.is_playing()).is_false()
	assert_int(_finished_count).is_equal(1)
	TestSupport.release(self, KEY_ENTER)


func test_keypad_enter_advances_too() -> void:
	TestSupport.press(self, KEY_KP_ENTER)

	assert_int(_intro.card_index).is_equal(1)
	TestSupport.release(self, KEY_KP_ENTER)


func test_an_echo_enter_does_nothing_and_is_swallowed() -> void:
	get_viewport().push_input(_echo(KEY_ENTER))

	assert_int(_intro.card_index).is_equal(0)
	assert_bool(_intro.is_playing()).is_true()
	assert_bool(get_viewport().is_input_handled()).is_true()


func test_next_is_a_visible_button_bottom_right_that_advances() -> void:
	var next := _intro.get_node("CutsceneControls/Next") as Button
	assert_object(next).is_not_null()
	assert_bool(next.visible).is_true()
	assert_str(next.text).is_equal(CutsceneControls.NEXT_TEXT)
	assert_str(CutsceneControls.NEXT_TEXT).is_equal("Next")
	assert_int(next.focus_mode).is_equal(Control.FOCUS_NONE)
	var rect := next.get_global_rect()
	var view := Rect2(Vector2.ZERO, VIEW)
	assert_bool(rect.get_center().x > view.size.x * 0.5).is_true()
	assert_bool(rect.get_center().y > view.size.y * 0.5).is_true()
	assert_bool(view.encloses(rect)).is_true()

	next.pressed.emit()

	assert_int(_intro.card_index).is_equal(1)
	assert_str(next.text).is_equal(CutsceneControls.NEXT_TEXT)
	next.pressed.emit()
	assert_bool(_intro.is_playing()).is_false()
	assert_int(_finished_count).is_equal(1)


func test_a_single_card_shows_next_too() -> void:
	_intro.play_one("x")

	var next := _intro.get_node("CutsceneControls/Next") as Button

	assert_object(next).is_not_null()
	assert_bool(next.visible).is_true()
	next.pressed.emit()
	assert_bool(_intro.is_playing()).is_false()


func test_a_completed_hold_skips_the_whole_sequence() -> void:
	TestSupport.press(self, KEY_ESCAPE)
	assert_bool(_intro.is_playing()).is_true()

	_intro.tick(CutsceneControls.SKIP_HOLD_S)

	assert_bool(_intro.is_playing()).is_false()
	assert_int(_finished_count).is_equal(1)
	assert_int(_intro.card_index).is_equal(0)
	TestSupport.release(self, KEY_ESCAPE)


func test_a_hold_skips_a_single_card_from_its_first_frame() -> void:
	_intro.play_one("x")
	TestSupport.press(self, KEY_ESCAPE)

	_intro.tick(CutsceneControls.SKIP_HOLD_S)

	assert_bool(_intro.is_playing()).is_false()
	assert_int(_finished_count).is_equal(1)
	TestSupport.release(self, KEY_ESCAPE)


func test_an_early_release_cancels_the_hold() -> void:
	TestSupport.press(self, KEY_ESCAPE)
	_intro.tick(0.3)
	TestSupport.release(self, KEY_ESCAPE)

	assert_bool(_intro.is_playing()).is_true()
	assert_bool(_controls().is_holding()).is_false()
	assert_float(_controls().progress()).is_equal(0.0)
	_intro.tick(1.0)
	assert_bool(_intro.is_playing()).is_true()


func test_progress_is_the_clamped_fraction_of_the_hold() -> void:
	assert_float(CutsceneControls.progress_for(CutsceneControls.SKIP_HOLD_S * 0.5)).is_equal(0.5)
	assert_float(CutsceneControls.progress_for(99.0)).is_equal(1.0)
	assert_float(CutsceneControls.progress_for(-1.0)).is_equal(0.0)

	TestSupport.press(self, KEY_ESCAPE)
	_intro.tick(0.3)

	assert_float(_controls().progress()).is_equal_approx(0.375, 0.001)
	TestSupport.release(self, KEY_ESCAPE)


func test_a_hold_survives_the_automatic_card_roll() -> void:
	_intro.tick(IntroSequence.CARD_S - 0.1)
	assert_int(_intro.card_index).is_equal(0)
	TestSupport.press(self, KEY_ESCAPE)

	_intro.tick(0.2)

	assert_int(_intro.card_index).is_equal(1)
	assert_bool(_intro.is_playing()).is_true()
	assert_bool(_controls().is_holding()).is_true()
	assert_float(_controls().progress()).is_equal_approx(0.25, 0.001)
	TestSupport.release(self, KEY_ESCAPE)


func test_a_natural_end_clears_the_hold_and_the_swallow_lasts_to_the_release() -> void:
	_intro.advance()
	_intro.tick(IntroSequence.CARD_S - 0.1)
	TestSupport.press(self, KEY_ESCAPE)

	_intro.tick(0.2)

	assert_bool(_intro.is_playing()).is_false()
	assert_int(_finished_count).is_equal(1)
	assert_bool(_controls().is_holding()).is_false()
	get_viewport().push_input(_echo(KEY_ESCAPE))
	assert_bool(get_viewport().is_input_handled()).override_failure_message("echo leaked").is_true()
	TestSupport.release(self, KEY_ESCAPE)
	assert_bool(get_viewport().is_input_handled()).override_failure_message("release").is_true()

	TestSupport.press(self, KEY_ESCAPE)

	assert_bool(get_viewport().is_input_handled()).is_false()
	TestSupport.release(self, KEY_ESCAPE)


func test_a_fresh_press_clears_a_stale_key_down_flag() -> void:
	TestSupport.press(self, KEY_ESCAPE)
	_intro.tick(CutsceneControls.SKIP_HOLD_S)
	assert_bool(_intro.is_playing()).is_false()

	TestSupport.press(self, KEY_ESCAPE)

	assert_bool(get_viewport().is_input_handled()).is_false()
	get_viewport().push_input(_echo(KEY_ESCAPE))
	assert_bool(get_viewport().is_input_handled()).is_false()


func test_desktop_layout_hints_the_hold_and_has_no_skip_button() -> void:
	var hint := _intro.get_node("CutsceneControls/Hint") as Label

	assert_object(hint).is_not_null()
	assert_str(hint.text).is_equal(CutsceneControls.HINT_TEXT)
	assert_str(CutsceneControls.HINT_TEXT).is_equal("Hold Esc to skip")
	assert_bool(hint.visible).is_true()
	assert_object(_intro.get_node_or_null("CutsceneControls/Skip")).is_null()
	assert_bool(_controls().visible).is_true()
	assert_float(_controls().progress()).is_equal(0.0)


func test_touch_layout_swaps_the_hint_for_a_skip_button() -> void:
	_intro.use_touch_environment(true, PackedStringArray())
	_intro.play()

	var skip := _intro.get_node("CutsceneControls/Skip") as Button
	var caption := _intro.get_node("CutsceneControls/Caption") as Label
	assert_object(skip).is_not_null()
	assert_object(caption).is_not_null()
	assert_str(caption.text).is_equal(CutsceneControls.TOUCH_CAPTION)
	assert_str(CutsceneControls.TOUCH_CAPTION).is_equal("Hold to skip")
	assert_object(_intro.get_node_or_null("CutsceneControls/Hint")).is_null()
	for node in _controls().find_children("*", "", true, false):
		if node is Label:
			assert_bool((node as Label).text.contains("Esc")).is_false()
		if node is Button:
			assert_bool((node as Button).text.contains("Esc")).is_false()
	var view := Rect2(Vector2.ZERO, VIEW)
	var skip_rect := skip.get_global_rect()
	var next_rect := _rect_of(_intro, "Next")
	assert_bool(skip_rect.get_center().x > view.size.x * 0.5).is_true()
	assert_bool(skip_rect.get_center().y < view.size.y * 0.5).is_true()
	assert_bool(view.encloses(skip_rect)).is_true()
	assert_bool(next_rect.get_center().y > view.size.y * 0.5).is_true()
	assert_bool(skip_rect.intersects(next_rect)).is_false()


func test_touch_buttons_scale_with_the_viewport() -> void:
	_intro.use_touch_environment(true, PackedStringArray())
	_intro.size = Vector2(2640.0, 1080.0)
	_intro.play()

	var factor := UIScale.factor_for_viewport(_intro.size)
	var base := Vector2(UITokens.BUTTON_MIN_WIDTH, UITokens.BUTTON_HEIGHT_TOUCH)
	assert_float(factor).is_greater(1.0)
	assert_vector(_rect_of(_intro, "Next").size).is_equal_approx(base * factor, Vector2(0.5, 0.5))
	assert_vector(_rect_of(_intro, "Skip").size).is_equal_approx(base * factor, Vector2(0.5, 0.5))


func test_the_touch_flag_selects_the_touch_layout() -> void:
	_intro.use_touch_environment(false, PackedStringArray(["--touch"]))
	_intro.play()

	assert_object(_intro.get_node_or_null("CutsceneControls/Skip")).is_not_null()
	assert_object(_intro.get_node_or_null("CutsceneControls/Hint")).is_null()


func test_a_tap_outside_next_and_skip_leaves_the_taunt_card_up() -> void:
	var card := _open_touch_taunt()

	_touch(0, Vector2(5.0, 5.0), true)
	_touch(0, Vector2(5.0, 5.0), false)

	assert_bool(card.is_playing()).is_true()
	assert_int(card.card_index).is_equal(0)
	card.skip()


func test_a_tap_on_next_advances_the_taunt_card() -> void:
	var card := _open_touch_taunt()
	var at := _rect_of(card, "Next").get_center()

	_touch(0, at, true)
	_touch(0, at, false)

	assert_bool(card.is_playing()).is_false()


func test_a_held_press_on_skip_ends_the_taunt_card() -> void:
	var card := _open_touch_taunt()
	_touch(0, _rect_of(card, "Skip").get_center(), true)
	assert_bool(card.is_playing()).is_true()

	card.tick(CutsceneControls.SKIP_HOLD_S)

	assert_bool(card.is_playing()).is_false()
	_touch(0, _rect_of(card, "Skip").get_center(), false)


func test_a_quick_tap_on_skip_does_not_skip() -> void:
	var card := _open_touch_taunt()
	var at := _rect_of(card, "Skip").get_center()

	_touch(0, at, true)
	card.tick(0.1)
	_touch(0, at, false)
	card.tick(CutsceneControls.SKIP_HOLD_S)

	assert_bool(card.is_playing()).is_true()
	card.skip()


func test_a_release_from_another_finger_does_not_cancel_the_hold() -> void:
	var card := _open_touch_taunt()
	var controls := card.get_node("CutsceneControls") as CutsceneControls
	var at := _rect_of(card, "Skip").get_center()
	_touch(0, at, true)
	card.tick(0.2)

	_touch(1, Vector2(5.0, 5.0), false)

	assert_bool(controls.is_holding()).is_true()
	_touch(0, at, false)
	assert_bool(controls.is_holding()).is_false()
	card.skip()


func test_a_second_finger_on_skip_does_not_restart_or_steal_the_hold() -> void:
	var card := _open_touch_taunt()
	var controls := card.get_node("CutsceneControls") as CutsceneControls
	var at := _rect_of(card, "Skip").get_center()
	_touch(0, at, true)
	card.tick(0.3)

	_touch(1, at, true)

	assert_float(controls.progress()).is_equal_approx(0.375, 0.001)
	card.tick(0.3)
	assert_float(controls.progress()).is_equal_approx(0.75, 0.001)
	_touch(1, at, false)
	assert_bool(controls.is_holding()).is_true()
	_touch(0, at, false)
	assert_bool(controls.is_holding()).is_false()
	card.skip()


## The premise under the touch layout: `TouchControls._input` marks every event
## handled while a card is the modal surface, so a key or click never reaches it.
func test_keys_and_clicks_do_not_reach_a_card_on_the_touch_layout() -> void:
	var card := _open_touch_taunt()

	TestSupport.press(self, KEY_ENTER)
	assert_bool(card.is_playing()).is_true()
	TestSupport.release(self, KEY_ENTER)
	TestSupport.press(self, KEY_ESCAPE)
	card.tick(CutsceneControls.SKIP_HOLD_S)
	assert_bool(card.is_playing()).is_true()
	TestSupport.release(self, KEY_ESCAPE)
	get_viewport().push_input(_click(_rect_of(card, "Next").get_center(), true))
	assert_bool(card.is_playing()).is_true()
	get_viewport().push_input(_click(_rect_of(card, "Next").get_center(), false))
	card.skip()


func test_the_skip_constants_and_action() -> void:
	assert_float(CutsceneControls.SKIP_HOLD_S).is_equal(0.8)
	assert_str(String(CutsceneControls.ACTION)).is_equal("skip_cutscene")
	assert_str(CutsceneControls.KEY_LABEL).is_equal("Esc")
	assert_bool(InputMap.has_action(CutsceneControls.ACTION)).is_true()
	assert_float(UITokens.HOLD_RING_RADIUS).is_greater(0.0)
	assert_float(UITokens.HOLD_RING_WIDTH).is_greater(0.0)


## The capture driver's hold (`--taunt-hold-frame=`) fed straight to the card, as
## `test_play_driver_capture.gd` feeds its other key events: the ring part-fills
## and the card stays up until the release.
func test_the_capture_drivers_hold_part_fills_the_ring_without_skipping() -> void:
	var driver_script: GDScript = load("res://tools/play/play_driver.gd")
	var frames: int = driver_script.TAUNT_HOLD_FRAMES
	_intro.play_one("x")
	var press: InputEventKey = driver_script.taunt_hold_event_for(40, 40)
	var release: InputEventKey = driver_script.taunt_hold_event_for(40 + frames, 40)

	_intro._unhandled_input(press)
	_intro.tick(float(frames) / 30.0)

	assert_float(_controls().progress()).is_equal_approx(0.5, 0.001)
	assert_bool(_intro.is_playing()).is_true()
	_intro._unhandled_input(release)
	assert_bool(_controls().is_holding()).is_false()
	assert_bool(_intro.is_playing()).is_true()
