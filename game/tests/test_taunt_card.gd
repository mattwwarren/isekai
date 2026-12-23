extends GdUnitTestSuite

## The taunt card (D-TAUNT, RFC 0008 B2): the one line floor five's boss below
## fires when its bravest are bested, shown once per body per run as a single
## silent-film intertitle on the owning peer's own screen.
##
## The oracle resends a still-armed taunt on every hello, so "once" is the game's
## job: `RunState.taunts_shown` is set on delivery, erased per body when that
## body's run ends, and cleared by `start_run()`. The card never opens over another
## modal — it waits for them — and it is never shown to a scripted, `--skip-intro`
## or bot body at all. No test here reaches a model (D-LLM): every line is a
## recorded fixture shape from `contract/fixtures/link_message/valid/`.

const ACTOR := "player:taunted"
const OTHER := "player:other"
const BOSS := "Ossery"
const LINE := "So the bravest fell to you. Keep walking down; I have a longer memory than they did."
const SEED := 20260929

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null
var _log: TestSupport.LogCapture = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	# `make_arena()` has no floor, and a floor still loading is one of the states
	# the card waits out; the cases that are not about it stand on a loaded one.
	_arena._floor_loaded = true
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)


## The card rebuilds its children in place and hands the old ones to
## `queue_free`, which runs only on an idle frame, so two frames are spent here
## for the reason `test_first_loan.gd` spends them.
func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	_log = null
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


func test_a_taunt_for_the_hosted_actor_opens_one_card_naming_the_boss() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	var card := _player._taunt_card()
	assert_object(card).is_not_null()
	if card == null:
		return
	assert_bool(card.is_playing()).is_true()
	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_array(card.cards).is_equal(["%s\n\n%s" % [BOSS, LINE]])
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()


## Consume on delivery, not receipt: an actor no body here carries has not seen
## the line, so a later resend must still be able to show it.
func test_a_taunt_for_an_unhosted_actor_is_not_consumed_and_a_later_delivery_presents_it() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(OTHER, BOSS, LINE)).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(OTHER)).is_false()
	assert_bool(_player._is_taunt_card_open()).is_false()

	var other: PlayerActor = auto_free(TestSupport.make_player(OTHER))
	_arena.actors.add_child(other, true)

	assert_bool(_arena.run_taunt.show_taunt_for(OTHER, BOSS, LINE)).is_true()
	assert_bool(other._is_taunt_card_open()).is_true()
	assert_bool(_player._is_taunt_card_open()).is_false()


## The same for an owner that is not connected: nothing reached anybody.
func test_a_taunt_for_a_disconnected_owner_stays_unconsumed_and_re_presents_on_a_later_delivery(
) -> void:
	_player.owner_peer_id = 99
	assert_bool(_arena.run_state._peer_is_connected(99)).is_false()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_false()
	assert_bool(_player._is_taunt_card_open()).is_false()

	_player.owner_peer_id = 1

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_true()


func test_a_second_taunt_for_the_same_actor_in_the_same_run_shows_nothing() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	_player._taunt_card().skip()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_false()

	assert_bool(_player._is_taunt_card_open()).is_false()


func test_start_run_clears_the_taunts_shown_gate_so_a_rearmed_taunt_shows_again() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	_player._taunt_card().skip()

	_arena.run_state.start_run(SEED + 1)

	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_false()
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_true()


## The oracle re-arms a body's taunt on its death frame, so the game erases that
## body's gate where the death settles — the mirror of the downing-count reset —
## and a mid-run rebirth never restarts the party's run to do it.
func test_a_death_clears_the_taunts_shown_gate_for_that_body_only() -> void:
	# The rebirth path `test_let_go_and_rebirth.gd` drives, on no floor at all.
	_arena._floor_loaded = false
	var other: PlayerActor = auto_free(TestSupport.make_player(OTHER))
	_arena.actors.add_child(other, true)
	_arena.run_state._mark_taunt_shown(ACTOR)
	_arena.run_state._mark_taunt_shown(OTHER)
	var epoch := _arena.run_state.run_epoch

	_player.hp_max = 1.0
	_player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, _arena)

	assert_bool(_player.is_dead).is_false()
	assert_bool(_arena.run_state.is_active()).is_true()
	(
		assert_str(_arena.run_state.run_epoch)
		. override_failure_message("a mid-run rebirth must not restart the run")
		. is_equal(epoch)
	)
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(OTHER)).is_true()
	(
		assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE))
		. override_failure_message("the reborn body's re-armed taunt is delivered again")
		. is_true()
	)
	assert_bool(_arena.run_taunt.show_taunt_for(OTHER, BOSS, LINE)).is_false()


## The per-body return seam (D-RETURN): #396 calls it beside its `returned` send.
func test_clear_taunt_shown_is_the_per_body_return_seam() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player(OTHER))
	_arena.actors.add_child(other, true)
	_arena.run_state._mark_taunt_shown(ACTOR)
	_arena.run_state._mark_taunt_shown(OTHER)

	_arena.run_state._clear_taunt_shown(ACTOR)

	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(OTHER)).is_true()
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(_arena.run_taunt.show_taunt_for(OTHER, BOSS, LINE)).is_false()


## The gate rides the run snapshot like every per-actor run dictionary does, and
## only that: nothing on a remote peer reads it to decide a presentation.
func test_taunts_shown_round_trips_through_snapshot_and_apply_snapshot() -> void:
	_arena.run_state._mark_taunt_shown(ACTOR)
	var copy: RunState = auto_free(RunState.new())

	copy.apply_snapshot(_arena.run_state.snapshot())

	assert_bool(copy._has_shown_taunt(ACTOR)).is_true()
	copy.start_run(SEED)
	assert_bool(copy._has_shown_taunt(ACTOR)).is_false()


## Operator-settled: a taunt for a run that has just ended belongs to that run.
## It is consumed and never rendered; the body's next run re-arms it.
func test_a_taunt_for_a_dead_or_game_over_player_is_marked_shown_but_not_rendered() -> void:
	_player.is_dead = true
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()
	_player.is_dead = false
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_false()
	assert_bool(_player._is_taunt_card_open()).is_false()

	_arena.run_state._clear_taunt_shown(ACTOR)
	_player.is_game_over = true
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()
	_player.is_game_over = false
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_false()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()


## Downed is not dead: the line waits, and shows once the body can act.
func test_a_taunt_is_held_while_the_player_is_downed_then_shown_once_when_they_can_act() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()

	_player.is_downed = false
	_arena.run_taunt._process(0.0)

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_array(_player._taunt_card().cards).is_equal(["%s\n\n%s" % [BOSS, LINE]])
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()
	_player._taunt_card().skip()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()


func test_a_held_taunt_is_dropped_if_the_player_dies_before_it_can_show() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	_player.is_dead = true
	_arena.run_taunt._process(0.0)
	_player.is_dead = false
	_player.is_downed = false
	_arena.run_taunt._process(0.0)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()


## A line this process held for its own body is dropped when that body's gate
## goes, the same as if the body's run had ended before it could show.
func test_a_locally_held_taunt_is_dropped_if_its_gate_is_cleared_while_held() -> void:
	var screen := TestSupport.open_level_up(_arena, _player)
	assert_bool(screen != null and screen.is_open()).is_true()
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	_arena.run_state._clear_taunt_shown(ACTOR)
	screen.close()
	_arena.run_taunt._process(0.0)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()


func test_a_held_taunt_is_dropped_if_its_body_leaves() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	_arena.actors.remove_child(_player)
	_arena.run_taunt._process(0.0)
	_arena.actors.add_child(_player, true)

	assert_bool(_arena.run_taunt._held.is_empty()).is_true()


func test_a_held_taunt_is_dropped_if_the_card_is_suppressed_while_held() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	_arena.run_taunt.card_suppressed = true
	_arena.run_taunt._process(0.0)

	assert_bool(_arena.run_taunt._held.is_empty()).is_true()


func test_a_taunt_is_held_while_a_level_up_menu_is_open_and_shown_when_it_closes() -> void:
	var screen := TestSupport.open_level_up(_arena, _player)
	assert_bool(screen != null and screen.is_open()).is_true()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_player._is_level_up_screen_open()).is_true()

	screen.close()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_true()

	# A stray digit is swallowed by the card (#1170): the card stays and the pick is not spent.
	TestSupport.press(self, KEY_1)
	assert_bool(_player._is_taunt_card_open()).is_true()
	(
		assert_int(_arena.run_level_up.pending_for(_player.actor_id))
		. override_failure_message("a stray digit spent a level-up through the card")
		. is_equal(1)
	)
	TestSupport.release(self, KEY_1)

	TestSupport.press(self, KEY_ENTER)

	assert_bool(_player._is_taunt_card_open()).is_false()
	(
		assert_int(_arena.run_level_up.pending_for(_player.actor_id))
		. override_failure_message("the press that dismissed the card also spent a level-up")
		. is_equal(1)
	)
	TestSupport.release(self, KEY_ENTER)


func test_the_hold_rule_covers_each_other_modal() -> void:
	var npc: NPCSquare = auto_free(TestSupport.add_npc_to_arena(_arena, "npc:hold", Vector2(64, 0)))
	var screens := _player.screens
	_assert_held_then_shown(
		"run event",
		func() -> void: screens.run_event_screen().open_event({"id": "event:hold"}, [], _player),
		func() -> void: screens.run_event_screen().close()
	)
	_assert_held_then_shown(
		"conversation",
		func() -> void: screens.conversation_screen().open(npc, _player),
		func() -> void: screens.conversation_screen().close()
	)
	# The false bottom's question (D-BOTTOM, RFC 0008 B3): open while the body is
	# asked, closed by its answer.
	_assert_held_then_shown(
		"bottom screen",
		func() -> void: _ask_bottom(screens.bottom_screen()),
		func() -> void: screens.bottom_screen().choose(RunBottom.GO_ON)
	)
	_assert_held_then_shown(
		"build screen",
		func() -> void: screens.build_screen().visible = true,
		func() -> void: screens.build_screen().visible = false
	)
	_assert_held_then_shown(
		"warp menu",
		func() -> void: screens.warp_menu().visible = true,
		func() -> void: screens.warp_menu().visible = false
	)
	_assert_held_then_shown(
		"death overlay",
		func() -> void: screens.death_overlay().visible = true,
		func() -> void: screens.death_overlay().visible = false
	)
	_assert_held_then_shown(
		"death beat",
		func() -> void: _player._death_beat_holding = true,
		func() -> void: _player._death_beat_holding = false
	)
	_assert_held_then_shown(
		"floor not loaded",
		func() -> void: _arena._floor_loaded = false,
		func() -> void: _arena._floor_loaded = true
	)

	# The origin flow, both of its surfaces: the opening cards, then the loan.
	_arena.run_state.start_run(SEED, true)
	_arena.run_state._arm_origin_for(_player)
	_player.local_surfaces.ensure_origin_flow()
	var intro := _player._intro_sequence()
	assert_bool(intro != null and intro.is_playing()).is_true()
	if intro == null:
		return
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).override_failure_message("intro").is_false()
	intro.advance()
	intro.advance()
	var origin := _player._origin_screen()
	assert_bool(origin.is_open()).is_true()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).override_failure_message("origin").is_false()
	origin.close()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).override_failure_message("origin").is_true()


func test_the_taunt_card_suppression_predicate_covers_scripted_skip_intro_and_bot_launches(
) -> void:
	var cases := [
		[PackedStringArray([]), false, false],
		[PackedStringArray(["--skip-intro"]), false, true],
		[PackedStringArray(["--bot=dodge"]), false, true],
		[PackedStringArray(["--bot=full-run"]), false, true],
		[PackedStringArray([]), true, true],
		[PackedStringArray(["--server", "--bot=dodge"]), false, true],
		[PackedStringArray(["--server"]), false, false],
	]
	for entry: Array in cases:
		var args: PackedStringArray = entry[0]
		var parsed := GameBootstrap.parse_launch_mode(args)
		(
			assert_bool(GameBootstrap.taunt_card_suppressed(parsed, bool(entry[1])))
			. override_failure_message("%s suppressed=%s" % [str(args), str(entry[1])])
			. is_equal(bool(entry[2]))
		)


## Assumption 4: a modal that opens while the card is already up sits under it,
## by attach order, and one Enter answers the card alone. A stray key is swallowed
## by the card and never reaches the modal (#1170).
func test_a_modal_opened_over_the_card_is_covered_and_one_enter_answers_only_the_card() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_true()
	var screen := TestSupport.open_level_up(_arena, _player)
	assert_bool(screen != null and screen.is_open()).is_true()

	TestSupport.press(self, KEY_1)

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(screen.is_open()).is_true()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(1)
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.release(self, KEY_1)

	TestSupport.press(self, KEY_ENTER)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(screen.is_open()).is_true()
	(
		assert_int(_arena.run_level_up.pending_for(_player.actor_id))
		. override_failure_message("the press that dismissed the card also took a level-up choice")
		. is_equal(1)
	)
	TestSupport.release(self, KEY_ENTER)


## A harness or a bot has nobody to answer a modal: the line is consumed and
## dropped, nothing is held, and the body is never frozen by it.
func test_a_scripted_or_bot_body_never_opens_the_card() -> void:
	_arena.run_taunt.card_suppressed = true

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_player._is_taunt_card_open()).is_false()
	var card := _player._taunt_card()
	assert_bool(card == null or not card.visible).is_true()
	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_true()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()
	_player.velocity = Vector2(120.0, 0.0)
	_player._physics_process(TestSupport.LINK_TICK)
	(
		assert_vector(_player.velocity)
		. override_failure_message("a suppressed card froze the body anyway")
		. is_equal(Vector2(120.0, 0.0))
	)

	_arena.run_state._clear_taunt_shown(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()
	_player.is_downed = false
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()

	_arena.run_state._clear_taunt_shown(ACTOR)
	var screen := TestSupport.open_level_up(_arena, _player)
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()
	screen.close()
	_arena.run_taunt._process(0.0)
	assert_bool(_player._is_taunt_card_open()).is_false()

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_false()
	assert_bool(_player._is_taunt_card_open()).is_false()


func test_a_booted_launch_sets_card_suppressed_from_its_arguments() -> void:
	var cases := [
		[PackedStringArray(["--skip-intro"]), true],
		[PackedStringArray(["--bot=dodge"]), true],
		[PackedStringArray([]), false],
	]
	for entry: Array in cases:
		var net := NetLoopback.new(get_tree())
		var bootstrap := TestSupport.boot_game(self, net.server_root, 0, entry[0])
		(
			assert_bool(bootstrap.arena.run_taunt.card_suppressed)
			. override_failure_message("booted with %s" % str(entry[0]))
			. is_equal(bool(entry[1]))
		)
		# Freed before the loopback, for `test_game_bootstrap_listen.gd`'s reason:
		# the booted game spawned a replicated body.
		bootstrap.free()
		net.teardown()


## Suppression is the receiving process's own: an authority launched with
## `--skip-intro` or `--bot` still hosts remote humans who see their card.
func test_a_suppressing_authority_still_rpcs_a_remote_owners_taunt() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_taunt.card_suppressed = true

	assert_bool(_net.server_arena.run_taunt.show_taunt_for(_guest.actor_id, BOSS, LINE)).is_true()
	await _net.pump_until(func() -> bool: return _client_body._is_taunt_card_open())

	assert_bool(_client_body._is_taunt_card_open()).is_true()
	_client_body._taunt_card().skip()

	_net.client_arena.run_taunt.card_suppressed = true
	_net.server_arena.run_state._clear_taunt_shown(_guest.actor_id)
	assert_bool(_net.server_arena.run_taunt.show_taunt_for(_guest.actor_id, BOSS, LINE)).is_true()
	await _rpc_barrier()

	assert_bool(_client_body._is_taunt_card_open()).is_false()
	assert_bool(_net.client_arena.run_taunt._held.is_empty()).is_true()


## Enter on the card's first frame dismisses it, and the press is spent on the
## card rather than passed to anything behind it. A stray key is swallowed and
## leaves the card up (#1170).
func test_enter_on_the_cards_first_frame_dismisses_it_and_clears_the_input_flag() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	TestSupport.press(self, KEY_SPACE)

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.assert_input_flag_clear(self)
	TestSupport.release(self, KEY_SPACE)

	TestSupport.press(self, KEY_ENTER)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(get_viewport().is_input_handled()).is_true()
	TestSupport.assert_input_flag_clear(self)
	assert_bool(get_viewport().is_input_handled()).is_false()
	TestSupport.release(self, KEY_ENTER)


func test_the_open_card_freezes_movement_input() -> void:
	# Control first: with nothing open the body keeps what it was carrying.
	_player.velocity = Vector2(120.0, 0.0)
	_player._physics_process(TestSupport.LINK_TICK)
	assert_vector(_player.velocity).is_equal(Vector2(120.0, 0.0))

	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()
	_player.movement_component.input_direction = Vector2.RIGHT
	_player._physics_process(TestSupport.LINK_TICK)

	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_vector(_player.velocity).is_equal(Vector2.ZERO)


## The authority's own screen never shows a remote body's card: the line goes to
## the owning peer, and the gate is consumed on the authority when it is sent.
func test_a_remote_peers_taunt_is_delivered_by_rpc_not_opened_locally() -> void:
	if not await _open_net():
		return

	assert_bool(_net.server_arena.run_taunt.show_taunt_for(_guest.actor_id, BOSS, LINE)).is_true()
	assert_bool(_net.server_arena.run_state._has_shown_taunt(_guest.actor_id)).is_true()
	assert_object(_guest.get_node_or_null("TauntLayer")).is_null()
	await _net.pump_until(func() -> bool: return _client_body._is_taunt_card_open())

	assert_bool(_client_body._is_taunt_card_open()).is_true()
	assert_array(_client_body._taunt_card().cards).is_equal(["%s\n\n%s" % [BOSS, LINE]])


## R10: the remote peer holds behind its own modal and never reads the gate — its
## own copy of it is never written, and the held line survives that absence.
func test_a_remote_line_held_behind_a_modal_on_the_remote_peer_is_kept_and_then_released() -> void:
	if not await _open_net():
		return
	TestSupport.open_level_up(_net.server_arena, _guest)
	var remote_screen := _client_body._level_up_screen()
	await _net.pump_until(func() -> bool: return remote_screen.is_open())
	assert_bool(remote_screen.is_open()).is_true()

	assert_bool(_net.server_arena.run_taunt.show_taunt_for(_guest.actor_id, BOSS, LINE)).is_true()
	var remote_taunt := _net.client_arena.run_taunt
	await _net.pump_until(func() -> bool: return remote_taunt._held.has(_client_body.actor_id))

	assert_bool(_client_body._is_taunt_card_open()).is_false()
	assert_bool(remote_taunt._held.has(_client_body.actor_id)).is_true()
	if not remote_taunt._held.has(_client_body.actor_id):
		return
	assert_bool(bool((remote_taunt._held[_client_body.actor_id] as Dictionary)["gated"])).is_false()
	assert_bool(_net.server_arena.run_state._has_shown_taunt(_guest.actor_id)).is_true()
	# The client's copy of the gate is whatever the last run-state sync carried,
	# stale by design; with it gone outright, the held line must still be kept.
	_net.client_arena.run_state._clear_taunt_shown(_client_body.actor_id)
	remote_taunt._process(0.0)
	assert_bool(remote_taunt._held.has(_client_body.actor_id)).is_true()

	remote_screen.close()
	remote_taunt._process(0.0)

	assert_bool(_client_body._is_taunt_card_open()).is_true()
	assert_array(_client_body._taunt_card().cards).is_equal(["%s\n\n%s" % [BOSS, LINE]])
	assert_bool(remote_taunt._held.is_empty()).is_true()


func test_a_remote_held_line_is_dropped_when_the_remote_body_dies() -> void:
	if not await _open_net():
		return
	TestSupport.open_level_up(_net.server_arena, _guest)
	var remote_screen := _client_body._level_up_screen()
	await _net.pump_until(func() -> bool: return remote_screen.is_open())
	assert_bool(_net.server_arena.run_taunt.show_taunt_for(_guest.actor_id, BOSS, LINE)).is_true()
	var remote_taunt := _net.client_arena.run_taunt
	await _net.pump_until(func() -> bool: return remote_taunt._held.has(_client_body.actor_id))
	assert_bool(remote_taunt._held.has(_client_body.actor_id)).is_true()

	# Death is the authority's to decide; the remote copy learns it by replication.
	_guest.is_dead = true
	await _net.pump_until(func() -> bool: return _client_body.is_dead)
	remote_taunt._process(0.0)
	remote_screen.close()
	remote_taunt._process(0.0)

	assert_bool(_client_body._is_taunt_card_open()).is_false()
	assert_bool(remote_taunt._held.is_empty()).is_true()
	_guest.is_dead = false


func test_the_taunt_card_is_a_touch_surface_while_open() -> void:
	assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)).is_true()

	var surface := _player.screens.active_touch_surface()

	assert_object(surface).is_same(_player._taunt_card())
	assert_bool(surface is IntroSequence).is_true()


## Pattern 6: no explicit layer. The hold rule keeps the card alone on screen, so
## it needs only to draw over the default-layer surfaces, which attach order does.
func test_the_taunt_layer_is_default_and_attached_between_touch_controls_and_game_over() -> void:
	var layer := _player.get_node_or_null("TauntLayer") as CanvasLayer
	assert_object(layer).is_not_null()
	if layer == null:
		return
	var default_layer: CanvasLayer = auto_free(CanvasLayer.new())
	assert_int(layer.layer).is_equal(default_layer.layer)
	var game_over := _player.get_node("GameOverLayer")
	assert_int(layer.get_index()).is_less(game_over.get_index())
	# Touch controls attach only on a touchscreen or under `--touch`, so on this
	# runner the default-layer surface attached just before them stands in.
	var touch := _player.get_node_or_null("TouchControlsLayer")
	var before: Node = touch if touch != null else _player.get_node("TeachPromptLayer")
	assert_int(layer.get_index()).is_greater(before.get_index())


func test_play_one_shows_a_single_card_that_finishes_on_the_first_advance() -> void:
	var intro: IntroSequence = auto_free(IntroSequence.new())
	add_child(intro)

	intro.play_one("A line.")

	assert_array(intro.cards).is_equal(["A line."])
	assert_bool(intro.is_playing()).is_true()
	assert_bool(intro.advance()).is_true()
	assert_bool(intro.is_playing()).is_false()
	intro.play_one("Another line.")
	assert_bool(intro.tick(IntroSequence.CARD_S)).is_false()
	assert_bool(intro.is_playing()).is_false()


## Found by the 2026-09-29 capture: a model-written line on one unwrapped label
## ran off both edges of the frame. It wraps inside a black margin instead.
func test_a_long_line_wraps_inside_the_frame() -> void:
	var intro: IntroSequence = auto_free(IntroSequence.new())
	add_child(intro)

	intro.play_one("%s\n\n%s" % [BOSS, LINE])

	var label := intro.get_node_or_null("Card") as Label
	assert_object(label).is_not_null()
	if label == null:
		return
	assert_int(label.autowrap_mode).is_equal(TextServer.AUTOWRAP_WORD_SMART)
	assert_float(label.position.x).is_greater(0.0)
	assert_float(label.position.x + label.size.x).is_less(intro.size.x)


## A late card is diagnosed from the log (#1256): each line says what became of
## the card, for whom, on which floor and why, and never what the card said.
func test_the_card_log_line_names_the_state_actor_floor_and_reason() -> void:
	assert_str(RunTaunt.card_log_line("held", ACTOR, 5, "modal")).is_equal(
		"taunt_card: state=held actor=%s floor=5 reason=modal" % ACTOR
	)
	assert_str(RunTaunt.card_log_line("shown", ACTOR, 6)).is_equal(
		"taunt_card: state=shown actor=%s floor=6" % ACTOR
	)


## Read off the engine's own log, so a card that stops printing fails here. The
## line waits several frames and prints once, and its text is in none of them.
func test_a_held_then_shown_card_prints_each_fate_once_and_never_its_text() -> void:
	_log = TestSupport.start_log_capture()
	_player.is_downed = true
	_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE)
	_arena.run_taunt._process(0.0)
	_arena.run_taunt._process(0.0)
	_player.is_downed = false
	_arena.run_taunt._process(0.0)

	assert_array(Array(_log.matching(LINE))).is_empty()
	var floor_index := _arena.floor_index
	(
		assert_array(Array(_log.matching("taunt_card:")))
		. is_equal(
			[
				RunTaunt.card_log_line("held", ACTOR, floor_index, "downed"),
				RunTaunt.card_log_line("shown", ACTOR, floor_index),
			]
		)
	)


func test_the_hold_reason_names_what_the_card_is_waiting_for() -> void:
	var taunt := _arena.run_taunt
	assert_str(taunt._hold_reason(_player)).is_empty()

	_arena._floor_loaded = false
	assert_str(taunt._hold_reason(_player)).is_equal("floor_loading")
	_arena._floor_loaded = true

	_player.screens.build_screen().visible = true
	assert_str(taunt._hold_reason(_player)).is_equal("modal")
	_player.screens.build_screen().visible = false

	_player._death_beat_holding = true
	assert_str(taunt._hold_reason(_player)).is_equal("death_beat")
	_player._death_beat_holding = false

	_player.is_downed = true
	assert_str(taunt._hold_reason(_player)).is_equal("downed")
	_player.is_downed = false
	assert_str(taunt._hold_reason(_player)).is_empty()


## Assumption 5, end to end: the live push through the link opens one card
## naming the boss, and the reconnect resend of the same still-armed taunt shows
## nothing — the reason the gate exists.
func test_a_fixture_taunt_frame_opens_the_card_and_a_hello_resend_shows_nothing() -> void:
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	LinkSupport.connect_oracle_link()
	var taunt := LinkSupport.make_taunt(ACTOR, 5, BOSS, LINE)

	peer.deliver(LinkSupport.make_taunt_refresh_frame(18, 5, [taunt]))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(_player._is_taunt_card_open()).is_true()
	assert_array(_player._taunt_card().cards).is_equal(["%s\n\n%s" % [BOSS, LINE]])
	_player._taunt_card().skip()

	peer.deliver(LinkSupport.make_hello_frame(19, [taunt]))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_bool(_player._is_taunt_card_open()).is_false()
	assert_bool(_arena.run_taunt._held.is_empty()).is_true()
	TestSupport.reset_oracle_link()


## Opens `label`'s modal, asserts the line waits behind it, closes it, and
## asserts the card opens on the first tick after — then clears the card and the
## gate so the next case starts from nothing.
func _assert_held_then_shown(label: String, open: Callable, close: Callable) -> void:
	_arena.run_state._clear_taunt_shown(ACTOR)
	open.call()
	(
		assert_bool(_arena.run_taunt.show_taunt_for(ACTOR, BOSS, LINE))
		. override_failure_message("%s: the line was not delivered into the hold" % label)
		. is_true()
	)
	_arena.run_taunt._process(0.0)
	(
		assert_bool(_player._is_taunt_card_open())
		. override_failure_message("%s: the card opened over it" % label)
		. is_false()
	)
	close.call()
	_arena.run_taunt._process(0.0)
	(
		assert_bool(_player._is_taunt_card_open())
		. override_failure_message("%s: the card did not open once it closed" % label)
		. is_true()
	)
	var card := _player._taunt_card()
	if card != null:
		card.skip()


## Asks `_player` the false bottom's question and lets its screen open on it.
## Online, so the ask records `offline: false`: offline the ask's own card would
## hold the screen first (RFC 0010 B4). Nothing loads after, so no request goes.
func _ask_bottom(screen: BottomScreen) -> void:
	_arena.floor_loader.configure(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD, "")
	_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, {"boss": {}})
	screen.reconcile()
	assert_bool(screen.is_open()).override_failure_message("the bottom screen").is_true()


## A server and one joined client, the client's body spawned on both, both
## floors standing and the authority's run begun. False (after failing the
## test) if the pair never came up.
func _open_net() -> bool:
	_net = NetLoopback.new(get_tree())
	_client_body = await _net.spawn_client_owned_player() as PlayerActor
	assert_object(_client_body).override_failure_message("the client never spawned").is_not_null()
	if _client_body == null:
		return false
	_guest = _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(_guest).is_not_null()
	# The client's floor only: that is where the card is classified. A loaded
	# floor on the authority would call itself clear, pay the run its XP and sync
	# it mid-test, underneath `_rpc_barrier`'s marker.
	_net.client_arena._floor_loaded = true
	_net.server_arena.run_state.start_run(SEED)
	return _guest != null


## Waits until everything the authority sent before this call has landed on the
## client: reliable RPCs share one ordered channel, so a run-state sync sent now
## arrives after them, and its marker is observable where a dropped line is not.
## At least the marker rather than exactly it: anything the authority pays the
## run after this call can only land on top of it.
func _rpc_barrier() -> void:
	var marker := _net.server_arena.run_state.experience + 37
	_net.server_arena.run_state.experience = marker
	_net.server_arena._sync_run_state_to(_guest)
	await _net.pump_until(func() -> bool: return _net.client_arena.run_state.experience >= marker)
	assert_int(_net.client_arena.run_state.experience).is_greater_equal(marker)
