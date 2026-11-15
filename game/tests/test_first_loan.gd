extends GdUnitTestSuite

## The opening: two silent-film cards, then the First Loan, then the run. The
## body is frozen across the whole of it, the loan is applied as one decision,
## and a launch with nobody to answer the question is never asked it.

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	# Armed before the body exists, the way a real launch does it: `start_run`
	# runs in `GameBootstrap._ready()` and the player is spawned after it.
	_arena.run_state.start_run(20260913, true)
	_player = auto_free(TestSupport.make_player("player:loan"))
	_arena.actors.add_child(_player, true)
	# `FloorSpawner.spawn_player` arms the body in the call that spawns it, and the
	# body's first physics tick attaches the opening layer.
	_arena.run_state._arm_origin_for(_player)
	_player.local_surfaces.ensure_origin_flow()


## Both surfaces rebuild their panel in place and hand the old one to
## `queue_free`, which only runs on an idle frame. A suite that never yields
## would count every discarded label as an orphan, so one frame is spent here
## letting the tree finish what the screens asked for.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_the_cards_are_the_two_lines_the_lore_reads() -> void:
	assert_int(IntroSequence.CARDS.size()).is_equal(2)
	assert_str(String(IntroSequence.CARDS[0])).is_equal(
		"There is but one truth.\nDeath is infinite and impermanent."
	)
	assert_str(String(IntroSequence.CARDS[1])).is_equal(
		"We become one to vanquish evil.\nWhat we do from now on is entirely our own."
	)


## The taunt card (D-TAUNT, RFC 0008 B2) reuses this node through `play_one`,
## so what a fresh instance plays must still be the lore's two lines.
func test_a_fresh_sequence_plays_the_two_opening_cards() -> void:
	var intro: IntroSequence = auto_free(IntroSequence.new())

	assert_array(intro.cards).is_equal(IntroSequence.CARDS)


## The iris opens, holds, and shuts, and the ink follows it in and out. Asserted
## through the pure stage function so the curve is checked without a viewport.
func test_a_card_irises_in_holds_and_irises_out() -> void:
	var opening := IntroSequence.stage_for(0.0)
	assert_float(float(opening["iris"])).is_equal_approx(IntroSequence.IRIS_SHUT, 0.001)
	assert_float(float(opening["ink"])).is_equal_approx(0.0, 0.001)

	var held := IntroSequence.stage_for(IntroSequence.IRIS_IN_S + IntroSequence.HOLD_S * 0.5)
	assert_float(float(held["iris"])).is_equal_approx(IntroSequence.IRIS_OPEN, 0.001)
	assert_float(float(held["ink"])).is_equal_approx(1.0, 0.001)

	var shut := IntroSequence.stage_for(IntroSequence.CARD_S)
	assert_float(float(shut["iris"])).is_equal_approx(IntroSequence.IRIS_SHUT, 0.001)
	assert_float(float(shut["ink"])).is_equal_approx(0.0, 0.001)


func test_the_cards_roll_on_their_own_clock() -> void:
	var intro: IntroSequence = auto_free(IntroSequence.new())
	add_child(intro)
	intro.play()

	assert_int(intro.card_index).is_equal(0)
	assert_bool(intro.tick(IntroSequence.CARD_S)).is_true()
	assert_int(intro.card_index).is_equal(1)
	assert_bool(intro.tick(IntroSequence.CARD_S)).is_false()
	assert_bool(intro.is_playing()).is_false()


## Two presses clear the opening: enough control to move past a thesis on a
## ninth run, not so little that one stray key eats it.
func test_a_press_advances_one_card_and_the_last_one_finishes() -> void:
	var intro: IntroSequence = auto_free(IntroSequence.new())
	add_child(intro)
	intro.play()

	assert_bool(intro.advance()).is_true()
	assert_int(intro.card_index).is_equal(1)
	assert_bool(intro.is_playing()).is_true()
	assert_bool(intro.advance()).is_true()
	assert_bool(intro.is_playing()).is_false()
	assert_bool(intro.advance()).is_false()


func test_an_armed_run_opens_the_cards_and_freezes_the_body() -> void:
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()
	var intro := _player._intro_sequence()
	assert_object(intro).is_not_null()
	assert_bool(intro.is_playing()).is_true()
	assert_bool(_player._is_origin_open()).is_true()

	_player.movement_component.input_direction = Vector2.RIGHT
	_player._physics_process(1.0 / 60.0)
	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)


func test_the_cards_hand_off_to_the_loan() -> void:
	var intro := _player._intro_sequence()
	intro.advance()
	intro.advance()

	var screen := _player._origin_screen()
	assert_object(screen).is_not_null()
	assert_bool(screen.is_open()).is_true()
	assert_bool(_player._is_origin_open()).is_true()
	assert_array(screen.choices()).is_equal(OriginCatalog.leanings())


func test_the_loan_is_one_decision_in_two_halves() -> void:
	var screen := _open_loan()
	var leaning: Dictionary = OriginCatalog.leanings()[0]
	var rite: Dictionary = OriginCatalog.rites()[0]

	assert_bool(screen.choose(String(leaning["id"]))).is_true()
	# Half an answer changes nothing: the body is still unlent and the run is
	# still owed a loan.
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()
	assert_array(SkillLedger.skills_for(_player.actor_id)).is_empty()
	assert_array(screen.choices()).is_equal(OriginCatalog.rites())

	assert_bool(screen.choose(String(rite["id"]))).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_false()
	assert_str(_arena.run_state.origin_leaning).is_equal(String(leaning["id"]))
	assert_str(_arena.run_state.origin_rite).is_equal(String(rite["id"]))


func test_the_leaning_spends_an_ordinary_run_upgrade() -> void:
	var screen := _open_loan()
	var leaning: Dictionary = OriginCatalog.leaning_for("leaning:heavy")
	var before := _player.verb_controller.verb_params.strike.power

	screen.choose(String(leaning["id"]))
	screen.choose("skill:loan:borrowed-step")

	assert_int(int(_arena.run_state.upgrade_levels.get(String(leaning["upgrade"]), 0))).is_equal(1)
	assert_float(_player.verb_controller.verb_params.strike.power).is_greater(before)


## The borrowed rite goes through `SkillLedger.apply_grant`, so the one authored
## skill in the game is validated exactly the way an oracle grant is (D-GEN).
func test_the_rite_is_granted_as_a_contract_skill() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	screen.choose("skill:loan:borrowed-step")

	var held: Array = SkillLedger.skills_for(_player.actor_id)
	assert_array(held).has_size(1)
	var granted: Dictionary = held[0]
	assert_str(String(granted["id"])).is_equal("skill:loan:borrowed-step")
	assert_str(String(granted["trigger"])).is_equal("dodge_burst")
	assert_float(float(granted["proficiency"])).is_equal(0.0)
	assert_str(String(granted["provenance"]["taught_by"])).is_not_empty()


func test_an_unknown_half_is_refused_and_leaves_the_run_owed() -> void:
	_open_loan()

	var unknown_leaning := _arena.run_state.choose_origin(
		_player, "leaning:nothing", "skill:loan:nothing"
	)
	var unknown_rite := _arena.run_state.choose_origin(
		_player, "leaning:swift", "skill:loan:nothing"
	)
	assert_bool(unknown_leaning).is_false()
	assert_bool(unknown_rite).is_false()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()
	assert_array(SkillLedger.skills).is_empty()


func test_the_loan_is_taken_once() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	screen.choose("skill:loan:borrowed-step")

	(
		assert_bool(
			_arena.run_state.choose_origin(_player, "leaning:heavy", "skill:loan:debt-collected")
		)
		. is_false()
	)
	assert_array(SkillLedger.skills_for(_player.actor_id)).has_size(1)


func test_going_back_reopens_the_body_question() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	assert_bool(screen.back()).is_true()
	assert_array(screen.choices()).is_equal(OriginCatalog.leanings())
	assert_bool(screen.back()).is_false()


func test_the_taken_loan_reads_on_the_build_panel() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	screen.choose("skill:loan:borrowed-step")

	assert_array(_arena.run_state.build_summary(_player)).contains(
		[OriginCatalog.summary_line("leaning:swift", "skill:loan:borrowed-step")]
	)
	assert_str(OriginCatalog.summary_line("", "")).is_equal("No loan taken")


func test_the_loan_travels_in_the_run_snapshot() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	screen.choose("skill:loan:borrowed-step")
	var snapshot := _arena.run_state.snapshot()

	var mirror: RunState = auto_free(RunState.new())
	mirror.apply_snapshot(snapshot)
	assert_bool(mirror.origin_pending_players.has(_player.actor_id)).is_false()
	assert_str(mirror.origin_leaning).is_equal("leaning:swift")
	assert_str(mirror.origin_rite).is_equal("skill:loan:borrowed-step")


## The pending bit is per body (D-BODY) and has no run-wide twin: the snapshot
## carries the host's own entry the way it carries a joiner's, so a peer reads the
## same answer the authority does. The host body is armed in `before_test`.
func test_the_pending_loan_travels_per_body_in_the_snapshot() -> void:
	var snapshot := _arena.run_state.snapshot()

	# The per-body map is the only key that carries a pending bit; there is no
	# run-wide twin beside it.
	var pending_keys := snapshot.keys().filter(
		func(key: Variant) -> bool: return String(key).begins_with("origin_pend")
	)
	assert_array(pending_keys).is_equal([RunState.ORIGIN_PENDING_PLAYERS_KEY])
	var entries: Dictionary = snapshot[RunState.ORIGIN_PENDING_PLAYERS_KEY]
	assert_bool(bool(entries.get(_player.actor_id, false))).is_true()

	var mirror: RunState = auto_free(RunState.new())
	mirror.apply_snapshot(snapshot)
	assert_bool(mirror._origin_pending_for(_player)).is_true()


## The launch gates decide who is armed at spawn: the local gate for the body this
## peer owns, the joiner gate for every other body.
func test_an_unarmed_local_gate_leaves_the_body_not_pending() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260913, false)
	var player := TestSupport.add_player_to_arena(self, arena, "player:unarmed")

	assert_bool(arena.run_state._arm_origin_for(player)).is_false()
	assert_bool(arena.run_state._origin_pending_for(player)).is_false()


func test_a_remote_body_is_armed_only_when_joiners_are_allowed() -> void:
	var closed: Arena = auto_free(TestSupport.make_arena())
	add_child(closed)
	closed.run_state.start_run(20260913, true, false)
	var shut_out := TestSupport.add_player_to_arena(self, closed, "player:shut-out")
	shut_out.owner_peer_id = multiplayer.get_unique_id() + 1
	assert_bool(closed.run_state._arm_origin_for(shut_out)).is_false()
	assert_bool(closed.run_state._origin_pending_for(shut_out)).is_false()

	var open: Arena = auto_free(TestSupport.make_arena())
	add_child(open)
	open.run_state.start_run(20260913, false, true)
	var joiner := TestSupport.add_player_to_arena(self, open, "player:joiner")
	joiner.owner_peer_id = multiplayer.get_unique_id() + 1
	assert_bool(open.run_state._arm_origin_for(joiner)).is_true()
	assert_bool(open.run_state._origin_pending_for(joiner)).is_true()


## Forgoing one body's loan is that body's alone: a body with nothing owed has
## nothing to give up, and a body that does give it up leaves the others owed.
func test_forgoing_one_loan_leaves_every_other_body_alone() -> void:
	var idle := TestSupport.add_player_to_arena(self, _arena, "player:idle")
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	_arena.run_state.origin_pending_players[other.actor_id] = true

	assert_bool(_arena.run_state._forgo_origin_for(idle)).is_false()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()

	assert_bool(_arena.run_state._forgo_origin_for(_player)).is_true()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_false()
	assert_bool(_arena.run_state._origin_pending_for(other)).is_true()
	assert_bool(_arena.run_state._forgo_origin_for(null)).is_false()


## A run snapshot held for a peer whose body never arrived is unreachable once that
## peer is gone, so the authority's disconnect path drops it with no body to find.
func test_a_disconnect_drops_a_snapshot_held_for_a_body_that_never_arrived() -> void:
	_arena.run_state._pending_player_snapshots[7] = {"x": 1}
	_arena.run_state._pending_player_snapshots[8] = {"x": 2}

	_arena.despawn_player(7)

	assert_bool(_arena.run_state._pending_player_snapshots.has(7)).is_false()
	assert_bool(_arena.run_state._pending_player_snapshots.has(8)).is_true()

	_arena.run_state.start_run(20260913, true)
	assert_bool(_arena.run_state._pending_player_snapshots.is_empty()).is_true()


## Every scripted launch has nobody to answer the question, and an unanswered
## modal would hang each of them rather than stopping at a decision.
func test_only_a_launch_with_somebody_to_ask_is_armed() -> void:
	var interactive := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_bool(GameBootstrap.origin_armed(interactive, false)).is_true()
	assert_bool(GameBootstrap.origin_armed(interactive, true)).is_false()

	var skipped := GameBootstrap.parse_launch_mode(PackedStringArray(["--skip-intro"]))
	assert_bool(bool(skipped["skip_intro"])).is_true()
	assert_bool(GameBootstrap.origin_armed(skipped, false)).is_false()

	var bot := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot=full-run"]))
	assert_bool(GameBootstrap.origin_armed(bot, false)).is_false()

	var server := GameBootstrap.parse_launch_mode(PackedStringArray(["--server"]))
	assert_bool(GameBootstrap.origin_armed(server, false)).is_false()

	# A remote client does not arm a local run. The authority arms its body after
	# it joins and sends the pending bit in the run snapshot.
	var client := GameBootstrap.parse_launch_mode(PackedStringArray(["--connect=127.0.0.1"]))
	assert_bool(GameBootstrap.origin_armed(client, false)).is_false()
	assert_bool(GameBootstrap.origin_joiners_armed(client, false)).is_false()
	var headless := GameBootstrap.parse_launch_mode(PackedStringArray(["--server"]))
	assert_bool(GameBootstrap.origin_joiners_armed(headless, false)).is_true()


func test_an_unarmed_run_never_shows_the_opening() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260913)
	var player: PlayerActor = auto_free(TestSupport.make_player("player:no-loan"))
	arena.actors.add_child(player, true)

	assert_bool(arena.run_state._origin_pending_for(player)).is_false()
	assert_object(player._intro_sequence()).is_null()
	assert_bool(player._is_origin_open()).is_false()


## Nothing may attack a run that has not begun. The body is frozen for the whole
## opening, so a hostile that could reach it would be hitting someone with no
## legal answer -- and on a `--floor=3` launch there are hostiles on the floor
## before the first card has finished.
func test_a_run_that_has_not_begun_is_not_in_the_fight() -> void:
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()
	assert_bool(_player.is_targetable()).is_false()

	var screen := _open_loan()
	screen.choose("leaning:swift")
	screen.choose("skill:loan:borrowed-step")
	assert_bool(_player.is_targetable()).is_true()


## The soft lock this pins: the screen is the last local layer attached, so it
## sees `1`-`9` before the screens behind it do. A digit it did nothing with must not
## be marked handled, or the screens behind it can never be answered.
func test_a_digit_the_screen_refuses_is_left_for_the_screens_behind() -> void:
	var screen := _open_loan()
	var viewport := get_viewport()
	assert_bool(viewport.is_input_handled()).is_false()

	var unused_digit := InputEventKey.new()
	unused_digit.pressed = true
	unused_digit.physical_keycode = KEY_9
	screen._unhandled_input(unused_digit)
	assert_bool(viewport.is_input_handled()).is_false()


## One decision taken once per run must not be spent by one held key.
func test_an_auto_repeat_echo_does_not_spend_the_loan() -> void:
	var screen := _open_loan()
	var press := InputEventKey.new()
	press.pressed = true
	press.physical_keycode = KEY_1
	screen._unhandled_input(press)
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()

	var echo := InputEventKey.new()
	echo.pressed = true
	echo.echo = true
	echo.physical_keycode = KEY_1
	screen._unhandled_input(echo)
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()
	assert_bool(screen.is_open()).is_true()


## What `after_test()` promises the next suite: the two cases above reach
## `_unhandled_input()` directly, so nothing after them clears the flag the
## screen set (#151).
func test_after_test_leaves_the_viewport_flag_clear_for_the_next_suite() -> void:
	var screen := _open_loan()
	var press := InputEventKey.new()
	press.pressed = true
	press.physical_keycode = KEY_1
	screen._unhandled_input(press)
	assert_bool(get_viewport().is_input_handled()).is_true()

	TestSupport.assert_input_flag_clear(self)

	assert_bool(get_viewport().is_input_handled()).is_false()


## A question nobody can answer has to stop being asked. `is_targetable` should
## make this unreachable; if it is ever reached, the run gives the loan up
## rather than staying owed one it must refuse forever.
func test_a_body_that_goes_down_forgoes_the_loan() -> void:
	_open_loan()
	_player.is_dead = true
	_player._physics_process(1.0 / 60.0)

	assert_bool(_arena.run_state._origin_pending_for(_player)).is_false()
	assert_bool(_player._is_origin_open()).is_false()
	assert_str(_arena.run_state.origin_leaning).is_empty()
	assert_array(SkillLedger.skills).is_empty()


## The loan belongs to the run and is answered by the authority (D-AUTH). A body
## on a peer that is not the authority is never shown the question.
func test_a_body_that_is_not_the_authority_is_never_asked() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260913, true)
	arena.set_multiplayer_authority(multiplayer.get_unique_id() + 1)
	var player: PlayerActor = auto_free(TestSupport.make_player("player:remote"))
	arena.actors.add_child(player, true)

	# Not the authority, so the arm is refused; the entry is seeded anyway so the
	# refusal below rests on the authority check and not on the map's absence.
	assert_bool(arena.run_state._arm_origin_for(player)).is_false()
	arena.run_state.origin_pending_players[player.actor_id] = true
	player.local_surfaces.ensure_origin_flow()
	assert_object(player._intro_sequence()).is_null()
	assert_bool(player._is_origin_open()).is_false()


## The two tool mains hand control to `main.tscn`, where they cannot add a launch
## argument -- the static is the only thing keeping a capture or a startup trace
## off an unanswerable modal. Asserted against the source rather than by running
## them: their `_ready` boots the real game with `change_scene_to_file`, so a
## suite that instantiated one would tear down its own scene tree mid-run. A
## shallow guard against the line being deleted is worth more here than no guard.
func test_the_tool_mains_suppress_the_opening() -> void:
	for script_path: String in [
		"res://tools/play/play_main.gd", "res://tools/play/startup_repro_main.gd"
	]:
		var source := FileAccess.get_file_as_string(script_path)
		(
			assert_str(source)
			. override_failure_message("%s no longer suppresses the opening" % script_path)
			. contains("GameBootstrap.suppress_intro = true")
		)


## A body reborn from its origin mid-run (D-LOAN, RFC 0007 B3) is asked for the
## loan again on the screen it already answered once — straight to the question,
## without replaying the opening cards, which belong to the run's first moment.
func test_a_rebirth_reopens_the_loan_without_the_cards() -> void:
	var screen := _open_loan()
	var leaning: Dictionary = OriginCatalog.leanings()[0]
	var rite: Dictionary = OriginCatalog.rites()[0]
	assert_bool(screen.choose(String(leaning["id"]))).is_true()
	assert_bool(screen.choose(String(rite["id"]))).is_true()
	assert_bool(screen.is_open()).is_false()

	assert_bool(_arena.run_state._arm_origin_for_rebirth(_player)).is_true()
	_player.local_surfaces.ensure_origin_flow()

	assert_bool(screen.is_open()).is_true()
	assert_bool(_player._intro_sequence().is_playing()).is_false()
	assert_array(screen.choices()).is_equal(OriginCatalog.leanings())


## The retry runs every physics frame for the local player, so the layer it
## attaches the first time must be the only one it ever attaches (#243). Counted
## by type under every `CanvasLayer` child rather than by name: Godot renames a
## duplicate sibling, so a second layer would not collide on its name.
func test_the_origin_layer_is_attached_only_once() -> void:
	assert_int(_origin_screen_count(_player)).is_equal(1)

	_player.local_surfaces.ensure_origin_flow()
	_player.local_surfaces._attach_origin_flow()

	assert_int(_origin_screen_count(_player)).is_equal(1)


## Once the loan is answered the run is no longer owed one, so the retry that
## reopens the screen on a rebirth must leave a settled screen shut.
func test_the_retry_does_not_reopen_an_answered_loan() -> void:
	var screen := _open_loan()
	assert_bool(screen.choose(String(OriginCatalog.leanings()[0]["id"]))).is_true()
	assert_bool(screen.choose(String(OriginCatalog.rites()[0]["id"]))).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_false()

	_player.local_surfaces.ensure_origin_flow()

	assert_bool(screen.is_open()).is_false()


## While the opening cards play the loan is still owed, but the question must not
## open over them: the reopen waits for the cards to hand off.
func test_the_retry_does_not_open_the_loan_over_the_playing_cards() -> void:
	var screen := _player._origin_screen()
	assert_bool(_player._intro_sequence().is_playing()).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()

	_player.local_surfaces.ensure_origin_flow()

	assert_bool(screen.is_open()).is_false()
	assert_bool(_player._intro_sequence().is_playing()).is_true()


## A body this peer does not hold the controller for is never asked the loan,
## even with its per-body entry pending and this peer the arena's authority.
## `owner_peer_id` is what `is_local_player()` reads once a peer is connected
## (the suite runs with one), and the per-body entry keeps the pending clause
## true for a body owned elsewhere. `PlayerActor._ready` only attaches the
## local stack `if is_local_player()`, so the absence of the layer straight
## after `_ready` proves nothing about the guard; the retry is what has to
## refuse, and it is asserted after it has run.
func test_a_pending_body_that_is_not_local_gets_no_origin_flow() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(20260913, true)
	var player: PlayerActor = auto_free(TestSupport.make_player("player:not-local"))
	player.owner_peer_id = multiplayer.get_unique_id() + 1
	arena.actors.add_child(player, true)
	arena.run_state.origin_pending_players[player.actor_id] = true
	assert_bool(arena.run_state._origin_pending_for(player)).is_true()
	assert_bool(arena.is_multiplayer_authority()).is_true()
	assert_bool(player.is_local_player()).is_false()
	assert_int(_origin_screen_count(player)).is_equal(0)

	player.local_surfaces.ensure_origin_flow()

	assert_int(_origin_screen_count(player)).is_equal(0)


## #771: the First Loan cards say what each choice does, not the in-world flavor
## the lore pages carry. A leaning reads as its upgrade's own one-line
## description, so the card and the level-up menu use one vocabulary.
func test_leaning_buttons_show_the_name_and_the_upgrade_description_not_the_flavor() -> void:
	var screen := _open_loan()

	for leaning: Dictionary in OriginCatalog.leanings():
		var text := (screen._buttons[String(leaning["id"])] as Button).text
		var description := ""
		for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
			if String(definition["id"]) == String(leaning["upgrade"]):
				description = String(definition["description"])
		assert_str(description).is_not_empty()
		assert_str(text).contains(String(leaning["name"]))
		assert_str(text).contains(description)
		assert_str(text).not_contains(String(leaning["flavor"]))
	assert_str((screen._buttons["leaning:swift"] as Button).text).is_equal(
		"Swift  —  -1 turn to dodge and parry cooldowns."
	)


func test_rite_buttons_show_name_and_effects_not_the_flavor() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")

	assert_str((screen._buttons["skill:loan:borrowed-step"] as Button).text).is_equal(
		"Borrowed Step  —  Reduces dodge cooldown by 1 turn"
	)
	for rite: Dictionary in OriginCatalog.rites():
		var text := (screen._buttons[String(rite["id"])] as Button).text
		assert_str(text).contains(String(rite["name"]))
		assert_str(text).not_contains(String(rite["flavor"]))


func test_a_loan_line_survives_a_half_it_cannot_resolve() -> void:
	assert_str(OriginCatalog.summary_line("", "")).is_equal("No loan taken")
	assert_str(OriginCatalog.summary_line("leaning:swift", "skill:loan:gone")).is_equal(
		"Loan: Swift"
	)


## Drives the opening to the point the loan is actually being asked for.
func _open_loan() -> OriginScreen:
	var intro := _player._intro_sequence()
	intro.advance()
	intro.advance()
	return _player._origin_screen()


## How many `OriginScreen`s sit under the player's `CanvasLayer` children,
## whatever those layers are called.
func _origin_screen_count(player: PlayerActor) -> int:
	var count := 0
	for child in player.get_children():
		if child is CanvasLayer:
			for grandchild in child.get_children():
				if grandchild is OriginScreen:
					count += 1
	return count


## RFC 0018 A3 (#1080, R5): the origin screen speaks plainly on both steps: no
## "we", "us" or "our", no "figure", no "the body".
func test_origin_step_one_reads_plainly() -> void:
	var screen := _open_loan()
	assert_str(screen._prompt_text()).is_equal(
		"There is nothing of yours to read yet. Choose a leaning to start with."
	)
	assert_str(screen._status_text()).is_equal("Step 1 of 2   •   your leaning")
	_assert_origin_plain(screen)


func test_origin_step_two_reads_plainly_and_names_the_leaning() -> void:
	var screen := _open_loan()
	screen.choose("leaning:swift")
	await get_tree().process_frame
	assert_str(screen._prompt_text()).starts_with("And one skill to start with")
	assert_str(screen._status_text()).starts_with("Step 2 of 2   •   your starting skill   •   ")
	var hint := "\n".join(LinkSupport.labels_under(screen))
	assert_str(hint).contains("Backspace goes back to your leaning.")
	_assert_origin_plain(screen)


func _assert_origin_plain(screen: OriginScreen) -> void:
	var words := "\n".join(
		[screen._prompt_text(), screen._status_text()] + LinkSupport.labels_under(screen)
	)
	assert_bool(RegEx.create_from_string("(?i)\\b(we|us|our)\\b").search(words) == null).is_true()
	assert_str(words.to_lower()).not_contains("figure")
	assert_str(words.to_lower()).not_contains("the body")
