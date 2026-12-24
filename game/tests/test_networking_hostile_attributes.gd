extends GdUnitTestSuite

## A hostile's applied stat block (RFC 0012 B3) reaches a remote client and a
## late joiner (D-JOIN) by the always-mode synchronizer `enemy_square.tscn`
## lists `attributes` and `resist` on, the `hp_max`/`will_max` precedent
## (`test_networking_enemy_maxima.gd`). The A1 assertions read the client's own
## copies of a hostile and of a player, so they prove the gap curve's golden
## values over replication, not only that the two peers agree. One asymmetric
## pair and its reverse run live and on late join; the full sweep is the
## authority's, in `test_hostile_stat_block.gd`.

const FIXTURE_FORMAT := "%s/fixtures/floor/valid/%s"
const BLOCK_FIXTURE := "09_hostile_attributes_and_resist.json"
const BASIC_FIXTURE := "01_basic.json"
const VECTORS_FORMAT := "%s/fixtures/gap_curve/01_vectors.json"
const POINTS_FIXTURE := "20_point_pool_full.json"
const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
const UNIQUE_ID := "enemy:room:3:1:0"
const UNRANKED_ID := "enemy:room:3:2:0"
const HIGH := 75.0
const LOW := 25.0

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


func test_a_live_client_reads_the_gap_from_a_strong_hostile() -> void:
	await _assert_live(_row(HIGH, LOW))


func test_a_live_client_reads_the_gap_from_a_weak_hostile() -> void:
	await _assert_live(_row(LOW, HIGH))


func test_a_late_joiner_reads_the_gap_from_a_strong_hostile() -> void:
	await _assert_late_join(_row(HIGH, LOW))


func test_a_late_joiner_reads_the_gap_from_a_weak_hostile() -> void:
	await _assert_late_join(_row(LOW, HIGH))


func test_a_live_client_reads_the_boss_block_and_both_resist_maps() -> void:
	var client_player := await _net.spawn_client_owned_player()
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return
	var doc := _fixture(BLOCK_FIXTURE)
	var boss: Dictionary = doc["boss"]
	var spawn: Dictionary = doc["spawns"][0]
	_net.server_arena.build_floor(doc)

	var client_boss := await _net.client_actor_when(
		FloorSpawner.BOSS_ACTOR_ID,
		func(actor: Actor) -> bool:
			return actor.attributes == _as_floats(boss[ActorAttributes.ATTRIBUTES_KEY])
	)
	assert_object(client_boss).is_not_null()
	if client_boss == null:
		return
	assert_dict(client_boss.attributes).is_equal(_as_floats(boss[ActorAttributes.ATTRIBUTES_KEY]))
	assert_dict(client_boss.resist).is_equal(_as_floats(boss[ActorAttributes.RESIST_KEY]))
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID,
		func(actor: Actor) -> bool:
			return actor.resist == _as_floats(spawn[ActorAttributes.RESIST_KEY])
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_dict(client_hostile.resist).is_equal(_as_floats(spawn[ActorAttributes.RESIST_KEY]))


func test_a_floor_without_a_block_replicates_empty_stores() -> void:
	var client_player := await _net.spawn_client_owned_player()
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return
	var doc := _fixture(BASIC_FIXTURE)
	var hp_max := float(doc["spawns"][0]["hp_max"])
	_net.server_arena.build_floor(doc)

	# The server-written maximum has arrived, so the always-mode sync has run.
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(actor: Actor) -> bool: return is_equal_approx(actor.hp_max, hp_max)
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_dict(client_hostile.attributes).is_empty()
	assert_dict(client_hostile.resist).is_empty()


## D-AUTH: a client's copy takes its block by replication only.
func test_a_client_applying_a_block_changes_nothing() -> void:
	var client_player := await _net.spawn_client_owned_player()
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return
	var doc := _fixture(BLOCK_FIXTURE)
	var spawn: Dictionary = doc["spawns"][0]
	var expected := _as_floats(spawn[ActorAttributes.ATTRIBUTES_KEY])
	_net.server_arena.build_floor(doc)
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(actor: Actor) -> bool: return actor.attributes == expected
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return

	(
		ActorAttributes
		. apply_spawn_block(
			client_hostile,
			{
				ActorAttributes.ATTRIBUTES_KEY: _six_ints(1),
				ActorAttributes.RESIST_KEY: {"shock": 1.0},
			}
		)
	)

	assert_dict(client_hostile.attributes).is_equal(expected)
	assert_dict(client_hostile.resist).is_equal(_as_floats(spawn[ActorAttributes.RESIST_KEY]))


## A spawn's rank and the rest travel in the spawn payload, never by synchronizer
## (RFC 0021 B1), so a live client and one that joins mid-floor are both asked.
func test_a_live_client_reads_the_point_fields() -> void:
	var connected := await _net.build_after_connect(_fixture(POINTS_FIXTURE))
	assert_bool(connected).override_failure_message("loopback never connected").is_true()
	if connected:
		await _assert_point_fields_on_the_client()


func test_a_late_joiner_reads_the_point_fields() -> void:
	var doc := _fixture(POINTS_FIXTURE)
	var peer_id := await _net.late_join(func() -> void: _net.server_arena.build_floor(doc))
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id > 0:
		await _assert_point_fields_on_the_client()


func _assert_point_fields_on_the_client() -> void:
	# [actor id, rank, encounter, spends, speed, unique name]
	var expected := [
		[HOSTILE_ID, "heavy", "encounter:world-1:4:0", ["might", "guard"], 1.0, ""],
		[
			UNIQUE_ID,
			"unique",
			"encounter:world-1:4:1",
			["speed", "speed", "big_blow"],
			2.0,
			"Harrow of the Ninth Kennel",
		],
		[UNRANKED_ID, "", "", [], 1.0, ""],
	]
	for row: Array in expected:
		var body := (
			await _net.client_actor_when(row[0], func(_actor: Actor) -> bool: return true)
			as EnemySquare
		)
		assert_object(body).override_failure_message("no client copy of %s" % row[0]).is_not_null()
		if body == null:
			continue
		assert_str(body.rank).is_equal(row[1])
		assert_str(body.encounter).is_equal(row[2])
		assert_array(body.spends).is_equal(row[3])
		assert_float(body.speed).is_equal(row[4])
		assert_str(body.unique_name).is_equal(row[5])
		assert_str(body.persona_name).is_equal(row[5])


func _assert_live(row: Dictionary) -> void:
	assert_dict(row).override_failure_message("the vectors file lost the row").is_not_empty()
	if row.is_empty():
		return
	var client_player := await _net.spawn_client_owned_player()
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return
	var server_player := _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(server_player).is_not_null()
	if server_player == null:
		return
	_net.server_arena._on_attributes_received(
		server_player.actor_id, _six_of(float(row["opposition"]))
	)
	_net.server_arena.build_floor(_doc_with_hostile_at(float(row["actor"])))
	await _assert_gap_on_the_client(row, server_player.actor_id)


func _assert_late_join(row: Dictionary) -> void:
	assert_dict(row).override_failure_message("the vectors file lost the row").is_not_empty()
	if row.is_empty():
		return
	var doc := _doc_with_hostile_at(float(row["actor"]))
	var peer_id := await _net.late_join(func() -> void: _net.server_arena.build_floor(doc))
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	var server_player := _net.server_arena.actor_for_peer(peer_id)
	assert_object(server_player).is_not_null()
	if server_player == null:
		return
	_net.server_arena._on_attributes_received(
		server_player.actor_id, _six_of(float(row["opposition"]))
	)
	await _assert_gap_on_the_client(row, server_player.actor_id)


## The row's `gap`, as the file states it, for every attribute, read from the
## client's own copies of the hostile and the player.
func _assert_gap_on_the_client(row: Dictionary, player_id: String) -> void:
	var hostile_store := _six_of(float(row["actor"]))
	var player_store := _six_of(float(row["opposition"]))
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(actor: Actor) -> bool: return actor.attributes == hostile_store
	)
	var client_player := await _net.client_actor_when(
		player_id, func(actor: Actor) -> bool: return actor.attributes == player_store
	)
	assert_object(client_hostile).is_not_null()
	assert_object(client_player).is_not_null()
	if client_hostile == null or client_player == null:
		return
	assert_dict(client_hostile.attributes).is_equal(hostile_store)
	assert_dict(client_player.attributes).is_equal(player_store)
	var tolerance := float(_vectors()["tolerance"])
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		var gap := GapCurve.gap(
			ActorAttributes.value(client_hostile.attributes, key),
			ActorAttributes.value(client_player.attributes, key)
		)
		assert_float(gap).override_failure_message("%s on %s" % [row, key]).is_equal_approx(
			float(row["gap"]), tolerance
		)


## Fixture 09 with its hostile's block set to six equal `value`s; the boss and
## both resist maps stay as the document has them.
func _doc_with_hostile_at(value: float) -> Dictionary:
	var doc := _fixture(BLOCK_FIXTURE)
	var spawn: Dictionary = doc["spawns"][0]
	spawn[ActorAttributes.ATTRIBUTES_KEY] = _six_ints(int(value))
	return doc


## The vectors file's row for exactly this pair, or `{}`.
func _row(actor_value: float, opposition: float) -> Dictionary:
	for row: Dictionary in _vectors()["vectors"]:
		if float(row["actor"]) == actor_value and float(row["opposition"]) == opposition:
			return row
	return {}


func _fixture(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(FIXTURE_FORMAT % [ContractLoader.contract_dir(), file_name])


func _vectors() -> Dictionary:
	var parsed: Variant = ContractLoader.read_json(VECTORS_FORMAT % ContractLoader.contract_dir())
	return parsed if parsed is Dictionary else {"tolerance": 0.0, "vectors": []}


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
