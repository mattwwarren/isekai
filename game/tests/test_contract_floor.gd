extends GdUnitTestSuite

# The floor document against its golden fixtures: the directory sweep, then
# floor five's bravest, a boss's own name and a rotation-one floor. Split out of
# `test_contract_loader.gd` by document (#712); the calm fixtures whose reason
# the bravest case cites live in `test_contract_link_message.gd`.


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


func _floor_fixture_path(file_name: String) -> String:
	return "%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]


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
