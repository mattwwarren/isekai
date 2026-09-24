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


## #338: the schedule dispatch is arbitrated by which bot, if any, already owns
## downed input -- only `full-run`/`strongarm` do (`full_run_bot.gd` presses
## `request_downed_action` unconditionally whenever a body it drives is
## downed); `dodge` has no downed-input path of its own.
func test_downed_input_owned_by_bot_for_full_run_and_strongarm_only() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())

	for owned_name: String in [GameBootstrap.FULL_RUN_BOT, GameBootstrap.STRONGARM_BOT]:
		driver._bot_name = owned_name
		assert_bool(driver._downed_input_owned_by_bot()).is_true()

	for unowned_name: String in ["", GameBootstrap.DODGE_BOT, "nonsense"]:
		driver._bot_name = unowned_name
		assert_bool(driver._downed_input_owned_by_bot()).is_false()


## #338: with resolution never observed, the quit frame falls back to the
## bounded max-wait past the schedule's own span rather than a fixed tail --
## the fallback D-AUTH requires when a downstream round trip never answers.
func test_report_frame_falls_back_to_the_max_wait_when_resolution_is_never_observed() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._death_frame = 5

	assert_int(driver._report_frame()).is_equal(
		(
			5
			+ PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE_SPAN_FRAMES
			+ PLAY_DRIVER_SCRIPT._DEATH_RESOLUTION_MAX_WAIT_FRAMES
		)
	)


## #338: once resolution is actually observed, the quit frame follows it
## directly instead of waiting out the bounded max.
func test_report_frame_follows_the_observed_resolution_frame_once_set() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._death_frame = 5
	driver._death_resolved_at_frame = 40

	assert_int(driver._report_frame()).is_equal(40 + PLAY_DRIVER_SCRIPT._DEATH_TAIL_MARGIN_FRAMES)


## #338: a still-downed body has not resolved -- neither reachable branch
## (rebirth in place, or terminal game over) has happened yet.
func test_death_has_not_resolved_while_still_downed() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, _ROOMY_CEILING)

	assert_bool(driver._death_has_resolved()).is_false()


## #338: the terminal game-over branch (RFC 0007 B3) is not resolved mid-beat,
## and is resolved once the beat actually ends.
func test_death_has_resolved_once_the_run_reaches_its_terminal_game_over() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	# The run has to be active for a solo death with no living player left to
	# reach game over rather than an in-place rebirth (GameOverFlow.respawn_after_death).
	arena.run_state.start_run(1)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	player.hp_max = 1.0
	player.take_damage(1.0e6, "enemy:downer")

	assert_bool(driver._death_has_resolved()).is_false()

	await TestSupport.finish_death(self, arena)

	assert_bool(player.is_game_over).is_true()
	assert_bool(driver._death_has_resolved()).is_true()


## #338: the "survived, never died" branch -- a landed call_out stands the
## body back up, and that alone counts as resolved.
func test_death_has_resolved_once_a_landed_call_out_stands_the_body_back_up() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(1)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, _ROOMY_CEILING)

	arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.CALL_OUT)

	assert_bool(player.is_downed).is_false()
	assert_bool(driver._death_has_resolved()).is_true()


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
