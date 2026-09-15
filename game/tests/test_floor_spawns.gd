extends GdUnitTestSuite

# What a floor document says stands on a floor, and what actually ends up
# standing there. Persona numbers are copied, never derived: since the contract
# carries `disposition`/`will_max`/`hp_max` outright, any band or scaling on
# this side would be a second, drifting opinion about a body the oracle already
# described.

const BOSS_BODY_HALF_EXTENT_PX := 18.0

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_hostile_spawn_becomes_an_enemy_square_at_the_documents_telegraph_tier() -> void:
	var doc := _fixture("01_basic.json")
	_arena.build_floor(doc)
	var spawn: Dictionary = doc["spawns"][0]
	var hostiles := _enemies_in_room(doc, spawn["room"])
	assert_int(hostiles.size()).is_equal(1)
	assert_int(hostiles[0].tier).is_equal(int(spawn["telegraph_tier"]))
	assert_float(hostiles[0].disposition).is_equal_approx(-1.0, 0.001)


## Six hostiles from three entries, not three: `count` is per entry.
func test_a_count_of_two_spawns_two_bodies_on_a_fixed_offset_row() -> void:
	var doc := _fixture("02_deeper_floor.json")
	var built := FloorBuilder.build(doc)
	auto_free(built["root"])
	var centers: Dictionary = built["room_centers"]
	_arena.build_floor(doc)

	var spawn: Dictionary = doc["spawns"][0]
	assert_int(int(spawn["count"])).is_equal(2)
	var hostiles := _enemies_in_room(doc, spawn["room"])
	assert_int(hostiles.size()).is_equal(2)

	var center: Vector2 = centers[spawn["room"]]
	var half_tile := Arena.TILE_PX * 0.5
	var seen := [hostiles[0].position.x, hostiles[1].position.x]
	seen.sort()
	assert_float(seen[0]).is_equal_approx(center.x - half_tile, 0.001)
	assert_float(seen[1]).is_equal_approx(center.x + half_tile, 0.001)
	assert_float(hostiles[0].position.y).is_equal_approx(center.y, 0.001)


func test_a_persona_spawn_copies_the_personas_own_numbers_and_text() -> void:
	var doc := _fixture("03_with_personas_and_rumors.json")
	_arena.build_floor(doc)
	var persona: Dictionary = doc["personas"][0]
	var npc := _npc_with_text(persona["text"])
	assert_bool(npc != null).override_failure_message("no NPC carried the persona text").is_true()
	if npc == null:
		return
	assert_str(npc.persona_name).is_equal(String(persona["name"]))
	assert_float(npc.disposition).is_equal_approx(float(persona["disposition"]), 0.001)
	assert_float(npc.will_max).is_equal_approx(float(persona["will_max"]), 0.001)
	assert_float(npc.hp_max).is_equal_approx(float(persona["hp_max"]), 0.001)
	# The persona names rumor ids; the body carries the objects the floor's own
	# pool resolves them to (R4), so the ids are what the two have in common.
	var held_ids: Array = []
	for rumor: Dictionary in npc.rumors:
		held_ids.append(rumor["id"])
	assert_array(held_ids).is_equal(persona["rumors"])


## The schema lets `actor_kind` and `persona_id` vary independently, so a
## neutral body with no persona is legal. It gets `Actor`'s own defaults rather
## than being skipped — a dropped spawn would silently under-populate a floor a
## future fixture legitimately describes.
func test_a_null_persona_neutral_spawn_keeps_the_actor_defaults() -> void:
	var doc := _fixture("03_with_personas_and_rumors.json")
	doc["personas"] = []
	for spawn: Dictionary in doc["spawns"]:
		spawn["persona_id"] = null
	_arena.build_floor(doc)
	var npc := _first_npc()
	assert_bool(npc != null).override_failure_message("the neutral spawn was dropped").is_true()
	if npc == null:
		return
	assert_float(npc.disposition).is_equal_approx(0.0, 0.001)
	assert_float(npc.hp_max).is_equal_approx(100.0, 0.001)
	assert_float(npc.will_max).is_equal_approx(100.0, 0.001)
	assert_str(npc.persona_text).is_empty()


func test_entry_neutral_spawns_do_not_push_an_idle_player_out_of_their_start() -> void:
	var doc := _fixture("03_with_personas_and_rumors.json")
	doc["personas"] = []
	doc["spawns"] = [_entry_neutral_spawn(), _entry_neutral_spawn()]
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)

	_arena.build_floor(doc)
	var entry := _arena.floor_state.entry_room_center()
	for _step in 30:
		await get_tree().physics_frame

	assert_vector(player.global_position).is_equal_approx(entry, Vector2.ONE * 0.001)
	assert_vector(player.velocity).is_equal_approx(Vector2.ZERO, Vector2.ONE * 0.001)
	assert_int(player.get_slide_collision_count()).is_equal(0)
	var entry_npcs: Array[NPCSquare] = []
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			var npc := child as NPCSquare
			entry_npcs.append(npc)
			assert_float(npc.global_position.distance_to(entry)).is_greater_equal(Arena.TILE_PX)
	for left_index in entry_npcs.size():
		for right_index in range(left_index + 1, entry_npcs.size()):
			(
				assert_float(
					entry_npcs[left_index].global_position.distance_to(
						entry_npcs[right_index].global_position
					)
				)
				. is_greater_equal(Arena.TILE_PX)
			)


## `Arena.build_floor` used to dispatch spawns before placing players at the
## entry (#153), so the collision check an entry-room spawn runs saw a stale
## player position — one carried over from wherever the previous floor left
## it, or `Vector2.ZERO` on first build. A body carried over like that
## (`Vector2(500.0, 500.0)`, mirroring a descent) must not collide with where
## the player actually lands.
func test_an_entry_room_spawn_never_lands_within_a_tile_of_a_placed_player() -> void:
	var player := _build_floor_with_player_at(Vector2(500.0, 500.0), [_entry_neutral_spawn()])
	var entry := _arena.floor_state.entry_room_center()
	assert_vector(player.global_position).is_equal_approx(entry, Vector2.ONE * 0.001)
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			var npc := child as NPCSquare
			assert_float(npc.global_position.distance_to(player.global_position)).is_greater_equal(
				Arena.TILE_PX
			)


## #153: every existing `ENTRY_SPAWN_OFFSETS` candidate sat south of the room
## centre, so a spawned body always landed below the player rather than beside
## it — invisible until it moved. The nearer offsets now tried first put a
## body at the player's own height.
func test_an_entry_room_spawn_prefers_beside_the_player_over_below() -> void:
	_build_floor_with_player_at(Vector2(500.0, 500.0), [_entry_neutral_spawn()])
	var entry := _arena.floor_state.entry_room_center()
	var npc := _first_npc()
	assert_bool(npc != null).override_failure_message("no NPC was spawned").is_true()
	if npc == null:
		return
	var beside_left := entry + Vector2(-Arena.TILE_PX, 0.0)
	var beside_right := entry + Vector2(Arena.TILE_PX, 0.0)
	var landed_beside := (
		npc.global_position.is_equal_approx(beside_left)
		or npc.global_position.is_equal_approx(beside_right)
	)
	(
		assert_bool(landed_beside)
		. override_failure_message(
			"NPC landed at %s, expected beside the player at %s" % [npc.global_position, entry]
		)
		. is_true()
	)


func test_two_entry_room_spawns_still_stay_a_tile_apart_from_each_other_and_the_player() -> void:
	var player := _build_floor_with_player_at(
		Vector2(500.0, 500.0), [_entry_neutral_spawn(), _entry_neutral_spawn()]
	)
	var entry_npcs: Array[NPCSquare] = []
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			entry_npcs.append(child as NPCSquare)
	assert_int(entry_npcs.size()).is_equal(2)
	(
		assert_float(entry_npcs[0].global_position.distance_to(player.global_position))
		. is_greater_equal(Arena.TILE_PX)
	)
	(
		assert_float(entry_npcs[1].global_position.distance_to(player.global_position))
		. is_greater_equal(Arena.TILE_PX)
	)
	(
		assert_float(entry_npcs[0].global_position.distance_to(entry_npcs[1].global_position))
		. is_greater_equal(Arena.TILE_PX)
	)


## One tier above the floor's own hostiles, and a visibly bigger body — the
## boss has to read as a different kind of fight before it swings.
func test_the_boss_spawns_a_tier_above_with_a_larger_body() -> void:
	var doc := _fixture("01_basic.json")
	_arena.build_floor(doc)
	var boss_doc: Dictionary = doc["boss"]
	var boss := _enemy_with_id("enemy:boss")
	assert_bool(boss != null).override_failure_message("no boss was spawned").is_true()
	if boss == null:
		return
	assert_int(boss.tier).is_equal(int(boss_doc["telegraph_tier"]) + 1)
	assert_float(boss.hp_max).is_equal_approx(float(boss_doc["hp_max"]), 0.001)
	assert_float(boss.will_max).is_equal_approx(float(boss_doc["will_max"]), 0.001)
	assert_float(boss.hp).is_equal_approx(float(boss_doc["hp_max"]), 0.001)
	assert_float(boss.half_extent()).is_equal_approx(BOSS_BODY_HALF_EXTENT_PX, 0.001)


func test_camera_half_extents_follow_the_live_room_rect() -> void:
	var doc := _fixture("01_basic.json")
	_arena.build_floor(doc)
	var built := FloorBuilder.build(doc)
	auto_free(built["root"])
	var centers: Dictionary = built["room_centers"]
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)
	player.global_position = centers["room:3"]

	var half_extents := _arena.current_room_half_extents_px()
	assert_vector(half_extents).is_equal_approx(Vector2(192.0, 160.0), Vector2.ONE * 0.001)


## The offline generator has to emit the same shape the oracle does, or a solo
## run builds a floor the shared validator would reject. S1 ships one flat
## number per field on every floor; A1 and B1 replace these with the curves.
func test_the_local_generator_emits_the_toughness_and_heal_fields_the_contract_requires() -> void:
	for floor in [0, 4, 9]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)

		assert_array(ContractLoader.validate("floor", doc)).is_empty()
		var spawns: Array = doc["spawns"]
		assert_bool(spawns.is_empty()).is_false()
		for spawn in spawns:
			assert_int(int(spawn["hp_max"])).is_equal(100)
			assert_int(int(spawn["strike_power"])).is_equal(12)
		assert_float(float(doc["heal_on_kill"])).is_equal_approx(1.0, 0.001)
		assert_str(String(doc["stairs_room"])).is_equal(String(doc["boss"]["room"]))
		assert_float(float(doc["respawn_after_s"])).is_equal_approx(300.0, 0.001)


func _fixture(file_name: String) -> Dictionary:
	var path := "%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]
	var doc := TestSupport.make_floor_doc(path)
	assert_bool(doc.is_empty()).override_failure_message("cannot read %s" % path).is_false()
	return doc


## A floor's spawns carry their room in their actor id, so a suite can ask for
## one room's bodies without re-deriving the embedding to find them by position.
func _enemies_in_room(_doc: Dictionary, room_id: String) -> Array:
	var prefix := "enemy:%s:" % room_id
	var found: Array = []
	for child in _arena.actors.get_children():
		if child is EnemySquare and String(child.actor_id).begins_with(prefix):
			found.append(child)
	return found


func _enemy_with_id(actor_id: String) -> EnemySquare:
	for child in _arena.actors.get_children():
		if child is EnemySquare and String(child.actor_id) == actor_id:
			return child
	return null


func _first_npc() -> NPCSquare:
	for child in _arena.actors.get_children():
		if child is NPCSquare:
			return child
	return null


func _npc_with_text(text: String) -> NPCSquare:
	for child in _arena.actors.get_children():
		if child is NPCSquare and String(child.persona_text) == text:
			return child
	return null


func _build_floor_with_player_at(pos: Vector2, spawns: Array) -> PlayerActor:
	var doc := _fixture("03_with_personas_and_rumors.json")
	doc["personas"] = []
	doc["spawns"] = spawns
	var player: PlayerActor = auto_free(TestSupport.make_player())
	player.global_position = pos
	_arena.actors.add_child(player, true)
	_arena.build_floor(doc)
	return player


func _entry_neutral_spawn() -> Dictionary:
	return {
		"room": "room:0",
		"actor_kind": "neutral",
		"archetype": "npc",
		"telegraph_tier": 0,
		"count": 1,
		"persona_id": null,
		"hp_max": 100,
		"strike_power": 12,
	}
