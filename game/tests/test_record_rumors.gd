extends GdUnitTestSuite

## The offline mirror's record rumors (RFC 0010 D-MEMORY (proposed;
## ARCHITECTURE.md entry pending #538), B3): `RecordRumors.overlay` appends the
## previous wiped run's record to a floor's pool as `about: player` rumors, in
## the oracle's slot order and wording (`rumors.py` `mint_record_rumors`), and
## leaves a rotation-zero document byte for byte as it was. The wording is the
## operator's decision, so every string is asserted as a literal.

const _WORLD := "world-1"
const _SEED := 20261007
const _VESS := "persona:world-1:4:1"
const _ORENI := "persona:world-1:4:0"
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


func test_fixture_a_floor_zero_carries_the_depth() -> void:
	var doc := RecordRumors.overlay(_source_doc(0), _fixture_a())

	assert_int(doc["rotation"]).is_equal(1)
	assert_int(typeof(doc["rotation"])).is_equal(TYPE_INT)
	assert_array(doc["rumors"]).is_equal([_player_rumor("rumor:0:0", _DEPTH_3)])


func test_fixture_a_floor_one_keeps_its_bundled_rumor_first() -> void:
	var doc := RecordRumors.overlay(_source_doc(1), _fixture_a())

	var rumors: Array = doc["rumors"]
	assert_int(rumors.size()).is_equal(2)
	assert_str(rumors[0]["id"]).is_equal("rumor:world-1:9:0")
	assert_dict(rumors[1]).is_equal(_player_rumor("rumor:1:1", _DEPTH_3))


func test_fixture_a_floor_two_names_the_death_then_the_depth() -> void:
	var source := _source_doc(2)
	var doc := RecordRumors.overlay(source, _fixture_a())

	var rumors: Array = doc["rumors"]
	assert_int(rumors.size()).is_equal(4)
	assert_dict(rumors[0]).is_equal(source["rumors"][0])
	assert_dict(rumors[1]).is_equal(source["rumors"][1])
	assert_dict(rumors[2]).is_equal(_player_rumor("rumor:2:2", _VESS_UNSAID))
	assert_dict(rumors[3]).is_equal(_player_rumor("rumor:2:3", _DEPTH_3))


func test_a_floor_two_death_gives_floor_zero_depth_only_and_floor_two_the_death() -> void:
	var record := _fixture_a()

	var zero: Array = RecordRumors.overlay(_source_doc(0), record)["rumors"]
	assert_int(zero.size()).is_equal(1)
	assert_str(zero[0]["text"]).is_equal(_DEPTH_3)
	for floor in [0, 1, 3, 10]:
		for rumor: Dictionary in RecordRumors.overlay(_source_doc(floor), record)["rumors"]:
			var text: String = rumor["text"]
			(
				assert_bool(text.contains("died") or text.contains("Vess"))
				. override_failure_message("floor %d names a death: %s" % [floor, text])
				. is_false()
			)
	var one: Array = RecordRumors.overlay(_source_doc(1), record)["rumors"]
	assert_array(_texts(one)).is_equal(
		["Something on floor 9 answers to the-choirmaster", _DEPTH_3]
	)
	for floor in [3, 10]:
		var pool: Array = RecordRumors.overlay(_source_doc(floor), record)["rumors"]
		assert_array(_texts(pool)).override_failure_message("floor %d" % floor).is_equal([_DEPTH_3])
	var two: Array = RecordRumors.overlay(_source_doc(2), record)["rumors"]
	assert_bool(_texts(two).has(_VESS_UNSAID)).is_true()


func test_floor_two_attaches_the_added_rumors_to_vess_only() -> void:
	var source := _source_doc(2)
	var doc := RecordRumors.overlay(source, _fixture_a())

	var personas: Array = doc["personas"]
	assert_str(personas[0]["id"]).is_equal(_ORENI)
	assert_array(personas[0]["rumors"]).is_equal(source["personas"][0]["rumors"])
	assert_array(personas[0]["rumors"]).is_equal(["rumor:world-1:4:0", "rumor:world-1:4:1"])
	assert_str(personas[1]["id"]).is_equal(_VESS)
	assert_array(personas[1]["rumors"]).is_equal(["rumor:2:2", "rumor:2:3"])


func test_the_attach_walks_one_cursor_across_the_personas() -> void:
	var doc := _three_persona_doc([[], [], []])
	var record := _record_with(
		{
			"6":
			{"killed": {"persona:a": _dead("Ana", ["enemy"]), "persona:b": _dead("Bo", ["enemy"])}}
		}
	)

	var overlaid := RecordRumors.overlay(doc, record)

	assert_array(_texts(overlaid["rumors"])).is_equal(
		["Ana died on floor 6", "The last descender got as far as floor 3", "Bo died on floor 6"]
	)
	var held: Array = []
	for persona: Dictionary in overlaid["personas"]:
		held.append(persona["rumors"])
	(
		assert_array(held)
		. is_equal(
			[
				["rumor:6:0", "rumor:6:1"],
				["rumor:6:2", "rumor:6:0"],
				["rumor:6:1", "rumor:6:2"],
			]
		)
	)


func test_a_persona_already_holding_an_added_id_skips_it_and_stops_at_two() -> void:
	var doc := _three_persona_doc([["rumor:6:0"], [], []])
	var record := _record_with(
		{
			"6":
			{"killed": {"persona:a": _dead("Ana", ["enemy"]), "persona:b": _dead("Bo", ["enemy"])}}
		}
	)

	var overlaid := RecordRumors.overlay(doc, record)

	var personas: Array = overlaid["personas"]
	assert_array(personas[0]["rumors"]).is_equal(["rumor:6:0", "rumor:6:1"])
	assert_array(personas[1]["rumors"]).is_equal(["rumor:6:2", "rumor:6:0"])
	assert_array(personas[2]["rumors"]).is_equal(["rumor:6:1", "rumor:6:2"])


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

	var zero: Array = RecordRumors.overlay(_source_doc(0), record)["rumors"]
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
	var two: Array = RecordRumors.overlay(_source_doc(2), record)["rumors"]
	(
		assert_array(_texts(two).slice(2))
		. is_equal(
			[
				_VESS_UNSAID,
				"The ones below named the last descender Answering Step",
				_DEPTH_3,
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
		var two: Array = RecordRumors.overlay(_source_doc(2), record)["rumors"]
		assert_str(two[2]["text"]).is_equal(expected)
	var npc := _record_with({"2": {"killed": {_VESS: _dead("Vess", ["npc"])}}})
	assert_str(RecordRumors.overlay(_source_doc(2), npc)["rumors"][2]["text"]).is_equal(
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

	var two: Array = RecordRumors.overlay(_source_doc(2), record)["rumors"]

	assert_array(_texts(two).slice(2)).is_equal(
		["Ana died on floor 2", _DEPTH_3, "Zed died on floor 2"]
	)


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

	var two: Array = RecordRumors.overlay(_source_doc(2), record)["rumors"]

	assert_int(two.size()).is_equal(RecordRumors.RUMOR_COUNT_MAX)
	assert_array(_ids(two)).is_equal(
		[
			"rumor:world-1:4:0",
			"rumor:world-1:4:1",
			"rumor:2:2",
			"rumor:2:3",
			"rumor:2:4",
			"rumor:2:5"
		]
	)
	(
		assert_array(_texts(two).slice(2))
		. is_equal(
			[
				"A died on floor 2",
				"The ones below named the last descender Answering Step",
				_DEPTH_3,
				"B died on floor 2",
			]
		)
	)


func test_no_rumor_blames_names_a_bravest_or_carries_an_actor_id() -> void:
	var record := _record_with(
		{"2": {"killed": {_VESS: _dead("Vess", ["player", "npc", "enemy"])}}}, ["Answering Step"]
	)
	for floor in range(LocalRecord.DEEPEST_MAX + 1):
		for rumor: Dictionary in RecordRumors.overlay(_source_doc(floor), record)["rumors"]:
			var text: String = rumor["text"]
			assert_bool(text.contains("is blamed")).is_false()
			assert_bool(text.contains("bravest")).is_false()
			assert_bool(text.contains("player:") or text.contains("npc:")).is_false()
			assert_bool(text.contains("persona:")).is_false()


func test_the_rite_pick_is_sorted_and_deterministic() -> void:
	var names := ["Cinder Hymn", "Answering Step", "Brass Vow", "Dusk Rite"]
	var reversed := names.duplicate()
	reversed.reverse()
	var first := RecordRumors.overlay(_source_doc(0), _record_with({}, names))
	var second := RecordRumors.overlay(_source_doc(0), _record_with({}, reversed))

	assert_dict(first["rumors"][0]).is_equal(second["rumors"][0])
	var text: String = first["rumors"][0]["text"]
	assert_bool(text.begins_with("The ones below named the last descender ")).is_true()
	assert_bool(names.has(text.trim_prefix("The ones below named the last descender "))).is_true()
	var again := RecordRumors.overlay(_source_doc(0), _record_with({}, names))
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
		var doc := RecordRumors.overlay(_source_doc(floor), record)
		var errors := ContractLoader.validate("floor", doc)
		assert_array(errors).override_failure_message("floor %d: %s" % [floor, errors]).is_empty()
		var pool_ids := _ids(doc["rumors"])
		for rumor: Dictionary in doc["rumors"]:
			assert_int(String(rumor["text"]).length()).is_less_equal(280)
		for persona: Dictionary in doc["personas"]:
			for held: String in persona["rumors"]:
				assert_bool(pool_ids.has(held)).override_failure_message(held).is_true()


func test_the_overlay_does_not_touch_its_input() -> void:
	var source := _source_doc(2)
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


## Floor six from the generator (no personas of its own), given three personas
## holding `held` and no base rumors, so the added ids start at zero.
func _three_persona_doc(held: Array) -> Dictionary:
	var doc := LocalFloorGenerator.build(_WORLD, 6, _SEED)
	var personas: Array = []
	for index in held.size():
		var persona := TestSupport.make_persona("persona:test:%d" % index, "P%d" % index)
		persona["rumors"] = held[index]
		personas.append(persona)
	doc["personas"] = personas
	doc["rumors"] = []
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
