extends GdUnitTestSuite

## The turn-based playground is deliberately a layer over the existing verb
## engine. These cases pin the seams that make it useful for design discovery:
## social range starts a fight, an enemy tell waits for a response, and the
## action panel names the social choices instead of hiding them in a radial.

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## `is_combat_for` widened from `PlayerActor` to `Actor` for B4, because D-MANA
## gates a hostile's own spend on the same question. The absolute
## "is this a live hostile" check it used to loop over read correctly only while
## the caller was always a player; asked by a hostile it would answer "is another
## hostile nearby", and a hostile's mana would never gate.
func test_combat_reads_the_same_both_ways_round() -> void:
	(
		assert_bool(_arena.turn_controller.is_combat_for(_player))
		. override_failure_message("a hostile beside the player is the player's fight")
		. is_true()
	)
	(
		assert_bool(_arena.turn_controller.is_combat_for(_enemy))
		. override_failure_message("and the player beside a hostile is that hostile's fight")
		. is_true()
	)


func test_hostiles_standing_together_are_not_in_combat() -> void:
	var other: EnemySquare = auto_free(TestSupport.make_enemy("enemy:second"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(80.0, 0.0)
	_player.global_position = Vector2(5000.0, 0.0)
	(
		assert_bool(_arena.turn_controller.is_combat_for(_enemy))
		. override_failure_message("a hostile's neighbours are not its opponents")
		. is_false()
	)


## The real-time fallback has to use the identical caller-relative rule rather
## than reverting to the old hostile-only check.
func test_the_real_time_fallback_reads_combat_the_same_both_ways_round() -> void:
	_arena.turn_controller.enabled = false
	assert_bool(_player.verb_controller._in_combat()).is_true()
	assert_bool(_enemy.verb_controller._in_combat()).is_true()


func test_the_real_time_fallback_ignores_a_hostile_s_neighbours() -> void:
	_arena.turn_controller.enabled = false
	var other: EnemySquare = auto_free(TestSupport.make_enemy("enemy:second"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(80.0, 0.0)
	_player.global_position = Vector2(5000.0, 0.0)
	assert_bool(_enemy.verb_controller._in_combat()).is_false()


func test_social_range_starts_battle_before_melee_range() -> void:
	_enemy.global_position = Vector2(180.0, 0.0)

	(
		assert_bool(_arena.turn_controller.is_combat_for(_player))
		. override_failure_message("social combat should start before a target reaches melee")
		. is_true()
	)
	assert_object(_player.aimed_target_for_verb("persuade")).is_same(_enemy)
	assert_object(_player.aimed_target_for_verb("strike")).is_null()


func test_beginning_battle_prepares_a_visible_enemy_tell() -> void:
	_arena.turn_controller.begin_battle(_player)

	assert_bool(_arena.turn_controller.is_player_turn(_player)).is_true()
	assert_int(_arena.turn_controller.turn_index).is_equal(1)
	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(1)
	assert_bool(_enemy.has_pending_turn_attack()).is_true()
	assert_int(_enemy.state).is_equal(EnemySquare.State.TELEGRAPH)
	assert_float(_enemy.telegraph_progress()).is_equal_approx(0.0, 0.001)


func test_combat_does_not_restore_mana_from_out_of_fight_clock_actions() -> void:
	var mana := _player.mana_component
	mana.spend(mana.mana_params.max_mana)
	var tick_before := _arena.turn_controller.current_tick

	_arena.turn_controller.advance_out_of_fight(_player)

	assert_float(mana.current).is_equal_approx(0.0, 0.001)
	assert_int(_arena.turn_controller.current_tick).is_equal(tick_before)


func test_a_disconnected_turn_player_ends_the_battle_before_the_next_tick() -> void:
	_arena.turn_controller.begin_battle(_player)
	_player.queue_free()
	await get_tree().process_frame

	# The authority can tick once after a peer disconnects. The controller must
	# clear its stale typed reference instead of passing a freed PlayerActor into
	# is_combat_for().
	_arena.turn_controller._physics_process(0.0)

	assert_bool(_arena.turn_controller._battle_started).is_false()
	assert_int(_arena.turn_controller.turn_index).is_equal(0)


func test_the_enemy_stays_frozen_until_the_player_answers() -> void:
	_arena.turn_controller.begin_battle(_player)
	_enemy.movement_component.input_direction = Vector2.LEFT

	_enemy._physics_process(2.0)

	assert_int(_enemy.state).is_equal(EnemySquare.State.TELEGRAPH)
	assert_float(_enemy.telegraph_progress()).is_equal_approx(0.0, 0.001)
	assert_vector(_enemy.velocity).is_equal(Vector2.ZERO)


func test_turn_based_mode_freezes_enemy_approach_before_combat_range() -> void:
	_enemy.global_position = Vector2(500.0, 0.0)
	_enemy.state = EnemySquare.State.APPROACH
	_enemy.movement_component.input_direction = Vector2.LEFT
	var before := _enemy.global_position

	_enemy._physics_process(2.0)

	assert_vector(_enemy.global_position).is_equal(before)
	assert_vector(_enemy.velocity).is_equal(Vector2.ZERO)


func test_turn_based_mode_does_not_attack_neutral_npcs_while_origin_is_pending() -> void:
	var npc := auto_free(TestSupport.make_npc("npc:origin-pending")) as NPCSquare
	_arena.actors.add_child(npc, true)
	npc.global_position = Vector2.ZERO
	_enemy.global_position = Vector2.ZERO
	_arena.run_state.origin_pending_players[_player.actor_id] = true

	assert_bool(_player.is_targetable()).is_false()
	_enemy._physics_process(5.0)

	assert_int(_enemy.state).is_equal(EnemySquare.State.IDLE)
	assert_array(EventSink.events()).is_empty()


func test_a_touch_turn_button_submits_before_its_release_can_clear_the_input_edge() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	_arena.turn_controller.begin_battle(_player)

	controls._press_button(1001, "dodge")
	controls._end_touch(1001)

	assert_array(EventSink.events()).has_size(2)
	assert_str(EventSink.events()[0]["verb"]).is_equal("dodge")
	assert_str(EventSink.events()[1]["verb"]).is_equal("strike")
	assert_int(_arena.turn_controller.turn_index).is_equal(2)


func test_a_touch_dpad_tap_submits_one_discrete_move_without_an_input_edge() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	_player.global_position = Vector2(500.0, 0.0)
	_enemy.global_position = Vector2(680.0, 0.0)
	_arena.turn_controller.begin_battle(_player)
	var before := _player.global_position

	controls._begin_touch(1002, controls.turn_move_button_center("move_right"))
	controls._end_touch(1002)

	(
		assert_float(_player.global_position.x)
		. override_failure_message(
			(
				"a combat D-pad tap should move one board step: before=%s after=%s"
				% [before, _player.global_position]
			)
		)
		. is_equal_approx(before.x + PlayerActor.TURN_MOVE_STEP_PX, 0.001)
	)
	assert_int(_arena.turn_controller.turn_index).is_equal(2)
	assert_bool(controls._turn_move_touches.is_empty()).is_true()
	assert_bool(Input.is_action_pressed("move_right")).is_false()


func test_a_turn_mode_touch_dpad_is_discrete_outside_combat_too() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(5000.0, 0.0)
	# This case exercises the turn-mode input seam, not collision geometry. The
	# suite keeps prior fixtures alive until teardown, so isolate these bodies
	# from any stale actor shapes before checking the exact board distance.
	_player.collision_layer = 0
	_player.collision_mask = 0
	_enemy.collision_layer = 0
	_enemy.collision_mask = 0
	# Teleports update the scene tree immediately but the physics server observes
	# them on its next tick. Let it catch up before exercising collision-aware
	# movement, otherwise the fixture can still contain the enemy's old position.
	await get_tree().physics_frame
	var before := _player.global_position
	assert_bool(_arena.turn_controller.enabled).is_true()
	assert_bool(_arena.is_multiplayer_authority()).is_true()
	assert_bool(_player.is_multiplayer_authority()).is_true()
	assert_bool(_player.is_local_player()).is_true()
	assert_bool(Input.is_action_pressed("move_left")).is_false()
	assert_bool(Input.is_action_pressed("move_right")).is_false()
	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_str(controls._turn_move_at(controls.turn_move_button_center("move_right"))).is_equal(
		"move_right"
	)
	var direct_before := _player.global_position
	assert_bool(_arena.turn_controller.request_player_move_step(_player, Vector2.RIGHT)).is_true()
	assert_float(_player.global_position.x).is_equal_approx(
		direct_before.x + PlayerActor.TURN_MOVE_STEP_PX, 0.001
	)
	_player.global_position = before

	controls._begin_touch(1004, controls.turn_move_button_center("move_right"))
	assert_float(_player.global_position.x).is_equal_approx(
		before.x + PlayerActor.TURN_MOVE_STEP_PX, 0.001
	)
	controls._end_touch(1004)

	(
		assert_float(_player.global_position.x)
		. override_failure_message(
			(
				"a turn-mode exploration tap should move one board step: before=%s after=%s"
				% [before, _player.global_position]
			)
		)
		. is_equal_approx(before.x + PlayerActor.TURN_MOVE_STEP_PX, 0.001)
	)
	assert_vector(_player.velocity).is_equal(Vector2.ZERO)
	assert_bool(controls._turn_move_touches.is_empty()).is_true()
	assert_bool(Input.is_action_pressed("move_right")).is_false()


func test_a_combat_touch_at_the_old_stick_center_does_not_start_analog_movement() -> void:
	var controls := auto_free(TouchControls.new()) as TouchControls
	add_child(controls)
	controls.player = _player
	controls.size = Vector2(1152.0, 648.0)
	_arena.turn_controller.begin_battle(_player)

	controls._begin_touch(1003, controls.turn_move_center())

	assert_int(controls._stick_index).is_equal(-1)
	assert_bool(controls._aim_pointers.has(1003)).is_true()
	controls._end_touch(1003)


func test_a_pending_level_up_freezes_enemy_motion_until_the_choice_is_made() -> void:
	_arena.turn_controller.enabled = false
	_enemy.state = EnemySquare.State.APPROACH
	_enemy.movement_component.input_direction = Vector2.RIGHT
	TestSupport.owe_level_up(_arena, _player)

	_enemy._physics_process(2.0)

	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)
	assert_vector(_enemy.velocity).is_equal(Vector2.ZERO)


## R11 (#610): the clock holds only standing hostiles, so a yielded or following
## square would tick in real time while a menu is up; an owed pick holds it.
func test_a_non_hostile_square_is_held_while_any_body_owes_a_pick() -> void:
	var turns := _arena.turn_controller
	_enemy.disposition = 0.5
	_enemy.global_position = Vector2(2000.0, 0.0)
	assert_bool(turns.should_pause_enemy(_enemy)).is_false()

	TestSupport.owe_level_up(_arena, _player)
	var before := _enemy._elapsed_ms
	_enemy._physics_process(0.0)
	(
		assert_float(_enemy._elapsed_ms)
		. override_failure_message("a non-hostile square ticked while a body owed a pick")
		. is_equal(before)
	)

	TestSupport.owe_level_up(_arena, _player, 0)
	_enemy._physics_process(0.0)
	assert_float(_enemy._elapsed_ms).is_greater(before)


## #610: a pick owed by one body blocks only that body's own decision.
func test_another_body_that_owes_nothing_can_act() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(0.0, 40.0)
	var turns := _arena.turn_controller
	turns._begin_or_join_battle(other)
	turns._begin_or_join_battle(_player)
	assert_object(turns._turn_player).is_same(other)

	TestSupport.owe_level_up(_arena, _player)

	assert_bool(turns.can_player_act(other)).is_true()
	assert_bool(turns._pick_owed(other)).is_false()
	assert_bool(turns._pick_owed(_player)).is_true()


## R16 (#610): a downed body cannot answer its menu, so its owed pick holds no
## square; standing it back up restores the hold.
func test_a_downed_owing_body_does_not_hold_a_non_hostile_square() -> void:
	_enemy.disposition = 0.5
	_enemy.global_position = Vector2(2000.0, 0.0)
	TestSupport.owe_level_up(_arena, _player)
	TestSupport.down_player(self, _player, 50.0)

	assert_bool(LevelUpPickHolds.any_pending(_arena.run_level_up)).is_false()
	var before := _enemy._elapsed_ms
	_enemy._physics_process(0.0)
	assert_float(_enemy._elapsed_ms).is_greater(before)

	_player.is_downed = false
	assert_bool(LevelUpPickHolds.any_pending(_arena.run_level_up)).is_true()
	before = _enemy._elapsed_ms
	_enemy._physics_process(0.0)
	assert_float(_enemy._elapsed_ms).is_equal(before)


func test_a_pending_level_up_blocks_the_action_menu_and_verb_path() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	TestSupport.owe_level_up(_arena, _player)

	menu._process(0.0)

	assert_bool(menu.is_open()).is_false()
	assert_bool(_arena.turn_controller.can_player_act(_player)).is_false()
	assert_dict(_player.verb_controller.resolve("dodge", {})).is_empty()
	assert_array(EventSink.events()).is_empty()


func test_a_dead_enemy_cannot_land_its_pending_turn_attack() -> void:
	_arena.turn_controller.begin_battle(_player)
	_enemy.hp = 0.0

	_player.verb_controller.resolve("dodge", {})

	assert_array(EventSink.events()).has_size(1)
	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(0)


func test_dodge_answers_the_pending_tell_before_the_next_one_is_prepared() -> void:
	_arena.turn_controller.begin_battle(_player)
	var before_hp := _player.hp

	_player.verb_controller.resolve("dodge", {})

	(
		assert_float(_player.hp)
		. override_failure_message("a turn dodge should answer the already-visible strike")
		. is_equal_approx(before_hp, 0.001)
	)
	assert_int(_arena.turn_controller.turn_index).is_equal(2)
	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(1)
	assert_array(EventSink.events()).has_size(2)
	assert_str(EventSink.events()[0]["verb"]).is_equal("dodge")
	assert_str(EventSink.events()[1]["verb"]).is_equal("strike")


func test_social_action_changes_will_then_allows_the_enemy_response() -> void:
	_arena.turn_controller.begin_battle(_player)
	var before_will := _enemy.will
	var before_hp := _player.hp

	_player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_float(_enemy.will).is_less(before_will)
	assert_float(_player.hp).is_less(before_hp)
	assert_int(_arena.turn_controller.turn_index).is_equal(2)


func test_action_panel_exposes_talk_and_each_social_verb_by_name() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	_arena.turn_controller.begin_battle(_player)
	menu._process(0.0)

	assert_bool(menu.is_open()).is_true()
	assert_array(menu.main_actions()).is_equal(["strike", "observe", "dodge", "block", "jump"])
	assert_array(menu.social_actions()).is_equal(["persuade", "intimidate", "deceive", "soothe"])

	menu._toggle_social()
	assert_bool(menu.is_talk_open()).is_true()


func test_talk_panel_uses_the_social_range_when_it_requests_a_target() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	_arena.turn_controller.begin_battle(_player)
	_enemy.global_position = Vector2(180.0, 0.0)

	menu._choose("persuade")

	assert_array(EventSink.events()).has_size(2)
	assert_str(EventSink.events()[0]["verb"]).is_equal("persuade")
	assert_str(EventSink.events()[0]["outcome"]).is_equal("success")


## The panel is where a turn-based player reads the fight, and until now the four
## social buttons were the only actions on it that reported nothing about what
## they were aimed at. A strike's progress is legible off the HP bar; a social
## verb's was not legible anywhere on this surface.
func test_talk_panel_shows_the_targets_will_as_a_fraction_on_each_social_button() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	_arena.turn_controller.begin_battle(_player)
	_enemy.will = 42.0

	menu.refresh()

	for verb: String in menu.social_actions():
		(
			assert_str(_button_text(menu, verb))
			. override_failure_message("%s's button says nothing about the will it spends" % verb)
			. is_equal("%s (42/%d)" % [verb.capitalize(), roundi(_enemy.will_max)])
		)


func test_talk_panel_social_buttons_show_no_fraction_without_a_target_in_range() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	_arena.turn_controller.begin_battle(_player)
	_enemy.global_position = Vector2(5000.0, 0.0)

	menu.refresh()

	for verb: String in menu.social_actions():
		(
			assert_str(_button_text(menu, verb))
			. override_failure_message("a fraction with nothing to count is not a reading")
			. is_equal(verb.capitalize())
		)


## The banner and the marker hang off replicated-field diffs rather than off the
## real-time resolution site, so the turn-based panel gets them for free. This is
## the case that proves "for free" rather than asserting it.
func test_a_turn_based_break_still_announces_and_marks() -> void:
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _player
	add_child(menu)
	_arena.turn_controller.begin_battle(_player)
	_enemy.persona_name = "Vaine"
	_enemy.disposition = -0.5
	_enemy.will = 1.0
	_player.mana_component.reset()
	_player.cooldowns.clear()

	menu._choose("persuade")

	await _settle()

	assert_str(_enemy.will_break_state).is_equal("yield")
	(
		assert_array(_floating_texts())
		. override_failure_message("a break driven through the turn panel announces like any other")
		. contains(["Vaine yields"])
	)
	(
		assert_object(_enemy.verb_telegraph_component.active_break_marker())
		. override_failure_message("the marker is not a real-time-only visual")
		. is_not_null()
	)


## D-GROUP's acceptance: twelve identical fodder read as one entry on the strip,
## yet every one of them still telegraphs and lands its own strike. Grouping is
## how the beat reads, never how many attacks it holds.
func test_twelve_identical_fodder_read_as_one_strip_entry_and_land_twelve_strikes() -> void:
	_retire_fixture_enemy()
	var fodder := _hostile_group(_arena, "husk", 12, Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)

	assert_int(turns.pending_attack_count(_player)).is_equal(12)
	var entries := turns.pending_strip_entries(_player)
	assert_int(entries.size()).is_equal(1)
	assert_int(entries[0][TurnBasedCombat.STRIP_COUNT_KEY]).is_equal(12)

	_player.verb_controller.resolve("dodge", {})

	var strikers := _strikers(EventSink.events())
	strikers.sort()
	var expected := _ids(fodder)
	expected.sort()
	assert_array(strikers).is_equal(expected)


## A twelfth member sharing the group's clock entry but standing out of strike
## range is not counted on the strip, does not swing and is not committed —
## exactly as a lone out-of-range hostile behaves.
func test_a_member_out_of_strike_range_does_not_act_as_part_of_the_group() -> void:
	_retire_fixture_enemy()
	var near := _hostile_group(_arena, "husk", 11, Vector2(40.0, 0.0))
	var straggler: EnemySquare = _hostile_group(_arena, "husk", 1, Vector2(180.0, 0.0))[0]
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	var straggler_next_at := straggler.next_at

	var entries := turns.pending_strip_entries(_player)
	assert_int(entries.size()).is_equal(1)
	assert_int(entries[0][TurnBasedCombat.STRIP_COUNT_KEY]).is_equal(11)
	assert_int(turns.pending_attack_count(_player)).is_equal(11)

	_player.verb_controller.resolve("dodge", {})

	var strikers := _strikers(EventSink.events())
	assert_int(strikers.size()).is_equal(near.size())
	assert_bool(strikers.has(straggler.actor_id)).is_false()
	assert_int(straggler.next_at).is_equal(straggler_next_at)


func test_a_different_archetype_or_speed_band_gets_its_own_pending_entry() -> void:
	_retire_fixture_enemy()
	_hostile_group(_arena, "husk", 12, Vector2(40.0, 0.0))
	_hostile_group(_arena, "choirmaster", 1, Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)

	assert_int(turns.pending_strip_entries(_player).size()).is_equal(2)


## The same twelve bodies, once as one horde and once as twelve archetypes the
## fold never joins (the pre-B4 rotation), take one identical decision and deal
## the player identical damage. Same ids, same speed, same seed: the archetype is
## the only difference, so grouping is the only thing that could move the total.
func test_the_same_twelve_at_the_pre_b4_rotation_deal_the_same_total_damage() -> void:
	_retire_fixture_enemy()
	_arena.run_state.run_seed = 20260927
	var horde := _hostile_group(_arena, "husk", 12, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)
	assert_int(_arena.turn_controller.pending_strip_entries(_player).size()).is_equal(1)
	_player.verb_controller.resolve("observe", {"target": horde[0]})
	var grouped_damage := _player.hp_max - _player.hp

	var rotation_arena: Arena = auto_free(TestSupport.make_arena())
	add_child(rotation_arena)
	rotation_arena.turn_controller.enabled = true
	rotation_arena.run_state.run_seed = 20260927
	var rotation_player: PlayerActor = auto_free(TestSupport.make_player())
	rotation_arena.actors.add_child(rotation_player, true)
	rotation_player.global_position = Vector2.ZERO
	var singles: Array[EnemySquare] = []
	for index: int in horde.size():
		var single: EnemySquare = auto_free(
			TestSupport.add_enemy_to_arena(
				rotation_arena, horde[index].actor_id, Vector2(40.0, 0.0)
			)
		)
		single.archetype = "husk-%d" % index
		singles.append(single)
	rotation_arena.turn_controller.begin_battle(rotation_player)
	(
		assert_int(rotation_arena.turn_controller.pending_strip_entries(rotation_player).size())
		. is_equal(12)
	)
	rotation_player.verb_controller.resolve("observe", {"target": singles[0]})
	var rotation_damage := rotation_player.hp_max - rotation_player.hp

	assert_float(grouped_damage).is_greater(0.0)
	assert_float(grouped_damage).is_equal_approx(rotation_damage, 0.001)


## Groups share no fate: a member that dies between its tell and its landing
## loses only its own strike, the same as a lone hostile does.
func test_a_group_members_death_between_prepare_and_resolve_does_not_affect_its_siblings() -> void:
	_retire_fixture_enemy()
	var trio := _hostile_group(_arena, "husk", 3, Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(3)
	var dead := trio[1]
	dead.hp = 0.0

	_player.verb_controller.resolve("dodge", {})

	var strikers := _strikers(EventSink.events())
	strikers.sort()
	var expected := [trio[0].actor_id, trio[2].actor_id]
	expected.sort()
	assert_array(strikers).is_equal(expected)


## The shared fixture's lone hostile has no archetype and would fold into a
## horde test's entries. Freed rather than only detached, so it is not left an
## orphan until the suite's teardown.
func _retire_fixture_enemy() -> void:
	_arena.actors.remove_child(_enemy)
	_enemy.free()


func _hostile_group(arena: Arena, archetype: String, count: int, at: Vector2) -> Array[EnemySquare]:
	var members := TestSupport.add_hostile_group(arena, archetype, 1.0, count, at)
	for member: EnemySquare in members:
		auto_free(member)
	return members


func _strikers(events: Array) -> Array:
	var strikers: Array = []
	for event: Dictionary in events:
		if str(event["verb"]) == "strike" and str(event["actor"]) != _player.actor_id:
			strikers.append(str(event["actor"]))
	return strikers


func _ids(bodies: Array[EnemySquare]) -> Array:
	var ids: Array = []
	for body: EnemySquare in bodies:
		ids.append(body.actor_id)
	return ids


func _button_text(menu: BattleActionMenu, verb: String) -> String:
	var button := menu._buttons.get(verb) as Button
	return "" if button == null else button.text


func _floating_texts() -> Array:
	var texts: Array = []
	for label in DamageNumbers.live_labels():
		texts.append(label.text)
	return texts


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
