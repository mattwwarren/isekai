extends GdUnitTestSuite

## The wanderer roster over an offline arena (RFC 0019 B2, D-WANDER). A persona
## whose floor-document entry carries a `kind` is a wanderer: the roster lays its
## run state over the immutable floor documents (D-FLOOR), steps it once per real
## floor transition with the seeded stream, and stands its body only on a floor
## the party has cleansed. Nothing here hits a model.
##
## The wanderer's home is floor 2; floors 0 and 1 below it are cleansed on the
## way, so it has a neighbour to step to. The two-room fixture floors hold one
## hostile each, which `FloorFixtures.cleanse` kills through the real death path.

const WANDERER := "persona:w:0"
const WANDERER_BODY := "npc:persona:w:0"
const FIXED := "persona:n:0"
const FIXED_BODY := "npc:persona:n:0"
const RUMOR_HELD := "rumor:w:0"
const RUMOR_OTHER := "rumor:w:1"
const HOME := 2
const SEED := 4242
const SEED_SEARCH := 40
const KILLER := "player:w"

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = _fresh_arena(SEED)


func after_test() -> void:
	EventSink.clear()
	# A floor left behind is retired with `queue_free`; one frame runs the queue.
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


# --- Registration -----------------------------------------------------------


func test_a_persona_with_kind_is_registered_and_one_without_is_not() -> void:
	var doc := FloorFixtures.make_wanderer_floor_doc(0, [FloorFixtures.wanderer_persona(WANDERER)])
	(doc["personas"] as Array).append(TestSupport.make_persona(FIXED, "Fixed"))
	(doc["spawns"] as Array).append(FloorFixtures.make_persona_spawn("room:1", FIXED))

	_arena.build_floor(doc)

	assert_array(_roster().wanderer_ids()).contains_exactly([WANDERER])
	assert_bool(WandererRoster.is_wanderer(FloorFixtures.wanderer_persona(WANDERER))).is_true()
	assert_bool(WandererRoster.is_wanderer(TestSupport.make_persona(FIXED, "Fixed"))).is_false()
	# The D-NPC path is untouched: the plain persona is stood by the spawner.
	assert_object(_arena.actor_for_id(FIXED_BODY)).is_not_null()
	assert_object(_arena.actor_for_id(WANDERER_BODY)).is_null()


func test_a_kind_persona_no_spawn_references_is_not_registered() -> void:
	var doc := FloorFixtures.make_two_room_floor_doc(0)
	(doc["personas"] as Array).append(FloorFixtures.wanderer_persona(WANDERER))

	_arena.build_floor(doc)

	assert_array(_roster().wanderer_ids()).is_empty()


## R2: a wanderer becomes known when its home floor's document is first built or
## when the loader's `refresh_loaded` delivers one that names it. Nothing fetches
## documents ahead.
func test_a_wanderer_named_by_a_refreshed_document_is_registered() -> void:
	_arena.build_floor(FloorFixtures.make_two_room_floor_doc(0))
	assert_array(_roster().wanderer_ids()).is_empty()

	_arena.floor_loader.refresh_loaded.emit(
		FloorFixtures.make_wanderer_floor_doc(0, [FloorFixtures.wanderer_persona(WANDERER)])
	)

	assert_array(_roster().wanderer_ids()).contains_exactly([WANDERER])
	assert_int(_roster().floor_of(WANDERER)).is_equal(0)
	assert_object(_body()).is_null()
	assert_bool(FloorFixtures.cleanse(_arena)).is_true()
	assert_object(_body()).is_not_null()


## `NPCSquare` resolves each of a persona's rumor ids with `rumor_pool.get(id)`,
## so the roster keeps its rumors as a Dictionary keyed by rumor id, holding only
## the entries the persona names. An Array would silently give the body none.
func test_the_roster_keeps_rumors_as_a_dictionary_keyed_by_rumor_id() -> void:
	var persona := FloorFixtures.wanderer_persona(WANDERER)
	persona["rumors"] = [RUMOR_HELD]
	var doc := FloorFixtures.make_wanderer_floor_doc(0, [persona])
	doc["rumors"] = [
		{"id": RUMOR_HELD, "text": "The stair keeps its own counsel."},
		{"id": RUMOR_OTHER, "text": "Nobody here holds this one."},
	]

	_arena.build_floor(doc)
	FloorFixtures.cleanse(_arena)

	var kept: Variant = _roster()._wanderers[WANDERER]["rumors"]
	assert_bool(kept is Dictionary).is_true()
	assert_array((kept as Dictionary).keys()).contains_exactly([RUMOR_HELD])
	var body := _body()
	assert_object(body).is_not_null()
	assert_int(body.rumors.size()).is_equal(1)
	assert_str(String(body.rumors[0]["id"])).is_equal(RUMOR_HELD)


# --- Acceptance 1: never on an uncleansed floor -----------------------------


func test_no_wanderer_body_on_an_uncleansed_floor() -> void:
	_enter(_arena, HOME)

	assert_bool(_arena.floor_state.is_floor_cleansed(HOME)).is_false()
	assert_object(_body()).is_null()
	assert_array(_roster().wanderer_ids()).contains_exactly([WANDERER])


func test_wanderer_appears_when_its_floor_is_cleansed() -> void:
	_enter(_arena, 0, true)
	_enter(_arena, 1, true)
	_enter(_arena, HOME)
	assert_object(_body()).is_null()

	assert_bool(FloorFixtures.cleanse(_arena)).is_true()

	var body := _body()
	assert_object(body).is_not_null()
	assert_str(body.persona_id).is_equal(WANDERER)
	assert_str(body.actor_id).is_equal(WANDERER_BODY)
	assert_int(_roster().floor_of(WANDERER)).is_equal(HOME)


## Arriving on a floor that is already cleansed stands the wanderer at arrival,
## with no clear flip to wait for.
func test_a_wanderer_stands_at_arrival_on_a_floor_already_cleansed() -> void:
	_enter(_arena, HOME, true)
	_arena.build_floor(_doc(HOME + 1))

	_arena.build_floor(_doc(HOME))

	assert_object(_body()).is_not_null()


func test_never_present_on_an_uncleansed_floor_over_many_seeds_and_transitions() -> void:
	for run_seed in [1, 2, 3, 4, 5]:
		var arena := _fresh_arena(run_seed)
		# Its own home stays uncleansed, so it has to step out of it (R1) to be
		# seen at all, and every floor it walks into must be a cleansed one.
		_enter(arena, 0, true)
		_enter(arena, 1, true)
		_enter(arena, HOME)
		_assert_only_on_cleansed_floors(arena, run_seed)
		for floor in [3, 4, 3, 2, 1, 0, 1, 2, 3, 2, 1, 2, 3, 4]:
			arena.build_floor(_doc(floor))
			_assert_only_on_cleansed_floors(arena, run_seed)
		_discard(arena)


# --- Stepping ---------------------------------------------------------------


func test_a_wanderer_steps_only_to_adjacent_cleansed_floors() -> void:
	for run_seed in [1, 2, 3]:
		var arena := _fresh_arena(run_seed)
		for floor in [0, 1, HOME, 3]:
			_enter(arena, floor, true)
		for floor in [2, 3, 2, 1, 2, 1, 0, 1, 2, 3, 2, 3]:
			var before := arena.wanderer_roster.floor_of(WANDERER)
			arena.build_floor(_doc(floor))
			var after := arena.wanderer_roster.floor_of(WANDERER)
			assert_int(absi(after - before)).is_less_equal(1)
			if after != before:
				assert_bool(arena.floor_state.is_floor_cleansed(after)).is_true()
		_discard(arena)


## A neighbour that is not cleansed is never entered: floor 3 stays uncleansed
## while the party walks floors 0 to 3, so the wanderer on 2 never goes there.
func test_never_steps_into_an_uncleansed_floor() -> void:
	for run_seed in range(1, 9):
		var arena := _fresh_arena(run_seed)
		for floor in [0, 1, HOME]:
			_enter(arena, floor, true)
		for floor in [3, 2, 3, 2, 3, 1, 3, 2, 3]:
			arena.build_floor(_doc(floor))
			assert_int(arena.wanderer_roster.floor_of(WANDERER)).is_not_equal(3)
		_discard(arena)


func test_step_is_seeded_and_repeatable_across_arenas() -> void:
	var path := [3, 2, 1, 2, 3, 2, 1, 0, 1, 2, 3, 2, 1, 2]
	var first := _trajectory(SEED, path)
	var second := _trajectory(SEED, path)

	assert_array(second).is_equal(first)
	var moved := false
	for floor: int in first:
		moved = moved or floor != HOME
	assert_bool(moved).override_failure_message("the wanderer never stepped").is_true()


func test_a_rebuild_of_the_same_floor_does_not_step() -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	var ordinal: int = _roster()._transitions

	for _i in 12:
		_arena.build_floor(_doc(HOME))

	assert_int(_roster()._transitions).is_equal(ordinal)
	assert_int(_roster().floor_of(WANDERER)).is_equal(HOME)


func test_first_build_does_not_step() -> void:
	_arena.build_floor(_doc(HOME))

	assert_int(_roster().floor_of(WANDERER)).is_equal(HOME)
	assert_int(_roster()._transitions).is_equal(0)


## The transition that registers a wanderer is not one it steps on, whichever
## stream the run was seeded with, even with cleansed neighbours to step to.
func test_a_newly_registered_wanderer_does_not_step_on_its_first_transition() -> void:
	for run_seed in range(1, 9):
		var arena := _fresh_arena(run_seed)
		_enter(arena, 0, true)
		_enter(arena, 1, true)
		_enter(arena, HOME)
		assert_int(arena.wanderer_roster.floor_of(WANDERER)).is_equal(HOME)
		_discard(arena)


# --- Death and backfill -----------------------------------------------------


func test_a_killed_wanderer_stays_dead_across_leave_return_and_steps() -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_kill_wanderer(_arena)

	for floor in [3, 2, 1, 2, 3, 2, 1, 0, 1, 2]:
		_arena.build_floor(_doc(floor))
		assert_object(_body()).is_null()

	assert_array(_roster().snapshot()["wanderers"]).is_empty()
	assert_int(_roster().floor_of(WANDERER)).is_equal(HOME)
	assert_bool(_arena.floor_state.is_spawn_dead(HOME, WANDERER_BODY)).is_true()


## No backfill: nothing the roster or the spawner is asked to do stands a dead
## wanderer up again, whatever document names it.
func test_a_killed_wanderer_is_never_respawned_by_apply_refresh_or_a_re_registered_document(
) -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_kill_wanderer(_arena)
	var doc := _doc(HOME)

	_arena.floor_spawner.apply_refresh(doc)
	_arena.floor_loader.refresh_loaded.emit(doc)
	_roster().register_floor(doc)
	_roster().spawn_present()

	assert_object(_body()).is_null()
	assert_array(_roster().wanderer_ids()).contains_exactly([WANDERER])


func test_a_killed_non_wanderer_persona_behaves_as_before() -> void:
	var doc := FloorFixtures.make_two_room_floor_doc(0)
	(doc["personas"] as Array).append(TestSupport.make_persona(FIXED, "Fixed"))
	(doc["spawns"] as Array).append(FloorFixtures.make_persona_spawn("room:1", FIXED))
	_arena.build_floor(doc)
	var npc := _arena.actor_for_id(FIXED_BODY)
	assert_object(npc).is_not_null()
	npc.take_damage(npc.hp_max * 2.0, KILLER)
	_arena.actors.remove_child(npc)
	npc.free()

	_arena.build_floor(_doc(1))
	_arena.build_floor(doc)

	assert_object(_arena.actor_for_id(FIXED_BODY)).is_null()
	assert_bool(_arena.floor_state.is_spawn_dead(0, FIXED_BODY)).is_true()
	assert_array(_roster().wanderer_ids()).is_empty()


# --- Placement (#1034) ------------------------------------------------------


## The stairs down stand at the centre of `room:1`, and bodies are put on the
## first candidates, so the wanderer has to be walked past all of them.
func test_an_arriving_wanderer_never_lands_within_a_tile_of_a_body_or_a_trigger() -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, floor != HOME)
	var center: Vector2 = _arena.floor_state.room_centers["room:1"]
	var crowd := [center]
	for index in 3:
		crowd.append(center + FloorSpawner.ENTRY_SPAWN_OFFSETS[index])
	for index in crowd.size():
		auto_free(TestSupport.add_npc_to_arena(_arena, "npc:decoy:%d" % index, crowd[index]))

	assert_bool(FloorFixtures.cleanse(_arena)).is_true()

	var body := _body()
	assert_object(body).is_not_null()
	for child in _arena.actors.get_children():
		if child is Actor and child != body:
			(
				assert_float(body.global_position.distance_to((child as Actor).global_position))
				. is_greater_equal(Arena.TILE_PX)
			)
	for point: Vector2 in _arena.floor_state.trigger_points():
		assert_float(body.global_position.distance_to(point)).is_greater_equal(Arena.TILE_PX)


## A wanderer that stepped down (to a deeper floor) arrives in that floor's entry
## room, and one that stepped up in its stairs room: the stair geometry.
func test_a_wanderer_arrives_in_the_entry_room_after_stepping_down_and_the_stairs_room_up() -> void:
	(
		assert_bool(
			_arrives_by(WandererRoster.ENTRY_ARRIVAL, "room:0", [3, 2, 3, 2, 3, 2, 3, 2, 3])
		)
		. is_true()
	)
	(
		assert_bool(
			_arrives_by(WandererRoster.STAIRS_ARRIVAL, "room:1", [1, 2, 1, 2, 1, 2, 1, 2, 1])
		)
		. is_true()
	)


# --- Snapshot ---------------------------------------------------------------


func test_the_snapshot_lists_every_cleansed_floor_up_to_the_deepest_arrival_even_after_ascending(
) -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_arena.build_floor(_doc(1))
	_arena.build_floor(_doc(0))

	var snapshot := _roster().snapshot()

	assert_array(snapshot["cleansed"]).is_equal([0, 1, HOME])
	var listed: Array = snapshot["wanderers"]
	assert_int(listed.size()).is_equal(1)
	assert_str(String(listed[0][0])).is_equal(WANDERER)
	assert_int(int(listed[0][1])).is_equal(_roster().floor_of(WANDERER))


# --- Lifecycle and guards ---------------------------------------------------


func test_end_run_clears_the_roster() -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_arena.floor_state.end_run()

	_roster().end_run()

	assert_array(_roster().wanderer_ids()).is_empty()
	assert_dict(_roster().snapshot()).is_equal({"wanderers": [], "cleansed": []})


## R5: a wanderer's lifetime is the run's, with no scene reload in between.
func test_a_killed_wanderer_lives_again_on_the_next_stair_after_end_run() -> void:
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_kill_wanderer(_arena)

	_arena.floor_state.end_run()
	_roster().end_run()
	_enter(_arena, HOME)
	assert_object(_body()).is_null()
	assert_bool(FloorFixtures.cleanse(_arena)).is_true()

	assert_object(_body()).is_not_null()
	assert_array(_roster().wanderer_ids()).contains_exactly([WANDERER])


func test_a_run_end_through_game_over_clears_the_roster_and_the_dead() -> void:
	var player := _arena.actor_for_id(KILLER) as PlayerActor
	_arena.run_state.start_run(1)
	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_kill_wanderer(_arena)

	_arena.game_over.end_game(player)

	assert_array(_roster().wanderer_ids()).is_empty()
	assert_bool(_arena.floor_state.is_spawn_dead(HOME, WANDERER_BODY)).is_false()


func test_a_run_end_without_a_roster_node_still_ends_the_run() -> void:
	var arena := _fresh_arena(SEED)
	var player := TestSupport.add_player_to_arena(self, arena, "player:bare")
	arena.run_state.start_run(1)
	arena.build_floor(_doc(0))
	arena.get_node("WandererRoster").free()

	arena.game_over.end_game(player)

	assert_bool(arena.run_state.is_active()).is_false()
	_discard(arena)


## D-AUTH: a replica's roster never registers, steps or spawns.
func test_a_replica_roster_never_registers_steps_or_spawns() -> void:
	_roster().set_multiplayer_authority(2)

	for floor in [0, 1, HOME]:
		_enter(_arena, floor, true)
	_arena.build_floor(_doc(3))
	_roster().spawn_present()

	assert_array(_roster().wanderer_ids()).is_empty()
	assert_int(_roster()._transitions).is_equal(0)
	assert_object(_body()).is_null()
	assert_bool(_roster().apply_snapshot({"wanderers": [[WANDERER, 1]], "cleansed": [1]})).is_true()
	assert_int(_roster().floor_of(WANDERER)).is_equal(1)
	assert_bool(_roster().is_cleansed(1)).is_true()
	assert_bool(_roster().is_cleansed(0)).is_false()
	_roster().set_multiplayer_authority(1)


func test_apply_snapshot_drops_malformed_rows() -> void:
	_roster().set_multiplayer_authority(2)

	var applied := _roster().apply_snapshot(
		{"wanderers": [[WANDERER, 1], ["x"], [5, 5], "y", [WANDERER, "z"]], "cleansed": [0, "a", 2]}
	)

	assert_bool(applied).is_true()
	assert_dict(_roster().snapshot()).is_equal({"wanderers": [[WANDERER, 1]], "cleansed": [0, 2]})
	_roster().set_multiplayer_authority(1)


# --- Helpers ----------------------------------------------------------------


func _roster() -> WandererRoster:
	return _arena.wanderer_roster


func _body() -> NPCSquare:
	return _arena.actor_for_id(WANDERER_BODY) as NPCSquare


func _fresh_arena(run_seed: int) -> Arena:
	var arena: Arena = TestSupport.make_arena()
	add_child(arena)
	arena.run_state.run_seed = run_seed
	TestSupport.add_player_to_arena(self, arena, KILLER)
	return arena


func _discard(arena: Arena) -> void:
	remove_child(arena)
	arena.free()


## Floor `floor`'s document: the wanderer's home carries the wanderer.
func _doc(floor: int) -> Dictionary:
	var wanderers := [FloorFixtures.wanderer_persona(WANDERER)] if floor == HOME else []
	return FloorFixtures.make_wanderer_floor_doc(floor, wanderers)


func _enter(arena: Arena, floor: int, cleanse := false) -> void:
	arena.build_floor(_doc(floor))
	if cleanse:
		assert_bool(FloorFixtures.cleanse(arena)).is_true()


## The wanderer's floor after each floor of `path`, on a fresh arena seeded with
## `run_seed`, floors 0 to 3 cleansed on the way in.
func _trajectory(run_seed: int, path: Array) -> Array:
	var arena := _fresh_arena(run_seed)
	for floor in [0, 1, HOME, 3]:
		_enter(arena, floor, true)
	var floors: Array = []
	for floor: int in path:
		arena.build_floor(_doc(floor))
		floors.append(arena.wanderer_roster.floor_of(WANDERER))
	_discard(arena)
	return floors


## Whether some seed has the wanderer step onto the floor the party stands on,
## arriving the way `arrival` names, with its body inside `room_id`.
func _arrives_by(arrival: String, room_id: String, path: Array) -> bool:
	for run_seed in range(1, SEED_SEARCH):
		var arena := _fresh_arena(run_seed)
		for floor in [0, 1, HOME, 3]:
			_enter(arena, floor, true)
		for floor: int in path:
			arena.build_floor(_doc(floor))
			var roster := arena.wanderer_roster
			var held: Dictionary = roster._wanderers[WANDERER]
			var body := arena.actor_for_id(WANDERER_BODY)
			if body == null or held["arrival"] != arrival or int(held["floor"]) != floor:
				continue
			var rect: Rect2 = arena.floor_state.room_rects[room_id]
			var inside := rect.has_point(body.global_position)
			_discard(arena)
			(
				assert_bool(inside)
				. override_failure_message("the arrival was outside %s" % room_id)
				. is_true()
			)
			return true
		_discard(arena)
	return false


func _assert_only_on_cleansed_floors(arena: Arena, run_seed: int) -> void:
	if arena.actor_for_id(WANDERER_BODY) == null:
		return
	(
		assert_bool(arena.floor_state.is_floor_cleansed(arena.floor_index))
		. override_failure_message(
			"a wanderer stood on uncleansed floor %d (seed %d)" % [arena.floor_index, run_seed]
		)
		. is_true()
	)


func _kill_wanderer(arena: Arena) -> void:
	var body := arena.actor_for_id(WANDERER_BODY)
	assert_object(body).override_failure_message("no wanderer body to kill").is_not_null()
	body.take_damage(body.hp_max * 2.0, KILLER)
	assert_bool(arena.floor_state.is_spawn_dead(arena.floor_index, WANDERER_BODY)).is_true()
	arena.actors.remove_child(body)
	body.free()
