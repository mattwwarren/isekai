extends GdUnitTestSuite

## The display capture is a real input client, not a second verb authority. In
## turn-based mode the visible action panel owns keyboard input, so the driver
## must send the physical keys the panel documents instead of only pressing
## low-level action states underneath it. gdUnit4 cannot transport InputEvents
## in headless mode, so the display run covers delivery and these cases pin the
## deterministic event mapping the driver feeds it.

const PLAY_DRIVER_SCRIPT := preload("res://tools/play/play_driver.gd")


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_driver_maps_main_action_to_the_panel_key() -> void:
	var event := PLAY_DRIVER_SCRIPT.menu_event_for("dodge", true)

	assert_int(event.physical_keycode).is_equal(KEY_3)
	assert_int(event.keycode).is_equal(KEY_3)
	assert_bool(event.pressed).is_true()


func test_driver_maps_social_direction_to_the_panel_choice() -> void:
	var event := PLAY_DRIVER_SCRIPT.menu_event_for("move_up", true, true)

	assert_int(event.physical_keycode).is_equal(KEY_1)
	assert_int(event.keycode).is_equal(KEY_1)
	assert_bool(event.pressed).is_true()


func test_driver_leaves_unmapped_actions_on_the_existing_action_path() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.menu_key_for("move_right")).is_equal(KEY_NONE)
	assert_int(PLAY_DRIVER_SCRIPT.menu_key_for("move_right", true)).is_equal(KEY_2)
