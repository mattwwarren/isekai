extends GdUnitTestSuite

## The display capture is a real input client, not a second verb authority. In
## turn-based mode the visible action panel owns keyboard input, so the driver
## must send the physical keys the panel documents instead of only pressing
## low-level action states underneath it. gdUnit4 cannot transport InputEvents
## in headless mode, so the display run covers delivery and these cases pin the
## deterministic event mapping the driver feeds it.

const PLAY_DRIVER_SCRIPT := preload("res://tools/play/play_driver.gd")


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
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)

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
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)

	arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.CALL_OUT)

	assert_bool(player.is_downed).is_false()
	assert_bool(driver._death_has_resolved()).is_true()


## D-EXHAUST (#1171): the scripted kill goes through `take_damage` alone, and
## damage taken adds no exhaustion. The blow really empties the HP bar, so the
## zero is not vacuous. (With no arena here the body is emptied but not marked
## downed, so the HP bar is the evidence, not `_kill_player`'s return.)
func test_kill_player_adds_no_exhaustion() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)

	assert_float(player.exhaustion_component.current).is_equal(0.0)

	driver._kill_player()

	assert_float(player.hp).is_equal(0.0)
	assert_float(player.hp).is_less(player.hp_max)
	assert_float(player.exhaustion_component.current).is_equal(0.0)


## #352: the scripted-play hook targets a payer by the same entries the panel
## itself exposes, never by picking one out of the air.
func test_the_downed_source_hook_targets_a_scar_before_an_option() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)

	var entries := panel.source_entries()
	assert_dict(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SCAR)).is_equal(
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	)


## #348: a held skill named "scar" is a skill, so the hook never mistakes it for
## the scar, whichever comes first in the list it is handed.
func test_the_downed_source_hook_never_mistakes_a_skill_named_scar_for_the_scar() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	var ids: Array[String] = ["scar"]
	var entries := DownedResolver.source_entries(ids)

	assert_dict(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SCAR)).is_equal(
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	)
	assert_dict(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SKILL)).is_equal(
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar")
	)
	var without_scar: Array[Dictionary] = [
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar"),
	]
	(
		assert_dict(driver._target_source_entry(without_scar, ContractLinkChecks.PAID_WITH_SCAR))
		. is_empty()
	)
	var none: Array[Dictionary] = []
	assert_dict(driver._target_source_entry(none, ContractLinkChecks.PAID_WITH_DEFAULT)).is_empty()


func test_the_downed_source_hook_targets_a_held_skill() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var skill := TestSupport.make_skill({"id": "skill:tide", "proficiency": 30.0})
	SkillLedger.apply_grant(player.actor_id, skill)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)

	var entries := panel.source_entries()
	assert_dict(driver._target_source_entry(entries, ContractLinkChecks.PAID_WITH_SKILL)).is_equal(
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
	)
	SkillLedger.clear()


## RFC 0011 B1b: a skill target also names that skill on the keep row,
## through the panel's own key; nothing the driver sends ever buys, and the
## default scar target sends nothing new.
func test_the_driver_sends_the_keep_key_only_for_a_skill_target_and_never_the_buy_key() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.downed_keep_key_for(ContractLinkChecks.PAID_WITH_SKILL)).is_equal(
		DownedPanel.KEEP_KEY
	)
	var kinds := [ContractLinkChecks.PAID_WITH_DEFAULT, ContractLinkChecks.PAID_WITH_SCAR, "", "?"]
	for kind: String in kinds:
		assert_int(PLAY_DRIVER_SCRIPT.downed_keep_key_for(kind)).is_equal(KEY_NONE)
	for kind: String in kinds + [ContractLinkChecks.PAID_WITH_SKILL]:
		assert_int(PLAY_DRIVER_SCRIPT.downed_keep_key_for(kind)).is_not_equal(DownedPanel.BUY_KEY)
	var default_target := str(PLAY_DRIVER_SCRIPT._DOWNED_SOURCE_SCHEDULE[9])
	assert_int(PLAY_DRIVER_SCRIPT.downed_keep_key_for(default_target)).is_equal(KEY_NONE)


## A held-2 body offered a buy: the scripted keep key names exactly the skill
## the row was parked on, and the let go it sends keeps that one and buys none.
func test_the_scripted_keep_key_names_exactly_the_skill_it_targets_and_never_buys() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	for skill_id: String in ["skill:tide", "skill:ember", "skill:gale", "skill:moss"]:
		var skill := TestSupport.make_skill({"id": skill_id, "proficiency": 30.0})
		assert_bool(SkillLedger.apply_grant(player.actor_id, skill)).is_true()
	RunSlots.store(
		arena.run_state.body_slots,
		player.actor_id,
		{RunSlots.HELD_KEY: 2, RunSlots.UNLOCKED_KEY: true, RunSlots.NEXT_PRICE_KEY: 10.0}
	)
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.keep_entries().has(DownedKeepRow.buy_entry())).is_true()
	var tide := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
	panel.source_button_for(tide).pressed.emit()

	var keep_key := PLAY_DRIVER_SCRIPT.downed_keep_key_for(ContractLinkChecks.PAID_WITH_SKILL)
	panel._unhandled_input(PLAY_DRIVER_SCRIPT._key_event(keep_key, true))
	panel._unhandled_input(PLAY_DRIVER_SCRIPT._key_event(keep_key, false))

	assert_array(panel._keep.named()).is_equal(PackedStringArray(["skill:tide"]))
	assert_bool(panel._keep.buy).is_false()
	panel._unhandled_input(PLAY_DRIVER_SCRIPT.downed_panel_event_for(DownedResolver.LET_GO, true))
	assert_array(player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:tide"]))
	assert_bool(player._pending_death_bought_slot).is_false()


## The unchanged path, driver side (R4's grep, superseded): one slot and no buy
## on offer hide the row, so the let_go schedule's keep key is a no-op and the
## payer row still names what is kept.
func test_the_scripted_keep_key_is_a_no_op_with_one_slot_and_the_payer_row_names_it() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var skill := TestSupport.make_skill({"id": "skill:tide", "proficiency": 30.0})
	assert_bool(SkillLedger.apply_grant(player.actor_id, skill)).is_true()
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	var panel := player.screens.downed_panel()
	panel._process(0.0)
	var tide := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
	panel.source_button_for(tide).pressed.emit()

	var keep_key := PLAY_DRIVER_SCRIPT.downed_keep_key_for(ContractLinkChecks.PAID_WITH_SKILL)
	panel._unhandled_input(PLAY_DRIVER_SCRIPT._key_event(keep_key, true))

	assert_array(panel.keep_entries()).is_empty()
	assert_array(panel._keep.named()).is_empty()
	panel._unhandled_input(PLAY_DRIVER_SCRIPT.downed_panel_event_for(DownedResolver.LET_GO, true))
	assert_array(player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:tide"]))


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


## #366: an unset or unknown `--downed-options=` value must always resolve
## back to the original schedule -- the direct proof that the named variant
## can never leak into an ordinary capture.
func test_the_default_downed_options_variant_is_the_original_schedule() -> void:
	for name: String in ["default", "", "nonsense"]:
		assert_dict(PLAY_DRIVER_SCRIPT._option_schedule_for(name)).is_equal(
			PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE
		)
		assert_dict(PLAY_DRIVER_SCRIPT._source_schedule_for(name)).is_equal(
			PLAY_DRIVER_SCRIPT._DOWNED_SOURCE_SCHEDULE
		)
	## #357: a named variant is never the fallback -- "struggle" resolves to its own
	## schedule, not to the default one an unknown name lands on.
	for variant: String in ["let_go", DownedResolver.STRUGGLE]:
		assert_dict(PLAY_DRIVER_SCRIPT._option_schedule_for(variant)).is_not_equal(
			PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE
		)


## #357: the struggle variant presses only STRUGGLE, and more than once: one
## press fails ~65% of the time at the default `struggle_chance`, which would
## leave the body downed and block the Nth downing.
func test_the_struggle_downed_options_variant_presses_only_struggle_more_than_once() -> void:
	var schedule := PLAY_DRIVER_SCRIPT._option_schedule_for(DownedResolver.STRUGGLE)
	assert_dict(schedule).is_not_equal(PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE)
	assert_bool(schedule.is_empty()).is_false()
	var press_offsets: Array[int] = []
	var release_offsets: Array[int] = []
	for offset: int in schedule.keys():
		var entry: Array = schedule[offset]
		assert_str(str(entry[0])).is_equal(DownedResolver.STRUGGLE)
		if bool(entry[1]):
			press_offsets.append(offset)
		else:
			release_offsets.append(offset)
	assert_int(press_offsets.size()).is_greater_equal(2)
	assert_int(release_offsets.size()).is_equal(press_offsets.size())
	press_offsets.sort()
	for index: int in press_offsets.size():
		var release: Array = schedule.get(press_offsets[index] + 2, [])
		assert_bool(release.size() == 2 and release[1] == false).is_true()
		if index > 0:
			assert_int(press_offsets[index] - press_offsets[index - 1]).is_greater_equal(3)


## #357: the struggle variant pays from the ceiling, never a scar. An unknown
## name falls through to the default scar-targeting schedule, so the variant needs
## its own explicit empty entry.
func test_the_struggle_variant_selects_no_non_ceiling_payer() -> void:
	assert_dict(PLAY_DRIVER_SCRIPT._source_schedule_for(DownedResolver.STRUGGLE)).is_empty()
	assert_bool(PLAY_DRIVER_SCRIPT._source_schedule_for("default").has(9)).is_true()


## #366: the let_go variant presses only LET_GO -- never struggle, aggress,
## escape or call_out -- so a scripted capture can show B3's fifth answer
## instead of call-out always winning the race back up.
func test_the_let_go_downed_options_variant_presses_only_let_go() -> void:
	var schedule := PLAY_DRIVER_SCRIPT._option_schedule_for("let_go")
	assert_bool(schedule.is_empty()).is_false()
	for offset: int in schedule.keys():
		var entry: Array = schedule[offset]
		assert_str(str(entry[0])).is_equal(DownedResolver.LET_GO)


## #366: the let_go variant reuses #352's source-targeting hook -- it targets
## a skill entry strictly before the LET_GO press, the same way the default
## schedule targets a scar before AGGRESS.
func test_the_let_go_variant_targets_a_skill_before_the_press() -> void:
	var source_schedule := PLAY_DRIVER_SCRIPT._source_schedule_for("let_go")
	var option_schedule := PLAY_DRIVER_SCRIPT._option_schedule_for("let_go")
	var skill_target_offset := -1
	for offset: int in source_schedule.keys():
		if str(source_schedule[offset]) == ContractLinkChecks.PAID_WITH_SKILL:
			skill_target_offset = offset
			break
	assert_int(skill_target_offset).is_greater_equal(0)
	var let_go_press_offset := -1
	for offset: int in option_schedule.keys():
		var entry: Array = option_schedule[offset]
		if entry[0] == DownedResolver.LET_GO and entry[1] == true:
			let_go_press_offset = offset
			break
	assert_int(let_go_press_offset).is_greater_equal(0)
	assert_int(skill_target_offset).is_less(let_go_press_offset)


## #366: the fixture the driver grants under `--hold-skill` is a valid Skill
## document -- shaped like `TestSupport.make_skill`, never read from
## `OriginCatalog` (D-LOAN, D-SEED).
func test_held_skill_fixture_is_a_valid_skill_document() -> void:
	var fixture := PLAY_DRIVER_SCRIPT._held_skill_fixture()
	assert_array(ContractLoader.validate("skill", fixture)).is_empty()
	assert_str(str(fixture["id"])).is_equal(PLAY_DRIVER_SCRIPT._HELD_SKILL_FIXTURE_ID)


## #366: before the driven player exists, granting the held skill is a no-op
## rather than a crash.
func test_grant_held_skill_is_a_no_op_before_the_player_exists() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._hold_skill = true

	driver._grant_held_skill()

	assert_bool(driver._held_skill_granted).is_false()


## #366: once the driven player exists, `--hold-skill` grants the fixture
## exactly once.
func test_grant_held_skill_grants_the_fixture_once_the_player_exists() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._hold_skill = true

	driver._grant_held_skill()

	assert_bool(driver._held_skill_granted).is_true()
	var held := SkillLedger.skills_for(player.actor_id)
	assert_array(held).has_size(1)
	assert_str(String(held[0]["id"])).is_equal(PLAY_DRIVER_SCRIPT._HELD_SKILL_FIXTURE_ID)


## #366: with the flag unset, granting the held skill stays a no-op -- the
## direct proof an ordinary capture never picks up the fixture.
func test_grant_held_skill_does_nothing_when_the_flag_is_unset() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)

	driver._grant_held_skill()

	assert_bool(driver._held_skill_granted).is_false()
	assert_array(SkillLedger.skills_for(player.actor_id)).is_empty()


## D-TAUNT, RFC 0008 B2: `--taunt-frame=N` names the frame the capture shows the
## taunt card on. Pure, so it is checked without `OS.get_cmdline_user_args()`.
func test_taunt_frame_argument_parses_the_frame_number_and_ignores_other_arguments() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.taunt_frame_from_argument("--taunt-frame=12")).is_equal(12)
	assert_int(PLAY_DRIVER_SCRIPT.taunt_frame_from_argument("--death-frame=12")).is_equal(-1)
	assert_int(PLAY_DRIVER_SCRIPT.taunt_frame_from_argument("--hold-skill")).is_equal(-1)
	assert_int(PLAY_DRIVER_SCRIPT.taunt_frame_from_argument("")).is_equal(-1)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_int(driver._taunt_frame).is_equal(-1)


## Offline only, like `--hold-skill`: a connected run's taunts are the oracle's to
## send. And without the flag there is nothing to show.
func test_show_taunt_card_is_a_no_op_while_the_oracle_link_is_active_and_without_the_flag() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena._floor_loaded = true
	arena.run_state.start_run(20260929)
	arena.run_taunt.card_suppressed = true
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._taunt_frame = 12
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure("http://oracle.invalid:8000", "world-1", "")
	OracleLink.poll(1.0 / 60.0)

	driver._show_taunt_card()

	assert_bool(player._is_taunt_card_open()).is_false()
	assert_bool(arena.run_taunt.card_suppressed).is_true()
	TestSupport.reset_oracle_link()

	driver._taunt_frame = -1
	driver._show_taunt_card()

	assert_bool(player._is_taunt_card_open()).is_false()
	assert_bool(arena.run_taunt.card_suppressed).is_true()
	assert_bool(arena.run_state._has_shown_taunt(player.actor_id)).is_false()


## The scripted capture is a suppressed launch (`play_main.gd` sets
## `GameBootstrap.suppress_intro`), so the flag is the capture's explicit ask for
## the human-facing card: suppression is lifted before the one call, and the gate
## keeps a second call from showing a second card.
func test_show_taunt_card_clears_card_suppressed_before_its_single_show_taunt_for_call() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena._floor_loaded = true
	arena.run_state.start_run(20260929)
	arena.run_taunt.card_suppressed = true
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._taunt_frame = 12

	driver._show_taunt_card()

	assert_bool(arena.run_taunt.card_suppressed).is_false()
	var card := player.get_node_or_null("TauntLayer/TauntCard") as IntroSequence
	assert_object(card).is_not_null()
	if card == null:
		return
	assert_bool(card.is_playing()).is_true()
	assert_str(String(card.cards[0])).contains(PLAY_DRIVER_SCRIPT._TAUNT_FIXTURE_BOSS_NAME)
	assert_bool(arena.run_state._has_shown_taunt(player.actor_id)).is_true()
	assert_bool(driver._taunt_shown).is_true()
	card.skip()

	driver._show_taunt_card()

	assert_bool(card.is_playing()).is_false()
	await get_tree().process_frame


func test_spawn_horde_is_a_no_op_before_the_player_exists() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._horde_size = 12

	driver._spawn_horde()

	assert_bool(driver._horde_spawned).is_false()


## #420: `--horde=` rings the driven player with one archetype's hostiles, all in
## strike range, so the turn strip has a horde to fold.
func test_spawn_horde_rings_the_player_with_one_archetype_in_strike_range() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._horde_size = 12

	driver._spawn_horde()

	assert_bool(driver._horde_spawned).is_true()
	var horde: Array = []
	for child in arena.actors.get_children():
		if child is EnemySquare:
			horde.append(auto_free(child))
	assert_int(horde.size()).is_equal(12)
	for member: EnemySquare in horde:
		assert_str(member.archetype).is_equal(PLAY_DRIVER_SCRIPT._HORDE_ARCHETYPE)
		assert_bool(member._in_strike_range(player)).is_true()


func test_spawn_horde_does_nothing_when_the_flag_is_unset() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)

	driver._spawn_horde()

	assert_bool(driver._horde_spawned).is_false()
	assert_int(arena.actors.get_child_count()).is_equal(1)


## #366: a scripted let go that names the held skill keeps it, and the next
## run starts holding it -- the ticket's first acceptance checkbox.
func test_a_scripted_let_go_keeps_the_held_skill_and_the_next_run_starts_holding_it() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260924)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._hold_skill = true
	driver._grant_held_skill()
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)

	arena.turn_controller.request_downed_action(
		player.actor_id,
		DownedResolver.LET_GO,
		"",
		"",
		PackedStringArray([PLAY_DRIVER_SCRIPT._HELD_SKILL_FIXTURE_ID])
	)
	await TestSupport.finish_death(self, arena)

	var kept := SkillLedger.skills_for(player.actor_id)
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal(PLAY_DRIVER_SCRIPT._HELD_SKILL_FIXTURE_ID)


## #366: a scripted let go with no held skill keeps nothing -- the ticket's
## second acceptance checkbox.
func test_a_scripted_let_go_with_no_held_skill_keeps_nothing() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260924)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)

	arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.LET_GO)
	await TestSupport.finish_death(self, arena)

	assert_array(SkillLedger.skills_for(player.actor_id)).is_empty()


## #357: `--downings=N` names how many scripted downings the capture runs. Pure,
## so it is checked without `OS.get_cmdline_user_args()`; anything that is not a
## positive count keeps the single downing every existing capture shows.
func test_downings_argument_parses_the_count_and_ignores_other_arguments() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("--downings=2")).is_equal(2)
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("--death-frame=2")).is_equal(1)
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("--downings=0")).is_equal(1)
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("--downings=-3")).is_equal(1)
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("")).is_equal(1)
	assert_int(PLAY_DRIVER_SCRIPT.downings_from_argument("--downings")).is_equal(1)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_int(driver._downings_target).is_equal(1)


## #801: `--kill-enemy-overkill=X` names the multiple of `hp_max` the scripted
## enemy kill deals, so a capture can show the mist. Pure, like the downings
## parse; anything that is not a positive multiple keeps today's 2.0.
func test_kill_enemy_overkill_argument_parses_the_multiple_and_defaults_to_two() -> void:
	var parse := func(argument: String) -> float:
		return PLAY_DRIVER_SCRIPT.kill_enemy_overkill_from_argument(argument)
	assert_float(parse.call("--kill-enemy-overkill=4")).is_equal(4.0)
	assert_float(parse.call("--kill-enemy-overkill=3.5")).is_equal(3.5)
	assert_float(parse.call("--kill-enemy-frame=60")).is_equal(2.0)
	assert_float(parse.call("--kill-enemy-overkill=0")).is_equal(2.0)
	assert_float(parse.call("--kill-enemy-overkill=-3")).is_equal(2.0)
	assert_float(parse.call("--kill-enemy-overkill=")).is_equal(2.0)
	assert_float(parse.call("")).is_equal(2.0)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_float(driver._kill_enemy_overkill).is_equal(2.0)


## Every existing `--kill-enemy-frame=` capture must stay a plain fade: the
## default multiple sits below the mist threshold, and the kill tail covers the
## longer of the two spans.
func test_the_default_kill_enemy_overkill_stays_below_the_mist_threshold() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_float(driver._kill_enemy_overkill).is_less(KillingBlow.MIST_OVERKILL_THRESHOLD)
	(
		assert_int(PLAY_DRIVER_SCRIPT._KILL_TAIL_FRAMES * 1000 / PLAY_DRIVER_SCRIPT._CAPTURE_FPS)
		. is_greater_equal(GameOverFlow.MIST_DISSOLVE_MS)
	)


## #357: a driver mid-way through a two-downing capture, its first downing stood
## back up by a landed struggle. Shared by the re-arm cases below.
func _driver_after_a_first_standing_downing(arena: Arena, player: PlayerActor) -> Node:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._downings_target = 2
	driver._downings_started = 1
	driver._death_frame = 5
	driver._death_resolved_at_frame = 40
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.STRUGGLE)
	return driver


func _arena_with_a_struggling_player() -> Array:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(1)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	player.downed_panel_params.struggle_chance = 1.0
	return [arena, player]


## #357: once the first downing resolved with the body standing, re-arming moves
## the anchor forward a visible gap and clears the resolution latch, so the
## report frame waits on the next downing instead of the finished one.
func test_rearm_moves_the_death_frame_after_a_standing_resolution() -> void:
	var made := _arena_with_a_struggling_player()
	var arena: Arena = made[0]
	var player: PlayerActor = made[1]
	var driver := _driver_after_a_first_standing_downing(arena, player)
	assert_bool(player.is_downed).is_false()

	assert_bool(driver._rearm_for_next_downing(40)).is_true()

	var new_death: int = 40 + PLAY_DRIVER_SCRIPT._REDOWN_GAP_FRAMES
	assert_int(driver._death_frame).is_equal(new_death)
	assert_int(driver._death_resolved_at_frame).is_equal(-1)
	assert_int(driver._report_frame()).is_equal(
		(
			new_death
			+ PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE_SPAN_FRAMES
			+ PLAY_DRIVER_SCRIPT._DEATH_RESOLUTION_MAX_WAIT_FRAMES
		)
	)


## #357: the re-armed kill lands on a standing body, so it is a second counted
## downing (D-RATCHET), not a no-op.
func test_rearm_then_kill_produces_a_second_counted_downing() -> void:
	var made := _arena_with_a_struggling_player()
	var arena: Arena = made[0]
	var player: PlayerActor = made[1]
	var driver := _driver_after_a_first_standing_downing(arena, player)
	assert_int(arena.run_state.downing_count(player.actor_id)).is_equal(1)
	assert_bool(driver._rearm_for_next_downing(40)).is_true()

	driver._kill_player()

	assert_bool(player.is_downed).is_true()
	assert_int(arena.run_state.downing_count(player.actor_id)).is_equal(2)


## #357: re-arming needs a standing body and a downing still owed. Every refusal
## leaves the anchor where it was, so the tail ends the run as it always has.
func test_rearm_is_refused_when_the_target_is_reached_or_the_body_is_not_standing() -> void:
	var made := _arena_with_a_struggling_player()
	var arena: Arena = made[0]
	var player: PlayerActor = made[1]
	var driver := _driver_after_a_first_standing_downing(arena, player)

	driver._downings_target = 1
	assert_bool(driver._rearm_for_next_downing(40)).is_false()
	assert_int(driver._death_frame).is_equal(5)
	assert_int(driver._report_frame()).is_equal(40 + PLAY_DRIVER_SCRIPT._DEATH_TAIL_MARGIN_FRAMES)

	driver._downings_target = 2
	player.take_damage(1.0e6, "enemy:downer")
	assert_bool(player.is_downed).is_true()
	assert_bool(driver._rearm_for_next_downing(40)).is_false()
	assert_int(driver._death_frame).is_equal(5)

	var bare: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(bare)
	bare._downings_target = 2
	bare._downings_started = 1
	bare._death_frame = 5
	player.get_parent().remove_child(player)
	assert_bool(bare._rearm_for_next_downing(40)).is_false()
	assert_int(bare._death_frame).is_equal(5)
	arena.actors.add_child(player, true)


## #357: a re-arm is also refused once the run reached game over, which
## `_death_has_resolved()` alone would read as resolved.
func test_rearm_is_refused_once_the_run_reached_game_over() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(1)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver._downings_target = 2
	driver._downings_started = 1
	driver._death_frame = 5
	player.hp_max = 1.0
	player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, arena)
	assert_bool(player.is_game_over).is_true()
	assert_bool(driver._death_has_resolved()).is_true()

	assert_bool(driver._rearm_for_next_downing(40)).is_false()

	assert_int(driver._death_frame).is_equal(5)


## #357: pins why a re-arm is gated on resolution. A second kill while the body
## is still downed is a silent no-op: `take_damage` only downs a body with hp.
func test_a_second_kill_while_still_downed_is_a_no_op() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(1)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	assert_int(arena.run_state.downing_count(player.actor_id)).is_equal(1)

	driver._kill_player()

	assert_bool(player.is_downed).is_true()
	assert_int(arena.run_state.downing_count(player.actor_id)).is_equal(1)


## One seeded run: down the body, struggle until it stands, twice, returning how
## many presses each downing took. A hard cap keeps a bad seed from looping.
func _struggle_attempts_for_two_downings(seed: int) -> Array[int]:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(seed)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	var attempts: Array[int] = []
	TestSupport.down_player(self, player, TestSupport.ROOMY_CEILING)
	for _downing in 2:
		var presses := 0
		while player.is_downed and presses < 12:
			arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.STRUGGLE)
			presses += 1
		attempts.append(presses)
		if _downing == 0:
			# The driver's own kill, minus its tree-wide player lookup: a second
			# arena in the same tree would hand it the first run's body.
			player.take_damage(player.hp_max * 2.0, "play:driver")
	return attempts


## #357 (D-AUTH): the same seed gives the same struggle outcomes, so a scripted
## capture of the ratchet reproduces.
func test_struggle_attempts_are_deterministic_per_seed() -> void:
	var first := _struggle_attempts_for_two_downings(20261004)
	var second := _struggle_attempts_for_two_downings(20261004)

	assert_array(first).is_equal(second)


## #337: `--bot-meditate-floor=N` names the floor whose meditation the capture
## waits for. Pure, so it is checked without `OS.get_cmdline_user_args()`; anything
## that is not a non-negative integer leaves the capture's tail alone.
func test_meditate_floor_argument_parses_the_floor_and_ignores_other_arguments() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("--bot-meditate-floor=2")).is_equal(
		2
	)
	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("--run-floors=2")).is_equal(-1)
	(
		assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("--bot-meditate-floor=abc"))
		. is_equal(-1)
	)
	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("--bot-meditate-floor=")).is_equal(
		-1
	)
	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("--bot-meditate-floor=-3")).is_equal(
		-1
	)
	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_from_argument("")).is_equal(-1)
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_int(driver._meditate_floor).is_equal(-1)


## #337: a capture that waits on a meditation but never sees one falls back to the
## bot's own frame budget (D-AUTH), so the driver never truncates the walk mid-way.
func test_report_frame_waits_out_the_bots_budget_when_no_meditation_is_observed() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._meditate_floor = 0

	assert_int(driver._report_frame()).is_equal(PLAY_DRIVER_SCRIPT._MEDITATE_MAX_WAIT_FRAMES)
	assert_int(PLAY_DRIVER_SCRIPT._MEDITATE_MAX_WAIT_FRAMES).is_equal(FullRunBot.DEFAULT_FRAMES)


## #337: once the meditation is observed the capture follows it with the same tail
## a death resolution gets, and the meditate branch outranks the death one: the
## death's own resolution lands long before the bot reaches the checkpoint.
func test_report_frame_follows_the_observed_meditation_and_outranks_the_death_branch() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._meditate_floor = 0
	driver._death_frame = 5
	driver._death_resolved_at_frame = 40

	assert_int(driver._report_frame()).is_equal(PLAY_DRIVER_SCRIPT._MEDITATE_MAX_WAIT_FRAMES)

	driver._meditated_at_frame = 900

	assert_int(driver._report_frame()).is_equal(900 + PLAY_DRIVER_SCRIPT._DEATH_TAIL_MARGIN_FRAMES)


## #337: only the floor the capture named latches it, and only once.
func test_the_meditation_latch_takes_only_the_named_floor_once() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	driver._meditate_floor = 1
	driver._frame = 10

	driver._on_meditate_submitted({"actor": "player:1", "floor": 0})

	assert_int(driver._meditated_at_frame).is_equal(-1)

	driver._on_meditate_submitted({"actor": "player:1", "floor": 1})
	driver._frame = 99
	driver._on_meditate_submitted({"actor": "player:1", "floor": 1})

	assert_int(driver._meditated_at_frame).is_equal(10)


## #337 regression: with the flag unset the death, kill and fixed-frame results are
## exactly what they were.
func test_report_frame_is_unchanged_when_no_meditation_is_awaited() -> void:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())

	assert_int(driver._report_frame()).is_equal(PLAY_DRIVER_SCRIPT._REPORT_FRAME)

	driver._kill_enemy_frame = 50

	assert_int(driver._report_frame()).is_equal(50 + PLAY_DRIVER_SCRIPT._KILL_TAIL_FRAMES)

	driver._death_frame = 5

	assert_int(driver._report_frame()).is_equal(
		(
			5
			+ PLAY_DRIVER_SCRIPT._DOWNED_OPTION_SCHEDULE_SPAN_FRAMES
			+ PLAY_DRIVER_SCRIPT._DEATH_RESOLUTION_MAX_WAIT_FRAMES
		)
	)

	driver._death_resolved_at_frame = 40

	assert_int(driver._report_frame()).is_equal(40 + PLAY_DRIVER_SCRIPT._DEATH_TAIL_MARGIN_FRAMES)


## #337: a mis-flagged capture must not sit out the bot's whole 18000-frame budget
## waiting on a bot that is not there, so only a full-run bot's launch keeps the
## flag. Every other bot name, and none, drops it.
func test_the_meditate_flag_is_kept_only_for_a_bot_that_walks_to_the_checkpoint() -> void:
	for kept_name: String in [GameBootstrap.FULL_RUN_BOT, GameBootstrap.STRONGARM_BOT]:
		assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_for_bot(2, kept_name)).is_equal(2)

	for dropped_name: String in ["", GameBootstrap.DODGE_BOT, "nonsense"]:
		assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_for_bot(2, dropped_name)).is_equal(-1)

	assert_int(PLAY_DRIVER_SCRIPT.meditate_floor_for_bot(-1, GameBootstrap.FULL_RUN_BOT)).is_equal(
		-1
	)


## `--taunt-hold-frame=N` presses the skip key on frame N and lets go
## `TAUNT_HOLD_FRAMES` later (#1170), well inside the hold so the ring part-fills.
func test_taunt_hold_frame_parses_and_does_not_shadow_taunt_frame() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.taunt_hold_frame_from_argument("--taunt-hold-frame=40")).is_equal(
		40
	)
	for other in ["--taunt-frame=40", "--death-frame=40", ""]:
		assert_int(PLAY_DRIVER_SCRIPT.taunt_hold_frame_from_argument(other)).is_equal(-1)
	assert_int(PLAY_DRIVER_SCRIPT.taunt_frame_from_argument("--taunt-hold-frame=40")).is_equal(-1)


func test_taunt_hold_event_presses_then_releases_the_skip_key() -> void:
	var frames: int = PLAY_DRIVER_SCRIPT.TAUNT_HOLD_FRAMES
	for frame in [39, 41, 51]:
		assert_object(PLAY_DRIVER_SCRIPT.taunt_hold_event_for(frame, 40)).is_null()
	assert_object(PLAY_DRIVER_SCRIPT.taunt_hold_event_for(40, -1)).is_null()
	var press: InputEventKey = PLAY_DRIVER_SCRIPT.taunt_hold_event_for(40, 40)
	var release: InputEventKey = PLAY_DRIVER_SCRIPT.taunt_hold_event_for(40 + frames, 40)

	assert_bool(press.pressed and not press.is_echo()).is_true()
	assert_bool(press.is_action(CutsceneControls.ACTION)).is_true()
	assert_bool(release.pressed).is_false()
	var seconds: float = float(frames) / 30.0
	assert_bool(seconds < CutsceneControls.SKIP_HOLD_S and seconds >= 0.25).is_true()
