extends GdUnitTestSuite

## The false bottom (D-BOTTOM, RFC 0008 B3): floor ten's boss falls, and every
## live body is asked once whether it goes back up or goes on. The stairs down
## on floor ten stay shut to a body until it has answered "go on"; "go back" is
## final and never descends. The answer is the authority's (D-AUTH): a remote
## body's screen asks over one RPC and closes on the replicated state change,
## and a lost answer re-arms after a stated number of physics ticks rather than
## on a wall clock (D-SIM).
##
## Offline (no `--oracle`) the descent ends at ten: the ask shows each body one
## card (`BottomScreen.OFFLINE_CARD_TEXT`), then a screen offering only "go back",
## and floor ten's stairs never open. The arena here is offline unless a case
## calls `_go_online`, which points the loader at an address nothing answers so
## the ask records `offline: false`; `_serve_pending_floor` then stands in for the
## oracle's reply where a case descends. Every floor is the generator's or a
## bundled document, and no test reaches a model (D-LLM).

const ACTOR := "player:bottom"
const OTHER := "player:late"
const WORLD := "world-1"
const SEED := 20261004
const LOCAL_SEED := 1
const TICK := 1.0 / 60.0
## A local port nothing listens on (`test_floor_loader.gd`'s trick). The loader
## is online, so an ask records `offline: false`, but no floor ever comes back.
const UNREACHABLE_ORACLE := "http://127.0.0.1:1"

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.floor_loader.configure("", WORLD, "", LOCAL_SEED)
	_player = _stand_on_bottom_floor(ACTOR)


## The bottom screen rebuilds its children in place and hands the old ones to
## `queue_free`, which runs only on an idle frame — `test_taunt_card.gd`'s reason.
func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	_client_body = null
	_guest = null
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_a_floor_ten_boss_clear_asks_each_live_body_exactly_once() -> void:
	var other := _add_player(OTHER, 2)

	_clear_floor()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)
	assert_str(_arena.run_bottom.state_for(other)).is_equal(RunBottom.ASKED)
	var entry: Dictionary = _arena.run_state.bottom_answers[ACTOR]
	assert_int(int(entry["floor"])).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_BACK)).is_true()

	# A second clear of the same floor — a refill walked back into — re-asks
	# nobody: the answered body keeps its answer, the asked one stays asked.
	_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, _arena.floor_state.floor_doc)

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)
	assert_str(_arena.run_bottom.state_for(other)).is_equal(RunBottom.ASKED)
	assert_int(_arena.run_state.bottom_answers.size()).is_equal(2)


## The arena's own once-per-floor reward returns early on a re-clear; the ask is
## placed before that return, and its own once-per-body rule is what keeps the
## second clear from asking anybody.
func test_a_refilled_floor_ten_re_clears_with_no_second_reward_and_no_second_ask() -> void:
	_go_online(_arena)
	_clear_floor()
	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON)).is_true()
	var points := _arena.run_state.upgrade_points
	var embers := _arena.run_state.embers

	_arena._floor_cleared = false
	_arena.evaluate_floor_clear()

	assert_int(_arena.run_state.upgrade_points).is_equal(points)
	assert_int(_arena.run_state.embers).is_equal(embers)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)


## Floor twenty is past the offline cap, so it is built straight from the
## generator and the descent off it is served as the oracle's.
func test_a_floor_twenty_boss_clear_asks_nobody_and_its_stairs_open() -> void:
	FloorFixtures.record_roster_dead(_arena, 20)
	_arena.build_floor(LocalFloorGenerator.build(WORLD, 20, LOCAL_SEED))
	assert_int(_arena.floor_index).is_equal(20)
	assert_bool(_arena.floor_state.floor_doc.has("boss")).is_true()
	_go_online(_arena)

	_clear_floor()

	assert_dict(_arena.run_state.bottom_answers).is_empty()
	assert_bool(_stairs().touch(_player)).is_true()
	assert_bool(_serve_pending_floor()).is_true()
	assert_int(_arena.floor_index).is_equal(21)


func test_floor_tens_stairs_refuse_an_asked_body_and_a_body_that_went_back() -> void:
	_clear_floor()

	assert_bool(_stairs().touch(_player)).is_false()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)

	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_BACK)).is_true()

	assert_bool(_stairs().touch(_player)).is_false()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	(
		assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON))
		. override_failure_message("go back is final: a second answer was taken")
		. is_false()
	)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)


## Online, going on is the oracle's floor eleven, and the ask shows no card.
func test_a_body_that_went_on_descends_and_floor_eleven_loads_online() -> void:
	_go_online(_arena)
	_clear_floor()
	_player.screens.bottom_screen().reconcile()
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON)).is_true()

	assert_bool(_stairs().touch(_player)).is_true()
	assert_bool(_serve_pending_floor()).is_true()

	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR + 1)
	assert_bool(_arena.is_floor_loaded()).is_true()
	assert_str(_arena.last_floor_error()).is_empty()


## Offline the mirror ends at ten (`FloorLoader.LOCAL_GENERATED_FLOOR_MAX`):
## floor eleven is an error on screen, and the arena keeps floor ten.
func test_offline_floor_eleven_is_an_error_and_not_a_floor() -> void:
	_arena.floor_loader.load_floor(RunBottom.BOTTOM_FLOOR + 1)

	assert_str(_arena.last_floor_error()).is_not_empty()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)


## The ask records the authority's offline flag in the entry, and offline the
## only answer is "go back": "go on" is refused while the body is still asked.
func test_an_offline_ask_records_the_flag_and_offers_only_go_back() -> void:
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal(
		[RunBottom.GO_BACK, RunBottom.GO_ON]
	)

	_ask()

	var entry: Dictionary = _arena.run_state.bottom_answers[ACTOR]
	assert_bool(bool(entry.get(RunBottom.OFFLINE_KEY, false))).is_true()
	assert_bool(_arena.run_bottom.is_offline_for(_player)).is_true()
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal([RunBottom.GO_BACK])
	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON)).is_false()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)


## Defence in depth: an entry that says "on" offline still never opens the
## stairs, however it came to be written.
func test_an_offline_entry_marked_on_still_keeps_the_stairs_shut() -> void:
	_arena.run_state.bottom_answers[ACTOR] = {
		"state": RunBottom.ON, "floor": RunBottom.BOTTOM_FLOOR, RunBottom.OFFLINE_KEY: true
	}
	_clear_floor()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)
	assert_bool(_arena.run_bottom.gate_stairs(_player)).is_false()
	assert_bool(_stairs().touch(_player)).is_false()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)


## R4: a hand-written or older entry with no `offline` key reads as online.
func test_an_entry_with_no_offline_key_reads_as_online() -> void:
	_arena.run_state.bottom_answers[ACTOR] = {
		"state": RunBottom.ASKED, "floor": RunBottom.BOTTOM_FLOOR
	}

	assert_bool(_arena.run_bottom.is_offline_for(_player)).is_false()
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal(
		[RunBottom.GO_BACK, RunBottom.GO_ON]
	)


## R4: the offline decision is the entry's alone, never the local loader's.
## With no entry the loader may be offline and the body still reads online.
func test_with_no_entry_is_offline_for_is_false_whatever_the_loader_says() -> void:
	assert_bool(_arena.floor_loader.is_offline()).is_true()

	assert_bool(_arena.run_bottom.is_offline_for(_player)).is_false()
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal(
		[RunBottom.GO_BACK, RunBottom.GO_ON]
	)


## A body that arrives after the clear has never been asked; its first touch of
## the stairs asks it, and does not let it through.
func test_a_late_joiner_is_asked_on_its_first_touch_of_the_stairs() -> void:
	_go_online(_arena)
	_clear_floor()
	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON)).is_true()
	var late := _add_player(OTHER, 2)
	assert_str(_arena.run_bottom.state_for(late)).is_empty()

	assert_bool(_stairs().touch(late)).is_false()

	assert_str(_arena.run_bottom.state_for(late)).is_equal(RunBottom.ASKED)
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_bool(_stairs().touch(_player)).is_true()


func test_a_dead_or_game_over_body_has_no_available_answer_and_is_never_asked() -> void:
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal(
		[RunBottom.GO_BACK, RunBottom.GO_ON]
	)
	_player.is_dead = true
	assert_array(_arena.run_bottom.available_answers(_player)).is_empty()

	_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, _arena.floor_state.floor_doc)

	assert_str(_arena.run_bottom.state_for(_player)).is_empty()
	_player.is_dead = false
	_player.is_game_over = true
	assert_array(_arena.run_bottom.available_answers(_player)).is_empty()
	_player.is_game_over = false
	_arena.run_state.end_run()
	assert_array(_arena.run_bottom.available_answers(_player)).is_empty()


## After an ask the answers follow the flag that ask recorded: the offline body
## has only "go back", and a body asked once the loader is online has both.
func test_after_an_ask_the_answers_are_go_back_offline_and_both_online() -> void:
	_ask()
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal([RunBottom.GO_BACK])

	_go_online(_arena)
	var late := _add_player(OTHER, 2)
	assert_bool(_arena.run_bottom.gate_stairs(late)).is_false()

	assert_str(_arena.run_bottom.state_for(late)).is_equal(RunBottom.ASKED)
	assert_array(_arena.run_bottom.available_answers(late)).is_equal(
		[RunBottom.GO_BACK, RunBottom.GO_ON]
	)
	assert_array(_arena.run_bottom.available_answers(_player)).is_equal([RunBottom.GO_BACK])


## An asked body that dies before it answers cannot answer; the authority
## refuses the late press rather than recording it for a corpse.
func test_an_answer_from_a_body_with_no_available_answer_is_refused() -> void:
	_ask()
	_player.is_dead = true

	assert_bool(_arena.run_bottom.answer(_player, RunBottom.GO_ON)).is_false()
	assert_bool(_arena.run_bottom.answer(_player, "go_sideways")).is_false()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)


## A joining peer reads the question from the run snapshot the authority sends,
## the same path every other per-body run dictionary rides.
func test_the_asked_state_round_trips_through_the_run_snapshot() -> void:
	_ask()
	var copy: RunState = auto_free(RunState.new())

	copy.apply_snapshot(_arena.run_state.snapshot())

	assert_dict(copy.bottom_answers).is_equal(_arena.run_state.bottom_answers)
	assert_str(String((copy.bottom_answers[ACTOR] as Dictionary)["state"])).is_equal(
		RunBottom.ASKED
	)
	(
		assert_bool(
			bool((copy.bottom_answers[ACTOR] as Dictionary).get(RunBottom.OFFLINE_KEY, false))
		)
		. is_true()
	)
	copy.start_run(SEED)
	assert_dict(copy.bottom_answers).is_empty()


func test_the_screen_opens_on_asked_and_closes_on_an_answer() -> void:
	var screen := _player.screens.bottom_screen()
	assert_object(screen).is_not_null()
	if screen == null:
		return
	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	_go_online(_arena)

	_ask()
	screen.reconcile()

	assert_bool(screen.is_open()).is_true()
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_player.screens.is_bottom_screen_open()).is_true()
	assert_bool(_player.is_other_modal_open()).is_true()
	assert_str(screen.button_for(RunBottom.GO_BACK).text).contains("ten refilled floors")
	assert_object(screen.button_for(RunBottom.GO_ON)).is_not_null()
	assert_str(_label_text(screen, "Title")).is_equal(BottomScreen.TITLE)
	assert_str(_label_text(screen, "Hint")).is_equal(BottomScreen.HINT_TEXT)
	assert_object(screen.get_node_or_null("Panel/Note")).is_null()
	assert_bool(screen.choose(RunBottom.GO_BACK)).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)


func test_the_screen_answers_its_number_keys_and_marks_the_press_handled() -> void:
	_go_online(_arena)
	_ask()
	var screen := _player.screens.bottom_screen()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()

	TestSupport.press(self, KEY_2)

	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)
	TestSupport.release(self, KEY_2)


func test_the_screen_waits_behind_a_level_up_and_opens_once_it_closes() -> void:
	var level_up := TestSupport.open_level_up(_arena, _player)
	assert_bool(level_up != null and level_up.is_open()).is_true()
	_go_online(_arena)
	_ask()
	var screen := _player.screens.bottom_screen()

	screen.reconcile()
	assert_bool(screen.is_open()).is_false()

	level_up.close()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()


func test_the_screen_never_opens_with_no_available_answer() -> void:
	_go_online(_arena)
	_ask()
	var screen := _player.screens.bottom_screen()
	_player.is_dead = true

	screen.reconcile()
	assert_bool(screen.is_open()).is_false()

	_player.is_dead = false
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()
	_player.is_game_over = true
	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	_player.is_game_over = false


func test_the_open_screen_freezes_movement_input() -> void:
	_go_online(_arena)
	_ask()
	_player.screens.bottom_screen().reconcile()
	_player.movement_component.input_direction = Vector2.RIGHT

	_player._physics_process(TICK)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_vector(_player.velocity).is_equal(Vector2.ZERO)


## D-TAUNT: the card never opens over another modal, and this is one.
func test_the_taunt_card_holds_while_the_bottom_screen_is_open() -> void:
	_go_online(_arena)
	_ask()
	var screen := _player.screens.bottom_screen()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, "Ossery", "Down here.")).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()

	assert_bool(screen.choose(RunBottom.GO_ON)).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_true()
	_player._taunt_card().skip()


## The authority answers its own scripted bodies itself, so no screen is ever
## left open for a harness with nobody at the keys. Online that answer is "go on".
func test_auto_answer_takes_go_on_for_a_body_this_process_owns() -> void:
	_arena.run_bottom.auto_answer = true
	_go_online(_arena)

	_clear_floor()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ON)
	_player.screens.bottom_screen().reconcile()
	assert_bool(_player.screens.is_bottom_screen_open()).is_false()
	assert_bool(_stairs().touch(_player)).is_true()
	assert_bool(_serve_pending_floor()).is_true()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR + 1)


## Offline the scripted answer is "go back": no card, no screen, and the stairs
## stay shut.
func test_offline_auto_answer_takes_go_back_and_never_opens_the_screen() -> void:
	_arena.run_bottom.auto_answer = true

	_clear_floor()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)
	_player.screens.bottom_screen().reconcile()
	assert_bool(_player.screens.is_bottom_screen_open()).is_false()
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_stairs().touch(_player)).is_false()
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)


## Offline the ask shows the card first, alone: the screen waits behind it. One
## Enter on its first frame ends it, and the press is spent on the card; a stray
## key leaves it up (#1170).
func test_an_offline_ask_shows_the_card_first_and_one_enter_dismisses_it() -> void:
	var screen := _player.screens.bottom_screen()
	_ask()

	screen.reconcile()

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_array(_player._taunt_card().cards).is_equal([BottomScreen.OFFLINE_CARD_TEXT])
	assert_bool(screen.is_open()).is_false()

	TestSupport.press(self, KEY_SPACE)

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.release(self, KEY_SPACE)

	TestSupport.press(self, KEY_ENTER)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.assert_input_flag_clear(self)
	assert_bool(get_viewport().is_input_handled()).is_false()
	TestSupport.release(self, KEY_ENTER)


## After the card, the offline screen: one "go back" row, no "go on", and its own
## title, note and hint.
func test_after_the_card_the_offline_screen_offers_only_go_back() -> void:
	var screen := _show_and_skip_the_card()

	screen.reconcile()

	assert_bool(screen.is_open()).is_true()
	assert_object(screen.button_for(RunBottom.GO_ON)).is_null()
	assert_object(screen.button_for(RunBottom.GO_BACK)).is_not_null()
	assert_str(screen.button_for(RunBottom.GO_BACK).text).contains(BottomScreen.GO_BACK_TEXT)
	assert_str(_label_text(screen, "Title")).is_equal(BottomScreen.OFFLINE_TITLE)
	assert_str(_label_text(screen, "Note")).is_equal(BottomScreen.OFFLINE_NOTE)
	assert_str(_label_text(screen, "Hint")).is_equal(BottomScreen.OFFLINE_HINT)
	assert_bool(_player._is_taunt_card_open()).is_false()


## Key 2 is inert offline and is not marked handled; key 1 answers and closes.
func test_the_offline_screen_ignores_key_two_and_answers_key_one() -> void:
	var screen := _show_and_skip_the_card()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()

	TestSupport.press(self, KEY_2)

	assert_bool(get_viewport().is_input_handled()).is_false()
	assert_bool(screen.is_open()).is_true()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)
	TestSupport.release(self, KEY_2)

	TestSupport.press(self, KEY_1)

	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.BACK)
	TestSupport.release(self, KEY_1)
	TestSupport.assert_input_flag_clear(self)


## A launch that suppresses the taunt card (scripted, `--skip-intro`, a bot)
## suppresses this one too: the offline screen opens directly.
func test_a_suppressed_card_opens_the_offline_screen_directly() -> void:
	_arena.run_taunt.card_suppressed = true
	var screen := _player.screens.bottom_screen()
	_ask()

	screen.reconcile()

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(screen.is_open()).is_true()
	assert_object(screen.button_for(RunBottom.GO_ON)).is_null()


## Each body is shown its own card, on its own process, once: the host's and the
## joined client's. A refilled floor ten's re-clear asks nobody, so neither is
## shown a second one.
func test_each_body_is_shown_its_own_card_and_a_re_clear_shows_none() -> void:
	if not await _open_net():
		return
	var host: PlayerActor = auto_free(TestSupport.make_player("player:host"))
	_net.server_arena.actors.add_child(host, true)
	_net.server_arena._floor_loaded = true
	var server_bottom := _net.server_arena.run_bottom
	server_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	var host_screen := host.screens.bottom_screen()
	host_screen.reconcile()
	await _net.pump_until(func() -> bool: return _client_body._is_taunt_card_open())

	assert_bool(host._is_taunt_card_open()).is_true()
	assert_array(host._taunt_card().cards).is_equal([BottomScreen.OFFLINE_CARD_TEXT])
	assert_bool(_client_body._is_taunt_card_open()).is_true()
	assert_array(_client_body._taunt_card().cards).is_equal([BottomScreen.OFFLINE_CARD_TEXT])
	host._taunt_card().skip()
	_client_body._taunt_card().skip()

	server_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	host_screen.reconcile()
	var client_screen := _client_body.screens.bottom_screen()
	await _net.pump_until(func() -> bool: return client_screen.is_open())

	assert_bool(host._is_taunt_card_open()).is_false()
	assert_bool(host_screen.is_open()).is_true()
	assert_bool(_client_body._is_taunt_card_open()).is_false()
	assert_bool(client_screen.is_open()).is_true()


## R3: the card is once per ask. A body that saw it, then died and came back
## still asked, is shown the screen with no second card.
func test_a_body_that_saw_the_card_then_died_and_came_back_asked_is_not_shown_it_again() -> void:
	var screen := _show_and_skip_the_card()
	_player.is_dead = true
	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	_player.is_dead = false

	screen.reconcile()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(screen.is_open()).is_true()


## A rebirth erases the entry (`GameOverFlow`), and its next ask is a new one:
## the card shows once more.
func test_a_fresh_ask_after_the_entry_is_erased_shows_the_card_again() -> void:
	var screen := _show_and_skip_the_card()
	screen.reconcile()
	assert_bool(screen.choose(RunBottom.GO_BACK)).is_true()
	_arena.run_state.bottom_answers.erase(ACTOR)
	screen.reconcile()

	_ask()
	screen.reconcile()

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(screen.is_open()).is_false()


## The same, with the screen still open when the entry goes: the reset runs
## before the open screen's own early return, so the next ask's card still shows.
func test_an_entry_erased_while_the_screen_is_open_shows_the_card_on_the_next_ask() -> void:
	var screen := _show_and_skip_the_card()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()
	_arena.run_state.bottom_answers.erase(ACTOR)

	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	_ask()
	screen.reconcile()

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(screen.is_open()).is_false()


## The launch sets the switch `GameBootstrap.bottom_auto_answers` names. Freed in
## the frame it booted, so the bot a `--bot` launch starts never ticks.
func test_a_booted_launch_sets_auto_answer_from_its_arguments() -> void:
	var cases := [
		[PackedStringArray(["--skip-intro"]), true],
		[PackedStringArray(["--bot=dodge"]), false],
		[PackedStringArray([]), false],
	]
	for entry: Array in cases:
		var net := NetLoopback.new(get_tree())
		var bootstrap := TestSupport.boot_game(self, net.server_root, 0, entry[0])
		(
			assert_bool(bootstrap.arena.run_bottom.auto_answer)
			. override_failure_message("booted with %s" % str(entry[0]))
			. is_equal(bool(entry[1]))
		)
		# Freed before the loopback, for `test_game_bootstrap_listen.gd`'s reason:
		# the booted game spawned a replicated body.
		bootstrap.free()
		net.teardown()


func test_a_remote_answer_is_taken_and_closes_the_owners_screen() -> void:
	if not await _open_net():
		return
	var server_bottom := _net.server_arena.run_bottom
	_go_online(_net.server_arena)
	server_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	assert_str(server_bottom.state_for(_guest)).is_equal(RunBottom.ASKED)
	var screen := _client_body.screens.bottom_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())
	assert_bool(screen.is_open()).is_true()

	assert_bool(screen.choose(RunBottom.GO_BACK)).is_true()
	await _net.pump_until(func() -> bool: return not screen.is_open())

	assert_str(server_bottom.state_for(_guest)).is_equal(RunBottom.BACK)
	assert_bool(screen.is_open()).is_false()


## The sender must own the body it answers for; one body's owner cannot answer
## another's question.
func test_a_remote_answer_for_a_body_the_sender_does_not_own_is_refused() -> void:
	if not await _open_net():
		return
	var host: PlayerActor = auto_free(TestSupport.make_player("player:host"))
	_net.server_arena.actors.add_child(host, true)
	var server_bottom := _net.server_arena.run_bottom
	_go_online(_net.server_arena)
	server_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	assert_str(server_bottom.state_for(host)).is_equal(RunBottom.ASKED)

	var client_bottom := _net.client_arena.run_bottom
	client_bottom._request_bottom_answer.rpc_id(1, host.actor_id, RunBottom.GO_ON)
	# Reliable RPCs share one ordered channel: once the guest's own answer has
	# landed, the forged one before it has too.
	client_bottom._request_bottom_answer.rpc_id(1, _guest.actor_id, RunBottom.GO_ON)
	await _net.pump_until(func() -> bool: return server_bottom.state_for(_guest) == RunBottom.ON)

	assert_str(server_bottom.state_for(_guest)).is_equal(RunBottom.ON)
	assert_str(server_bottom.state_for(host)).is_equal(RunBottom.ASKED)


## R6 (D-AUTH's stated maximum wait per leg): a remote press sends one answer and
## disables the buttons; with no reply the latch re-arms after
## `ANSWER_REPLY_TICKS` physics ticks — a count, never a wall clock (D-SIM) — and
## nothing is re-sent until the player presses again.
func test_a_lost_remote_answer_re_arms_after_the_stated_tick_bound() -> void:
	if not await _open_net():
		return
	var server_bottom := _net.server_arena.run_bottom
	_go_online(_net.server_arena)
	server_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	var screen := _client_body.screens.bottom_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())
	assert_bool(screen.is_open()).is_true()
	var sent: Array = []
	screen._send_answer = func(actor_id: String, choice: String) -> void:
		sent.append([actor_id, choice])

	assert_bool(screen.choose(RunBottom.GO_BACK)).is_true()
	assert_array(sent).is_equal([[_client_body.actor_id, RunBottom.GO_BACK]])
	assert_bool(screen.button_for(RunBottom.GO_BACK).disabled).is_true()
	assert_bool(screen.choose(RunBottom.GO_BACK)).is_false()
	assert_int(sent.size()).is_equal(1)

	for _tick: int in BottomScreen.ANSWER_REPLY_TICKS - 1:
		screen._physics_process(TICK)
	assert_bool(screen.button_for(RunBottom.GO_BACK).disabled).is_true()
	assert_int(sent.size()).is_equal(1)

	screen._physics_process(TICK)
	assert_bool(screen.button_for(RunBottom.GO_BACK).disabled).is_false()
	assert_bool(screen.is_open()).is_true()
	assert_str(screen.status_text()).is_equal(BottomScreen.NO_REPLY_TEXT)
	assert_int(sent.size()).is_equal(1)

	assert_bool(screen.choose(RunBottom.GO_BACK)).is_true()
	assert_int(sent.size()).is_equal(2)
	for _tick: int in 10:
		screen._physics_process(TICK)
	assert_int(screen._ticks_waiting).is_greater(0)

	# The replicated change before the bound: the screen closes, the latch clears.
	assert_bool(server_bottom.answer(_guest, RunBottom.GO_BACK)).is_true()
	await _net.pump_until(func() -> bool: return not screen.is_open())
	assert_bool(screen.is_open()).is_false()
	assert_bool(screen._answer_in_flight).is_false()
	assert_int(screen._ticks_waiting).is_equal(0)


## R4 (D-JOIN): a client's screen follows the authority's replicated flag, never
## its own launch flags. A client whose own loader is online, under an offline
## server, is shown the card and then only "go back".
func test_a_client_online_itself_follows_an_offline_servers_flag() -> void:
	if not await _open_net():
		return
	_go_online(_net.client_arena)
	_net.server_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	var screen := _client_body.screens.bottom_screen()

	await _net.pump_until(func() -> bool: return _client_body._is_taunt_card_open())
	assert_bool(_client_body._is_taunt_card_open()).is_true()
	assert_bool(screen.is_open()).is_false()
	_client_body._taunt_card().skip()
	await _net.pump_until(func() -> bool: return screen.is_open())

	assert_bool(screen.is_open()).is_true()
	assert_object(screen.button_for(RunBottom.GO_ON)).is_null()
	assert_object(screen.button_for(RunBottom.GO_BACK)).is_not_null()


## The reverse: a client offline itself, under an online server, is shown no
## card and both answers.
func test_a_client_offline_itself_follows_an_online_servers_flag() -> void:
	if not await _open_net():
		return
	assert_bool(_net.client_arena.floor_loader.is_offline()).is_true()
	_go_online(_net.server_arena)
	_net.server_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	var screen := _client_body.screens.bottom_screen()

	await _net.pump_until(func() -> bool: return screen.is_open())

	assert_bool(screen.is_open()).is_true()
	assert_bool(_client_body._is_taunt_card_open()).is_false()
	assert_object(screen.button_for(RunBottom.GO_ON)).is_not_null()
	assert_object(screen.button_for(RunBottom.GO_BACK)).is_not_null()


## The ask is the authority's alone (D-AUTH): a client's own `RunBottom` never
## writes an entry, even with its run state active and its body able to answer.
func test_a_client_arena_never_asks() -> void:
	if not await _open_net():
		return
	var client_run := _net.client_arena.run_state
	client_run.start_run(SEED)

	assert_bool(_net.client_arena.run_bottom._ask(_client_body, RunBottom.BOTTOM_FLOOR)).is_false()
	assert_bool(client_run.bottom_answers.has(_client_body.actor_id)).is_false()


## Puts `arena`'s loader online at `UNREACHABLE_ORACLE`, keeping the suite's world
## and seed so `FloorFixtures.record_roster_dead` still reaches the generator. Call
## it after the floor under test is built: the ask records the flag when it asks,
## and it asks every body present at the first clear. While online, every
## `Arena.build_floor` fires `FloorLoader.notify_entered`'s real POST at the
## unreachable address, which fails later with a harmless `push_warning`.
func _go_online(arena: Arena) -> void:
	arena.floor_loader.configure(UNREACHABLE_ORACLE, WORLD, "", LOCAL_SEED)


## Plays the oracle for the floor the online loader is waiting on: the
## generator's floor, emitted as the oracle's reply would be. False if nothing
## is pending. Resets the loader's private `_pending_floor` so the real request's
## later failure is a no-op (`_retry_or_fail` ignores a floor below zero). The
## emit builds the floor, which fires `notify_entered`'s POST (see `_go_online`).
func _serve_pending_floor() -> bool:
	var loader := _arena.floor_loader
	var floor := loader._pending_floor
	if floor < 0:
		return false
	loader._pending_floor = -1
	loader.floor_loaded.emit(LocalFloorGenerator.build(WORLD, floor, LOCAL_SEED))
	return true


## Offline: asks `_player`, shows its card and skips it, so the next reconcile
## opens the screen. Returns the screen.
func _show_and_skip_the_card() -> BottomScreen:
	var screen := _player.screens.bottom_screen()
	_ask()
	screen.reconcile()
	assert_bool(_player._is_taunt_card_open()).is_true()
	_player._taunt_card().skip()
	return screen


func _label_text(screen: BottomScreen, label_name: String) -> String:
	var label := screen.get_node_or_null("Panel/%s" % label_name) as Label
	assert_object(label).override_failure_message("no %s label" % label_name).is_not_null()
	return label.text if label != null else ""


func _stand_on_bottom_floor(actor_id: String) -> PlayerActor:
	FloorFixtures.record_roster_dead(_arena, RunBottom.BOTTOM_FLOOR)
	_arena.floor_loader.load_floor(RunBottom.BOTTOM_FLOOR)
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_bool(_arena.floor_state.floor_doc.has("boss")).is_true()
	return _add_player(actor_id, 1)


func _add_player(actor_id: String, peer_id: int) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	player.owner_peer_id = peer_id
	_arena.actors.add_child(player, true)
	player.global_position = _arena.floor_state.entry_room_center()
	return player


## The ask alone, without the clear's XP and level-up that the arena's own path
## pays out alongside it.
func _ask() -> void:
	_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, _arena.floor_state.floor_doc)
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.ASKED)


func _clear_floor() -> void:
	assert_bool(_arena.evaluate_floor_clear()).is_true()


func _stairs() -> Stairs:
	return _arena.floor_state.floor_root.get_node_or_null("Stairs") as Stairs


## A server and one joined client, the client's body spawned on both and the
## client's floor marked loaded — the screen waits out a floor still loading.
func _open_net() -> bool:
	_net = NetLoopback.new(get_tree())
	_client_body = await _net.spawn_client_owned_player() as PlayerActor
	assert_object(_client_body).override_failure_message("the client never spawned").is_not_null()
	if _client_body == null:
		return false
	_guest = _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(_guest).is_not_null()
	_net.client_arena._floor_loaded = true
	_net.server_arena.run_state.start_run(SEED)
	return _guest != null
