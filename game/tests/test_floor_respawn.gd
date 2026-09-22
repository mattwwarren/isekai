extends GdUnitTestSuite

# The leave timer (D-ASCENT): leaving a floor starts its document's
# `respawn_after_s`, and when it fires the roster stands again and the floor is
# no longer clear. This deliberately reverses #143's rule that a restood roster
# is not an un-cleared floor -- and it is now the *only* thing that stands a
# roster back up, because meditation no longer touches it
# (`test_meditation.gd`).
#
# The timer is driven by back-dating `FloorState`'s own deadline rather than
# waiting five minutes out, the same idiom `test_death_and_decay.gd` uses on
# `GameOverFlow.death_deadline_ms`.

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


func test_leaving_a_floor_before_its_timer_fires_leaves_the_roster_unchanged_on_return() -> void:
	_kill(HOSTILE_ID)

	_leave()
	_return()

	(
		assert_object(_arena.actor_for_id(HOSTILE_ID))
		. override_failure_message("the roster stood back up before the floor's timer fired")
		. is_null()
	)
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_true()


func test_leaving_a_floor_past_its_timer_stands_the_roster_back_up_on_return() -> void:
	_kill(HOSTILE_ID)

	_leave()
	_expire(0)
	_return()

	var standing := _arena.actor_for_id(HOSTILE_ID)
	(
		assert_object(standing)
		. override_failure_message("the floor's timer fired and the roster stayed down")
		. is_not_null()
	)
	assert_bool(standing is EnemySquare).is_true()
	assert_float(standing.hp).is_equal(standing.hp_max)
	(
		assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID))
		. override_failure_message("a respawned hostile still reads as dead to a later rebuild")
		. is_false()
	)


## The half of D-ASCENT that reverses #143 on purpose: a roster that stands again
## is a floor that has to be ended again.
func test_a_respawned_floor_is_no_longer_clear_on_return() -> void:
	_kill(HOSTILE_ID)
	_kill(FloorSpawner.BOSS_ACTOR_ID)
	assert_bool(_arena.evaluate_floor_clear()).is_true()

	_leave()
	_expire(0)
	_return()

	(
		assert_bool(_arena.evaluate_floor_clear())
		. override_failure_message("a respawned floor was still counted as cleared")
		. is_false()
	)


## D-FODDER survives a respawn: a hostile stood back up carries the spawn entry's
## own toughness, not `Actor`'s defaults. A rebuild that dropped it would make
## the floor quietly easier every time its timer fired.
func test_a_respawned_hostile_carries_the_spawn_entrys_toughness() -> void:
	_kill(HOSTILE_ID)

	_leave()
	_expire(0)
	_return()

	var standing := _arena.actor_for_id(HOSTILE_ID)
	assert_object(standing).is_not_null()
	assert_float(standing.hp_max).is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	assert_float(standing.hp).is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	assert_float(standing.verb_controller.verb_params.strike.power).is_equal_approx(
		float(HOSTILE_STRIKE_POWER), 0.001
	)


## Settled Item A3's "whole hostile roster, no carve-out" for a hostile that
## was only wounded when the party left, not killed outright: the rebuild is
## a fresh spawn-entry instance either way, so a half-dead survivor comes back
## whole rather than patched up from where it was left.
func test_a_wounded_hostile_comes_back_at_full_health() -> void:
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	hostile.take_damage(hostile.hp_max * 0.5, "player:returning")
	assert_float(hostile.hp).is_less(float(HOSTILE_HP_MAX))
	assert_bool(_arena.floor_state.is_spawn_dead(0, HOSTILE_ID)).is_false()

	_leave()
	_expire(0)
	_return()

	var standing := _arena.actor_for_id(HOSTILE_ID)
	assert_object(standing).is_not_null()
	assert_float(standing.hp_max).is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	(
		assert_float(standing.hp)
		. override_failure_message("a wounded hostile came back at less than full hp")
		. is_equal_approx(float(HOSTILE_HP_MAX), 0.001)
	)


## Unlike #143's rest, which walked `doc["spawns"]` alone and so could never
## touch the boss, the leave timer restands the whole hostile roster: the floor
## is genuinely un-cleared, and a floor whose ending is already beaten would not
## be.
func test_a_respawned_floor_stands_a_dead_boss_back_up() -> void:
	_kill(FloorSpawner.BOSS_ACTOR_ID)

	_leave()
	_expire(0)
	_return()

	(
		assert_object(_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID))
		. override_failure_message("the floor's ending stayed beaten after its timer fired")
		. is_not_null()
	)
	assert_bool(_arena.floor_state.is_spawn_dead(0, FloorSpawner.BOSS_ACTOR_ID)).is_false()


## Only the hostile half of the dead-spawn record is cleared. A persona that fell
## is the oracle's to replace (C4), and a respawn that stood it back up would be
## answering that with a copy the oracle never wrote.
func test_a_respawned_floor_leaves_dead_persona_npcs_untouched() -> void:
	var npc := _arena.actor_for_id(NPC_ID)
	assert_object(npc).is_not_null()
	npc.take_damage(npc.hp_max * 2.0, "player:returning")
	TestSupport.fall_through_downed(_arena)
	_arena.actors.remove_child(npc)
	# Freed outright rather than queued, the same reason `test_death_and_refresh.gd`
	# gives: a pending `queue_free` is still pending when the orphan check runs.
	npc.free()

	_leave()
	_expire(0)
	_return()

	(
		assert_object(_arena.actor_for_id(NPC_ID))
		. override_failure_message("a floor respawn stood a dead persona back up")
		. is_null()
	)
	assert_bool(_arena.floor_state.is_spawn_dead(0, NPC_ID)).is_true()


## The other half of the persona carve-out: a persona still standing when the
## party leaves is not the hostile roster the leave timer rebuilds, and is not
## in the dead-spawn record either, so it comes through the cycle exactly as
## it was left rather than being touched by a rebuild meant for something else.
func test_a_respawned_floor_leaves_living_persona_npcs_untouched() -> void:
	var npc := _arena.actor_for_id(NPC_ID)
	assert_object(npc).is_not_null()

	_leave()
	_expire(0)
	_return()

	var standing := _arena.actor_for_id(NPC_ID)
	(
		assert_object(standing)
		. override_failure_message("a floor respawn removed a living persona NPC")
		. is_not_null()
	)
	(
		assert_float(standing.hp)
		. override_failure_message("a floor respawn left a living persona NPC dead")
		. is_greater(0.0)
	)
	assert_str(standing.persona_id).is_equal("persona:0:0")
	assert_str(standing.persona_name).is_equal("Oreni")
	assert_bool(_arena.floor_state.is_spawn_dead(0, NPC_ID)).is_false()


## Each departure restarts the clock rather than stacking a second one, and a
## return inside the window neither fires the timer nor forgets it.
func test_re_entering_a_floor_twice_within_the_window_does_not_double_arm_or_early_fire() -> void:
	_kill(HOSTILE_ID)

	_leave()
	_return()
	_leave()
	_return()

	(
		assert_object(_arena.actor_for_id(HOSTILE_ID))
		. override_failure_message("two trips inside the window stood the roster back up")
		. is_null()
	)
	(
		assert_bool(_arena.floor_state.is_respawn_due(0))
		. override_failure_message("the floor's timer fired inside its own window")
		. is_false()
	)


func _kill(actor_id: String) -> void:
	var actor := _arena.actor_for_id(actor_id)
	assert_object(actor).override_failure_message("no body with id %s" % actor_id).is_not_null()
	actor.take_damage(actor.hp_max * 2.0, "player:returning")
	TestSupport.fall_through_downed(_arena)
	assert_bool(_arena.floor_state.is_spawn_dead(0, actor_id)).is_true()


## A floor transition, which is the one thing that arms a floor's leave timer.
## The destination is deliberately a bare floor of its own so nothing about it
## can be mistaken for the roster under test.
func _leave() -> void:
	_arena.build_floor(_floor_doc(1))


func _return() -> void:
	_arena.build_floor(_floor_doc(0))


## Back-dates the floor's deadline so the next return reads it as due, rather
## than waiting `respawn_after_s` out in real time.
func _expire(floor: int) -> void:
	(
		assert_bool(_arena.floor_state._floor_left_deadline_ms.has(floor))
		. override_failure_message("leaving floor %d armed no timer" % floor)
		. is_true()
	)
	_arena.floor_state._floor_left_deadline_ms[floor] = Time.get_ticks_msec() - 1


func _floor_doc(floor: int) -> Dictionary:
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
		"respawn_after_s": 300.0,
	}
	if floor != 0:
		return doc
	# Toughness unlike `Actor`'s defaults, so a rebuild that ignored the document
	# would be visible rather than coincidentally right (D-FODDER).
	doc["spawns"] = [
		TestSupport.make_hostile_spawn("room:1", 0, 1, HOSTILE_HP_MAX, HOSTILE_STRIKE_POWER),
		_persona_spawn("persona:0:0"),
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


func _persona_spawn(persona_id: String) -> Dictionary:
	return {
		"room": "room:1",
		"actor_kind": "neutral",
		"archetype": "npc",
		"telegraph_tier": 0,
		"count": 1,
		"persona_id": persona_id,
		"hp_max": 100,
		"strike_power": 12,
	}
