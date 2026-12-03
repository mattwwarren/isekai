extends GdUnitTestSuite

## The offline mirror's record rumors (RFC 0010 D-MEMORY, B3): `RecordRumors.overlay` appends the
## previous wiped run's record to the lost persona's floor as `about: player`
## rumors, in the oracle's slot order and wording. A rotation-zero document
## stays byte for byte as it was.

const _WORLD := "world-1"
const _SEED := 20261007
const _VESS := "persona:world-1:4:1"
const _LOST := "persona:test:lost"
const _DEPTH_3 := "The last descender got as far as floor 3"
const _VESS_UNSAID := "Vess died on floor 2, and nobody has said who"
const _VESS_UNBLAMED := "Vess died on floor 2"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_strings_are_the_operator_literals() -> void:
	assert_str(RecordRumors.RECORD_TEMPLATE_DEPTH).is_equal(
		"The last descender got as far as floor {n}"
	)
	assert_str(RecordRumors.RECORD_TEMPLATE_RITE).is_equal(
		"The ones below named the last descender {rite}"
	)
	assert_str(RecordRumors.RECORD_TEMPLATE_DEATH_BLAMED).is_equal(
		"{victim} died on floor {n}, and {killer} is blamed"
	)
	assert_str(RecordRumors.RECORD_TEMPLATE_DEATH_UNSAID).is_equal(
		"{victim} died on floor {n}, and nobody has said who"
	)
	assert_str(RecordRumors.RECORD_TEMPLATE_DEATH_UNBLAMED).is_equal("{victim} died on floor {n}")
	assert_str(RecordRumors.RECORD_TEMPLATE_BRAVEST_BESTED).is_equal(
		"{name}, the bravest on floor {n}, was bested"
	)
	assert_str(RecordRumors.RECORD_RITE_KIND).is_equal("record-rite")
	assert_str(RecordRumors.PLAYER_SUBJECT).is_equal("player")
	assert_int(RecordRumors.RUMOR_COUNT_MAX).is_equal(6)
	assert_int(RecordRumors.PERSONA_RUMOR_CAP).is_equal(2)


func test_rotation_zero_leaves_every_floor_byte_for_byte() -> void:
	var rotation_zero := LocalRecord.new("")
	for floor in range(LocalRecord.DEEPEST_MAX + 1):
		var source := JSON.stringify(_source_doc(floor))
		(
			assert_str(JSON.stringify(RecordRumors.overlay(_source_doc(floor), null)))
			. override_failure_message("floor %d with no record" % floor)
			. is_equal(source)
		)
		(
			assert_str(JSON.stringify(RecordRumors.overlay(_source_doc(floor), rotation_zero)))
			. override_failure_message("floor %d at rotation zero" % floor)
			. is_equal(source)
		)


func test_persona_free_mirror_floors_keep_the_rotation_and_have_no_rumors() -> void:
	var record := _fixture_a()
	for floor in [0, 1, 3, 10]:
		var source := _source_doc(floor)
		assert_array(source["personas"]).is_empty()
		assert_array(source["rumors"]).is_empty()

		var doc := RecordRumors.overlay(source, record)
		assert_int(doc["rotation"]).is_equal(1)
		assert_int(typeof(doc["rotation"])).is_equal(TYPE_INT)
		assert_array(doc["rumors"]).is_empty()


func test_a_legacy_floor_keeps_its_bundled_rumors_and_personas() -> void:
	var source := _source_doc(2)
	var doc := RecordRumors.overlay(source, _fixture_a())

	assert_int(doc["rotation"]).is_equal(1)
	assert_array(doc["rumors"]).is_equal(source["rumors"])
	assert_array(doc["personas"]).is_equal(source["personas"])


func test_only_the_lost_carries_the_death_and_depth_record() -> void:
	var source := _doc_with_lost(2)
	var adventurer := FloorFixtures.wanderer_persona("persona:test:adventurer")
	source["personas"].push_front(adventurer)
	var doc := RecordRumors.overlay(source, _fixture_a())

	assert_array(doc["rumors"]).is_equal(
		(
			source["rumors"]
			+ [_player_rumor("rumor:2:2", _VESS_UNSAID), _player_rumor("rumor:2:3", _DEPTH_3)]
		)
	)
	assert_array(doc["personas"].slice(0, -1)).is_equal(source["personas"].slice(0, -1))
	assert_str(doc["personas"][-1]["id"]).is_equal(_LOST)
	assert_array(doc["personas"][-1]["rumors"]).is_equal(["rumor:2:2", "rumor:2:3"])


func test_a_retired_lost_persona_cannot_carry_new_rumors() -> void:
	var source := _doc_with_lost(0)
	source["personas"][-1]["retired"] = true

	var doc := RecordRumors.overlay(source, _fixture_a())

	assert_int(doc["rotation"]).is_equal(1)
	assert_array(doc["rumors"]).is_empty()
	assert_array(doc["personas"][-1]["rumors"]).is_empty()


func test_record_deaths_are_only_read_from_the_carriers_floor() -> void:
	var record := _fixture_a()
	for floor in [0, 3, 10]:
		var doc := RecordRumors.overlay(_doc_with_lost(floor), record)
		assert_array(_texts(doc["rumors"])).is_equal([_DEPTH_3])
	var two := RecordRumors.overlay(_doc_with_lost(2), record)
	assert_array(_texts(two["rumors"]).slice(2)).is_equal([_VESS_UNSAID, _DEPTH_3])


func test_a_lost_persona_with_one_rumor_only_takes_one_more() -> void:
	var source := _doc_with_lost(2)
	var original: String = source["rumors"][0]["id"]
	source["personas"][-1]["rumors"] = [original]

	var doc := RecordRumors.overlay(source, _fixture_a())

	assert_array(_texts(doc["rumors"]).slice(2)).is_equal([_VESS_UNSAID])
	assert_array(doc["personas"][-1]["rumors"]).is_equal([original, "rumor:2:2"])


func test_kept_skills_give_floor_zero_a_rite_before_the_depth() -> void:
	var record := (
		LocalRecord
		. from_dict(
			{
				"rotation": 1,
				"record":
				{
					"deepest": 3,
					"floors": {"2": {"killed": {_VESS: _dead("Vess", ["player"])}}},
					"rites": ["Answering Step"],
				},
			}
		)
	)

	var zero: Array = RecordRumors.overlay(_doc_with_lost(0), record)["rumors"]
	(
		assert_array(zero)
		. is_equal(
			[
				_player_rumor(
					"rumor:0:0", "The ones below named the last descender Answering Step"
				),
				_player_rumor("rumor:0:1", _DEPTH_3),
			]
		)
	)
	var two: Array = RecordRumors.overlay(_doc_with_lost(2), record)["rumors"]
	(
		assert_array(_texts(two).slice(2))
		. is_equal(
			[
				_VESS_UNSAID,
				"The ones below named the last descender Answering Step",
			]
		)
	)


func test_a_player_killer_is_unsaid_and_any_other_is_unblamed() -> void:
	var cases := {
		_VESS_UNSAID: ["enemy", "player"],
		_VESS_UNBLAMED: ["enemy"],
	}
	for expected: String in cases:
		var record := _record_with({"2": {"killed": {_VESS: _dead("Vess", cases[expected])}}})
		var two: Array = RecordRumors.overlay(_doc_with_lost(2), record)["rumors"]
		assert_str(two[2]["text"]).is_equal(expected)
	var npc := _record_with({"2": {"killed": {_VESS: _dead("Vess", ["npc"])}}})
	assert_str(RecordRumors.overlay(_doc_with_lost(2), npc)["rumors"][2]["text"]).is_equal(
		_VESS_UNBLAMED
	)


func test_deaths_on_one_floor_sort_by_persona_id() -> void:
	var record := _record_with(
		{
			"2":
			{
				"killed":
				{
					"persona:z": _dead("Zed", ["enemy"]),
					"persona:a": _dead("Ana", ["enemy"]),
				}
			}
		}
	)

	var two: Array = RecordRumors.overlay(_doc_with_lost(2), record)["rumors"]

	assert_array(_texts(two).slice(2)).is_equal(["Ana died on floor 2", _DEPTH_3])


func test_the_pool_is_capped_at_six_in_priority_order() -> void:
	var killed := {}
	for letter in ["a", "b", "c", "d", "e"]:
		killed["persona:%s" % letter] = _dead(letter.to_upper(), ["enemy"])
	var record := (
		LocalRecord
		. from_dict(
			{
				"rotation": 1,
				"record":
				{"deepest": 3, "floors": {"2": {"killed": killed}}, "rites": ["Answering Step"]},
			}
		)
	)

	var source := _doc_with_lost(2)
	for index in range(2, 5):
		source["rumors"].append(
			{
				"id": "rumor:floor:%d" % index,
				"about": "floor",
				"subject": "2",
				"text": "A floor rumor"
			}
		)

	var doc := RecordRumors.overlay(source, record)

	assert_int(doc["rumors"].size()).is_equal(RecordRumors.RUMOR_COUNT_MAX)
	assert_array(doc["rumors"].slice(0, -1)).is_equal(source["rumors"])
	assert_dict(doc["rumors"][-1]).is_equal(_player_rumor("rumor:2:5", "A died on floor 2"))
	assert_array(doc["personas"][-1]["rumors"]).is_equal(["rumor:2:5"])


func test_no_rumor_blames_names_a_bravest_or_carries_an_actor_id() -> void:
	var record := _record_with(
		{"2": {"killed": {_VESS: _dead("Vess", ["player", "npc", "enemy"])}}}, ["Answering Step"]
	)
	for floor in range(LocalRecord.DEEPEST_MAX + 1):
		for rumor: Dictionary in RecordRumors.overlay(_doc_with_lost(floor), record)["rumors"]:
			var text: String = rumor["text"]
			assert_bool(text.contains("is blamed")).is_false()
			assert_bool(text.contains("bravest")).is_false()
			assert_bool(text.contains("player:") or text.contains("npc:")).is_false()
			assert_bool(text.contains("persona:")).is_false()


func test_the_rite_pick_is_sorted_and_deterministic() -> void:
	var names := ["Cinder Hymn", "Answering Step", "Brass Vow", "Dusk Rite"]
	var reversed := names.duplicate()
	reversed.reverse()
	var first := RecordRumors.overlay(_doc_with_lost(0), _record_with({}, names))
	var second := RecordRumors.overlay(_doc_with_lost(0), _record_with({}, reversed))

	assert_dict(first["rumors"][0]).is_equal(second["rumors"][0])
	var text: String = first["rumors"][0]["text"]
	assert_bool(text.begins_with("The ones below named the last descender ")).is_true()
	assert_bool(names.has(text.trim_prefix("The ones below named the last descender "))).is_true()
	var again := RecordRumors.overlay(_doc_with_lost(0), _record_with({}, names))
	assert_str(again["rumors"][0]["text"]).is_equal(text)


func test_every_overlaid_floor_passes_the_contract() -> void:
	var killed := {}
	for letter in ["a", "b", "c"]:
		killed["persona:%s" % letter] = _dead("N".repeat(40), ["player"])
	var floors := {}
	for floor in range(LocalRecord.DEEPEST_MAX + 1):
		floors[str(floor)] = {"killed": killed.duplicate(true)}
	var record := _record_with(floors, ["R".repeat(40)])

	for floor in range(LocalRecord.DEEPEST_MAX + 1):
		var doc := RecordRumors.overlay(_doc_with_lost(floor), record)
		var errors := ContractLoader.validate("floor", doc)
		assert_array(errors).override_failure_message("floor %d: %s" % [floor, errors]).is_empty()
		var pool_ids := _ids(doc["rumors"])
		for rumor: Dictionary in doc["rumors"]:
			assert_int(String(rumor["text"]).length()).is_less_equal(280)
		for persona: Dictionary in doc["personas"]:
			for held: String in persona["rumors"]:
				assert_bool(pool_ids.has(held)).override_failure_message(held).is_true()


func test_the_overlay_does_not_touch_its_input() -> void:
	var source := _doc_with_lost(2)
	var before := JSON.stringify(source)

	RecordRumors.overlay(source, _fixture_a())

	assert_str(JSON.stringify(source)).is_equal(before)


func _fixture_a() -> LocalRecord:
	return _record_with({"2": {"killed": {_VESS: _dead("Vess", ["player"])}}})


func _record_with(floors: Dictionary, rites: Array = []) -> LocalRecord:
	return LocalRecord.from_dict(
		{"rotation": 1, "record": {"deepest": 3, "floors": floors, "rites": rites}}
	)


func _dead(name: String, killers: Array) -> Dictionary:
	return {"name": name, "killers": killers}


func _player_rumor(id: String, text: String) -> Dictionary:
	return {"id": id, "about": "player", "subject": "player", "text": text}


## The independent source the overlay is compared against: the bundled JSON for
## floors 0-2, the generator for the rest.
func _source_doc(floor: int) -> Dictionary:
	if floor < FloorLoader.LOCAL_FLOOR_COUNT:
		return TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % floor)
	return LocalFloorGenerator.build(_WORLD, floor, _SEED)


## Give a mirror floor a lost persona without changing the shipped fixtures.
func _doc_with_lost(floor: int) -> Dictionary:
	var doc := _source_doc(floor)
	doc["personas"].append(FloorFixtures.wanderer_persona(_LOST, "lost"))
	doc["spawns"].append(FloorFixtures.make_persona_spawn("room:0", _LOST))
	return doc


func _texts(pool: Array) -> Array:
	var out: Array = []
	for rumor: Dictionary in pool:
		out.append(rumor["text"])
	return out


func _ids(pool: Array) -> Array:
	var out: Array = []
	for rumor: Dictionary in pool:
		out.append(rumor["id"])
	return out
