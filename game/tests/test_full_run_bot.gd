extends GdUnitTestSuite

## The full-run bot's policy is small enough to test without starting a second
## Godot process. These tests pin the contract it relies on: every generated
## room is named in a deterministic order, every pair is reachable through the
## builder's geometry, and choice selection never spends what the run cannot
## afford.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_generated_floor_rooms_have_a_deterministic_play_order() -> void:
	var first := LocalFloorGenerator.build("world-1", 8, 4242)
	var repeated := LocalFloorGenerator.build("world-1", 8, 4242)
	var ids := FullRunPolicy.run_room_ids(first)
	var expected: Array[String] = []
	var stairs_id := String(first["stairs_room"])
	for room: Dictionary in first["rooms"]:
		if String(room["id"]) != stairs_id:
			expected.append(String(room["id"]))
	expected.append(stairs_id)

	assert_array(ids).is_equal(FullRunPolicy.run_room_ids(repeated))
	assert_array(ids).is_equal(expected)
	assert_int(ids.size()).is_equal(first["rooms"].size())
	assert_str(ids[0]).is_equal("room:0")
	assert_str(ids.back()).is_equal(String(first["stairs_room"]))


## D-CADENCE: the walk ends at the stairs on every floor, whether or not there
## is a boss standing on them. Keyed off `boss.room`, a bossless floor dropped
## its ending from the route entirely rather than routing to it.
func test_the_play_order_ends_at_the_stairs_on_boss_and_bossless_floors_alike() -> void:
	for floor: int in [0, 4, 7, 10, 13, 20]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var ids := FullRunPolicy.run_room_ids(doc)
		var stairs_id := String(doc["stairs_room"])

		(
			assert_str(ids.back())
			. override_failure_message("floor %d: the walk does not end at the stairs" % floor)
			. is_equal(stairs_id)
		)
		assert_int(ids.size()).is_equal((doc["rooms"] as Array).size())
		assert_bool(doc.has("boss")).is_equal(floor > 0 and floor % 10 == 0)


func test_generated_floor_graph_has_a_route_between_every_play_target() -> void:
	for floor in [0, 1, 3, 8, 10, 24]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var built := FloorBuilder.build(doc)
		var ids := FullRunPolicy.run_room_ids(doc)
		for start_index in ids.size():
			for goal_index in ids.size():
				var route := FullRunPolicy.room_route(
					doc, built["room_centers"], ids[start_index], ids[goal_index]
				)
				assert_bool(route.size() >= 1).is_true()
				assert_str(route[0]).is_equal(ids[start_index])
				assert_str(route.back()).is_equal(ids[goal_index])
		auto_free(built["root"])


func test_strength_is_preferred_only_when_the_choice_is_affordable() -> void:
	var choices := [
		{
			"id": "executioner",
			"category": RunUpgrades.STRENGTH_CATEGORY,
			"cost_points": 1,
			"cost_embers": 1,
		},
		{
			"id": "quickstep",
			"category": RunUpgrades.DODGE_CATEGORY,
			"cost_points": 0,
			"cost_embers": 0,
		},
	]

	assert_str(FullRunPolicy.preferred_choice(choices, 1, 1)).is_equal("executioner")
	assert_str(FullRunPolicy.preferred_choice(choices, 0, 0)).is_equal("quickstep")


func test_same_seed_produces_the_same_room_routes() -> void:
	var first := LocalFloorGenerator.build("world-1", 12, 991)
	var second := LocalFloorGenerator.build("world-1", 12, 991)
	var first_built := FloorBuilder.build(first)
	var second_built := FloorBuilder.build(second)
	var first_ids := FullRunPolicy.run_room_ids(first)
	var second_ids := FullRunPolicy.run_room_ids(second)

	assert_array(first_ids).is_equal(second_ids)
	for index in first_ids.size():
		var first_route := FullRunPolicy.room_route(
			first, first_built["room_centers"], first_ids[0], first_ids[index]
		)
		var second_route := FullRunPolicy.room_route(
			second, second_built["room_centers"], second_ids[0], second_ids[index]
		)
		assert_array(first_route).is_equal(second_route)
	auto_free(first_built["root"])
	auto_free(second_built["root"])


## The end-of-run report is how a scripted descent says what the body it drove
## actually grew into. Read off `last_result` rather than stdout: the JSON line
## is `scripts/gameplay-test.sh`'s seam, not a suite's.
func test_the_end_of_run_report_includes_the_final_maximums() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	bot.actor = player
	add_child(bot)

	bot._finish(true, "test")

	assert_float(float(bot.last_result["hp_max"])).is_equal_approx(player.hp_max, 0.001)
	assert_float(float(bot.last_result["will_max"])).is_equal_approx(player.will_max, 0.001)
	(
		assert_float(float(bot.last_result["mana_max"]))
		. override_failure_message("the report reads the live pool, not a starting constant")
		. is_equal_approx(player.mana_component.mana_params.max_mana, 0.001)
	)


func test_the_end_of_run_report_reflects_growth_the_run_earned() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	bot.actor = player
	add_child(bot)
	var hp_max_start := player.hp_max
	player.apply_vitals({"hp_max_bonus": 30.0, "will_max_bonus": 0.0, "mana_max_bonus": 0.0})

	bot._finish(true, "test")

	(
		assert_float(float(bot.last_result["hp_max"]))
		. override_failure_message("a run that grew a body must report what it grew into")
		. is_equal_approx(hp_max_start + 30.0, 0.001)
	)


## The `FULL_RUN_VERB` line is how a measurement run reads mana and exhaustion
## per verb off stdout (#865). A pure formatter over a fixture event, so the
## columns a parser keys on are pinned without a model or a scene.
func test_the_verb_log_line_names_the_verb_and_the_bars_after_it() -> void:
	var event := {"actor": "player:1", "verb": "strike", "outcome": "success", "target": "e:1"}
	var vitals := {"hp_pct": 80.0, "mana": -8.0, "mana_pct": -8.0, "exhaustion": 4.4}

	var line := FullRunPolicy.verb_log_line(120, event, vitals)

	assert_str(line).is_equal(
		(
			"FULL_RUN_VERB frame=120 actor=player:1 verb=strike outcome=success target=e:1"
			+ " hp_pct=80.0 mana=-8.0 mana_pct=-8.0 exhaustion=4.4"
		)
	)


func test_the_verb_log_line_marks_a_targetless_verb() -> void:
	var event := {"actor": "player:1", "verb": "dodge", "outcome": "failure", "target": null}
	var vitals := {"hp_pct": 100.0, "mana": 0.0, "mana_pct": 0.0, "exhaustion": 0.0}

	assert_str(FullRunPolicy.verb_log_line(7, event, vitals)).contains("target=none")
