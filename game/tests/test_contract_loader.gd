extends GdUnitTestSuite

# The game side must reach the same verdict as the oracle on every golden
# fixture; CI diffs the two pass/fail matrices (RFC 0001, Epic I).
#
# This suite keeps the loader itself (the contract root, the vocabulary it reads
# from common.json, an unknown doc type) and the small documents: decay,
# backlash and rotation. The other documents are swept and pinned beside their
# own suites, `test_contract_event.gd`, `test_contract_skill.gd`,
# `test_contract_floor.gd`, `test_contract_link_message.gd` and
# `test_contract_link_downed.gd`, through the shared `ContractFixtures` helpers.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_decay_debt_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "decay_debt")


func test_decay_distribution_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "decay_distribution")


func test_backlash_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "backlash")


func test_rotation_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "rotation")


## The rotation ops (RFC 0010 S1) are defined once on `ContractRotationChecks`,
## and they and the clamp must be the schema's — the game never ships
## rotation.json, so this reads it from the repo like the rest of the suite.
func test_rotation_ops_and_clamp_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/rotation.json" % ContractLoader.contract_dir()
	)
	var defs: Dictionary = schema["$defs"]
	var ops: Array = []
	for key: String in defs:
		var properties: Dictionary = (defs[key] as Dictionary).get("properties", {})
		if properties.has("op"):
			ops.append(properties["op"]["const"])
	assert_array(ContractRotationChecks.ROTATION_OPS).contains_exactly_in_any_order(ops)
	var shift: Dictionary = defs["roster_mix"]["properties"]["shift"]
	assert_float(ContractRotationChecks.MAX_SHIFT).is_equal(float(shift["maximum"]))
	assert_float(-ContractRotationChecks.MAX_SHIFT).is_equal(float(shift["minimum"]))


## The lean's clamps (D-LEAN in ARCHITECTURE.md) are
## defined once on `ContractRotationChecks` and must be the schema's, and its
## ambient types the vocabulary's: the game reads them from common.json.
func test_lean_clamps_and_types_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/rotation.json" % ContractLoader.contract_dir()
	)
	var defs: Dictionary = schema["$defs"]
	var intensity: Dictionary = defs["lean_ambient"]["properties"]["intensity"]
	assert_int(ContractRotationChecks.LEAN_INTENSITY_MIN).is_equal(int(intensity["minimum"]))
	assert_int(ContractRotationChecks.LEAN_INTENSITY_MAX).is_equal(int(intensity["maximum"]))
	var resilience: Dictionary = defs["lean"]["properties"]["resilience"]
	assert_int(ContractRotationChecks.LEAN_RESILIENCE_MIN).is_equal(int(resilience["minimum"]))
	assert_int(ContractRotationChecks.LEAN_RESILIENCE_MAX).is_equal(int(resilience["maximum"]))
	var types: Array = defs["lean_ambient"]["properties"]["damage_type"]["enum"]
	assert_array(ContractLoader.damage_types()).contains_exactly(types)
	assert_str(ContractRotationChecks.OP_LEAN).is_equal("lean")


## A lean says at least one thing: neither `ambient` nor `resilience` is refused.
func test_a_lean_with_neither_half_is_refused() -> void:
	var errors: Array = ContractLoader.validate("rotation", {"moves": [{"op": "lean", "floor": 2}]})
	assert_array(errors).is_equal(["rotation.moves[0]: a lean needs ambient or resilience"])


## A null half is not absent: `ambient` must be an object, `resilience` an integer.
func test_a_lean_with_a_null_half_is_refused() -> void:
	var null_ambient: Array = ContractLoader.validate(
		"rotation", {"moves": [{"op": "lean", "floor": 2, "ambient": null}]}
	)
	assert_array(null_ambient).is_equal(["rotation.moves[0].ambient: expected an object"])
	var null_resilience: Array = ContractLoader.validate(
		"rotation", {"moves": [{"op": "lean", "floor": 2, "resilience": null}]}
	)
	assert_array(null_resilience).is_equal(["rotation.moves[0].resilience: expected an integer"])


## A value between the lean's clamp and the floor's scale is refused with the lean's code.
func test_a_lean_outside_its_clamps_names_its_code() -> void:
	var lean := {
		"op": "lean",
		"floor": 2,
		"ambient": {"damage_type": "heat", "intensity": 60},
		"resilience": 90
	}
	(
		assert_array(ContractLoader.validate("rotation", {"moves": [lean]}))
		. is_equal(
			[
				(
					"rotation.moves[0].ambient.intensity: %s"
					% ContractRotationChecks.LEAN_INTENSITY_OUTSIDE_CLAMP
				),
				(
					"rotation.moves[0].resilience: %s"
					% ContractRotationChecks.LEAN_RESILIENCE_OUTSIDE_CLAMP
				),
			]
		)
	)


## A rotation is an object holding a `moves` array; anything else is refused
## before a move is read, the way a backlash's `op` is.
func test_a_rotation_document_needs_its_moves_array() -> void:
	assert_array(ContractLoader.validate("rotation", {})).is_equal(
		["rotation: missing required key moves"]
	)
	assert_array(ContractLoader.validate("rotation", {"moves": {}})).is_equal(
		["rotation.moves: expected an array"]
	)


## The opposition table (RFC 0013 proposal D-OPPOSE, not yet in ARCHITECTURE.md)
## is read from common.json, not restated: it is the schema's `const`, one row,
## `str` opposed by `con`, every key and value one of the six attributes.
func test_the_opposition_table_is_the_schemas() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	var table: Dictionary = ContractLoader.opposition()
	assert_dict(table).is_equal(schema["$defs"]["opposition"]["const"])
	assert_int(table.size()).is_equal(1)
	assert_str(table["str"]).is_equal("con")
	for key: String in table:
		assert_array(ContractFloorChecks.ATTRIBUTE_KEYS).contains([key, table[key]])


## The table follows the schema it is loaded from: a doctored common.json moves
## it, so a hardcoded `{"str": "con"}` would fail here. A fresh instance of the
## vocabulary script keeps the shared `ContractLoader` state untouched.
func test_the_opposition_follows_the_loaded_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	var doctored: Dictionary = (schema as Dictionary).duplicate(true)
	doctored["$defs"]["opposition"]["const"] = {"str": "dex"}
	var enums := _vocabulary_loaded_from(doctored)
	assert_dict(enums.get("_opposition")).is_equal({"str": "dex"})
	enums.free()


## The rider table (RFC 0014 proposal D-RIDERTABLE, not yet in ARCHITECTURE.md)
## is read from common.json, not restated: it is the schema's `const`, one row
## per type that attaches a rider. A type with no row (`dark`, `light`, a future
## type) is a silent lookup, never an error.
func test_the_rider_table_is_the_schemas() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	var table: Dictionary = ContractLoader.rider_table()
	assert_dict(table).is_equal(schema["$defs"]["rider"]["const"])
	assert_array(table.keys()).contains_exactly_in_any_order(["heat", "chill", "shock"])
	assert_bool(table.has("dark")).is_false()
	assert_bool(table.has("light")).is_false()
	assert_object(table.get("unknown")).is_null()


## The table follows the schema it is loaded from: a doctored common.json moves
## it, so a hardcoded table would fail here. A fresh instance of the vocabulary
## script keeps the shared `ContractLoader` state untouched.
func test_the_rider_table_follows_the_loaded_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	var doctored: Dictionary = (schema as Dictionary).duplicate(true)
	var row := {"kind": "attr", "attribute": "str"}
	doctored["$defs"]["rider"]["const"] = {"heat": row}
	var enums := _vocabulary_loaded_from(doctored)
	assert_dict(enums.get("_rider")).is_equal({"heat": row})
	enums.free()


## An answer's clamp (RFC 0013 proposal D-ANSWER, not yet in ARCHITECTURE.md)
## is defined once on `ContractRotationChecks` and must be the schema's, and its
## attributes the floor's six.
func test_an_answer_pins_its_clamp_to_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/rotation.json" % ContractLoader.contract_dir()
	)
	var answer: Dictionary = schema["$defs"]["answer"]
	var strength: Dictionary = answer["properties"]["strength"]
	assert_int(ContractRotationChecks.ANSWER_STRENGTH_MIN).is_equal(int(strength["minimum"]))
	assert_int(ContractRotationChecks.ANSWER_STRENGTH_MAX).is_equal(int(strength["maximum"]))
	var attributes: Array = answer["properties"]["attribute"]["enum"]
	assert_array(attributes).contains_exactly(ContractFloorChecks.ATTRIBUTE_KEYS)
	assert_array(answer["properties"]["verb"]["enum"]).contains_exactly(ContractLoader.verbs())
	assert_str(ContractRotationChecks.OP_ANSWER).is_equal("answer")


## Each refusal of an answer names its field, as the oracle's does.
func test_answer_refusals_name_the_field() -> void:
	var where := "rotation.moves[0]"
	var outside := "%s.strength: %s" % [where, ContractRotationChecks.ANSWER_STRENGTH_OUTSIDE_CLAMP]
	assert_array(_answer_errors({"strength": 0})).is_equal([outside])
	assert_array(_answer_errors({"strength": 4})).is_equal([outside])
	assert_array(_answer_errors({"strength": 1.5})).is_equal(
		["%s.strength: expected an integer" % where]
	)
	assert_array(_answer_errors({"verb": "bash"})).is_equal(
		["%s.verb: bash is not a legal value" % where]
	)
	assert_array(_answer_errors({"attribute": "mana"})).is_equal(
		["%s.attribute: mana is not a legal value" % where]
	)
	assert_array(_answer_errors({"damage_type": null})).is_equal(
		["%s.damage_type: %s is not a legal value" % [where, str(null)]]
	)
	var missing: Dictionary = {"op": "answer", "verb": "strike", "attribute": "con"}
	assert_array(ContractLoader.validate("rotation", {"moves": [missing]})).is_equal(
		["%s: missing required key strength" % where]
	)


## A fresh instance of the vocabulary script with `schema` loaded into it, so a
## doctored schema never touches the shared `ContractLoader` state. The caller
## frees it.
func _vocabulary_loaded_from(schema: Dictionary) -> Node:
	var enums: Node = load("res://autoload/contract_schema_enums.gd").new()
	enums.call("_load_vocabulary", schema)
	return enums


## A one-answer rotation with `change` laid over strike, con, strength 2.
func _answer_errors(change: Dictionary) -> Array:
	var answer: Dictionary = {"op": "answer", "verb": "strike", "attribute": "con", "strength": 2}
	answer.merge(change, true)
	return ContractLoader.validate("rotation", {"moves": [answer]})


## The backlash ops (#327) are defined once on `ContractBacklashChecks`, and the
## list must be the schema's `backlash_op` enum — a pin against a typo in an
## `OP_*` constant, or a reviewer re-typing a raw literal at a dispatch site.
func test_backlash_ops_are_defined_once() -> void:
	(
		assert_array(ContractBacklashChecks.BACKLASH_OPS)
		. override_failure_message(
			(
				"BACKLASH_OPS %s should match the schema backlash_op enum %s"
				% [ContractBacklashChecks.BACKLASH_OPS, ContractLoader.backlash_ops()]
			)
		)
		. contains_exactly_in_any_order(ContractLoader.backlash_ops())
	)
	(
		assert_array(ContractBacklashChecks.BACKLASH_OPS)
		. is_equal(
			[
				ContractBacklashChecks.OP_PANEL_SHUFFLE,
				ContractBacklashChecks.OP_VERB_SUBSTITUTE,
				ContractBacklashChecks.OP_AIM_DRIFT,
			]
		)
	)
	assert_str(ContractBacklashChecks.OP_PANEL_SHUFFLE).is_equal("panel_shuffle")
	assert_str(ContractBacklashChecks.OP_VERB_SUBSTITUTE).is_equal("verb_substitute")
	assert_str(ContractBacklashChecks.OP_AIM_DRIFT).is_equal("aim_drift")


func test_verb_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.verbs()).has_size(13)


func test_target_path_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.target_paths()).has_size(64)


## RFC 0015 S1: the closed red-roll pool enum, mirrored from common.json.
func test_red_pools_mirror_the_schema_enum() -> void:
	var schema_path := "%s/schema/common.json" % ContractLoader.contract_dir()
	var file := FileAccess.open(schema_path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % schema_path).is_true()
	if file == null:
		return
	var schema: Dictionary = JSON.parse_string(file.get_as_text())
	var pool_enum: Array = schema["$defs"]["red_roll"]["properties"]["pool"]["enum"]
	assert_array(ContractLoader.RED_POOLS).is_equal(pool_enum)


func test_unknown_doc_type_is_rejected() -> void:
	assert_array(ContractLoader.validate("nonexistent", {})).is_not_empty()


func test_contract_root_defaults_to_the_sibling_contract_directory() -> void:
	var loader: Node = ContractLoader.get_script().new()
	var expected: String = (
		"%s/contract" % ProjectSettings.globalize_path("res://").get_base_dir().get_base_dir()
	)
	var resolved: String = String(loader.call("_resolve_contract_dir"))
	loader.free()
	assert_str(resolved).is_equal(expected)


func test_contract_root_setting_overrides_the_fallback() -> void:
	var previous: Variant = ProjectSettings.get_setting(ContractLoader.CONTRACT_ROOT_SETTING, "")
	var configured := "/tmp/isekai-contract-root"
	ProjectSettings.set_setting(ContractLoader.CONTRACT_ROOT_SETTING, configured)
	var loader: Node = ContractLoader.get_script().new()
	var resolved: String = String(loader.call("_resolve_contract_dir"))
	loader.free()
	ProjectSettings.set_setting(ContractLoader.CONTRACT_ROOT_SETTING, previous)
	assert_str(resolved).is_equal(configured)


## Game-side mirror of the oracle's MIRRORED_ENUMS parametrized test
## (test_fixtures.py): common.json's $defs is the source of truth, so every
## loaded vocabulary array must report the same member set as its schema enum.
func test_enums_mirror_the_schema() -> void:
	var schema_path := "%s/schema/common.json" % ContractLoader.contract_dir()
	var file := FileAccess.open(schema_path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % schema_path).is_true()
	if file == null:
		return
	var schema: Dictionary = JSON.parse_string(file.get_as_text())
	var defs: Dictionary = schema["$defs"]

	var cases := [
		["verb", ContractLoader.verbs()],
		["target_path", ContractLoader.target_paths()],
		["outcome", ContractLoader.outcomes()],
		["target_kind", ContractLoader.target_kinds()],
		["decay_class", ContractLoader.decay_classes()],
		["motif_kind", ContractLoader.motif_kinds()],
		["effect_op", ContractLoader.effect_ops()],
		["condition_op", ContractLoader.condition_ops()],
		["effect_form", ContractLoader.effect_forms()],
		["backlash_op", ContractLoader.backlash_ops()],
		["room_kind", ContractLoader.room_kinds()],
		["floor_event_kind", ContractLoader.floor_event_kinds()],
		["actor_kind", ContractLoader.actor_kinds()],
		["rumor_about", ContractLoader.rumor_abouts()],
		["downed_option", ContractLoader.downed_options()],
		["paid_with", ContractLoader.paid_with_values()],
	]
	for case in cases:
		var defs_key: String = case[0]
		var loaded: Array = case[1]
		var expected: Array = defs[defs_key]["enum"]
		(
			assert_array(loaded)
			. override_failure_message(
				"%s: expected %s, got %s" % [defs_key, str(expected), str(loaded)]
			)
			. contains_exactly_in_any_order(expected)
		)

	var expected_durations: Array = defs["duration"]["oneOf"][0]["enum"]
	(
		assert_array(ContractLoader.duration_strings())
		. override_failure_message(
			(
				"duration: expected %s, got %s"
				% [str(expected_durations), str(ContractLoader.duration_strings())]
			)
		)
		. contains_exactly_in_any_order(expected_durations)
	)


## The one annotation strip (`_`-prefixed keys) the game has: `validate` runs it
## and so does the condition-vectors loader in tests. It reaches every depth,
## keeps a key that merely contains an underscore, leaves its input alone and
## passes a non-container through unchanged.
func test_strip_underscore_keys_drops_annotations_at_every_depth() -> void:
	var doc := {
		"_reason": "annotation",
		"a_b": 1,
		"nested": {"_x": 2, "kept": null},
		"items": [{"_y": 3, "name": "n"}, "text", 4.5, null],
	}
	var expected := {
		"a_b": 1,
		"nested": {"kept": null},
		"items": [{"name": "n"}, "text", 4.5, null],
	}
	assert_dict(ContractLoader.strip_underscore_keys(doc)).is_equal(expected)
	assert_bool(doc.has("_reason")).is_true()
	assert_bool((doc["nested"] as Dictionary).has("_x")).is_true()
	assert_str(ContractLoader.strip_underscore_keys("text")).is_equal("text")
	assert_float(ContractLoader.strip_underscore_keys(4.5)).is_equal(4.5)
	assert_that(ContractLoader.strip_underscore_keys(null)).is_null()


## RFC 0012 A6: a timed duration is `{"turns": n}`, its bounds written in three
## places. The string branch stays at `oneOf[0]` (the enum mirror above reads
## it); this pins the object branch and the chain's minimum to the loader's.
func test_the_turn_bounds_mirror_the_schema() -> void:
	var dir := ContractLoader.contract_dir()
	var common: Dictionary = ContractLoader.read_json("%s/schema/common.json" % dir)
	var effect: Dictionary = ContractLoader.read_json("%s/schema/effect.json" % dir)
	var turns_branch: Dictionary = common["$defs"]["duration"]["oneOf"][1]
	var turns: Dictionary = turns_branch["properties"]["turns"]
	var window: Dictionary = effect["$defs"]["chain_effect"]["properties"]["window_turns"]

	assert_str(String(turns_branch["type"])).is_equal("object")
	assert_array(turns_branch["required"]).is_equal(["turns"])
	assert_bool(turns_branch["additionalProperties"]).is_false()
	assert_int(int(turns["minimum"])).is_equal(ContractLoader.DURATION_TURNS_MIN)
	assert_int(int(turns["maximum"])).is_equal(ContractLoader.DURATION_TURNS_MAX)
	assert_int(int(window["minimum"])).is_equal(ContractLoader.CHAIN_WINDOW_TURNS_MIN)
	assert_bool(window.has("maximum")).is_false()


func test_a_turn_count_inside_the_bounds_is_legal() -> void:
	for turns: int in [ContractLoader.DURATION_TURNS_MIN, 3, ContractLoader.DURATION_TURNS_MAX]:
		assert_array(ContractLoader.validate("effect", _timed({"turns": turns}))).is_empty()
	assert_array(ContractLoader.validate("effect", _window(1))).is_empty()


func test_an_illegal_duration_is_refused_naming_why() -> void:
	var cases := [
		[1500, 'effect.duration: expected instant, while, or {"turns": n}'],
		[{"turns": 0}, "effect.duration.turns: duration_turns_outside_range (1..100)"],
		[{"turns": 101}, "effect.duration.turns: duration_turns_outside_range (1..100)"],
		[{"turns": null}, "effect.duration.turns: expected an integer"],
		[{"turns": 3, "extra": 1}, "effect.duration: unexpected key extra"],
	]
	for case: Array in cases:
		assert_array(ContractLoader.validate("effect", _timed(case[0]))).is_equal([case[1]])


func test_a_chain_window_is_whole_turns_from_one() -> void:
	assert_array(ContractLoader.validate("effect", _window(0))).is_equal(
		["effect.window_turns: below 1.0"]
	)
	var legacy := {"form": "chain", "from": "dodge", "to": "strike", "window_ms": 600}
	assert_array(ContractLoader.validate("effect", legacy)).is_equal(
		["effect: missing required key window_turns", "effect: unexpected key window_ms"]
	)


func _timed(duration: Variant) -> Dictionary:
	return {
		"target": "verb.strike.power",
		"op": "mul",
		"value": 1.15,
		"when": null,
		"duration": duration,
	}


func _window(window_turns: int) -> Dictionary:
	return {"form": "chain", "from": "dodge", "to": "strike", "window_turns": window_turns}
