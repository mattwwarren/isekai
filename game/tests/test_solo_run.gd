extends GdUnitTestSuite

## The solo sandbox's new seam: a run can keep building past the bundled
## fixtures, events offer build choices, and a death ends the run holding only
## what the body chose to keep, without requiring a live oracle.

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_a_run_cannot_clear_or_collect_rewards_before_its_first_floor_loads() -> void:
	var points := _arena.run_state.upgrade_points
	var embers := _arena.run_state.embers

	assert_bool(_arena.is_floor_loaded()).is_false()
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	_arena._on_floor_clear()

	assert_bool(_arena.is_floor_cleared()).is_false()
	assert_int(_arena.run_state.upgrade_points).is_equal(points)
	assert_int(_arena.run_state.embers).is_equal(embers)


func test_generated_offline_floors_are_valid_and_scale_beyond_floor_two() -> void:
	var shallow := LocalFloorGenerator.build("world-1", 3, 12345)
	var deep := LocalFloorGenerator.build("world-1", 12, 12345)

	assert_array(ContractLoader.validate("floor", shallow)).is_empty()
	assert_array(ContractLoader.validate("floor", deep)).is_empty()
	assert_int(shallow["floor"]).is_equal(3)
	assert_int(deep["floor"]).is_equal(12)
	assert_int(deep["rooms"].size()).is_greater(shallow["rooms"].size())
	assert_int(deep["spawns"][0]["count"]).is_greater_equal(shallow["spawns"][0]["count"])
	for event: Dictionary in deep["events"]:
		assert_str(String(event["kind"])).is_equal(ContractVocabulary.MINIBOSS_EVENT_KIND)


func test_a_credited_kill_restores_the_killer_to_full_hp_once() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:wounded"))
	_arena.actors.add_child(player, true)
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:one", Vector2(64, 0))
	player.hp = 20.0

	_arena.run_state._record_hostile_defeat(enemy, 0, false, player)
	assert_float(player.hp).is_equal(player.hp_max)

	player.hp = 20.0
	_arena.run_state._record_hostile_defeat(enemy, 0, false, player)
	assert_float(player.hp).is_equal(20.0)


func test_combat_xp_levels_once_and_presents_sampled_upgrade_choices() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:level"))
	_arena.actors.add_child(player, true)

	assert_int(_arena.run_state.record_defeat("enemy:one", 0)).is_equal(17)
	assert_int(_arena.run_state.level).is_equal(1)
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_int(_arena.run_state.record_defeat("enemy:one", 0)).is_equal(0)

	# A fodder body pays a third (#1217), so level 2's 100 XP takes six of them.
	for body: String in ["two", "three", "four", "five"]:
		_arena.run_state.record_defeat("enemy:%s" % body, 0)
	assert_int(_arena.run_state.level).is_equal(1)
	_arena.run_state.record_defeat("enemy:six", 0)
	assert_int(_arena.run_state.level).is_equal(2)
	# A level-up awards points, not a pick; the pick it once raised is owed by hand.
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_dict(_arena.run_state.attribute_points[player.actor_id]).is_equal(
		{"ordinal": 1, "unspent": 3}
	)
	TestSupport.owe_level_up(_arena, player)
	assert_int(RunUpgrades.level_up_choices(_arena.run_state).size()).is_equal(3)

	var choice: Dictionary = RunUpgrades.level_up_choices(_arena.run_state)[0]
	var choice_id := String(choice["id"])
	assert_bool(_arena.run_level_up.choose_level_up(choice_id, player)).is_true()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_int(int(_arena.run_state.upgrade_levels[choice_id])).is_equal(1)


func test_a_maxed_level_up_can_be_cleared_and_dead_players_cannot_choose() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:level-cap"))
	_arena.actors.add_child(player, true)
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		_arena.run_state.upgrade_levels[String(definition["id"])] = RunState.MAX_UPGRADE_LEVEL
	TestSupport.owe_level_up(_arena, player)

	assert_str(String(RunUpgrades.level_up_choices(_arena.run_state)[0]["id"])).is_equal(
		RunUpgrades.REST_CHOICE_ID
	)
	assert_bool(_arena.run_level_up.choose_level_up(RunUpgrades.REST_CHOICE_ID, player)).is_true()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)

	TestSupport.owe_level_up(_arena, player)
	player.is_dead = true
	assert_bool(_arena.run_level_up.choose_level_up(RunUpgrades.REST_CHOICE_ID, player)).is_false()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(1)


func test_level_progression_survives_a_run_snapshot_round_trip() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:round-trip"))
	_arena.actors.add_child(player, true)
	_arena.run_state.add_experience(300)
	var snapshot := _arena.run_state.snapshot()

	_arena.run_state.level = 1
	_arena.run_state.experience = 0
	_arena.run_state.total_experience = 0
	_arena.run_state.level_ups_pending = {}
	_arena.run_state.attribute_points = {}
	_arena.run_state.apply_snapshot(snapshot)

	assert_int(_arena.run_state.level).is_equal(int(snapshot["level"]))
	assert_int(_arena.run_state.experience).is_equal(int(snapshot["experience"]))
	assert_dict(_arena.run_state.level_ups_pending).is_equal(snapshot["level_ups_pending"])
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_dict(_arena.run_state.attribute_points).is_equal(snapshot["attribute_points"])
	assert_dict(_arena.run_state.attribute_points[player.actor_id]).is_equal(
		{"ordinal": 2, "unspent": 6}
	)


func test_the_sandbox_cap_still_embeds_every_generated_room() -> void:
	var doc := LocalFloorGenerator.build("world-1", 9999, 12345)
	var built := FloorBuilder.build(doc)
	auto_free(built["root"])

	assert_int(doc["rooms"].size()).is_equal(26)
	assert_int(built["room_rects"].size()).is_equal(doc["rooms"].size())
	# Keyed on `stairs_room`, which every floor carries: 9999 is off the boss
	# cadence and has no boss room to look for (D-CADENCE).
	assert_bool(built["room_centers"].has(String(doc["stairs_room"]))).is_true()


func test_generated_floor_is_reproducible_but_a_new_seed_changes_it() -> void:
	var first := LocalFloorGenerator.build("world-1", 7, 12345)
	var repeated := LocalFloorGenerator.build("world-1", 7, 12345)
	var changed := LocalFloorGenerator.build("world-1", 7, 12346)

	assert_dict(first).is_equal(repeated)
	assert_dict(first).is_not_equal(changed)


func test_floor_loader_generates_floor_three_when_no_local_json_exists() -> void:
	_arena.floor_loader.configure("", "world-1", "", 12345)
	_arena.floor_loader.load_floor(3)

	assert_int(_arena.floor_index).is_equal(3)
	assert_str(_arena.last_floor_error()).is_empty()
	assert_bool(_arena.floor_state.floor_doc.has("events")).is_true()


func test_an_event_waits_until_its_room_is_safe() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:event-safety"))
	_arena.actors.add_child(player, true)
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["events"] = [
		{
			"id": "event:test:safety",
			"room": "room:1",
			"kind": "shop",
			"title": "The Quiet Counter",
			"text": "A small counter waits in the chamber.",
		}
	]
	_arena.build_floor(doc)
	var event: Dictionary = doc["events"][0]

	assert_bool(_arena._event_room_has_hostile(String(event["room"]))).is_true()
	assert_bool(_arena.activate_run_event(event, player)).is_false()

	for child in _arena.actors.get_children():
		if (
			child is EnemySquare
			and _arena.floor_state.room_rects[String(event["room"])].has_point(
				(child as EnemySquare).global_position
			)
		):
			(child as EnemySquare).hp = 0.0
	assert_bool(_arena._event_room_has_hostile(String(event["room"]))).is_false()


func test_a_firepit_choice_restores_the_player_and_adds_a_build_upgrade() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)
	player.hp = 1.0
	player.mana_component.current = 0.0
	var event := {
		"id": "event:test:firepit",
		"kind": "firepit",
		"title": "The Blue Fire",
		"text": "Rest.",
	}
	var choice: Dictionary = RunUpgrades.event_choices(_arena.run_state, event)[0]

	assert_bool(_arena.run_state.choose_event_option(event, choice["id"], player)).is_true()
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)
	assert_int(int(_arena.run_state.upgrade_levels[choice["id"]])).is_equal(1)
	assert_bool(_arena.run_state.is_event_claimed(event["id"])).is_true()


func test_an_unaffordable_shop_can_always_be_left() -> void:
	var event := {
		"id": "event:test:shop",
		"kind": "shop",
		"title": "The Counter",
		"text": "Nothing here is free.",
	}
	_arena.run_state.upgrade_points = 0
	_arena.run_state.embers = 0

	var choices := RunUpgrades.event_choices(_arena.run_state, event)
	var leave: Dictionary = choices.back()
	assert_str(String(leave["id"])).is_equal(RunUpgrades.LEAVE_CHOICE_ID)
	assert_int(int(leave["cost_points"])).is_equal(0)
	assert_int(int(leave["cost_embers"])).is_equal(0)
	(
		assert_bool(_arena.run_state.choose_event_option(event, RunUpgrades.LEAVE_CHOICE_ID, null))
		. is_true()
	)
	assert_bool(_arena.run_state.is_event_claimed(event["id"])).is_true()


func test_revisiting_a_cleared_floor_does_not_pay_the_reward_again() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:reward"))
	_arena.actors.add_child(player, true)
	_arena.build_floor(LocalFloorGenerator.build("world-1", 3, 12345))

	_arena._on_floor_clear()
	var points := _arena.run_state.upgrade_points
	var embers := _arena.run_state.embers
	var currency := player.carried_currency

	_arena.build_floor(LocalFloorGenerator.build("world-1", 3, 12345))
	_arena._on_floor_clear()
	await get_tree().process_frame

	assert_int(_arena.run_state.upgrade_points).is_equal(points)
	assert_int(_arena.run_state.embers).is_equal(embers)
	assert_int(player.carried_currency).is_equal(currency)


## Solo, letting go ends the run (D-DEATH, RFC 0007 B3): the next run starts
## from the top holding only the named skill, at the proficiency it had, and the
## First Loan is not offered on top of it.
func test_a_solo_let_go_ends_the_run_and_keeps_only_the_named_skill() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:let-go"))
	_arena.actors.add_child(player, true)
	_grant(player, "skill:kept", 42.0)
	_grant(player, "skill:lost", 18.0)
	TestSupport.down_player(self, player, 1000.0)

	_arena.turn_controller.request_downed_action(
		player.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:kept"])
	)
	await TestSupport.finish_death(self, _arena)

	assert_bool(player.is_game_over).is_true()
	assert_str(player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_LET_GO)
	assert_bool(_arena.run_state.is_active()).is_false()
	var kept := SkillLedger.skills_for(player.actor_id)
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal("skill:kept")
	assert_float(float(kept[0]["proficiency"])).is_equal_approx(42.0, 0.001)
	var next: PlayerActor = TestSupport.relaunch_run(self, [player])[0]
	(
		assert_bool(Arena.containing(next).run_state._origin_pending_for(next))
		. override_failure_message("the next run offers the First Loan beside the kept skill")
		. is_false()
	)
	assert_object(next.get_node_or_null(PlayerLocalSurfaces.ORIGIN_LAYER)).is_null()


## Solo, a body with nothing left dies without a panel and ends the run; the next
## run starts from its origin (D-LOAN) holding no skill.
func test_a_solo_nothing_left_death_ends_the_run_and_rearms_the_origin() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:nothing-left"))
	_arena.actors.add_child(player, true)
	_grant(player, "skill:spent", 0.0)
	player.hp_max = 1.0

	player.take_damage(1.0e6, "enemy:downer")
	assert_bool(player.is_dead).is_true()
	await TestSupport.finish_death(self, _arena)

	assert_bool(player.is_game_over).is_true()
	assert_str(player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_NO_SACRIFICE)
	assert_array(SkillLedger.skills_for(player.actor_id)).is_empty()
	var next: PlayerActor = TestSupport.relaunch_run(self, [player])[0]
	assert_bool(Arena.containing(next).run_state._origin_pending_for(next)).is_true()
	assert_object(next.get_node_or_null(PlayerLocalSurfaces.ORIGIN_LAYER)).is_not_null()


func _grant(player: PlayerActor, skill_id: String, proficiency: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(player.actor_id, skill)).is_true()
