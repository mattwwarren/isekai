extends GdUnitTestSuite

## The three screens that used to centre their own panel and never scale
## (RunEventScreen, GameOverScreen, ConversationScreen) now draw on ModalFrame, so
## on a phone they scale as the other four do. Those three also opt in to the
## height clamp (#920), so a panel that outgrows a short phone is shrunk to fit;
## the other four keep the width scale alone. `_fit_to` pins the viewport: a
## headless one is 64x64.

const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)
const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)
const SHORT_PHONE_VIEWPORT := Vector2(1920.0, 720.0)
const WIDE_PHONE_VIEWPORT := Vector2(2400.0, 1080.0)
const PHONE_VIEWPORTS: Array[Vector2] = [SHORT_PHONE_VIEWPORT, WIDE_PHONE_VIEWPORT, PHONE_VIEWPORT]
const WIDTH_SCALE_1920 := 1920.0 / 1152.0


func _scale_after_fit(screen: ModalFrame, viewport: Vector2) -> float:
	add_child(auto_free(screen))
	screen._fit_to(viewport)
	return screen._ui_scale


## Fits a fresh screen to `viewport` and builds its base frame, so the panel is
## laid out against that size. The caller must not have added the screen.
func _panel_after_fit(screen: ModalFrame, viewport: Vector2) -> ColorRect:
	_scale_after_fit(screen, viewport)
	return screen._rebuild_frame()


## Asserts the panel of a fresh `screen` fitted to each viewport in order has
## the scale and position given for it.
func _assert_layouts(make: Callable, scales: Array[float], positions: Array[Vector2]) -> void:
	for i in PHONE_VIEWPORTS.size():
		var panel := _panel_after_fit(make.call(), PHONE_VIEWPORTS[i])
		assert_vector(panel.scale).is_equal_approx(Vector2.ONE * scales[i], Vector2.ONE * 0.01)
		assert_vector(panel.position).is_equal_approx(positions[i], Vector2.ONE * 0.01)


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


func test_the_conversation_panel_fits_every_phone_viewport() -> void:
	for viewport in PHONE_VIEWPORTS:
		var panel := _panel_after_fit(ConversationScreen.new(), viewport)
		var extent := panel.size * panel.scale

		assert_float(extent.y).is_less_equal(viewport.y + 0.001)
		assert_float(panel.position.x).is_greater_equal(0.0)
		assert_float(panel.position.y).is_greater_equal(-0.001)
		assert_float(panel.position.x + extent.x).is_less_equal(viewport.x)
		assert_float(panel.position.y + extent.y).is_less_equal(viewport.y + 0.001)


func test_the_conversation_panel_is_shrunk_on_a_short_phone() -> void:
	_assert_layouts(
		ConversationScreen.new,
		[1.44, 2.0, 2.0],
		[Vector2(412.8, 0.0), Vector2(440.0, 40.0), Vector2(560.0, 40.0)]
	)


func test_the_run_event_panel_is_not_shrunk() -> void:
	_assert_layouts(
		RunEventScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(376.667, 60.0), Vector2(500.0, 180.0), Vector2(620.0, 180.0)]
	)


func test_the_game_over_panel_is_not_shrunk() -> void:
	_assert_layouts(
		GameOverScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(360.0, 35.0), Vector2(480.0, 150.0), Vector2(600.0, 150.0)]
	)


func test_the_account_panel_is_unchanged() -> void:
	_assert_layouts(
		AccountScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(376.667, 60.0), Vector2(500.0, 180.0), Vector2(620.0, 180.0)]
	)


## Origin overflows a 720 px phone today; the ticket leaves it so, and pinning
## the negative y proves the clamp did not leak into it.
func test_the_origin_panel_is_unchanged() -> void:
	_assert_layouts(
		OriginScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(310.0, -31.667), Vector2(420.0, 70.0), Vector2(540.0, 70.0)]
	)


func test_the_bottom_panel_is_unchanged() -> void:
	_assert_layouts(
		BottomScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(310.0, 143.333), Vector2(420.0, 280.0), Vector2(540.0, 280.0)]
	)


func test_the_canned_level_up_panel_is_unchanged() -> void:
	_assert_layouts(
		LevelUpScreen.new,
		[WIDTH_SCALE_1920, 2.0, 2.0],
		[Vector2(326.667, 68.333), Vector2(440.0, 190.0), Vector2(560.0, 190.0)]
	)


func test_only_the_three_moved_screens_clamp_to_the_viewport_height() -> void:
	for screen: ModalFrame in [
		RunEventScreen.new(), GameOverScreen.new(), ConversationScreen.new()
	]:
		add_child(auto_free(screen))
		assert_bool(screen._clamps_to_viewport_height()).is_true()
	for screen: ModalFrame in [
		AccountScreen.new(), OriginScreen.new(), BottomScreen.new(), LevelUpScreen.new()
	]:
		add_child(auto_free(screen))
		assert_bool(screen._clamps_to_viewport_height()).is_false()
