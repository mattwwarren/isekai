extends GdUnitTestSuite

## The display capture is a real input client, not a second verb authority. In
## turn-based mode the visible action panel owns keyboard input, so the driver
## must send the physical keys the panel documents instead of only pressing
## low-level action states underneath it. gdUnit4 cannot transport InputEvents
## in headless mode, so the display run covers delivery and these cases pin the
## deterministic event mapping the driver feeds it.

const PLAY_DRIVER_SCRIPT := preload("res://tools/play/play_driver.gd")
## Ceiling a fixture starts from when it wants room for many spends.
const _ROOMY_CEILING := 1000.0


func after_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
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


## #352: the scripted-play hook targets a payer by the same entries the panel
## itself exposes, never by picking one out of the air.
func test_the_downed_source_hook_targets_a_scar_before_an_option() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, _ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)

	var entries := panel.source_entries()
	assert_str(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SCAR)).is_equal(
		"scar"
	)


func test_the_downed_source_hook_targets_a_held_skill() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var skill := TestSupport.make_skill({"id": "skill:tide", "proficiency": 30.0})
	SkillLedger.apply_grant(player.actor_id, skill)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, _ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)

	var entries := panel.source_entries()
	assert_str(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SKILL)).is_equal(
		"skill:tide"
	)
	SkillLedger.clear()


## The default schedule ships one entry, a scar targeted before AGGRESS's own
## press, so an ordinary capture actually exercises a non-default payer rather
## than scheduling a permanent no-op.
func test_the_default_source_schedule_targets_a_scar_before_aggress() -> void:
	assert_bool(PLAY_DRIVER_SCRIPT._DOWNED_SOURCE_SCHEDULE.has(9)).is_true()
	assert_str(str(PLAY_DRIVER_SCRIPT._DOWNED_SOURCE_SCHEDULE[9])).is_equal(
		ContractLinkChecks.PAID_WITH_SCAR
	)
	## Read the AGGRESS-press offset back from the production schedule rather
	## than hand-copying it, so the two schedules can't silently drift apart.
	var aggress_press_offset := -1
	for offset: int in PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE.keys():
		var entry: Array = PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE[offset]
		if entry[0] == DownedResolver.AGGRESS and entry[1] == true:
			aggress_press_offset = offset
			break
	assert_int(aggress_press_offset).is_greater_equal(0)
	assert_int(9).is_less(aggress_press_offset)
