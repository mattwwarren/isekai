extends GdUnitTestSuite

## The three screens that used to centre their own panel and never scale
## (RunEventScreen, GameOverScreen, ConversationScreen) now draw on ModalFrame, so
## on a phone they scale as the other four do. `_fit_to` pins the viewport: a
## headless one is 64x64.

const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)
const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)


func _scale_after_fit(screen: ModalFrame, viewport: Vector2) -> float:
	add_child(auto_free(screen))
	screen._fit_to(viewport)
	return screen._ui_scale


func test_the_run_event_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(RunEventScreen.new(), PHONE_VIEWPORT)).is_equal_approx(2.0, 0.001)


func test_the_game_over_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(GameOverScreen.new(), PHONE_VIEWPORT)).is_equal_approx(2.0, 0.001)


func test_the_conversation_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(ConversationScreen.new(), PHONE_VIEWPORT)).is_equal_approx(
		2.0, 0.001
	)


func test_all_three_are_unscaled_at_the_reference_viewport() -> void:
	for screen: ModalFrame in [
		RunEventScreen.new(), GameOverScreen.new(), ConversationScreen.new()
	]:
		assert_float(_scale_after_fit(screen, REFERENCE_VIEWPORT)).is_equal_approx(1.0, 0.001)


func test_an_opened_run_event_panel_is_centred_and_scaled_on_a_phone() -> void:
	var screen := RunEventScreen.new()
	add_child(auto_free(screen))
	screen._fit_to(PHONE_VIEWPORT)

	screen.open_event({"id": "e", "title": "A room", "text": "It waits."}, [], null)

	assert_vector(screen._panel.scale).is_equal_approx(Vector2(2.0, 2.0), Vector2.ONE * 0.001)
	var expected := UIScale.centered_panel_position(PHONE_VIEWPORT, RunEventScreen.PANEL_SIZE, 2.0)
	assert_vector(screen._panel.position).is_equal_approx(expected, Vector2.ONE * 0.001)
