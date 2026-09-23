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


func test_driver_maps_each_downed_option_to_its_panel_key() -> void:
	for option: String in DownedResolver.OPTIONS:
		var event := PLAY_DRIVER_SCRIPT.downed_panel_event_for(option, true)

		assert_int(event.physical_keycode).is_equal(KEY_1 + DownedResolver.OPTIONS.find(option))
		assert_bool(event.pressed).is_true()


func test_driver_leaves_unknown_downed_option_unmapped() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.downed_panel_key_for("nonsense")).is_equal(KEY_NONE)


func test_report_frame_covers_the_full_downed_option_schedule() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._death_frame = 5

	assert_int(driver._report_frame()).is_equal(
		(
			5
			+ PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE_SPAN_FRAMES
			+ PLAY_DRIVER_SCRIPT._DEATH_TAIL_FRAMES
		)
	)


func test_kill_player_credits_the_targets_exhaustion() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)

	assert_float(player.exhaustion_component.current).is_equal(0.0)

	driver._kill_player()

	assert_float(player.exhaustion_component.current).is_greater(0.0)
