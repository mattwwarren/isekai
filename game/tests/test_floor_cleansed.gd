extends GdUnitTestSuite

# Cleansing, not refilling (RFC 0019 D-CLEANSE). A floor the party has cleared
# (every hostile dead or non-hostile at the flip) stays cleared for the run. A
# killed hostile or boss stays dead however long the party is gone, and nothing
# on a floor stands back up. A party's death starts a fresh stair, which starts
# uncleansed.
#
# The old leave timer (`respawn_after_ticks`) is read and ignored. These cases
# move the clock far past the old window to prove nothing fires.

const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
const NPC_ID := "npc:persona:0:0"
const HOSTILE_HP_MAX := 44
const HOSTILE_STRIKE_POWER := 6

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:returning"))
	_arena.actors.add_child(_player, true)
	_arena.build_floor(_floor_doc(0))


func after_test() -> void:
	EventSink.clear()
	# A floor left behind is retired with `queue_free`; one frame is what
	# actually runs the queue, so without it every replaced body is still
	# standing when the orphan check runs.
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_shared_party_arrival_spreads_players_clear_of_stairs_up() -> void:
	var second_player: PlayerActor = auto_free(TestSupport.make_player("player:second"))
	_arena.actors.add_child(second_player, true)
	_arena.build_floor(_floor_doc(1))
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs_up).is_not_null()

	assert_float(_player.global_position.distance_to(second_player.global_position)).is_greater(
		Arena.TILE_PX
	)
	assert_float(_player.global_position.distance_to(stairs_up.global_position)).is_greater(
		Arena.TILE_PX
	)
	assert_float(second_player.global_position.distance_to(stairs_up.global_position)).is_greater(
		Arena.TILE_PX
	)

	await get_tree().physics_frame
	await get_tree().process_frame
	assert_bool(stairs_up.get_overlapping_bodies().has(_player)).is_false()
	assert_bool(stairs_up.get_overlapping_bodies().has(second_player)).is_false()
	assert_int(_arena.floor_index).is_equal(1)


## Leaving does not stand anything up, however far the clock has moved.
func test_a_killed_hostile_stays_dead_after_any_number_of_ticks() -> void:
	_kill(HOSTILE_ID)

	_leave()
	_arena.turn_controller.current_tick = 300_000 * 10
	_return()
	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_null()
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_true()

	_leave()
	_arena.turn_controller.current_tick = 1 << 40
	_return()
	(
		assert_object(_arena.actor_for_id(HOSTILE_ID))
		. override_failure_message("a killed hostile stood back up after a huge tick gap")
		. is_null()
	)


func test_a_killed_boss_stays_dead_after_any_number_of_ticks() -> void:
	_kill(FloorSpawner.BOSS_ACTOR_ID)

	_leave()
	_arena.turn_controller.current_tick = 300_000 * 10
	_return()

	(
		assert_object(_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID))
		. override_failure_message("a killed boss stood back up")
		. is_null()
	)
	assert_bool(_arena.floor_state.is_spawn_dead(0, FloorSpawner.BOSS_ACTOR_ID)).is_true()


## A stored `respawn_after_ticks` is read and ignored, whether it is 0 (which the
## old refill treated as immediate) or absent (RFC 0019 S1). Both documents still
## validate against the floor contract.
func test_a_stored_respawn_after_ticks_is_read_and_ignored() -> void:
	_kill(HOSTILE_ID)
	var zero_doc := _floor_doc(0, 0)
	assert_array(ContractLoader.validate("floor", zero_doc)).is_empty()
	_arena.build_floor(_floor_doc(1))
	_arena.build_floor(zero_doc)
	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_null()

	var absent_doc := _floor_doc(0)
	absent_doc.erase(ContractLoader.FLOOR_RESPAWN_AFTER_TICKS)
	assert_array(ContractLoader.validate("floor", absent_doc)).is_empty()
	_arena.build_floor(_floor_doc(1))
	_arena.build_floor(absent_doc)
	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_null()


## Out-of-fight steps spend the walker's interval on the clock (D-CLOCK); a party
## that walks about for a long while still does not revive a left floor.
func test_out_of_fight_steps_never_revive_a_left_floor() -> void:
	_kill(HOSTILE_ID)
	var interval := TimelineClock.interval(_player)

	_arena.build_floor(_floor_doc(1, interval * 2))
	_arena.build_floor(_floor_doc(0, interval * 2))
	_arena.build_floor(_floor_doc(1, interval * 2))
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()

	_walk_steps(3)
	_return()

	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_null()
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_true()


## A wounded hostile that survives a leave comes back at full health when the
## floor is rebuilt from its document (existing behaviour, pinned by a
## characterization case only; see the plan's Non-Goals).
func test_a_wounded_hostile_returns_at_full_health_on_rebuild() -> void:
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	hostile.take_damage(hostile.hp_max * 0.5, "player:returning")
	assert_float(hostile.hp).is_less(float(HOSTILE_HP_MAX))
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_false()

	_leave()
	_return()

	var standing := _arena.actor_for_id(HOSTILE_ID)
	assert_object(standing).is_not_null()
	assert_float(standing.hp_max).is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	(
		assert_float(standing.hp)
		. override_failure_message("a wounded hostile came back at less than full hp")
		. is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	)


## A persona that fell stays down. A persona still standing is untouched.
func test_a_dead_persona_stays_dead_and_a_living_one_is_untouched() -> void:
	var npc := _arena.actor_for_id(NPC_ID)
	assert_object(npc).is_not_null()
	npc.take_damage(npc.hp_max * 2.0, "player:returning")
	_arena.actors.remove_child(npc)
	# Freed outright rather than queued, the same reason `test_death_and_refresh.gd`
	# gives: a pending `queue_free` is still pending when the orphan check runs.
	npc.free()

	_leave()
	_return()

	assert_object(_arena.actor_for_id(NPC_ID)).is_null()
	assert_bool(_arena.floor_state.is_spawn_dead(0, NPC_ID)).is_true()


func test_a_living_persona_survives_a_leave_untouched() -> void:
	var npc := _arena.actor_for_id(NPC_ID)
	assert_object(npc).is_not_null()

	_leave()
	_return()

	var standing := _arena.actor_for_id(NPC_ID)
	(
		assert_object(standing)
		. override_failure_message("a floor return removed a living persona NPC")
		. is_not_null()
	)
	assert_float(standing.hp).is_greater(0.0)
	assert_str(standing.persona_id).is_equal("persona:0:0")
	assert_str(standing.persona_name).is_equal("Oreni")
	assert_bool(_arena.floor_state.is_spawn_dead(0, NPC_ID)).is_false()


## A floor whose hostiles are all still standing is not cleansed, and clearing is
## not claimed for it.
func test_a_floor_is_not_cleansed_while_a_hostile_stands() -> void:
	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_false()
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_false()


## Killing the last hostile and the boss cleanses the floor, once, on the flip.
func test_a_floor_whose_last_hostile_falls_is_cleansed() -> void:
	_kill(HOSTILE_ID)
	_kill(FloorSpawner.BOSS_ACTOR_ID)

	assert_bool(_arena.evaluate_floor_clear()).is_true()

	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_true()


## A cleansed floor stays clear and stays down through a leave, however long
## the party is gone.
func test_cleansed_survives_leaving_and_any_ticks() -> void:
	_kill(HOSTILE_ID)
	_kill(FloorSpawner.BOSS_ACTOR_ID)
	assert_bool(_arena.evaluate_floor_clear()).is_true()

	_leave()
	_arena.turn_controller.current_tick = 300_000 * 10
	_return()

	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_true()
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_null()
	assert_object(_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID)).is_null()


## The record is per floor. Cleansing floor zero does not cleanse floor one.
func test_cleansed_is_per_floor() -> void:
	_kill(HOSTILE_ID)
	_kill(FloorSpawner.BOSS_ACTOR_ID)
	assert_bool(_arena.evaluate_floor_clear()).is_true()

	_leave()

	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_true()
	assert_bool(_arena.floor_state.is_floor_cleansed(1)).is_false()


## A hostile yielded at the moment of cleansing does not count as standing (D-SOCIAL),
## so the floor flips clear; it must also not be stood back up as hostile when the
## cleansed floor is rebuilt.
func test_cleansing_a_floor_freezes_a_yielded_hostile_out_of_the_rebuild() -> void:
	_arena.build_floor(_two_hostile_doc())
	# The boss carries the hostile prefix too, so it is excluded from the roster.
	var ids := _hostile_ids().filter(
		func(id: String) -> bool: return id != FloorSpawner.BOSS_ACTOR_ID
	)
	assert_int(ids.size()).is_equal(2)
	var kept_id: String = ids[0]
	var yielded_id: String = ids[1]
	var yielded := _arena.actor_for_id(yielded_id) as EnemySquare
	assert_object(yielded).is_not_null()
	yielded.disposition = 0.0
	yielded.enter_break_state("yield", 30000)
	_kill(kept_id)
	_kill(FloorSpawner.BOSS_ACTOR_ID)

	assert_bool(_arena.evaluate_floor_clear()).is_true()
	_leave()
	_return()

	assert_object(_arena.actor_for_id(yielded_id)).is_null()
	assert_bool(_arena.floor_state.is_spawn_dead(0, yielded_id)).is_true()
	assert_object(_arena.actor_for_id(kept_id)).is_null()


## A death starts a fresh stair (D-WHEEL), and its floor record is dropped with
## the run: floor zero of a new run is not cleansed.
func test_a_deaths_fresh_stair_starts_uncleansed() -> void:
	_kill(HOSTILE_ID)
	_kill(FloorSpawner.BOSS_ACTOR_ID)
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	_arena.run_state.start_run(1)

	_arena.game_over.end_game(_player)

	assert_bool(_arena.floor_state.is_floor_cleansed(0)).is_false()


## The dead-spawn record is the run's too (RFC 0019 B2, D-WHEEL): a new run's
## stair stands its dead up again, or a wanderer killed once would stay dead for
## every run the arena outlives.
func test_end_run_clears_the_dead_spawn_ids() -> void:
	_kill(HOSTILE_ID)
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_true()

	_arena.floor_state.end_run()

	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_false()
	_leave()
	_return()
	assert_object(_arena.actor_for_id(HOSTILE_ID)).is_not_null()


## The same, through the path `end_game` actually takes.
func test_a_deaths_fresh_stair_stands_the_dead_up_again() -> void:
	_kill(HOSTILE_ID)
	_arena.run_state.start_run(1)

	_arena.game_over.end_game(_player)

	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_false()


func test_a_fresh_arena_starts_with_no_floor_cleansed() -> void:
	var fresh := auto_free(TestSupport.make_arena()) as Arena
	add_child(fresh)
	assert_bool(fresh.floor_state.is_floor_cleansed(0)).is_false()


func _kill(actor_id: String) -> void:
	var actor := _arena.actor_for_id(actor_id)
	assert_object(actor).override_failure_message("no body with id %s" % actor_id).is_not_null()
	actor.take_damage(actor.hp_max * 2.0, "player:returning")
	assert_bool(_arena.floor_state.is_spawn_dead(0, actor_id)).is_true()


func _hostile_ids() -> Array[String]:
	var ids: Array[String] = []
	for child in _arena.actors.get_children():
		if child is Actor and (child as Actor).actor_id.begins_with(FloorState.HOSTILE_ID_PREFIX):
			ids.append((child as Actor).actor_id)
	return ids


## A floor transition. The destination is a bare floor of its own so nothing about
## it can be mistaken for the roster under test.
func _leave() -> void:
	_arena.build_floor(_floor_doc(1))


func _return() -> void:
	_arena.build_floor(_floor_doc(0))


## Out-of-fight board steps, walked in strides the way `MovementComponent` moves
## a body, each full `TURN_MOVE_STEP_PX` one turn-consuming decision.
func _walk_steps(steps: int) -> void:
	var stride := PlayerActor.TURN_MOVE_STEP_PX / 4.0
	# A floor build places the body without walking it; this settles where the
	# walk starts, so the first stride is not read as a warp and dropped.
	_player.post_move_step()
	for _step: int in steps:
		for _stride: int in 4:
			_player.global_position += Vector2(stride, 0.0)
			_player.post_move_step()


## Floor zero with two hostile spawns in `room:1`, for the yielded-hostile case.
func _two_hostile_doc() -> Dictionary:
	var doc := _floor_doc(0)
	doc["spawns"] = [
		FloorFixtures.make_hostile_spawn("room:1", 0, 2, HOSTILE_HP_MAX, HOSTILE_STRIKE_POWER),
		FloorFixtures.make_persona_spawn("room:1", "persona:0:0"),
	]
	return doc


func _floor_doc(floor: int, respawn_after_ticks := 300_000) -> Dictionary:
	var doc := {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
			{"id": "room:2", "kind": "boss", "depth": 2, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"], ["room:1", "room:2"]],
		"spawns": [],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:2",
		"respawn_after_ticks": respawn_after_ticks,
	}
	if floor != 0:
		return doc
	# Toughness unlike `Actor`'s defaults, so a rebuild that ignored the document
	# would be visible rather than coincidentally right (D-FODDER).
	doc["spawns"] = [
		FloorFixtures.make_hostile_spawn("room:1", 0, 1, HOSTILE_HP_MAX, HOSTILE_STRIKE_POWER),
		FloorFixtures.make_persona_spawn("room:1", "persona:0:0"),
	]
	doc["personas"] = [TestSupport.make_persona("persona:0:0", "Oreni")]
	doc["boss"] = {
		"room": "room:2",
		"archetype": "the-warden",
		"telegraph_tier": 1,
		"hp_max": 200,
		"will_max": 60,
	}
	return doc
