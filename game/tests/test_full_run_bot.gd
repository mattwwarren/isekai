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
	var ids := FullRunBot.run_room_ids(first)
	var expected: Array[String] = []
	var boss_id := String(first["boss"]["room"])
	for room: Dictionary in first["rooms"]:
		if String(room["id"]) != boss_id:
			expected.append(String(room["id"]))
	expected.append(boss_id)

	assert_array(ids).is_equal(FullRunBot.run_room_ids(repeated))
	assert_array(ids).is_equal(expected)
	assert_int(ids.size()).is_equal(first["rooms"].size())
	assert_str(ids[0]).is_equal("room:0")
	assert_str(ids.back()).is_equal(String(first["boss"]["room"]))


func test_generated_floor_graph_has_a_route_between_every_play_target() -> void:
	for floor in [0, 1, 3, 8, 24]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var built := FloorBuilder.build(doc)
		var ids := FullRunBot.run_room_ids(doc)
		for start_index in ids.size():
			for goal_index in ids.size():
				var route := FullRunBot.room_route(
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
			"category": "strength",
			"cost_points": 1,
			"cost_embers": 1,
		},
		{
			"id": "quickstep",
			"category": "dodge",
			"cost_points": 0,
			"cost_embers": 0,
		},
	]

	assert_str(FullRunBot.preferred_choice(choices, 1, 1)).is_equal("executioner")
	assert_str(FullRunBot.preferred_choice(choices, 0, 0)).is_equal("quickstep")


func test_same_seed_produces_the_same_room_routes() -> void:
	var first := LocalFloorGenerator.build("world-1", 12, 991)
	var second := LocalFloorGenerator.build("world-1", 12, 991)
	var first_built := FloorBuilder.build(first)
	var second_built := FloorBuilder.build(second)
	var first_ids := FullRunBot.run_room_ids(first)
	var second_ids := FullRunBot.run_room_ids(second)

	assert_array(first_ids).is_equal(second_ids)
	for index in first_ids.size():
		var first_route := FullRunBot.room_route(
			first, first_built["room_centers"], first_ids[0], first_ids[index]
		)
		var second_route := FullRunBot.room_route(
			second, second_built["room_centers"], second_ids[0], second_ids[index]
		)
		assert_array(first_route).is_equal(second_route)
	auto_free(first_built["root"])
	auto_free(second_built["root"])
