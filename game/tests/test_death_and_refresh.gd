extends GdUnitTestSuite

# C4's two new link frames. A persona-backed NPC that falls reports its death up
# the link; the oracle answers later with a `refresh`, and the arena re-fetches
# the floor and stands up only the personas it has not already seen.

const FLOOR_INDEX := 2
const PLAYER_HP_MAX := 100.0
const HURT_HP := 10.0

var _arena: Arena
var _deaths: Array = []
var _refresh_floors: Array = []


func before_test() -> void:
	EventSink.clear()
	_deaths = []
	_refresh_floors = []
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.floor_index = FLOOR_INDEX
	EventSink.death_submitted.connect(_record_death)
	OracleLink.refresh_requested.connect(_record_refresh)


func after_test() -> void:
	EventSink.death_submitted.disconnect(_record_death)
	OracleLink.refresh_requested.disconnect(_record_refresh)
	EventSink.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


func test_a_persona_backed_npc_reports_its_death() -> void:
	var npc := _spawn_persona_npc("persona:2:0")

	npc.take_damage(npc.hp_max * 2.0, "player:1")
	TestSupport.fall_through_downed(_arena)

	assert_int(_deaths.size()).is_equal(1)
	var payload: Dictionary = _deaths[0]
	assert_str(str(payload["actor"])).is_equal("npc:persona:2:0")
	assert_int(int(payload["floor"])).is_equal(FLOOR_INDEX)
	assert_str(str(payload["killer"])).is_equal("player:1")
	assert_int(int(payload["t_ms"])).is_greater_equal(0)


func test_the_reported_death_is_a_legal_link_payload() -> void:
	var npc := _spawn_persona_npc("persona:2:0")

	npc.take_damage(npc.hp_max * 2.0, "player:1")
	TestSupport.fall_through_downed(_arena)

	assert_array(ContractLoader.validate("death", _deaths[0])).is_empty()
	var frame := {"type": "death", "seq": 1, "payload": _deaths[0]}
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


## An anonymous body was never a persona, so there is nothing for the oracle to
## write a replacement for.
func test_an_anonymous_npc_reports_no_death() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:room:0:1", Vector2.ZERO)
	)

	npc.take_damage(npc.hp_max * 2.0, "player:1")

	assert_array(_deaths).is_empty()


func test_a_body_hit_again_after_it_fell_reports_one_death() -> void:
	var npc := _spawn_persona_npc("persona:2:0")

	npc.take_damage(npc.hp_max * 2.0, "player:1")
	npc.take_damage(npc.hp_max * 2.0, "player:1")
	TestSupport.fall_through_downed(_arena)
	npc.take_damage(npc.hp_max * 2.0, "player:1")
	TestSupport.fall_through_downed(_arena)

	assert_int(_deaths.size()).is_equal(1)


func test_a_strike_carries_its_own_actor_id_as_the_killer() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:9"))
	_arena.actors.add_child(player, true)
	player.global_position = Vector2.ZERO
	var npc := _spawn_persona_npc("persona:2:1", Vector2(20.0, 0.0))
	npc.hp_max = 1.0
	npc.hp = 1.0

	player.verb_controller.resolve("strike", {"target": npc})
	TestSupport.resolve_turn_consuming_decisions(_arena, npc, 1)

	assert_int(_deaths.size()).is_equal(1)
	assert_str(str(_deaths[0]["killer"])).is_equal("player:9")


func test_a_refresh_frame_is_a_legal_link_message() -> void:
	var frame := {"type": "refresh", "seq": 4, "payload": {"floor": 2}}

	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


func test_a_refresh_frame_missing_its_floor_is_refused() -> void:
	var frame := {"type": "refresh", "seq": 4, "payload": {}}

	assert_array(ContractLoader.validate("link_message", frame)).is_not_empty()


func test_a_death_frame_missing_its_killer_is_refused() -> void:
	var frame := {
		"type": "death",
		"seq": 4,
		"payload": {"actor": "npc:persona:2:0", "floor": 2, "t_ms": 10},
	}

	assert_array(ContractLoader.validate("link_message", frame)).is_not_empty()


## Driven through a configured link rather than a bare `receive_frame`: the frame
## is applied against the delivery buffer, which only exists once the link has
## actually been opened.
func test_an_inbound_refresh_asks_for_that_floor() -> void:
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure("http://oracle.invalid:8000", "world-1", "")

	OracleLink.receive_frame({"type": "refresh", "seq": 1, "payload": {"floor": 5}})

	assert_array(_refresh_floors).is_equal([5])


## The dedup rule: the floor document still describes everyone, so a refresh that
## re-spawned it wholesale would double the bodies already standing.
func test_apply_refresh_spawns_only_personas_it_has_not_already_seen() -> void:
	_arena.build_floor(_floor_doc())
	var before := _npc_ids()

	_arena.apply_refresh(_floor_doc_with_replacement())

	var after := _npc_ids()
	assert_int(after.size()).is_equal(before.size() + 1)
	assert_array(after).contains(["npc:persona:0:1"])


func test_apply_refresh_carrying_nothing_new_spawns_nothing() -> void:
	_arena.build_floor(_floor_doc())
	var before := _npc_ids()

	_arena.apply_refresh(_floor_doc())

	assert_array(_npc_ids()).is_equal(before)


## B4's dead-spawn record outranks a refresh: what was killed stays killed.
func test_apply_refresh_does_not_stand_a_dead_persona_back_up() -> void:
	_arena.build_floor(_floor_doc())
	var npc := _npc_named("npc:persona:0:0")
	assert_object(npc).is_not_null()
	npc.take_damage(npc.hp_max * 2.0, "player:1")
	TestSupport.fall_through_downed(_arena)
	_arena.actors.remove_child(npc)
	# Freed outright rather than queued: a `queue_free` is still pending when the
	# suite's orphan check runs, so the detached body and its children would all
	# be counted as leaks. Nothing else holds a reference to it by this point.
	npc.free()

	_arena.apply_refresh(_floor_doc())

	assert_array(_npc_ids()).not_contains(["npc:persona:0:0"])


## The join the oracle needs: a dying body's `actor` has to name a persona.
func test_a_persona_backed_spawn_takes_its_persona_id_as_its_actor_id() -> void:
	_arena.build_floor(_floor_doc())

	assert_array(_npc_ids()).contains(["npc:persona:0:0"])


## Plain methods rather than lambdas, so `after_test` can disconnect exactly what
## `before_test` connected. `EventSink` and `OracleLink` are autoloads and outlive
## the suite: a connection left behind would still be listening on the next test,
## which would then see one death reported once per test that had run before it.
func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


func _record_refresh(floor: int) -> void:
	_refresh_floors.append(floor)


## D-HEAL: a credited kill restores the share the floor document names, not the
## whole bar every time. A half share is what tells a reader of the document
## apart from the hardcoded constant that used to stand here — at the full share
## the two agree, so only the partial ones are evidence.
func test_a_kill_on_a_half_share_floor_restores_half_the_bar() -> void:
	var healed := await _hp_after_a_credited_kill(0.5)

	assert_float(healed).is_equal_approx(HURT_HP + PLAYER_HP_MAX * 0.5, 0.001)


func test_a_kill_on_a_boss_floor_share_restores_a_quarter_of_the_bar() -> void:
	var healed := await _hp_after_a_credited_kill(0.25)

	assert_float(healed).is_equal_approx(HURT_HP + PLAYER_HP_MAX * 0.25, 0.001)


## The full share still tops the bar off rather than overflowing it.
func test_a_kill_on_a_full_share_floor_fills_the_bar_and_stops() -> void:
	var healed := await _hp_after_a_credited_kill(1.0)

	assert_float(healed).is_equal_approx(PLAYER_HP_MAX, 0.001)


## A floor document naming no share at all — an offline or pre-D-HEAL doc —
## still heals, from `RunState`'s own constant.
func test_a_floor_naming_no_share_falls_back_to_the_constant() -> void:
	var doc := _floor_doc()
	doc.erase("heal_on_kill")

	var healed := await _hp_after_a_credited_kill(1.0, doc)

	assert_float(healed).is_equal_approx(PLAYER_HP_MAX, 0.001)


## One full cycle: build the floor, hurt a player, have it kill a hostile, and
## report the HP the player is left standing on. The frame at the end is what
## actually runs the `queue_free` the death path queues for the fallen body.
func _hp_after_a_credited_kill(fraction: float, doc: Dictionary = {}) -> float:
	_arena.build_floor(doc if not doc.is_empty() else _floor_doc(fraction))
	var player: PlayerActor = auto_free(TestSupport.make_player("player:heal"))
	# Stood clear of the entry room's centre, where the checkpoint is, and stood
	# there *before* entering the tree: on floor zero that room is the hub, so a
	# body that overlaps the trigger even for the frame it is added meditates
	# (D-MEDITATE) and comes back to full, hiding whatever share the kill
	# restored. The trigger reads the position the body arrived at, not the one
	# it is moved to afterwards.
	player.position = _arena.floor_state.entry_room_center() + Vector2(Arena.TILE_PX * 3.0, 0.0)
	_arena.actors.add_child(player, true)
	player.hp_max = PLAYER_HP_MAX
	player.hp = HURT_HP
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:heal"))
	_arena.actors.add_child(enemy, true)

	enemy.take_damage(enemy.hp_max * 2.0, player.actor_id)
	TestSupport.fall_through_downed(_arena)
	await get_tree().process_frame

	return player.hp


func _spawn_persona_npc(persona_id: String, at: Vector2 = Vector2.ZERO) -> NPCSquare:
	return auto_free(
		TestSupport.add_npc_to_arena(
			_arena, "npc:%s" % persona_id, at, TestSupport.make_persona(persona_id, "Oreni")
		)
	)


func _npc_ids() -> Array:
	var ids: Array = []
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			ids.append((child as NPCSquare).actor_id)
	ids.sort()
	return ids


func _npc_named(actor_id: String) -> NPCSquare:
	for child in _arena.actors.get_children():
		if child is NPCSquare and (child as NPCSquare).actor_id == actor_id:
			return child as NPCSquare
	return null


func _spawn(persona_id: String) -> Dictionary:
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


## `heal_on_kill` is a parameter because D-HEAL makes it the floor's own call:
## a suite asserting the heal actually reads the document needs a floor that
## names something other than the full bar the constant fallback would give.
func _floor_doc(heal_on_kill: float = 1.0) -> Dictionary:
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
		"spawns": [_spawn("persona:0:0")],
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
		"heal_on_kill": heal_on_kill,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}


func _floor_doc_with_replacement() -> Dictionary:
	var doc := _floor_doc()
	var personas: Array = doc["personas"]
	personas.append(TestSupport.make_persona("persona:0:1", "Vess"))
	var spawns: Array = doc["spawns"]
	spawns.append(_spawn("persona:0:1"))
	return doc
