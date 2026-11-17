extends GdUnitTestSuite

# What a floor document says stands on a floor, and what actually ends up
# standing there. Persona numbers are copied, never derived: since the contract
# carries `disposition`/`will_max`/`hp_max` outright, any band or scaling on
# this side would be a second, drifting opinion about a body the oracle already
# described.

const BOSS_BODY_HALF_EXTENT_PX := 18.0
const MINIBOSS_EVENT_ID := "event:5:0"
const HOSTILE_ROOM_ID := "room:1"
const TWO_HOSTILE_ROOM_ID := "room:2"
const MINIBOSS_ROOM_ID := "room:6"
const BOSS_ROOM_ID := "room:3"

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


## #611: the oracle puts personas in hostile chambers, and a non-entry room
## used to give every cross-entry spawn the same stand-point, its centre. The
## persona (drawn grey, `COLOR_NEUTRAL`) landed exactly on the red husk, so one
## grey square covered the other.
func test_a_persona_never_spawns_on_a_hostile_sharing_its_room() -> void:
	var doc := _fixture("03_with_personas_and_rumors.json")
	_arena.build_floor(doc)

	var centers: Dictionary = _arena.floor_state.room_centers
	var hostiles := _enemies_in_room(doc, HOSTILE_ROOM_ID)
	assert_int(hostiles.size()).is_equal(1)
	assert_vector(hostiles[0].global_position).is_equal_approx(
		centers[HOSTILE_ROOM_ID], Vector2.ONE * 0.001
	)
	_assert_no_two_bodies_within_a_tile()


## The row keeps its documented offsets; it is the later persona that steps
## aside, so a hostile roster stands exactly where the document puts it.
func test_personas_in_a_two_hostile_room_stand_clear_and_the_row_keeps_its_offsets() -> void:
	var doc := _fixture("05_miniboss_bravest.json")
	_arena.build_floor(doc)

	var center: Vector2 = _arena.floor_state.room_centers[TWO_HOSTILE_ROOM_ID]
	var hostiles := _enemies_in_room(doc, TWO_HOSTILE_ROOM_ID)
	assert_int(hostiles.size()).is_equal(2)
	var half_tile := Arena.TILE_PX * 0.5
	var seen := [hostiles[0].global_position.x, hostiles[1].global_position.x]
	seen.sort()
	assert_float(seen[0]).is_equal_approx(center.x - half_tile, 0.001)
	assert_float(seen[1]).is_equal_approx(center.x + half_tile, 0.001)
	assert_float(hostiles[0].global_position.y).is_equal_approx(center.y, 0.001)
	assert_float(hostiles[1].global_position.y).is_equal_approx(center.y, 0.001)
	_assert_no_two_bodies_within_a_tile()


## A refresh stands a backfill replacement up in the dead persona's room. That
## room's centre is where a hostile already stands, so the replacement has to
## step off it rather than land on it.
func test_a_backfill_replacement_does_not_land_on_a_standing_body() -> void:
	var doc := FloorFixtures.make_two_room_floor_doc(2)
	_arena.build_floor(doc)
	var hostiles := _enemies_in_room(doc, HOSTILE_ROOM_ID)
	assert_int(hostiles.size()).is_equal(1)

	var refreshed := doc.duplicate(true)
	var persona := TestSupport.make_persona("persona:2:0", "Oreni")
	persona["room"] = HOSTILE_ROOM_ID
	refreshed["personas"].append(persona)
	var spawn := _entry_neutral_spawn()
	spawn["room"] = HOSTILE_ROOM_ID
	spawn["persona_id"] = "persona:2:0"
	refreshed["spawns"].append(spawn)
	_arena.floor_spawner.apply_refresh(refreshed)

	var replacement := _first_npc()
	assert_bool(replacement != null).override_failure_message("no replacement spawned").is_true()
	if replacement == null:
		return
	(
		assert_float(replacement.global_position.distance_to(hostiles[0].global_position))
		. is_greater_equal(Arena.TILE_PX)
	)


## The miniboss stands 52 px east of its room's centre. At four members a row
## member stands 48 px east, so the fixed offset put the two four pixels apart.
func test_a_miniboss_does_not_stand_on_a_row_member() -> void:
	var doc := _fixture("05_miniboss_bravest.json")
	for spawn: Dictionary in doc["spawns"]:
		if String(spawn["room"]) == MINIBOSS_ROOM_ID and String(spawn["actor_kind"]) == "hostile":
			spawn["count"] = 4
	_arena.build_floor(doc)

	var miniboss := _enemy_with_id(FloorSpawner.miniboss_actor_id(MINIBOSS_EVENT_ID))
	assert_bool(miniboss != null).override_failure_message("no miniboss was spawned").is_true()
	assert_int(_enemies_in_room(doc, MINIBOSS_ROOM_ID).size()).is_equal(4)
	_assert_no_two_bodies_within_a_tile()


## The boss is placed outside the occupancy rule on purpose: a regression that
## routes it through the rule would move it off its room's centre. Generated
## documents never share the boss room, so the document is built to.
func test_the_boss_stands_at_its_room_centre_whatever_else_shares_the_room() -> void:
	var doc := _fixture("03_with_personas_and_rumors.json")
	doc["spawns"][1]["room"] = BOSS_ROOM_ID
	doc["personas"][0]["room"] = BOSS_ROOM_ID
	_arena.build_floor(doc)

	var boss := _enemy_with_id(FloorSpawner.BOSS_ACTOR_ID)
	assert_bool(boss != null).override_failure_message("no boss was spawned").is_true()
	if boss == null:
		return
	var centers: Dictionary = _arena.floor_state.room_centers
	assert_vector(boss.global_position).is_equal_approx(centers[BOSS_ROOM_ID], Vector2.ONE * 0.001)


## The offline generator mirrors the oracle's roster, and it appends a neutral
## social spawn that can land in a hostile chamber. Guard, not a repro: it may
## pass before the fix.
func test_local_floors_never_stand_two_bodies_within_a_tile() -> void:
	for floor: int in [0, 4, 5, 9, 15]:
		_arena.build_floor(LocalFloorGenerator.build("world-1", floor, 4242))
		await get_tree().process_frame
		_assert_no_two_bodies_within_a_tile()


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
## run builds a floor the shared validator would reject.
func test_the_local_generator_emits_the_toughness_and_heal_fields_the_contract_requires() -> void:
	for floor: int in [0, 4, 5, 7, 9, 10, 11]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)

		assert_array(ContractLoader.validate("floor", doc)).is_empty()
		var spawns: Array = doc["spawns"]
		# A boss floor holds no hostile pack (D-CADENCE as amended by #1043).
		if LocalFloorGenerator.is_boss_floor(floor):
			for spawn in spawns:
				assert_str(String(spawn["actor_kind"])).is_not_equal("hostile")
		else:
			assert_bool(spawns.is_empty()).is_false()
			for spawn in spawns:
				assert_int(int(spawn["hp_max"])).is_equal(LocalFloorGenerator.hostile_hp_max(floor))
				assert_int(int(spawn["strike_power"])).is_equal(
					LocalFloorGenerator.hostile_strike_power(floor)
				)
		assert_float(float(doc["heal_on_kill"])).is_equal_approx(
			LocalFloorGenerator.heal_on_kill(floor), 0.001
		)
		assert_int(int(doc["respawn_after_ticks"])).is_equal(300_000)
		assert_dict(doc[ContractFloorChecks.POOL_ON_DEFEAT_FIELD]).is_equal(
			LocalFloorGenerator.pool_on_defeat(floor)
		)


## D-FODDER: flat and untelegraphed through floor four, ramping to the first
## boss floor's 100/12 and past it. Pinned as absolute numbers rather than
## against the curve functions, so a curve rewritten to a different shape is a
## failure here rather than a test that agrees with whatever it is handed.
func test_the_toughness_curve_is_flat_through_the_fodder_floors_then_ramps() -> void:
	for floor: int in range(0, 5):
		assert_int(LocalFloorGenerator.hostile_hp_max(floor)).is_equal(30)
		assert_int(LocalFloorGenerator.hostile_strike_power(floor)).is_equal(9)
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		for spawn in doc["spawns"]:
			assert_int(int(spawn["telegraph_tier"])).is_equal(0)

	# Mid-ramp. Strike power carries only three points across six floors, so
	# rounding lands it on 12 a floor early; HP has the range to stay strictly
	# under until the boss floor. The curve is pinned at its endpoints and
	# required to never fall, which is the property that matters.
	assert_int(LocalFloorGenerator.hostile_hp_max(7)).is_greater(30)
	assert_int(LocalFloorGenerator.hostile_hp_max(7)).is_less(100)
	assert_int(LocalFloorGenerator.hostile_strike_power(7)).is_greater(9)
	assert_int(LocalFloorGenerator.hostile_strike_power(7)).is_less(12)

	assert_int(LocalFloorGenerator.hostile_hp_max(10)).is_greater_equal(100)
	assert_int(LocalFloorGenerator.hostile_strike_power(10)).is_greater_equal(12)
	assert_int(LocalFloorGenerator.hostile_hp_max(11)).is_greater(100)
	assert_int(LocalFloorGenerator.hostile_strike_power(11)).is_greater(12)

	for floor: int in range(1, 21):
		(
			assert_int(LocalFloorGenerator.hostile_hp_max(floor))
			. override_failure_message("hp_max fell at floor %d" % floor)
			. is_greater_equal(LocalFloorGenerator.hostile_hp_max(floor - 1))
		)
		(
			assert_int(LocalFloorGenerator.hostile_strike_power(floor))
			. override_failure_message("strike_power fell at floor %d" % floor)
			. is_greater_equal(LocalFloorGenerator.hostile_strike_power(floor - 1))
		)


## D-HEAL: a kill pays the whole bar back while the floors are fodder, half of
## it once the curve bites, and a quarter on a boss floor.
func test_the_heal_ramp_pays_less_the_deeper_the_floor() -> void:
	for floor: int in range(0, 5):
		assert_float(LocalFloorGenerator.heal_on_kill(floor)).is_equal_approx(1.0, 0.001)
	for floor: int in [5, 7, 9, 11, 19]:
		assert_float(LocalFloorGenerator.heal_on_kill(floor)).is_equal_approx(0.5, 0.001)
	for floor: int in [10, 20, 30]:
		assert_float(LocalFloorGenerator.heal_on_kill(floor)).is_equal_approx(0.25, 0.001)


## RFC 0015 A3: structure only, never absolute numbers (those live in the parity
## suite via `contract/fixtures/pool_on_defeat`). Both shares sit on [0, 1], a
## boss floor's pair is strictly lower, and every non-boss floor shares one pair.
func test_the_defeat_shares_are_two_tiers_with_the_boss_pair_lower() -> void:
	var non_boss: Dictionary = LocalFloorGenerator.pool_on_defeat(1)
	for floor: int in [0, 1, 4, 5, 9, 11, 19, 20, 30]:
		var pair: Dictionary = LocalFloorGenerator.pool_on_defeat(floor)
		for key: String in ContractFloorChecks.POOL_ON_DEFEAT_KEYS:
			assert_float(float(pair[key])).is_between(0.0, 1.0)
		if LocalFloorGenerator.is_boss_floor(floor):
			assert_float(float(pair["body"])).is_less(float(non_boss["body"]))
			assert_float(float(pair["mana"])).is_less(float(non_boss["mana"]))
		else:
			assert_dict(pair).is_equal(non_boss)


## D-CADENCE: a boss on every tenth floor from ten on, and nothing but the
## stairs on the floors between. Floor zero is the first combat floor, not a
## tenth one, so it never carries a boss.
func test_only_every_tenth_floor_from_ten_on_carries_a_boss() -> void:
	for floor: int in range(0, 31):
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var expected := floor > 0 and floor % 10 == 0

		assert_array(ContractLoader.validate("floor", doc)).is_empty()
		(
			assert_bool(doc.has("boss"))
			. override_failure_message("floor %d: boss presence is wrong" % floor)
			. is_equal(expected)
		)
		var stairs_room := String(doc["stairs_room"])
		var kinds: Dictionary = {}
		for room in doc["rooms"]:
			kinds[String(room["id"])] = String(room["kind"])
		(
			assert_bool(kinds.has(stairs_room))
			. override_failure_message("floor %d: stairs_room names no room" % floor)
			. is_true()
		)
		assert_str(String(kinds[stairs_room])).is_equal("boss" if expected else "chamber")
		if expected:
			assert_str(String(doc["boss"]["room"])).is_equal(stairs_room)


## A miniboss is a cadence beat, not a die roll: it lands only on the halfway
## floors, however many seeds are swept looking for one elsewhere.
func test_a_miniboss_event_only_appears_on_the_halfway_floors() -> void:
	for floor: int in range(1, 21):
		for seed: int in [1, 4242, 99991, 20260915]:
			var doc := LocalFloorGenerator.build("world-1", floor, seed)
			for event in doc["events"]:
				if String(event["kind"]) != ContractVocabulary.MINIBOSS_EVENT_KIND:
					continue
				(
					assert_int(floor % 10)
					. override_failure_message(
						"floor %d seed %d carries a miniboss off the cadence" % [floor, seed]
					)
					. is_equal(5)
				)


## Fodder floors run two rooms longer, so the opening of a descent is a place to
## practise the verbs rather than a corridor.
func test_the_fodder_floors_run_two_rooms_longer() -> void:
	for floor: int in range(0, 5):
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var expected := LocalFloorGenerator.ROOM_COUNT_BASE + floor / 2 + 2
		assert_int((doc["rooms"] as Array).size()).is_equal(expected)
	for floor: int in [5, 6, 8]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var expected := LocalFloorGenerator.ROOM_COUNT_BASE + floor / 2
		assert_int((doc["rooms"] as Array).size()).is_equal(expected)


## D-FODDER on the dispatch side: what a body can take and what its strike costs
## come from the spawn entry, not from `Actor`'s defaults. The values are
## deliberately unlike the defaults, or this passes without anything reading the
## document at all.
func test_a_dispatched_hostile_carries_the_spawn_entrys_toughness() -> void:
	var doc := _fixture("01_basic.json")
	doc["spawns"] = [FloorFixtures.make_hostile_spawn("room:1", 0, 1, 55, 7)]
	_arena.build_floor(doc)

	var hostiles := _enemies_in_room(doc, "room:1")
	assert_int(hostiles.size()).is_equal(1)
	var enemy: EnemySquare = hostiles[0]
	assert_float(enemy.hp_max).is_equal_approx(55.0, 0.001)
	assert_float(enemy.hp).is_equal_approx(55.0, 0.001)
	assert_float(enemy.verb_controller.verb_params.strike.power).is_equal_approx(7.0, 0.001)


## The ticket's literal acceptance criterion: a fodder body (hp_max=30,
## strike_power=9) dies in three player strikes, and its own strike needs
## twelve to kill a fresh player. Driven through real `Actor.take_damage`
## calls, counted to death, rather than asserting the values landed on the
## body — every other test in this file would still pass if the damage
## arithmetic (or a strike verb that never read `verb_params.strike.power`)
## were broken.
func test_the_fodder_body_dies_in_three_and_kills_a_fresh_player_in_twelve() -> void:
	var doc := _fixture("01_basic.json")
	doc["spawns"] = [FloorFixtures.make_hostile_spawn("room:1", 0, 1, 30, 9)]
	_arena.build_floor(doc)
	var hostiles := _enemies_in_room(doc, "room:1")
	assert_int(hostiles.size()).is_equal(1)
	var enemy: EnemySquare = hostiles[0]

	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)

	var player_power: float = player.verb_controller.verb_params.strike.power
	var enemy_power: float = enemy.verb_controller.verb_params.strike.power

	var strikes_to_kill_enemy := 0
	while enemy.hp > 0.0:
		enemy.take_damage(player_power, player.actor_id)
		strikes_to_kill_enemy += 1
	(
		assert_int(strikes_to_kill_enemy)
		. override_failure_message(
			(
				"expected 3 player strikes at power %s to kill a %s-hp fodder body, took %d"
				% [player_power, enemy.hp_max, strikes_to_kill_enemy]
			)
		)
		. is_equal(3)
	)

	player.hp = player.hp_max
	var strikes_to_kill_player := 0
	while player.hp > 0.0:
		player.take_damage(enemy_power, enemy.actor_id)
		strikes_to_kill_player += 1
	(
		assert_int(strikes_to_kill_player)
		. override_failure_message(
			(
				"expected 12 fodder strikes at power %s to kill a fresh %s-hp player, took %d"
				% [enemy_power, player.hp_max, strikes_to_kill_player]
			)
		)
		. is_equal(12)
	)


## The stairs stand where `stairs_room` says, on a floor with no boss at all.
func test_a_bossless_floor_builds_and_puts_the_stairs_in_its_stairs_room() -> void:
	var doc := _fixture("04_no_boss.json")
	_arena.build_floor(doc)

	assert_bool(doc.has("boss")).is_false()
	assert_object(_enemy_with_id(FloorSpawner.BOSS_ACTOR_ID)).is_null()
	var stairs := _arena.find_child("Stairs", true, false) as Stairs
	assert_object(stairs).is_not_null()
	var centers: Dictionary = _arena.floor_state.room_centers
	assert_vector(stairs.position).is_equal_approx(
		centers[String(doc["stairs_room"])], Vector2.ONE * 0.001
	)


## Every floor's entry room holds no hostile spawn, so an arriving party is
## never ambushed on landing. General to every floor rather than hub-specific:
## the hub (D-HUB) is floor zero's entry room alone, and this rule covers floor
## nine's entry room just the same. Mirrors the oracle's chamber-only roster
## (D-FLOOR parity). Floor 10 is a boss floor and holds no hostile at all
## (D-CADENCE as amended by #1043), so it passes vacuously; the entry-room rule
## is exercised by the non-boss floors 0, 4 and 9.
func test_no_floors_entry_room_ever_gets_a_hostile_spawn() -> void:
	for floor: int in [0, 4, 9, 10]:
		var doc := LocalFloorGenerator.build("world-1", floor, 4242)
		var entry_room := ""
		for room in doc["rooms"]:
			if String(room["kind"]) == "entry":
				entry_room = String(room["id"])
		(
			assert_str(entry_room)
			. override_failure_message("floor %d names no entry room" % floor)
			. is_not_empty()
		)
		for spawn in doc["spawns"]:
			if String(spawn["actor_kind"]) == "hostile":
				(
					assert_str(String(spawn["room"]))
					. override_failure_message("floor %d puts a hostile in the entry room" % floor)
					. is_not_equal(entry_room)
				)


## A miniboss's `name`/`will_max`/`archetype` come off the document (D-BRAVEST,
## RFC 0008 B1), not a floor-index formula -- `hp_max` alone stays
## formula-derived, since the contract's `floor_event` schema has no `hp_max`
## field.
func test_a_miniboss_spawns_with_the_documents_name_will_max_and_archetype() -> void:
	var doc := _fixture("05_miniboss_bravest.json")
	_arena.build_floor(doc)
	var miniboss_id := FloorSpawner.miniboss_actor_id(MINIBOSS_EVENT_ID)
	var miniboss := _enemy_with_id(miniboss_id)
	assert_bool(miniboss != null).override_failure_message("no miniboss was spawned").is_true()
	if miniboss == null:
		return
	assert_str(miniboss.persona_name).is_equal("Halbrec")
	assert_float(miniboss.will_max).is_equal_approx(90.0, 0.001)
	assert_float(miniboss.will).is_equal_approx(90.0, 0.001)
	assert_str(miniboss.archetype).is_equal(ContractVocabulary.BRAVEST_ARCHETYPE)
	assert_float(miniboss.hp_max).is_equal_approx(80.0 + 5 * 20.0, 0.001)

	# The break event a persuade lands on the miniboss carries the same
	# actor id the spawn minted -- the acceptance bullet's "same break event...
	# with the miniboss's actor id".
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)
	miniboss.disposition = -0.5
	miniboss.will = 1.0
	var event := player.verb_controller.resolve("persuade", {"target": miniboss})
	assert_str(String(event.get("target", ""))).is_equal(miniboss_id)


## The schema's own back-compat guarantee: a miniboss event carrying none of the
## three optional fields still spawns, on the old floor-index formulas.
func test_a_miniboss_with_no_bravest_fields_still_spawns_with_formula_defaults() -> void:
	var doc := _fixture("05_miniboss_bravest.json")
	for event: Dictionary in doc["events"]:
		event.erase("name")
		event.erase("will_max")
		event.erase("motif_id")
	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	_arena.build_floor(doc)
	var miniboss := _enemy_with_id(FloorSpawner.miniboss_actor_id(MINIBOSS_EVENT_ID))
	assert_bool(miniboss != null).override_failure_message("no miniboss was spawned").is_true()
	if miniboss == null:
		return
	assert_str(miniboss.persona_name).is_empty()
	assert_float(miniboss.will_max).is_equal_approx(60.0 + 5 * 10.0, 0.001)


## The offline generator has to carry the same three fields the oracle does, or
## a solo run's miniboss event fails the shared validator.
func test_the_local_generators_floor_five_carries_a_named_bravest_that_validates() -> void:
	# Seed 6, matching `contract/fixtures/floor/valid/05_miniboss_bravest.json` --
	# the one floor-5 seed a miniboss event is known to land on (the retired
	# shop, firepit and social draws of the same slot are no longer emitted, #1176).
	var doc := LocalFloorGenerator.build("world-1", 5, 6)
	var miniboss_events: Array = []
	for event: Dictionary in doc["events"]:
		if String(event["kind"]) == ContractVocabulary.MINIBOSS_EVENT_KIND:
			miniboss_events.append(event)
	assert_int(miniboss_events.size()).is_equal(1)
	var event: Dictionary = miniboss_events[0]
	assert_str(String(event.get("name", ""))).is_not_empty()
	assert_bool(event.has("will_max")).is_true()
	assert_bool(MotifCatalog.motif_ids().has(String(event.get("motif_id", "")))).is_true()
	assert_array(ContractLoader.validate("floor", doc)).is_empty()


## Floor 9 of the 2026-11-12 playtest stood its one persona on the stairs down: a
## lone body in a room other than the entry spawns at the room's centre, and the
## stairs stand there too. The checkpoint has the same shape. A spawn keeps every
## trigger's tile clear.
func test_a_lone_neutral_spawn_never_stands_on_the_stairs_or_the_checkpoint() -> void:
	for trigger_key: String in ["stairs_room", "checkpoint"]:
		var doc := _fixture("01_basic.json")
		var spawn := _entry_neutral_spawn()
		spawn["room"] = doc[trigger_key]
		doc["spawns"].append(spawn)
		_arena.build_floor(doc)
		await get_tree().process_frame
		assert_object(_first_npc()).is_not_null()
		_assert_no_body_on_a_trigger()


## Guard over the offline generator, which can put a persona in the stairs or
## checkpoint room the same way the oracle's roster can.
func test_local_floors_never_stand_a_body_on_a_trigger() -> void:
	for floor: int in [0, 1, 3, 4, 6, 7, 9, 15]:
		_arena.build_floor(LocalFloorGenerator.build("world-1", floor, 4242))
		await get_tree().process_frame
		_assert_no_body_on_a_trigger()


## A warp lands on its checkpoint, but never on a body standing there. Two bodies
## put down on one point cannot step apart: a turn step is one
## `move_and_collide`, and from a coincident overlap it moves nothing.
func test_a_warp_onto_an_occupied_checkpoint_lands_a_tile_clear_of_the_body() -> void:
	_arena.build_floor(_fixture("01_basic.json"))
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	var hostiles := _enemies_in_room({}, HOSTILE_ROOM_ID)
	assert_object(checkpoint).is_not_null()
	assert_int(hostiles.size()).is_equal(1)
	if checkpoint == null or hostiles.is_empty():
		return
	var standing: EnemySquare = hostiles[0]
	standing.global_position = checkpoint.global_position
	var player := TestSupport.add_player_to_arena(self, _arena, "player:warp")
	var key := FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)

	assert_bool(_arena.floor_transitions.place_at_checkpoint(player, key)).is_true()

	assert_float(player.global_position.distance_to(standing.global_position)).is_greater_equal(
		Arena.TILE_PX
	)


func test_a_warp_onto_a_clear_checkpoint_lands_on_it() -> void:
	_arena.build_floor(_fixture("01_basic.json"))
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(checkpoint).is_not_null()
	if checkpoint == null:
		return
	var player := TestSupport.add_player_to_arena(self, _arena, "player:warp")
	var key := FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)

	assert_bool(_arena.floor_transitions.place_at_checkpoint(player, key)).is_true()

	assert_vector(player.global_position).is_equal_approx(
		checkpoint.global_position, Vector2.ONE * 0.001
	)


## An ascent lands beside the stairs down of the floor above, and the same rule
## holds there: a body standing on that spot moves the landing, not the body.
func test_an_ascent_onto_an_occupied_landing_lands_a_tile_clear_of_the_body() -> void:
	_arena.build_floor(_fixture("01_basic.json"))
	var stairs := FloorFixtures.find_stairs(_arena)
	var hostiles := _enemies_in_room({}, HOSTILE_ROOM_ID)
	assert_object(stairs).is_not_null()
	assert_int(hostiles.size()).is_equal(1)
	if stairs == null or hostiles.is_empty():
		return
	var standing: EnemySquare = hostiles[0]
	standing.global_position = stairs.global_position + FloorTransitions.TRIGGER_STANDOFF_PX
	var player := TestSupport.add_player_to_arena(self, _arena, "player:ascend")

	assert_bool(_arena.floor_transitions._place_at_stairs_down(player)).is_true()

	assert_float(player.global_position.distance_to(standing.global_position)).is_greater_equal(
		Arena.TILE_PX
	)


## No current spawn path reaches the stairs up (the entry candidates all sit at
## or below the arrival row, the stairs up in the north-west corner), so the
## reservation is held at the predicate: every trigger point, the stairs up's
## included, is never a clear spot.
func test_no_trigger_point_is_ever_a_clear_spawn_spot() -> void:
	_arena.build_floor(LocalFloorGenerator.build("world-1", 1, 4242))
	await get_tree().process_frame
	var points := _arena.floor_state.trigger_points()
	assert_int(points.size()).is_equal(3)
	for point: Vector2 in points:
		(
			assert_bool(_arena.floor_spawner._is_spot_clear(point))
			. override_failure_message("trigger point %s reads as a clear spawn spot" % point)
			. is_false()
		)


## The spawner keeps clear of `FloorState.trigger_points`, and the trigger nodes
## are placed from it too. If the two ever disagree, spawns would keep clear of
## a spot nothing stands on.
func test_the_trigger_nodes_stand_on_the_trigger_points() -> void:
	_arena.build_floor(LocalFloorGenerator.build("world-1", 1, 4242))
	await get_tree().process_frame
	var stairs := FloorFixtures.find_stairs(_arena)
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs).is_not_null()
	assert_object(checkpoint).is_not_null()
	assert_object(stairs_up).is_not_null()
	if stairs == null or checkpoint == null or stairs_up == null:
		return
	var state := _arena.floor_state
	var tolerance := Vector2.ONE * 0.001
	assert_vector(stairs.global_position).is_equal_approx(state.stairs_down_point(), tolerance)
	assert_vector(checkpoint.global_position).is_equal_approx(state.checkpoint_point(), tolerance)
	assert_vector(stairs_up.global_position).is_equal_approx(state.stairs_up_point(), tolerance)


## Every non-player body stands at least a tile from every trigger on the floor.
## The boss is the one body placed on a trigger by design (its room's centre is
## the stairs room's on a boss floor), so it is left out.
func _assert_no_body_on_a_trigger() -> void:
	var triggers: Array[Node2D] = []
	for trigger: Node2D in [
		FloorFixtures.find_stairs(_arena),
		FloorFixtures.find_checkpoint(_arena),
		FloorFixtures.find_stairs_up(_arena),
	]:
		if trigger != null:
			triggers.append(trigger)
	assert_int(triggers.size()).is_greater_equal(2)
	for child in _arena.actors.get_children():
		if child is PlayerActor or not child is Actor:
			continue
		var body := child as Actor
		if body.actor_id == FloorSpawner.BOSS_ACTOR_ID:
			continue
		for trigger in triggers:
			var apart := body.global_position.distance_to(trigger.global_position)
			(
				assert_float(apart)
				. override_failure_message(
					"%s stands %s px from %s" % [body.actor_id, apart, trigger.name]
				)
				. is_greater_equal(Arena.TILE_PX)
			)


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


## Every pair of bodies on the floor stands at least a tile apart, the #153
## entry rule applied to the whole floor. Read straight after a build or a
## refresh, before any physics frame can have pushed a body.
func _assert_no_two_bodies_within_a_tile() -> void:
	var bodies: Array[Actor] = []
	for child in _arena.actors.get_children():
		if child is Actor:
			bodies.append(child as Actor)
	for left_index in bodies.size():
		for right_index in range(left_index + 1, bodies.size()):
			var left := bodies[left_index]
			var right := bodies[right_index]
			var apart := left.global_position.distance_to(right.global_position)
			(
				assert_float(apart)
				. override_failure_message(
					(
						"%s and %s stand %s px apart at %s and %s"
						% [
							left.actor_id,
							right.actor_id,
							apart,
							left.global_position,
							right.global_position
						]
					)
				)
				. is_greater_equal(Arena.TILE_PX)
			)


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
