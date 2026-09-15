extends GdUnitTestSuite

# Resting at a checkpoint (#143). The first touch records the room and nothing
# else; a touch on a checkpoint already recorded is the rest: the resting
# player's hp and stamina go back to full and the floor's hostile roster is
# rebuilt from the document. Driven through `Checkpoint.touch()` rather than
# real physics frames, the same split `test_descent_and_warp.gd` uses.

const HOSTILE_ID := "enemy:room:0:0:0"
const NPC_ID := "npc:persona:0:0"
const HURT_HP := 40.0
const HURT_STAMINA := 5.0
const HURT_WILL := 10.0
const RESPAWN_HP_MAX := 44
const RESPAWN_STRIKE_POWER := 6

var _arena: Arena
var _player: PlayerActor
var _checkpoint: Checkpoint
var _meditations: Array = []


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_meditations = []
	# A plain method rather than a lambda, so `after_test` disconnects exactly
	# what this connected: `EventSink` is an autoload and outlives the suite.
	EventSink.meditate_submitted.connect(_record_meditate)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:rested"))
	_arena.actors.add_child(_player, true)
	_arena.build_floor(_floor_doc())
	_checkpoint = TestSupport.find_checkpoint(_arena)


func after_test() -> void:
	EventSink.meditate_submitted.disconnect(_record_meditate)
	EventSink.clear()
	DamageNumbers.clear()
	# The rebuilt roster's old bodies leave on `queue_free`, which is what a
	# rest triggered from a physics callback needs — freeing outright while the
	# physics server is flushing queries is the error that idiom exists to
	# avoid. One frame is what actually runs the queue, so without it every
	# replaced body is still standing when the orphan check runs.
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


## The first touch is the recording, and a recording is not a rest — otherwise
## walking into a checkpoint on the way past would heal the floor's whole state
## back to the moment before the fight.
func test_a_checkpoint_not_yet_recorded_does_not_rest() -> void:
	_hurt(_player)

	assert_bool(_checkpoint.touch(_player)).is_true()

	assert_float(_player.hp).is_equal(HURT_HP)
	assert_float(_player.stamina_component.current).is_equal(HURT_STAMINA)
	assert_array(_meditations).is_empty()


func test_resting_at_an_already_recorded_checkpoint_heals_to_max() -> void:
	_checkpoint.touch(_player)
	_hurt(_player)

	assert_bool(_checkpoint.touch(_player)).is_true()

	assert_float(_player.hp).is_equal(_player.hp_max)
	assert_float(_player.stamina_component.current).is_equal(
		_player.stamina_component.stamina_params.max_stamina
	)


## Will is the social pool and a rest is not a conversation. Healing it here
## would hand back a break the floor's NPCs actually earned.
func test_resting_leaves_will_unchanged() -> void:
	_checkpoint.touch(_player)
	_hurt(_player)

	_checkpoint.touch(_player)

	assert_float(_player.will).is_equal(HURT_WILL)


## `CheckpointRest.rest` runs on the authority, where every connected body is in
## reach — so the rester has to be named rather than swept for, exactly as
## `warp_to` names its mover.
func test_resting_heals_only_the_resting_player() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	_checkpoint.touch(_player)
	_hurt(_player)
	_hurt(other)

	_checkpoint.touch(_player)

	(
		assert_float(other.hp)
		. override_failure_message("a second player was healed by someone else's rest")
		. is_equal(HURT_HP)
	)
	assert_float(other.stamina_component.current).is_equal(HURT_STAMINA)


func test_resting_respawns_dead_floor_hostiles_from_the_document() -> void:
	_checkpoint.touch(_player)
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	var archetype: String = hostile.archetype
	assert_str(archetype).is_not_empty()
	hostile.take_damage(hostile.hp_max * 2.0, "player:rested")
	assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, HOSTILE_ID)).is_true()

	_checkpoint.touch(_player)

	var standing := _arena.actor_for_id(HOSTILE_ID)
	(
		assert_str(standing.archetype)
		. override_failure_message("a rest rebuilt the hostile without its archetype")
		. is_equal(archetype)
	)
	(
		assert_object(standing)
		. override_failure_message("the floor's hostile did not stand back up after a rest")
		. is_not_null()
	)
	assert_bool(standing is EnemySquare).is_true()
	assert_float(standing.hp).is_equal(standing.hp_max)
	(
		assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, HOSTILE_ID))
		. override_failure_message("a respawned hostile still reads as dead to a later rebuild")
		. is_false()
	)


## D-FODDER survives a rest: a hostile stood back up carries the spawn entry's
## own toughness, not `Actor`'s defaults. A rebuild that dropped it would make
## the floor quietly harder every time the player rested.
func test_a_respawned_hostile_carries_the_spawn_entrys_toughness() -> void:
	_checkpoint.touch(_player)
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	assert_float(hostile.hp_max).is_equal_approx(float(RESPAWN_HP_MAX), 0.001)
	hostile.take_damage(hostile.hp_max * 2.0, "player:rested")

	_checkpoint.touch(_player)

	var standing := _arena.actor_for_id(HOSTILE_ID)
	assert_object(standing).is_not_null()
	assert_float(standing.hp_max).is_equal_approx(float(RESPAWN_HP_MAX), 0.001)
	assert_float(standing.hp).is_equal_approx(float(RESPAWN_HP_MAX), 0.001)
	assert_float(standing.verb_controller.verb_params.strike.power).is_equal_approx(
		float(RESPAWN_STRIKE_POWER), 0.001
	)


## The roster is rebuilt, not repaired: a hostile still standing is replaced by
## a fresh one rather than topped back up where it stood.
func test_resting_rebuilds_standing_hostiles_too_not_just_dead_ones() -> void:
	_checkpoint.touch(_player)
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	hostile.hp = hostile.hp_max / 2.0

	_checkpoint.touch(_player)

	var rebuilt := _arena.actor_for_id(HOSTILE_ID)
	assert_object(rebuilt).is_not_null()
	(
		assert_object(rebuilt)
		. override_failure_message("a standing hostile was healed in place instead of rebuilt")
		. is_not_same(hostile)
	)
	assert_float(rebuilt.hp).is_equal(rebuilt.hp_max)


## A rest rebuilds the fight, not the floor. An NPC is somebody the player has
## been talking to, and standing up a second copy of them would be a stranger
## wearing the same name.
func test_resting_leaves_non_hostile_npcs_untouched() -> void:
	_checkpoint.touch(_player)
	var npc := _arena.actor_for_id(NPC_ID)
	assert_object(npc).is_not_null()
	npc.hp = HURT_HP
	var stood_at := npc.global_position

	_checkpoint.touch(_player)

	(
		assert_object(_arena.actor_for_id(NPC_ID))
		. override_failure_message("the NPC was rebuilt rather than left where it stood")
		. is_same(npc)
	)
	assert_float(npc.hp).is_equal(HURT_HP)
	assert_vector(npc.global_position).is_equal(stood_at)


## Only the hostile half of the dead-spawn record is cleared. A persona that
## fell is the oracle's to replace (C4), and a rest that stood it back up would
## be answering that with a copy the oracle never wrote.
func test_resting_leaves_a_dead_persona_npc_dead() -> void:
	_checkpoint.touch(_player)
	var npc := _arena.actor_for_id(NPC_ID)
	npc.take_damage(npc.hp_max * 2.0, "player:rested")
	_arena.actors.remove_child(npc)
	# Freed outright rather than queued, the same reason
	# `test_death_and_refresh.gd` gives: a pending `queue_free` is still pending
	# when the suite's orphan check runs.
	npc.free()

	_checkpoint.touch(_player)

	(
		assert_object(_arena.actor_for_id(NPC_ID))
		. override_failure_message("a rest stood a dead persona back up")
		. is_null()
	)


## The boss is the floor's one fight that a rest never resets: a beaten boss
## stays beaten and a wounded one stays wounded, because the rebuild walks the
## document's `spawns` list and the boss is not on it.
func test_resting_leaves_a_wounded_boss_wounded_and_in_place() -> void:
	_checkpoint.touch(_player)
	var boss := _arena.actor_for_id(Arena.BOSS_ACTOR_ID)
	assert_object(boss).is_not_null()
	boss.hp = boss.hp_max * 0.3

	_checkpoint.touch(_player)

	var after := _arena.actor_for_id(Arena.BOSS_ACTOR_ID)
	assert_object(after).override_failure_message("the boss was rebuilt by a rest").is_same(boss)
	assert_float(after.hp).is_equal(boss.hp_max * 0.3)


func test_meditating_leaves_a_dead_boss_dead() -> void:
	_checkpoint.touch(_player)
	var boss := _arena.actor_for_id(Arena.BOSS_ACTOR_ID)
	boss.take_damage(boss.hp_max * 2.0, "player:rested")
	assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, Arena.BOSS_ACTOR_ID)).is_true()

	_checkpoint.touch(_player)

	assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, Arena.BOSS_ACTOR_ID)).is_true()
	var after := _arena.actor_for_id(Arena.BOSS_ACTOR_ID)
	if after != null:
		(
			assert_object(after)
			. override_failure_message("a meditation stood the boss back up")
			. is_same(boss)
		)


func test_meditating_emits_a_meditate_link_payload() -> void:
	_checkpoint.touch(_player)

	_checkpoint.touch(_player)

	assert_int(_meditations.size()).is_equal(1)
	var payload: Dictionary = _meditations[0]
	assert_str(str(payload["actor"])).is_equal("player:rested")
	assert_int(int(payload["floor"])).is_equal(_arena.floor_index)
	assert_int(int(payload["t_ms"])).is_greater_equal(0)
	assert_array(ContractLoader.validate("meditate", payload)).is_empty()
	var frame := {"type": "meditate", "seq": 1, "payload": payload}
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


func test_a_meditate_frame_missing_its_actor_is_refused() -> void:
	var frame := {"type": "meditate", "seq": 4, "payload": {"floor": 0, "t_ms": 10}}

	assert_array(ContractLoader.validate("link_message", frame)).is_not_empty()


## A rest is a beat, not a screen: the only thing it puts in front of the player
## is the same floating text every other reported moment uses.
func test_meditating_stamps_a_meditated_beat_and_plays_no_menu() -> void:
	_checkpoint.touch(_player)
	var controls_before := _control_count()
	var stamped_before := _player.last_rest_at_ms

	_checkpoint.touch(_player)
	await _settle()

	assert_int(_player.last_rest_at_ms).is_not_equal(stamped_before)
	(
		assert_array(_floating_texts())
		. override_failure_message("a rest left no floating text behind")
		. contains(["Rested."])
	)
	(
		assert_int(_control_count())
		. override_failure_message("a rest opened a screen instead of playing a beat")
		. is_equal(controls_before)
	)


func _record_meditate(payload: Dictionary) -> void:
	_meditations.append(payload)


func _hurt(player: PlayerActor) -> void:
	player.hp = HURT_HP
	player.will = HURT_WILL
	player.stamina_component.current = HURT_STAMINA


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _floating_texts() -> Array:
	var texts: Array = []
	for label in DamageNumbers.live_labels():
		texts.append(label.text)
	return texts


## Every `Control` hanging off the player or the arena. A menu would be one more
## of them; the bars already there are the baseline each case compares against.
func _control_count() -> int:
	return _controls_under(_player) + _controls_under(_arena)


func _controls_under(node: Node) -> int:
	var found := 0
	for child in node.get_children():
		if child is Control:
			found += 1
		found += _controls_under(child)
	return found


func _floor_doc() -> Dictionary:
	return {
		"id": "floor:test:0",
		"world": "test",
		"floor": 0,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "boss", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		# Toughness unlike `Actor`'s defaults, so a rebuild that ignored the
		# document would be visible rather than coincidentally right (D-FODDER).
		"spawns":
		[
			TestSupport.make_hostile_spawn("room:0", 0, 1, RESPAWN_HP_MAX, RESPAWN_STRIKE_POWER),
			_persona_spawn("persona:0:0"),
		],
		"personas": [TestSupport.make_persona("persona:0:0", "Oreni")],
		"rumors": [],
		"boss":
		{
			"room": "room:1",
			"archetype": "the-warden",
			"telegraph_tier": 1,
			"hp_max": 200,
			"will_max": 60,
		},
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_s": 300.0,
	}


func _persona_spawn(persona_id: String) -> Dictionary:
	return {
		"room": "room:0",
		"actor_kind": "neutral",
		"archetype": "npc",
		"telegraph_tier": 0,
		"count": 1,
		"persona_id": persona_id,
		"hp_max": 100,
		"strike_power": 12,
	}
