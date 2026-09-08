extends GdUnitTestSuite

## The solo sandbox's new seam: a run can keep building past the bundled
## fixtures, events offer build choices, and death can trade one kind of power
## for another without requiring a live oracle.

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()


func test_generated_offline_floors_are_valid_and_scale_beyond_floor_two() -> void:
	var shallow := LocalFloorGenerator.build("world-1", 3, 12345)
	var deep := LocalFloorGenerator.build("world-1", 12, 12345)

	assert_array(ContractLoader.validate("floor", shallow)).is_empty()
	assert_array(ContractLoader.validate("floor", deep)).is_empty()
	assert_int(shallow["floor"]).is_equal(3)
	assert_int(deep["floor"]).is_equal(12)
	assert_int(deep["rooms"].size()).is_greater(shallow["rooms"].size())
	assert_int(deep["spawns"][0]["count"]).is_greater_equal(shallow["spawns"][0]["count"])
	assert_bool(deep["events"].size() >= 1).is_true()


func test_the_sandbox_cap_still_embeds_every_generated_room() -> void:
	var doc := LocalFloorGenerator.build("world-1", 9999, 12345)
	var built := FloorBuilder.build(doc)
	auto_free(built["root"])

	assert_int(doc["rooms"].size()).is_equal(26)
	assert_int(built["room_rects"].size()).is_equal(doc["rooms"].size())
	assert_bool(built["room_centers"].has(doc["boss"]["room"])).is_true()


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


func test_a_firepit_choice_restores_the_player_and_adds_a_build_upgrade() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)
	player.hp = 1.0
	player.stamina_component.current = 0.0
	var event := {
		"id": "event:test:firepit",
		"kind": "firepit",
		"title": "The Blue Fire",
		"text": "Rest.",
	}
	var choice: Dictionary = _arena.run_state.event_choices(event)[0]

	assert_bool(_arena.run_state.choose_event_option(event, choice["id"], player)).is_true()
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.stamina_component.current).is_equal_approx(
		player.stamina_component.stamina_params.max_stamina, 0.001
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

	var choices := _arena.run_state.event_choices(event)
	var leave: Dictionary = choices.back()
	assert_str(String(leave["id"])).is_equal("leave")
	assert_int(int(leave["cost_points"])).is_equal(0)
	assert_int(int(leave["cost_embers"])).is_equal(0)
	assert_bool(_arena.run_state.choose_event_option(event, "leave", null)).is_true()
	assert_bool(_arena.run_state.is_event_claimed(event["id"])).is_true()


func test_revisiting_a_cleared_floor_does_not_pay_the_reward_again() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:reward"))
	_arena.actors.add_child(player, true)
	_arena.floor_index = 3

	_arena._on_floor_clear()
	var points := _arena.run_state.upgrade_points
	var embers := _arena.run_state.embers
	var currency := player.carried_currency

	_arena.build_floor(LocalFloorGenerator.build("world-1", 3, 12345))
	_arena._on_floor_clear()

	assert_int(_arena.run_state.upgrade_points).is_equal(points)
	assert_int(_arena.run_state.embers).is_equal(embers)
	assert_int(player.carried_currency).is_equal(currency)


func test_rebirth_can_trade_an_llm_skill_for_a_return() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:rebirth"))
	_arena.actors.add_child(player, true)
	(
		SkillLedger
		. apply_grant(
			player.actor_id,
			TestSupport.make_skill({"id": "skill:rebirth", "proficiency": 50.0}),
		)
	)

	assert_bool(_arena.run_state.rebirth(player, "skill:rebirth")).is_true()
	var skill: Dictionary = SkillLedger.skills_for(player.actor_id)[0]
	assert_float(skill["proficiency"]).is_equal_approx(25.0, 0.001)
	assert_int(_arena.run_state.rebirths).is_equal(1)


func test_active_run_opens_rebirth_choices_and_returns_with_a_scar() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:rebirth-ui"))
	_arena.actors.add_child(player, true)
	_arena.handle_death(player)
	_arena.death_deadline_ms = Time.get_ticks_msec() - 1
	await get_tree().physics_frame
	await get_tree().process_frame

	var screen := player.rebirth_screen()
	assert_bool(screen != null).is_true()
	if screen == null:
		return
	assert_bool(screen.is_open()).is_true()
	assert_bool(_arena.complete_rebirth(player, "scar")).is_true()
	assert_bool(player.is_dead).is_false()
	assert_int(_arena.run_state.scars).is_equal(1)
