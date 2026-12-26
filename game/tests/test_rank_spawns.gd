extends GdUnitTestSuite

## A spawn's rank, encounter, spends, speed and name on the body it makes (RFC 0021
## B1; D-SPEED, D-PRESSURE). `test_contract_floor_points.gd` says which documents are
## legal; `test_networking_hostile_attributes.gd` covers a client's copy.

const FIXTURE_FORMAT := "%s/fixtures/floor/valid/%s"
const POINTS_FIXTURE := "20_point_pool_full.json"
const BOSS_FIXTURE := "09_hostile_attributes_and_resist.json"
const MINIBOSS_FIXTURE := "05_miniboss_bravest.json"
const HEAVY_IDS := ["enemy:room:1:0:0", "enemy:room:1:0:1"]
const UNIQUE_ID := "enemy:room:3:1:0"
const UNRANKED_ID := "enemy:room:3:2:0"
## The fixture's spawn entries.
const HEAVIES := 0
const UNRANKED := 2

var _arena: Arena


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_both_bodies_of_a_heavy_entry_carry_its_fields() -> void:
	_arena.build_floor(_fixture(POINTS_FIXTURE))
	for actor_id: String in HEAVY_IDS:
		var heavy := _body(actor_id)
		assert_str(heavy.rank).is_equal("heavy")
		assert_int(heavy.points).is_equal(2)
		assert_str(heavy.encounter).is_equal("encounter:world-1:4:0")
		assert_array(heavy.spends).is_equal(["might", "guard"])
		assert_float(heavy.speed).is_equal(1.0)
		assert_str(heavy.unique_name).is_empty()
		assert_str(heavy.persona_name).is_empty()


## The display name is the unique's own (RFC 0021 B4); the node keeps its id-derived name.
func test_a_unique_carries_its_name_and_its_speed() -> void:
	_arena.build_floor(_fixture(POINTS_FIXTURE))
	var unique := _body(UNIQUE_ID)
	assert_str(unique.rank).is_equal("unique")
	assert_int(unique.points).is_equal(3)
	assert_float(unique.speed).is_equal(2.0)
	# The document's own number: a stored body is never recomputed from its rank.
	assert_float(unique.hp_max).is_equal(50.0)
	assert_str(unique.unique_name).is_equal("Harrow of the Ninth Kennel")
	assert_str(unique.persona_name).is_equal("Harrow of the Ninth Kennel")
	assert_str(unique.persona_id).is_empty()
	assert_str(String(unique.name)).is_equal("Enemy_enemy_room_3_1_0")


func test_an_unranked_spawn_keeps_every_default() -> void:
	_arena.build_floor(_fixture(POINTS_FIXTURE))
	_assert_defaults(_body(UNRANKED_ID))
	assert_str(_body(UNRANKED_ID).persona_name).is_empty()


func test_a_speed_with_no_rank_is_honoured() -> void:
	var doc := _fixture(POINTS_FIXTURE)
	doc["spawns"][UNRANKED]["speed"] = 1.5
	_arena.build_floor(doc)
	var husk := _body(UNRANKED_ID)
	assert_float(husk.speed).is_equal(1.5)
	assert_str(husk.rank).is_empty()
	assert_int(husk.points).is_equal(0)


## The document's numbers already hold the purchases, so `spends` buys nothing twice.
func test_a_ranked_bodys_numbers_are_taken_as_written() -> void:
	var doc := _fixture(POINTS_FIXTURE)
	var block := {}
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		block[key] = 50
	block[ActorAttributes.STR] = 58
	block[ActorAttributes.CON] = 58
	doc["spawns"][HEAVIES][ActorAttributes.ATTRIBUTES_KEY] = block
	_arena.build_floor(doc)
	for actor_id: String in HEAVY_IDS:
		var heavy := _body(actor_id)
		assert_array(heavy.spends).is_equal(["might", "guard"])
		for key: String in block:
			assert_float(float(heavy.attributes[key])).is_equal(float(block[key]))
		assert_float(heavy.verb_controller.verb_params.strike.power).is_equal(15.0)
		assert_float(heavy.hp_max).is_equal(20.0)


func test_a_boss_is_unranked() -> void:
	_arena.build_floor(_fixture(BOSS_FIXTURE))
	_assert_defaults(_body(FloorSpawner.BOSS_ACTOR_ID))


func test_a_bravest_is_unranked() -> void:
	var doc := _fixture(MINIBOSS_FIXTURE)
	_arena.build_floor(doc)
	var bravest := _body(FloorSpawner.miniboss_actor_id(str(doc["events"][0]["id"])))
	assert_str(bravest.archetype).is_equal(ContractVocabulary.BRAVEST_ARCHETYPE)
	_assert_defaults(bravest)


## The payload carries the fields, so a body is never in the tree without them.
func test_the_fields_are_set_before_the_body_enters_the_tree() -> void:
	var seen := {}
	_arena.actors.child_entered_tree.connect(
		func(node: Node) -> void:
			if node is EnemySquare:
				var body := node as EnemySquare
				seen[body.actor_id] = [body.rank, body.speed]
	)
	_arena.build_floor(_fixture(POINTS_FIXTURE))
	assert_array(seen.get(HEAVY_IDS[0], [])).is_equal(["heavy", 1.0])
	assert_array(seen.get(UNIQUE_ID, [])).is_equal(["unique", 2.0])
	assert_array(seen.get(UNRANKED_ID, [])).is_equal(["", 1.0])


func _assert_defaults(body: EnemySquare) -> void:
	assert_str(body.rank).is_empty()
	assert_int(body.points).is_equal(0)
	assert_str(body.encounter).is_empty()
	assert_array(body.spends).is_empty()
	assert_float(body.speed).is_equal(1.0)
	assert_str(body.unique_name).is_empty()


func _body(actor_id: String) -> EnemySquare:
	var body := _arena.actor_for_id(actor_id) as EnemySquare
	assert_object(body).override_failure_message("no body %s" % actor_id).is_not_null()
	return body


func _fixture(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(FIXTURE_FORMAT % [ContractLoader.contract_dir(), file_name])
