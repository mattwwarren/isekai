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


## D-CADENCE as amended by #1043: a boss floor holds no pack to fight, and a
## miniboss's room holds none either, yet the walk still visits every room and
## ends at the stairs, where the boss stands on a boss floor.
func test_a_boss_floor_with_no_chambers_to_clear_still_walks_every_room_and_ends_at_the_boss_room(
) -> void:
	for floor: int in [10, 20]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var ids := FullRunPolicy.run_room_ids(doc)
		var stairs_id := String(doc["stairs_room"])
		assert_str(stairs_id).is_equal(String(doc["boss"]["room"]))
		assert_str(ids.back()).is_equal(stairs_id)
		var sorted_ids := ids.duplicate()
		sorted_ids.sort()
		var room_ids := FloorFixtures.room_ids_of(doc)
		room_ids.sort()
		assert_array(sorted_ids).is_equal(room_ids)
		for spawn: Dictionary in doc["spawns"]:
			assert_str(String(spawn["actor_kind"])).is_not_equal(FloorSpawner.HOSTILE_ACTOR_KIND)
		var built := FloorBuilder.build(doc)
		auto_free(built["root"])
		var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
		for start_id: String in ids:
			for goal_id: String in ids:
				var route := FullRunPolicy.room_route(
					doc, built["room_centers"], start_id, goal_id, paths
				)
				assert_str(route[0]).is_equal(start_id)
				assert_str(route.back()).is_equal(goal_id)
	for floor: int in [5, 15]:
		var builds := FloorFixtures.find_miniboss_builds(floor)
		(
			assert_array(builds)
			. override_failure_message("floor %d: no miniboss" % floor)
			. is_not_empty()
		)
		for build: Dictionary in builds:
			var doc: Dictionary = build["doc"]
			var ids := FullRunPolicy.run_room_ids(doc)
			assert_str(ids.back()).is_equal(String(doc["stairs_room"]))
			for room_id: String in build["rooms"]:
				(
					assert_array(ids)
					. override_failure_message("floor %d seed %d" % [floor, build["seed"]])
					. contains([room_id])
				)


## Every hop of every route is a corridor the builder drew, in either
## orientation: a route never crosses a loop edge it skipped (#864).
func test_generated_floor_graph_has_a_route_between_every_play_target() -> void:
	for floor in [0, 1, 3, 8, 10, 24]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var built := FloorBuilder.build(doc)
		var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
		var ids := FullRunPolicy.run_room_ids(doc)
		for start_index in ids.size():
			for goal_index in ids.size():
				var route := FullRunPolicy.room_route(
					doc, built["room_centers"], ids[start_index], ids[goal_index], paths
				)
				assert_bool(route.size() >= 1).is_true()
				assert_str(route[0]).is_equal(ids[start_index])
				assert_str(route.back()).is_equal(ids[goal_index])
				for hop in route.size() - 1:
					var a := route[hop]
					var b := route[hop + 1]
					(
						assert_bool(
							(
								paths.has(FloorBuilder.corridor_group_name(a, b))
								or paths.has(FloorBuilder.corridor_group_name(b, a))
							)
						)
						. override_failure_message(
							"floor %d: %s -> %s has no corridor" % [floor, a, b]
						)
						. is_true()
					)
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
			first,
			first_built["room_centers"],
			first_ids[0],
			first_ids[index],
			first_built[FloorBuilder.PATHS_KEY]
		)
		var second_route := FullRunPolicy.room_route(
			second,
			second_built["room_centers"],
			second_ids[0],
			second_ids[index],
			second_built[FloorBuilder.PATHS_KEY]
		)
		assert_array(first_route).is_equal(second_route)
	auto_free(first_built["root"])
	auto_free(second_built["root"])


## A routed edge is one the builder drew a corridor for. Pure policy: the
## centres are typed in and the paths are made by hand, one two-point polyline per
## document edge, so only which keys `corridor_paths` holds is under test.
func test_routed_edges_are_the_document_edges_with_a_drawn_corridor() -> void:
	var doc := FloorFixtures.make_blocked_aligned_loop_doc()
	var edges: Array = doc["edges"]
	var with_loop := _hand_paths(doc, true)
	var without_loop := _hand_paths(doc, false)

	assert_array(FullRunPolicy.routed_edges(doc, with_loop)).is_equal(edges)
	assert_array(FullRunPolicy.routed_edges(doc, without_loop)).is_equal(edges.slice(0, 5))


## The control: with the aligned loop edge room:3 -> room:5 routed, the aligned
## pass takes it as a one-hop shortcut; with it skipped, the route is the long
## way round over the tree, so the paths argument is what the route reads.
func test_a_route_never_takes_a_loop_edge_the_builder_skipped() -> void:
	var doc := FloorFixtures.make_blocked_aligned_loop_doc()
	var centers := _blocked_aligned_centers()

	(
		assert_array(
			FullRunPolicy.room_route(doc, centers, "room:5", "room:3", _hand_paths(doc, true))
		)
		. is_equal(["room:5", "room:3"])
	)
	(
		assert_array(
			FullRunPolicy.room_route(doc, centers, "room:5", "room:3", _hand_paths(doc, false))
		)
		. is_equal(["room:5", "room:4", "room:0", "room:2", "room:3"])
	)


## The same document on the real builder: its aligned loop edge runs into
## room:2's doorless left wall, so the builder skips it and the bot goes round.
func test_the_builder_skips_a_blocked_aligned_loop_edge_and_the_route_goes_round() -> void:
	var doc := FloorFixtures.make_blocked_aligned_loop_doc()
	var built := FloorFixtures.build_floor(self, doc)
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]

	assert_bool(paths.has(FloorBuilder.corridor_group_name("room:3", "room:5"))).is_false()
	(
		assert_array(
			FullRunPolicy.room_route(doc, built["room_centers"], "room:5", "room:3", paths)
		)
		. is_equal(["room:5", "room:4", "room:0", "room:2", "room:3"])
	)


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
	(
		assert_float(float(bot.last_result["body_max"]))
		. override_failure_message("the report reads the live body pool too")
		. is_equal_approx(player.body_component.body_params.max_body, 0.001)
	)


func test_the_end_of_run_report_reflects_growth_the_run_earned() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	bot.actor = player
	add_child(bot)
	var hp_max_start := player.hp_max
	player.apply_vitals(LinkSupport.make_vitals(30.0, 0.0, 0.0, null, 12.0))

	bot._finish(true, "test")

	assert_float(float(bot.last_result["body_max"])).is_equal_approx(150.0 + 12.0, 0.001)

	(
		assert_float(float(bot.last_result["hp_max"]))
		. override_failure_message("a run that grew a body must report what it grew into")
		. is_equal_approx(hp_max_start + 30.0, 0.001)
	)


## `FloorFixtures.make_blocked_aligned_loop_doc()`'s room centres, typed in from
## the builder's embedding of it.
static func _blocked_aligned_centers() -> Dictionary:
	return {
		"room:0": Vector2(0, 0),
		"room:1": Vector2(256, 0),
		"room:2": Vector2(0, 256),
		"room:3": Vector2(288, 256),
		"room:4": Vector2(-240, 0),
		"room:5": Vector2(-240, 256),
	}


## A hand-made `corridor_paths` for `doc`: every edge's group name, its loop edge
## (the last) only when `with_loop`.
static func _hand_paths(doc: Dictionary, with_loop: bool) -> Dictionary:
	var centers := _blocked_aligned_centers()
	var edges: Array = doc["edges"]
	var paths: Dictionary = {}
	for index in edges.size():
		if index == edges.size() - 1 and not with_loop:
			continue
		var a := String(edges[index][0])
		var b := String(edges[index][1])
		paths[FloorBuilder.corridor_group_name(a, b)] = PackedVector2Array([centers[a], centers[b]])
	return paths


## The `FULL_RUN_VERB` line is how a measurement run reads mana and exhaustion
## per verb off stdout (#865). A pure formatter over a fixture event, so the
## columns a parser keys on are pinned without a model or a scene.
func test_the_verb_log_line_names_the_verb_and_the_bars_after_it() -> void:
	var event := {"actor": "player:1", "verb": "strike", "outcome": "success", "target": "e:1"}
	var vitals := {
		"hp_pct": 80.0,
		"mana": -8.0,
		"mana_pct": -8.0,
		"exhaustion": 4.4,
		"body": -12.0,
		"body_pct": -8.0
	}

	var line := FullRunPolicy.verb_log_line(120, event, vitals)

	(
		assert_str(line)
		. is_equal(
			(
				"FULL_RUN_VERB frame=120 actor=player:1 verb=strike outcome=success target=e:1"
				+ " hp_pct=80.0 mana=-8.0 mana_pct=-8.0 exhaustion=4.4 body=-12.0 body_pct=-8.0 skills_fired=0"
			)
		)
	)


func test_the_verb_log_line_counts_the_skills_the_event_fired_and_keeps_the_old_prefix() -> void:
	var event := {
		"actor": "player:1",
		"verb": "strike",
		"outcome": "success",
		"target": "e:1",
		"skills_fired": ["a", "b"],
	}
	var vitals := {
		"hp_pct": 80.0,
		"mana": 1.0,
		"mana_pct": 1.0,
		"exhaustion": 0.0,
		"body": 2.0,
		"body_pct": 2.0
	}

	var line := FullRunPolicy.verb_log_line(5, event, vitals)

	assert_str(line).ends_with(" skills_fired=2")
	assert_str(line).starts_with(
		"FULL_RUN_VERB frame=5 actor=player:1 verb=strike outcome=success target=e:1 hp_pct=80.0"
	)


func test_the_verb_log_line_marks_a_targetless_verb() -> void:
	var event := {"actor": "player:1", "verb": "dodge", "outcome": "failure", "target": null}
	var vitals := {"hp_pct": 100.0, "mana": 0.0, "mana_pct": 0.0, "exhaustion": 0.0}

	assert_str(FullRunPolicy.verb_log_line(7, event, vitals)).contains("target=none")
	assert_str(FullRunPolicy.verb_log_line(7, event, vitals)).contains("body=0.0 body_pct=0.0")


func test_presented_events_keeps_only_the_events_the_game_presents() -> void:
	# #1176: a stored floor may name a retired kind, which has no trigger, so the bot must skip it.
	var events := [
		{"id": "event:1:0", "room": "room:1", "kind": "shop"},
		{"id": "event:1:1", "room": "room:2", "kind": "firepit"},
		{"id": "event:1:2", "room": "room:3", "kind": "social"},
		{"id": "event:1:3", "room": "room:4", "kind": "miniboss"},
	]
	assert_array(FullRunPolicy.presented_events({"events": events})).is_equal([events[3]])
	assert_array(FullRunPolicy.presented_events({})).is_empty()
	(
		assert_array(FullRunPolicy.presented_events({"events": [events[0], events[1], events[2]]}))
		. is_empty()
	)
	for run_seed: int in [1, 2, 3]:
		var generated := LocalFloorGenerator.build("world-1", 5, run_seed)
		var presented := FullRunPolicy.presented_events(generated)
		for event: Dictionary in generated.get("events", []):
			assert_bool(presented.has(event)).is_equal(RunEventTrigger.is_presented(event))


## One decision of the opt-in defence, with every verb usable unless `overrides` says so.
func _defence(memory: Dictionary, overrides := {}) -> String:
	return FullRunPolicy.defence_verb(
		memory,
		bool(overrides.get("opening", false)),
		bool(overrides.get("tell", true)),
		bool(overrides.get("can_dodge", true)),
		bool(overrides.get("can_block", true))
	)


## #1282: dodge and block take turns, and between two answers the bot gets one decision
## of its own, so defending never stops the run.
func test_the_defence_alternates_and_never_answers_twice_running() -> void:
	var memory := {}
	var verbs: Array = []
	for _decision: int in 6:
		verbs.append(_defence(memory))
	assert_array(verbs).is_equal(["dodge", "", "block", "", "dodge", ""])


func test_a_held_opening_is_struck_before_a_tell_is_answered() -> void:
	var memory := {}
	assert_str(_defence(memory, {"opening": true})).is_equal("strike")
	assert_str(_defence(memory)).is_equal("dodge")
	assert_str(_defence(memory, {"opening": true})).is_equal("strike")
	# The strike was the decision between two answers.
	assert_str(_defence(memory)).is_equal("block")


func test_an_unusable_answer_falls_to_the_other_and_the_turn_passes_on() -> void:
	var memory := {}
	assert_str(_defence(memory, {"can_dodge": false})).is_equal("block")
	assert_str(_defence(memory)).is_empty()
	assert_str(_defence(memory)).is_equal("dodge")
	assert_str(_defence(memory)).is_empty()
	assert_str(_defence(memory, {"can_block": false})).is_equal("dodge")


func test_with_no_tell_or_no_usable_answer_the_defence_stands_aside() -> void:
	var memory := {}
	assert_str(_defence(memory, {"tell": false})).is_empty()
	assert_str(_defence(memory, {"can_dodge": false, "can_block": false})).is_empty()
	# Neither was an answer, so the next tell is still answered, dodge first.
	assert_str(_defence(memory)).is_equal("dodge")


## A player and one hostile in strike reach, on an arena with the clock on.
func _stand_fight() -> Dictionary:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	auto_free(fight["player"])
	auto_free(fight["enemy"])
	fight["arena"] = arena
	return fight


func test_only_a_standing_hostiles_pending_blow_at_this_body_is_a_tell() -> void:
	var fight := _stand_fight()
	var arena: Arena = fight["arena"]
	var player: PlayerActor = fight["player"]
	var enemy: EnemySquare = fight["enemy"]
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	arena.actors.add_child(other, true)
	other.global_position = Vector2(40.0, 40.0)
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_false()

	assert_bool(enemy.prepare_turn_attack(other)).is_true()
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_false()
	enemy.cancel_turn_attack()

	assert_bool(enemy.prepare_turn_attack(player)).is_true()
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_true()
	# Dead or soothed, its blow never lands.
	enemy.disposition = 1.0
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_false()
	enemy.disposition = -1.0
	enemy.hp = 0.0
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_false()
	enemy.hp = 1.0
	enemy.cancel_turn_attack()
	# The real-time wind-up alone is not the turn clock's tell.
	enemy.begin_telegraph(0, player)
	assert_bool(FullRunTargets.pending_tell(arena, player)).is_false()


func test_the_oldest_opening_on_a_standing_hostile_in_reach_is_the_one_struck() -> void:
	var fight := _stand_fight()
	var arena: Arena = fight["arena"]
	var player: PlayerActor = fight["player"]
	var first: EnemySquare = fight["enemy"]
	var second: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:second", Vector2(-40.0, 0.0))
	)
	second.set_physics_process(false)
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_null()

	# A turned persona can be answered too, and is not a hostile square.
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(arena, "npc:turned", Vector2(0.0, 40.0))
	)
	player.opening_component.record(npc)
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_null()

	player.opening_component.record(first)
	player.opening_component.record(second)
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_same(first)
	first.global_position = Vector2(2000.0, 0.0)
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_same(second)
	second.disposition = 1.0
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_null()
	second.disposition = -1.0
	second.hp = 0.0
	assert_object(FullRunTargets.open_hostile_in_reach(arena, player)).is_null()


func test_a_verb_can_answer_only_when_it_is_ready_and_paid_for() -> void:
	var player: PlayerActor = _stand_fight()["player"]
	var body := player.body_component
	for verb: String in [VerbParams.STRIKE, VerbParams.DODGE, VerbParams.BLOCK]:
		assert_bool(FullRunTargets.can_answer(player, verb)).is_true()
		player.cooldowns[verb] = player.turn_count + 1
		assert_bool(FullRunTargets.can_answer(player, verb)).is_false()
		player.cooldowns.clear()

	# Dodge costs 22 and a block parries on 10: between them only the block is paid for,
	# and an opening is struck whatever the pool holds.
	body.current = 15.0
	assert_bool(FullRunTargets.can_answer(player, VerbParams.DODGE)).is_false()
	assert_bool(FullRunTargets.can_answer(player, VerbParams.BLOCK)).is_true()
	body.current = 0.0
	assert_bool(FullRunTargets.can_answer(player, VerbParams.BLOCK)).is_false()
	assert_bool(FullRunTargets.can_answer(player, VerbParams.STRIKE)).is_true()

	body.reset()
	player.stagger(1000)
	for verb: String in [VerbParams.STRIKE, VerbParams.DODGE, VerbParams.BLOCK]:
		assert_bool(FullRunTargets.can_answer(player, verb)).is_false()


## A bot over `_stand_fight`'s bodies that never ticks, so a case asks it for one decision.
func _bot_in(fight: Dictionary) -> FullRunBot:
	EventSink.clear()
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.actor = fight["player"]
	bot._arena = fight["arena"]
	return bot


## `[verb, target]` of the player's last Event.
func _last_decision() -> Array:
	var event: Dictionary = EventSink.events().back()
	return [event["verb"], event["target"]]


func test_the_defence_strikes_the_opened_body_and_answers_when_it_cannot() -> void:
	var fight := _stand_fight()
	var arena: Arena = fight["arena"]
	var player: PlayerActor = fight["player"]
	var opened: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:opened", Vector2(-60.0, 0.0))
	)
	opened.set_physics_process(false)
	var bot := _bot_in(fight)
	player.opening_component.record(opened)
	assert_bool(opened.prepare_turn_attack(player)).is_true()

	# Farther than the other hostile, and struck because it is the open one.
	assert_bool(bot._defend()).is_true()
	assert_array(_last_decision()).is_equal(["strike", "enemy:opened"])
	# A strike that is not ready is not pressed: the tell is answered instead.
	player.cooldowns[VerbParams.STRIKE] = player.turn_count + 1
	assert_bool(bot._defend()).is_true()
	assert_str(_last_decision()[0]).is_equal("dodge")
	EventSink.clear()


func test_the_defence_takes_no_decision_with_nothing_to_answer() -> void:
	var bot := _bot_in(_stand_fight())
	assert_bool(bot._defend()).is_false()
	assert_array(EventSink.events()).is_empty()
