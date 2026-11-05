extends GdUnitTestSuite

## A floor document's stat block lands on the body it spawned (RFC 0012 B3),
## on the authority. Applying a block is never gated: no `--spawn-attributes`
## anywhere here, only documents that carry blocks and documents that do not.
## Hostiles and the boss are applied; a persona's block and her neutral spawn's
## stay unread (no consumer exists yet), which fixture 09 documents. The
## replicated half is `test_networking_hostile_attributes.gd`.

const FIXTURE_FORMAT := "%s/fixtures/floor/valid/%s"
const BLOCK_FIXTURE := "09_hostile_attributes_and_resist.json"
const BASIC_FIXTURE := "01_basic.json"
const BLOW_TYPE_FIXTURE := "15_spawn_blow_type_each_of_five.json"
const VECTORS_FORMAT := "%s/fixtures/gap_curve/01_vectors.json"
const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_hostile_takes_its_spawns_block_and_keeps_its_toughness() -> void:
	var doc := _fixture(BLOCK_FIXTURE)
	var spawn: Dictionary = doc["spawns"][0]
	_net.server_arena.build_floor(doc)

	var hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	if hostile == null:
		return
	assert_dict(hostile.attributes).is_equal(_as_floats(spawn[ActorAttributes.ATTRIBUTES_KEY]))
	assert_dict(hostile.resist).is_equal(_as_floats(spawn[ActorAttributes.RESIST_KEY]))
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		assert_int(typeof(hostile.attributes[key])).is_equal(TYPE_FLOAT)
	assert_float(hostile.hp_max).is_equal(float(spawn["hp_max"]))
	assert_float(hostile.verb_controller.verb_params.strike.power).is_equal(
		float(spawn["strike_power"])
	)


func test_the_boss_takes_its_own_block() -> void:
	var doc := _fixture(BLOCK_FIXTURE)
	var boss: Dictionary = doc["boss"]
	_net.server_arena.build_floor(doc)

	var body := _net.server_arena.actor_for_id(FloorSpawner.BOSS_ACTOR_ID)
	assert_object(body).is_not_null()
	if body == null:
		return
	assert_dict(body.attributes).is_equal(_as_floats(boss[ActorAttributes.ATTRIBUTES_KEY]))
	assert_dict(body.resist).is_equal(_as_floats(boss[ActorAttributes.RESIST_KEY]))
	assert_float(body.hp_max).is_equal(float(boss["hp_max"]))
	# RFC 0014 B5: a boss never carries a blow type, so it stays untyped.
	assert_str((body as EnemySquare).blow_type).is_empty()


## The hostiles-only decision: fixture 09's persona and her neutral spawn both
## carry blocks, and neither reaches an `NPCSquare`.
func test_persona_and_neutral_spawn_blocks_stay_unread() -> void:
	_net.server_arena.build_floor(_fixture(BLOCK_FIXTURE))

	var npcs := 0
	for child: Node in _net.server_arena.actors.get_children():
		if not child is NPCSquare:
			continue
		npcs += 1
		assert_dict((child as Actor).attributes).is_empty()
		assert_dict((child as Actor).resist).is_empty()
	assert_int(npcs).is_greater(0)


func test_a_floor_without_a_block_leaves_the_hostile_neutral() -> void:
	_net.server_arena.build_floor(_fixture(BASIC_FIXTURE))

	var hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	if hostile == null:
		return
	assert_dict(hostile.attributes).is_empty()
	assert_dict(hostile.resist).is_empty()
	assert_str((hostile as EnemySquare).blow_type).is_empty()
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		assert_float(ActorAttributes.value(hostile.attributes, key)).is_equal(
			ActorAttributes.NEUTRAL
		)


## The block moves nothing else: fixture 09 with its hostile's block taken out
## builds the same body in every other respect.
func test_stripping_the_block_changes_nothing_else() -> void:
	var stripped := _fixture(BLOCK_FIXTURE)
	var spawn: Dictionary = stripped["spawns"][0]
	spawn.erase(ActorAttributes.ATTRIBUTES_KEY)
	spawn.erase(ActorAttributes.RESIST_KEY)
	_net.server_arena.build_floor(stripped)
	var without := _snapshot(_net.server_arena.actor_for_id(HOSTILE_ID))
	_net.teardown()
	_net = NetLoopback.new(get_tree())
	_net.server_arena.build_floor(_fixture(BLOCK_FIXTURE))
	var with_block := _snapshot(_net.server_arena.actor_for_id(HOSTILE_ID))

	assert_dict(without).is_not_empty()
	assert_dict(with_block).is_equal(without)


## R13: A1's golden vectors hold between a hostile's applied block and a player's
## store, on the authority. Rows with a non-integer value are skipped: the
## contract's attribute scale is integral, so no document carries one.
func test_the_a1_vectors_hold_between_a_spawned_block_and_a_players_store() -> void:
	_net.server_arena.build_floor(_fixture(BASIC_FIXTURE))
	var player := _net.server_arena.floor_spawner.spawn_player(1)
	assert_object(player).is_not_null()
	if player == null:
		return
	var vectors := _vectors()
	var tolerance := float(vectors["tolerance"])
	var swept := 0
	for row: Dictionary in vectors["vectors"]:
		var actor_value := float(row["actor"])
		var opposition := float(row["opposition"])
		if not _is_integral(actor_value) or not _is_integral(opposition):
			continue
		swept += 1
		var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
		ActorAttributes.apply_spawn_block(
			enemy, {ActorAttributes.ATTRIBUTES_KEY: _six_ints(int(actor_value))}
		)
		_net.server_arena._on_attributes_received(player.actor_id, _six_of(opposition))
		for key: String in ActorAttributes.ATTRIBUTE_KEYS:
			var gap := GapCurve.gap(
				ActorAttributes.value(enemy.attributes, key),
				ActorAttributes.value(player.attributes, key)
			)
			(
				assert_float(gap)
				. override_failure_message("%s vs %s on %s" % [actor_value, opposition, key])
				. is_equal_approx(float(row["gap"]), tolerance)
			)
	assert_int(swept).is_equal(23)


## The offline mirror's block reaches the arena's bodies unchanged.
func test_a_mirrored_floors_blocks_reach_its_bodies() -> void:
	var doc := LocalFloorGenerator.build("world-1", 6, 4242, true)
	_net.server_arena.build_floor(doc)

	var spawns: Array = doc["spawns"]
	var checked := 0
	for entry: int in spawns.size():
		var spawn: Dictionary = spawns[entry]
		if String(spawn["actor_kind"]) != FloorSpawner.HOSTILE_ACTOR_KIND:
			continue
		for index: int in int(spawn["count"]):
			var actor_id := _net.server_arena.floor_spawner.spawn_actor_id(
				spawn, String(spawn["room"]), entry, index, true
			)
			var body := _net.server_arena.actor_for_id(actor_id)
			assert_object(body).override_failure_message(actor_id).is_not_null()
			if body == null:
				continue
			checked += 1
			assert_dict(body.attributes).is_equal(_as_floats(spawn[ActorAttributes.ATTRIBUTES_KEY]))
			assert_dict(body.resist).is_equal(_as_floats(spawn.get(ActorAttributes.RESIST_KEY, {})))
	assert_int(checked).is_greater(0)


## RFC 0014 B5: a spawn's `blow_type` reaches its body raw (`dark` and `light`
## are stored, and neutralised only when a blow reads them), in the document's
## order, and a spawn without one leaves its body untyped.
func test_a_spawn_carrying_blow_type_reaches_its_body_and_a_neutral_stays_untyped() -> void:
	var doc := _fixture(BLOW_TYPE_FIXTURE)
	_net.server_arena.build_floor(doc)

	var spawns: Array = doc["spawns"]
	var seen: Array = []
	for entry: int in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var actor_id := _net.server_arena.floor_spawner.spawn_actor_id(
			spawn, String(spawn["room"]), entry, 0, true
		)
		var body := _net.server_arena.actor_for_id(actor_id)
		assert_object(body).override_failure_message(actor_id).is_not_null()
		if body == null:
			continue
		var blow_type := (body as EnemySquare).blow_type
		assert_str(blow_type).override_failure_message(actor_id).is_equal(
			String(spawn[ContractFloorChecks.BLOW_TYPE_KEY])
		)
		seen.append(blow_type)
	assert_array(seen).is_equal(["heat", "chill", "shock", "dark", "light"])
	# The same floor with the key taken out builds untyped bodies.
	_net.teardown()
	_net = NetLoopback.new(get_tree())
	var stripped := _fixture(BLOW_TYPE_FIXTURE)
	for spawn: Dictionary in stripped["spawns"]:
		spawn.erase(ContractFloorChecks.BLOW_TYPE_KEY)
	_net.server_arena.build_floor(stripped)
	var untyped := 0
	for entry: int in (stripped["spawns"] as Array).size():
		var spawn: Dictionary = stripped["spawns"][entry]
		var body := _net.server_arena.actor_for_id(
			_net.server_arena.floor_spawner.spawn_actor_id(
				spawn, String(spawn["room"]), entry, 0, true
			)
		)
		assert_object(body).is_not_null()
		if body == null:
			continue
		untyped += 1
		assert_str((body as EnemySquare).blow_type).is_empty()
	assert_int(untyped).is_equal(5)


## R12: applying a block emits nothing.
func test_applying_a_block_emits_no_event() -> void:
	_net.server_arena.build_floor(_fixture(BASIC_FIXTURE))
	var before := EventSink.events().size()
	var hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	if hostile == null:
		return
	var block := _fixture(BLOCK_FIXTURE)["spawns"][0] as Dictionary

	ActorAttributes.apply_spawn_block(hostile, block)

	assert_dict(hostile.attributes).is_equal(_as_floats(block[ActorAttributes.ATTRIBUTES_KEY]))
	assert_int(EventSink.events().size()).is_equal(before)


func test_a_null_actor_is_a_no_op() -> void:
	ActorAttributes.apply_spawn_block(null, {ActorAttributes.ATTRIBUTES_KEY: _six_ints(60)})
	assert_array(EventSink.events()).is_empty()


func _fixture(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(FIXTURE_FORMAT % [ContractLoader.contract_dir(), file_name])


func _vectors() -> Dictionary:
	var parsed: Variant = ContractLoader.read_json(VECTORS_FORMAT % ContractLoader.contract_dir())
	assert_bool(parsed is Dictionary).is_true()
	return parsed if parsed is Dictionary else {"tolerance": 0.0, "vectors": []}


func _snapshot(actor: Actor) -> Dictionary:
	if actor == null:
		return {}
	return {
		"actor_id": actor.actor_id,
		"position": actor.global_position,
		"hp": actor.hp,
		"hp_max": actor.hp_max,
		"will_max": actor.will_max,
		"strike": actor.verb_controller.verb_params.strike.power,
		"archetype": (actor as EnemySquare).archetype,
	}


static func _as_floats(source: Dictionary) -> Dictionary:
	var copy := {}
	for key: String in source:
		copy[key] = float(source[key])
	return copy


static func _six_ints(value: int) -> Dictionary:
	var block := {}
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		block[key] = value
	return block


static func _six_of(value: float) -> Dictionary:
	var store := {}
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		store[key] = value
	return store


static func _is_integral(value: float) -> bool:
	return is_equal_approx(value, roundf(value))
