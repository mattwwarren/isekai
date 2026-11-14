extends GdUnitTestSuite

# The floor document against its golden fixtures: the directory sweep, then
# floor five's bravest, a boss's own name and a rotation-one floor. Split out of
# `test_contract_loader.gd` by document (#712); the calm fixtures whose reason
# the bravest case cites live in `test_contract_link_message.gd`. The stat
# block a spawn, persona or boss may carry (RFC 0012 S2) and the blow type a
# spawn alone may carry (RFC 0014 S2) close the file.

const STAT_BLOCK_FIXTURE := "09_hostile_attributes_and_resist.json"
const STAT_BLOCK_BOUNDS := "10_stat_block_at_its_bounds.json"
const STAT_BLOCK_ERASE := "<erase>"
const BLOW_TYPE_FIXTURE := "15_spawn_blow_type_each_of_five.json"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_floor_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "floor")


## Floor five's bravest (D-BRAVEST, RFC 0008 S1): a miniboss event may carry a
## name, a will pool and the shipped motif its rite is invented from. Named
## beside the floor sweep for the calm fixtures' reason — the sweep counts
## files, and only a named test says the three keys survived validation intact.
func test_floor_fives_bravest_is_accepted_with_its_fields_intact() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(
		self, _floor_fixture_path("05_miniboss_bravest.json")
	)

	var errors: Array = ContractLoader.validate("floor", doc)

	(
		assert_array(errors)
		. override_failure_message("floor five's bravest should be accepted, got %s" % str(errors))
		. is_empty()
	)
	var event: Dictionary = doc["events"][0]
	assert_str(str(event["kind"])).is_equal(ContractVocabulary.MINIBOSS_EVENT_KIND)
	assert_str(str(event["name"])).is_equal("Halbrec")
	assert_int(int(event["will_max"])).is_equal(90)
	assert_str(str(event["motif_id"])).is_equal("dodge_burst")


## The three miniboss keys belong to `kind: miniboss` and nothing else, and the
## refusal names the key rather than failing on some other ground.
func test_a_miniboss_field_on_another_kind_is_refused_naming_the_key() -> void:
	for key in ContractFloorChecks.MINIBOSS_KEYS:
		var doc := _floor_five_with_a_bare_event()
		var event: Dictionary = doc["events"][0]
		event["kind"] = "shop"
		event[key] = _bravest_event()[key]

		var errors: Array = ContractLoader.validate("floor", doc)

		var expected := "floor.events[0]: %s rides only a miniboss event" % key
		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [key, expected, str(errors)])
			. is_equal([expected])
		)


## Optional, never null — omission is the only way to say a miniboss has none.
func test_a_miniboss_field_is_optional_and_never_null() -> void:
	var bare := _floor_five_with_a_bare_event()
	assert_array(ContractLoader.validate("floor", bare)).is_empty()

	for key in ContractFloorChecks.MINIBOSS_KEYS:
		var doc: Dictionary = ContractFixtures.load_doc(
			self, _floor_fixture_path("05_miniboss_bravest.json")
		)
		doc["events"][0][key] = null

		var errors: Array = ContractLoader.validate("floor", doc)

		(
			assert_array(errors)
			. override_failure_message("%s: an explicit null should be rejected" % key)
			. is_not_empty()
		)


## A boss entry may carry its own name (D-TAUNT, RFC 0008 S1), optional, never
## null, and bounded the way a persona's name is.
func test_a_boss_entry_carrying_its_name_is_accepted() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(
		self, _floor_fixture_path("02_deeper_floor.json")
	)

	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_str(str(doc["boss"]["name"])).is_equal("Ossery")

	doc["boss"]["name"] = null
	(
		assert_array(ContractLoader.validate("floor", doc))
		. override_failure_message("an explicit null boss name should be rejected")
		. contains(["floor.boss.name: expected a non-empty string"])
	)

	doc["boss"]["name"] = "N".repeat(ContractLoader.PERSONA_NAME_MAX_LEN + 1)
	assert_array(ContractLoader.validate("floor", doc)).is_equal(
		["floor.boss.name: longer than 40 characters"]
	)


## A floor at rotation one names itself and its personas their kin and their
## text's source (RFC 0010 S1); each field is optional, never null, and bounded
## the way a persona's name is.
func test_a_rotation_one_floor_is_accepted_and_its_fields_are_held_to_grammar() -> void:
	var path := _floor_fixture_path("07_rotation_one_persona_ids.json")
	var doc: Dictionary = ContractFixtures.load_doc(self, path)
	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_int(int(doc["rotation"])).is_equal(1)
	assert_str(str(doc["name"])).is_equal("The Floor of Lamps")
	assert_str(str(doc["personas"][0]["lineage"])).is_equal("Oreni")
	assert_str(str(doc["personas"][1]["source"])).is_equal("recorded")
	var cases := [
		["rotation", null, "floor.rotation: expected an integer"],
		["name", null, "floor.name: expected a non-empty string"],
		["name", "N".repeat(41), "floor.name: longer than 40 characters"],
		["lineage", null, "floor.personas[0].lineage: expected a non-empty string"],
		["lineage", "L".repeat(41), "floor.personas[0].lineage: longer than 40 characters"],
		["source", null, "floor.personas[0].source: <null> is not a legal value"],
		["source", "hybrid", "floor.personas[0].source: hybrid is not a legal value"],
	]
	for case: Array in cases:
		var edited: Dictionary = ContractFixtures.load_doc(self, path)
		var target: Dictionary = (
			edited if case[0] in ["rotation", "name"] else edited["personas"][0]
		)
		target[case[0]] = case[1]
		var errors: Array = ContractLoader.validate("floor", edited)
		assert_array(errors).override_failure_message("%s: got %s" % [case, errors]).contains(
			[case[2]]
		)


## `respawn_after_ticks` is optional and never null (RFC 0019 S1): a floor
## without it is accepted, and a null or a negative one is refused by name.
func test_a_floor_without_respawn_after_ticks_is_accepted() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(
		self, _floor_fixture_path("18_floor_without_respawn_after_ticks.json")
	)

	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_bool(doc.has("respawn_after_ticks")).is_false()


## A persona's `kind` is optional and never null (RFC 0019 S1): fixture 19 holds
## an adventurer, a lost persona and one with no kind, and each bad value is
## refused by name.
func test_a_persona_kind_is_accepted_and_held_to_grammar() -> void:
	var path := _floor_fixture_path("19_persona_kind_adventurer_and_lost.json")
	var doc: Dictionary = ContractFixtures.load_doc(self, path)
	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_str(str(doc["personas"][0]["kind"])).is_equal("adventurer")
	assert_str(str(doc["personas"][1]["kind"])).is_equal("lost")
	assert_bool(doc["personas"][2].has("kind")).is_false()
	var cases := [
		["kind", null, "floor.personas[0].kind: <null> is not a legal value"],
		["kind", "wanderer", "floor.personas[0].kind: wanderer is not a legal value"],
		["respawn_after_ticks", null, "floor.respawn_after_ticks: expected an integer"],
		["respawn_after_ticks", -1, "floor.respawn_after_ticks: below 0.0"],
	]
	for case: Array in cases:
		var edited: Dictionary = ContractFixtures.load_doc(self, path)
		var target: Dictionary = (
			edited if case[0] == "respawn_after_ticks" else edited["personas"][0]
		)
		target[case[0]] = case[1]
		var errors: Array = ContractLoader.validate("floor", edited)
		assert_array(errors).override_failure_message("%s: got %s" % [case, errors]).contains(
			[case[2]]
		)


## The game's persona kinds are the schema's enum, read from floor.json the way
## the world-shape test reads the defeat bounds, so the two cannot drift apart.
func test_the_game_persona_kinds_are_the_schema_enum() -> void:
	var schema: Dictionary = ContractLoader.read_json(
		"%s/schema/floor.json" % ContractLoader.contract_dir()
	)
	var kind: Dictionary = schema["$defs"]["persona"]["properties"]["kind"]
	assert_array(kind["enum"]).is_equal(ContractLoader.PERSONA_KINDS)


## A spawn, a persona and a boss may carry the six attributes and a resist map
## (RFC 0012 S2); both are optional, so the persona and spawn without them sit
## beside the ones with them in the same document.
func test_a_floor_carrying_stat_blocks_is_accepted_with_its_blocks_intact() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(self, _floor_fixture_path(STAT_BLOCK_FIXTURE))

	var errors: Array = ContractLoader.validate("floor", doc)

	(
		assert_array(errors)
		. override_failure_message("the stat-block floor should be accepted, got %s" % str(errors))
		. is_empty()
	)
	var hostile: Dictionary = doc["spawns"][0]
	assert_int(int(hostile["attributes"]["str"])).is_equal(70)
	assert_float(float(hostile["resist"]["heat"])).is_equal(0.5)
	assert_float(float(hostile["resist"]["chill"])).is_equal(-0.5)
	assert_int(int(doc["personas"][0]["attributes"]["wis"])).is_equal(80)
	assert_float(float(doc["boss"]["resist"]["heat"])).is_equal(0.75)
	for key in ContractFloorChecks.STAT_BLOCK_KEYS:
		assert_bool((doc["personas"][1] as Dictionary).has(key)).is_false()
		assert_bool((doc["spawns"][2] as Dictionary).has(key)).is_false()


## Every attribute at 0 or 100 and every resist at -1, 0 or 1, the reserved
## `dark` and `light` included, is inside the grammar; an empty map is too.
func test_a_stat_block_at_its_bounds_is_accepted() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(self, _floor_fixture_path(STAT_BLOCK_BOUNDS))

	var errors: Array = ContractLoader.validate("floor", doc)

	(
		assert_array(errors)
		. override_failure_message("the at-bounds floor should be accepted, got %s" % str(errors))
		. is_empty()
	)
	assert_float(float(doc["spawns"][0]["resist"]["dark"])).is_equal(-1.0)
	assert_float(float(doc["spawns"][0]["resist"]["light"])).is_equal(1.0)
	assert_int(int(doc["spawns"][0]["attributes"]["str"])).is_equal(100)
	assert_dict(doc["spawns"][1]["resist"]).is_empty()


## Each case edits one key of one carrier of the stat-block floor and names
## the one message it must draw, so nothing else is emitted. `""` replaces the
## whole field; `STAT_BLOCK_ERASE` removes the key instead of setting it.
func test_a_stat_block_is_held_to_its_grammar() -> void:
	var scale_code: String = ContractFloorChecks.ATTRIBUTE_OUTSIDE_SCALE
	var range_code: String = ContractFloorChecks.RESIST_OUTSIDE_RANGE
	var cases := [
		["spawn", "attributes", "str", 101, "floor.spawns[0].attributes.str: %s" % scale_code],
		["persona", "attributes", "dex", -1, "floor.personas[0].attributes.dex: %s" % scale_code],
		["boss", "attributes", "con", 50.5, "floor.boss.attributes.con: expected an integer"],
		[
			"spawn",
			"attributes",
			"lck",
			STAT_BLOCK_ERASE,
			"floor.spawns[0].attributes: missing required key lck"
		],
		["spawn", "attributes", "luck", 50, "floor.spawns[0].attributes: unexpected key luck"],
		["spawn", "attributes", "", null, "floor.spawns[0].attributes: expected an object"],
		["spawn", "resist", "heat", 1.5, "floor.spawns[0].resist.heat: %s" % range_code],
		["boss", "resist", "heat", -1.5, "floor.boss.resist.heat: %s" % range_code],
		[
			"persona",
			"resist",
			"",
			{"magic": 0.5},
			"floor.personas[0].resist: magic is not a legal damage type"
		],
		["spawn", "resist", "", null, "floor.spawns[0].resist: expected an object"],
		["spawn", "resist", "heat", "half", "floor.spawns[0].resist.heat: expected a number"],
	]
	for case: Array in cases:
		var doc: Dictionary = ContractFixtures.load_doc(
			self, _floor_fixture_path(STAT_BLOCK_FIXTURE)
		)
		var carrier := _stat_block_carrier(doc, case[0])
		if case[2] == "":
			carrier[case[1]] = case[3]
		elif typeof(case[3]) == TYPE_STRING and case[3] == STAT_BLOCK_ERASE:
			(carrier[case[1]] as Dictionary).erase(case[2])
		else:
			carrier[case[1]][case[2]] = case[3]

		var errors: Array = ContractLoader.validate("floor", doc)

		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [case, case[4], errors])
			. is_equal([case[4]])
		)


## An attribute off the scale and a resist out of range are told apart by the
## message alone, the game's half of the distinct signal the oracle's error
## types give.
func test_the_two_out_of_bounds_messages_differ() -> void:
	assert_str(ContractFloorChecks.ATTRIBUTE_OUTSIDE_SCALE).is_not_equal(
		ContractFloorChecks.RESIST_OUTSIDE_RANGE
	)


## Every damage type is a legal resist key, reserved ones included. The
## vocabulary is loaded lazily, so it is read only after the loader has run;
## an empty list would make the loop pass on nothing.
func test_every_damage_type_is_a_legal_resist_key() -> void:
	assert_str(ContractLoader.contract_dir()).is_not_empty()
	var damage_types: Array = ContractLoader._damage_types
	assert_array(damage_types).is_not_empty()
	for damage_type: String in damage_types:
		var doc: Dictionary = ContractFixtures.load_doc(
			self, _floor_fixture_path(STAT_BLOCK_FIXTURE)
		)
		doc["spawns"][0]["resist"] = {damage_type: -0.5}
		doc["personas"][0]["resist"] = {damage_type: 1.0}
		doc["boss"]["resist"] = {damage_type: -1.0}

		var errors: Array = ContractLoader.validate("floor", doc)

		(
			assert_array(errors)
			. override_failure_message(
				"%s should be a legal resist key, got %s" % [damage_type, errors]
			)
			. is_empty()
		)


## A spawn alone may carry `blow_type`, one of the five damage types (RFC 0014
## S2, D-BLOWTYPE proposal): the five-spawn fixture is accepted with each value
## intact, in the vocabulary's order.
func test_a_spawn_blow_type_of_each_of_the_five_is_accepted() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(self, _floor_fixture_path(BLOW_TYPE_FIXTURE))

	var errors: Array = ContractLoader.validate("floor", doc)

	(
		assert_array(errors)
		. override_failure_message("the blow-type floor should be accepted, got %s" % str(errors))
		. is_empty()
	)
	var expected := ["heat", "chill", "shock", "dark", "light"]
	assert_int((doc["spawns"] as Array).size()).is_equal(expected.size())
	for i in expected.size():
		assert_str(str(doc["spawns"][i]["blow_type"])).is_equal(expected[i])
	assert_str(ContractLoader.contract_dir()).is_not_empty()
	var damage_types: Array = ContractLoader._damage_types
	assert_array(damage_types).is_not_empty()
	for damage_type: String in damage_types:
		var typed: Dictionary = ContractFixtures.load_doc(
			self, _floor_fixture_path(STAT_BLOCK_FIXTURE)
		)
		typed["spawns"][0]["blow_type"] = damage_type

		var typed_errors: Array = ContractLoader.validate("floor", typed)

		(
			assert_array(typed_errors)
			. override_failure_message(
				"%s should be a legal blow_type, got %s" % [damage_type, typed_errors]
			)
			. is_empty()
		)


## A neutral spawn is still a spawn: the key is inert there and no conditional
## rule refuses it.
func test_a_neutral_spawn_may_carry_a_blow_type() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(self, _floor_fixture_path(STAT_BLOCK_FIXTURE))
	assert_str(str(doc["spawns"][1]["actor_kind"])).is_equal("neutral")
	doc["spawns"][1]["blow_type"] = "heat"

	var errors: Array = ContractLoader.validate("floor", doc)

	assert_array(errors).is_empty()


## The three refusals, each by its exact message: an unknown value, an explicit
## null (the schema has no null branch) and the key on a persona or the boss,
## which the closed shapes already refuse.
func test_a_blow_type_is_held_to_the_vocabulary_on_a_spawn_only() -> void:
	var cases := [
		[
			"40_spawn_blow_type_unknown.json",
			"floor.spawns[0].blow_type: magic is not a legal value"
		],
		["41_spawn_blow_type_null.json", "floor.spawns[0].blow_type: <null> is not a legal value"],
		["42_persona_blow_type.json", "floor.personas[0]: unexpected key blow_type"],
		["43_boss_blow_type.json", "floor.boss: unexpected key blow_type"],
	]
	for case: Array in cases:
		var doc: Dictionary = ContractFixtures.load_doc(
			self, _floor_fixture_path(case[0], "invalid")
		)

		var errors: Array = ContractLoader.validate("floor", doc)

		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [case[0], case[1], errors])
			. is_equal([case[1]])
		)


## `STAT_BLOCK_KEYS` is shared by a spawn, a persona and a boss and indexed by
## position in `ActorAttributes`, so `blow_type` is a constant of its own.
func test_the_stat_block_keys_are_unchanged() -> void:
	assert_array(ContractFloorChecks.STAT_BLOCK_KEYS).is_equal(["attributes", "resist"])
	assert_str(ContractFloorChecks.BLOW_TYPE_KEY).is_equal("blow_type")
	assert_bool(ContractFloorChecks.BLOW_TYPE_KEY in ContractFloorChecks.STAT_BLOCK_KEYS).is_false()


## A spawn without the key is accepted and stays without it.
func test_a_spawn_without_a_blow_type_is_accepted() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(self, _floor_fixture_path("04_no_boss.json"))

	var errors: Array = ContractLoader.validate("floor", doc)

	assert_array(errors).is_empty()
	for spawn: Dictionary in doc["spawns"]:
		assert_bool(spawn.has("blow_type")).is_false()


func _stat_block_carrier(doc: Dictionary, carrier: String) -> Dictionary:
	match carrier:
		"spawn":
			return doc["spawns"][0]
		"persona":
			return doc["personas"][0]
	return doc["boss"]


func _floor_fixture_path(file_name: String, kind := "valid") -> String:
	return "%s/fixtures/floor/%s/%s" % [ContractLoader.contract_dir(), kind, file_name]


func _bravest_event() -> Dictionary:
	var doc: Dictionary = ContractFixtures.load_doc(
		self, _floor_fixture_path("05_miniboss_bravest.json")
	)
	return doc["events"][0]


## Floor five's document with its miniboss event stripped of the three optional
## keys, so a case can put back exactly the one it is about.
func _floor_five_with_a_bare_event() -> Dictionary:
	var doc: Dictionary = ContractFixtures.load_doc(
		self, _floor_fixture_path("05_miniboss_bravest.json")
	)
	for key in ContractFloorChecks.MINIBOSS_KEYS:
		(doc["events"][0] as Dictionary).erase(key)
	return doc
