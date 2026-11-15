extends GdUnitTestSuite

# The verb marks document (RFC 0018 S1, proposal D-MARKS, not yet in
# ARCHITECTURE.md): one mark for each of the thirteen verbs, the two modifier
# marks and a fallback, as stroke data every client draws. The game reaches the
# oracle's verdict on every fixture under `fixtures/marks/` (CI diffs the two
# matrices); this suite pins what a sweep cannot: the shipped document, its
# fixture copy and bundled mirror, the closed sets against `marks.json`, the
# unit square the schema cannot fully express, and the refusals by name.

const SHIPPED_RELATIVE := "marks/shipped.json"
const COPY_RELATIVE := "fixtures/marks/valid/01_shipped.json"
const BUNDLED_PATH := "res://contract/marks/shipped.json"
const MODIFIER_KEYS := ["count", "condition"]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _canonical(relative: String) -> String:
	return "%s/%s" % [ContractLoader.contract_dir(), relative]


func _schema() -> Dictionary:
	var schema: Variant = ContractLoader.read_json(_canonical("schema/marks.json"))
	assert_bool(schema is Dictionary).is_true()
	return schema if schema is Dictionary else {}


func _shipped() -> Dictionary:
	return ContractFixtures.load_doc(self, _canonical(SHIPPED_RELATIVE))


func _bytes(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
	return "" if file == null else file.get_as_text()


## The shipped document with one change applied to a deep copy of it.
func _mutated(mutation: Callable) -> Dictionary:
	var doc: Dictionary = _shipped().duplicate(true)
	mutation.call(doc)
	return doc


func _all_marks(doc: Dictionary) -> Dictionary:
	var marks := {}
	for verb: String in doc["verbs"]:
		marks["verb:%s" % verb] = doc["verbs"][verb]
	for modifier: String in doc["modifiers"]:
		marks["modifier:%s" % modifier] = doc["modifiers"][modifier]
	marks["fallback"] = doc["fallback"]
	return marks


func test_marks_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "marks")


func test_the_shipped_document_is_accepted() -> void:
	assert_array(ContractLoader.validate("marks", _shipped())).is_empty()


## The fixture is judged by both validators in CI, so it stands in for the
## shipped document there only while the two are the same bytes.
func test_the_fixture_copy_is_byte_identical_to_the_shipped_document() -> void:
	assert_str(_bytes(_canonical(COPY_RELATIVE))).is_equal(_bytes(_canonical(SHIPPED_RELATIVE)))


func test_the_bundled_mirror_equals_the_canonical_document() -> void:
	assert_str(_bytes(BUNDLED_PATH)).is_equal(_bytes(_canonical(SHIPPED_RELATIVE)))


func test_the_fixture_survives_a_json_round_trip() -> void:
	var loaded := ContractFixtures.load_doc(self, _canonical(COPY_RELATIVE))
	var again: Variant = JSON.parse_string(JSON.stringify(loaded))
	assert_bool(again is Dictionary).is_true()
	assert_array(ContractLoader.validate("marks", again)).is_empty()


func test_the_shipped_keys_are_the_verbs_and_the_two_modifiers() -> void:
	var doc := _shipped()
	assert_array(doc["verbs"].keys()).contains_exactly_in_any_order(ContractLoader.verbs())
	assert_array(doc["modifiers"].keys()).contains_exactly_in_any_order(MODIFIER_KEYS)


## The verbs come from common.json at runtime, so the schema's own key sets
## are held to the same list rather than restating the thirteen here.
func test_the_schema_names_the_same_verbs_and_modifiers() -> void:
	var properties: Dictionary = _schema()["properties"]
	var verbs: Dictionary = properties["verbs"]
	assert_array(verbs["required"]).contains_exactly_in_any_order(ContractLoader.verbs())
	assert_array(verbs["properties"].keys()).contains_exactly_in_any_order(ContractLoader.verbs())
	var modifiers: Dictionary = properties["modifiers"]
	assert_array(modifiers["required"]).contains_exactly_in_any_order(MODIFIER_KEYS)
	assert_array(modifiers["properties"].keys()).contains_exactly_in_any_order(MODIFIER_KEYS)


## The kind set and the bounds are defined once on `ContractMarksChecks` and
## must be the schema's (the pattern of `test_rotation_ops_and_clamp_match_the_schema`).
func test_the_kinds_and_bounds_match_the_schema() -> void:
	var defs: Dictionary = _schema()["$defs"]
	var kinds: Array = []
	for branch: Dictionary in defs["stroke"]["oneOf"]:
		kinds.append(branch["properties"]["kind"]["const"])
	assert_array(ContractMarksChecks.STROKE_KINDS).contains_exactly_in_any_order(kinds)
	var modifiers: Array = _schema()["properties"]["modifiers"]["required"]
	assert_array(ContractMarksChecks.MODIFIER_KEYS).contains_exactly_in_any_order(modifiers)
	var coord: Dictionary = defs["coord"]
	assert_float(ContractMarksChecks.COORD_MIN).is_equal(float(coord["minimum"]))
	assert_float(ContractMarksChecks.COORD_MAX).is_equal(float(coord["maximum"]))
	var radius: Dictionary = defs["radius"]
	assert_float(0.0).is_equal(float(radius["exclusiveMinimum"]))
	assert_float(ContractMarksChecks.RADIUS_MAX).is_equal(float(radius["maximum"]))
	var angle: Dictionary = defs["angle"]
	assert_float(ContractMarksChecks.ANGLE_MIN).is_equal(float(angle["minimum"]))
	assert_float(ContractMarksChecks.ANGLE_MAX).is_equal(float(angle["maximum"]))


## Every number the validators bound is in the unit square, but a circle's
## extent is its centre plus or minus its radius, which JSON Schema cannot
## compare; the shipped marks are checked here instead (README "Verb marks").
func test_every_shipped_stroke_stays_inside_the_unit_square() -> void:
	var marks := _all_marks(_shipped())
	for name: String in marks:
		var strokes: Array = marks[name]
		for index in strokes.size():
			var stroke: Dictionary = strokes[index]
			var low := Vector2(INF, INF)
			var high := Vector2(-INF, -INF)
			if stroke["kind"] == "line":
				for point: Array in stroke["points"]:
					low = low.min(Vector2(point[0], point[1]))
					high = high.max(Vector2(point[0], point[1]))
			else:
				var center := Vector2(stroke["center"][0], stroke["center"][1])
				low = center - Vector2.ONE * float(stroke["radius"])
				high = center + Vector2.ONE * float(stroke["radius"])
			var where := "%s stroke %d" % [name, index]
			assert_bool(low.x >= 0.0 and low.y >= 0.0).override_failure_message(where).is_true()
			assert_bool(high.x <= 1.0 and high.y <= 1.0).override_failure_message(where).is_true()


func test_the_marks_are_pairwise_distinct() -> void:
	var marks := _all_marks(_shipped())
	var seen := {}
	for name: String in marks:
		seen[JSON.stringify(marks[name], "", true)] = name
	assert_int(seen.size()).is_equal(marks.size())
	assert_int(marks.size()).is_equal(ContractLoader.verbs().size() + MODIFIER_KEYS.size() + 1)


## Each violation of the grammar, the path its first error must name, and why.
func test_a_violation_is_refused_and_names_its_path() -> void:
	var cases := {
		"missing verb":
		[
			func(d: Dictionary) -> void: d["verbs"].erase("soothe"),
			"marks.verbs: missing required key soothe"
		],
		"fourteenth verb":
		[
			func(d: Dictionary) -> void: d["verbs"]["levitate"] = d["verbs"]["dodge"],
			"marks.verbs: unexpected key levitate"
		],
		"unknown top-level key":
		[func(d: Dictionary) -> void: d["palette"] = {}, "marks: unexpected key palette"],
		"unknown stroke key":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["width"] = 2,
			"marks.verbs.dodge[0]: unexpected key width"
		],
		"stroke kind curve":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["kind"] = "curve",
			"marks.verbs.dodge[0].kind"
		],
		"coordinate above one":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][0] = 1.01,
			"marks.verbs.dodge[0].points[0][0]"
		],
		"coordinate below zero":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][1] = -0.01,
			"marks.verbs.dodge[0].points[0][1]"
		],
		"boolean coordinate":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][0] = true,
			"marks.verbs.dodge[0].points[0][0]"
		],
		"string coordinate":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][0] = "0.5",
			"marks.verbs.dodge[0].points[0][0]"
		],
		"radius zero":
		[
			func(d: Dictionary) -> void: d["verbs"]["block"][1]["radius"] = 0,
			"marks.verbs.block[1].radius"
		],
		"radius above half":
		[
			func(d: Dictionary) -> void: d["verbs"]["block"][1]["radius"] = 0.6,
			"marks.verbs.block[1].radius"
		],
		"string radius":
		[
			func(d: Dictionary) -> void: d["verbs"]["block"][1]["radius"] = "0.1",
			"marks.verbs.block[1].radius"
		],
		"arc from above range":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][1]["from"] = 360.5,
			"marks.verbs.dodge[1].from"
		],
		"arc to below range":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][1]["to"] = -360.5,
			"marks.verbs.dodge[1].to"
		],
		"string angle":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][1]["to"] = "90",
			"marks.verbs.dodge[1].to"
		],
		"line with one point":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"] = [[0.5, 0.5]],
			"marks.verbs.dodge[0].points"
		],
		"point with three numbers":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0] = [0.5, 0.5, 0.5],
			"marks.verbs.dodge[0].points[0]"
		],
		"stroke without a kind":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0].erase("kind"),
			"marks.verbs.dodge[0]: missing required key kind"
		],
		"stroke that is not an object":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0] = 5,
			"marks.verbs.dodge[0]: expected an object"
		],
		"mark that is not an array":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"] = "x",
			"marks.verbs.dodge: expected an array"
		],
		"points that are not an array":
		[
			func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"] = "x",
			"marks.verbs.dodge[0].points: expected an array"
		],
		"empty mark": [func(d: Dictionary) -> void: d["verbs"]["dodge"] = [], "marks.verbs.dodge"],
		"missing modifier":
		[
			func(d: Dictionary) -> void: d["modifiers"].erase("condition"),
			"marks.modifiers: missing required key condition"
		],
		"extra modifier":
		[
			func(d: Dictionary) -> void: d["modifiers"]["order"] = d["modifiers"]["count"],
			"marks.modifiers: unexpected key order"
		],
		"missing fallback":
		[func(d: Dictionary) -> void: d.erase("fallback"), "marks: missing required key fallback"],
	}
	for label: String in cases:
		var case: Array = cases[label]
		var errors: Array = ContractLoader.validate("marks", _mutated(case[0]))
		assert_array(errors).override_failure_message("%s should be refused" % label).is_not_empty()
		if errors.is_empty():
			continue
		assert_str(str(errors[0])).override_failure_message(label).starts_with(case[1])


## The bounds themselves are in: the same cases the oracle's suite accepts.
func test_a_bound_itself_is_accepted() -> void:
	var cases := {
		"coordinate zero": func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][0] = 0,
		"coordinate one": func(d: Dictionary) -> void: d["verbs"]["dodge"][0]["points"][0][0] = 1,
		"radius half": func(d: Dictionary) -> void: d["verbs"]["block"][1]["radius"] = 0.5,
		"arc from at the floor": func(d: Dictionary) -> void: d["verbs"]["dodge"][1]["from"] = -360,
		"arc to at the ceiling": func(d: Dictionary) -> void: d["verbs"]["dodge"][1]["to"] = 360,
	}
	for label: String in cases:
		var errors: Array = ContractLoader.validate("marks", _mutated(cases[label]))
		assert_array(errors).override_failure_message("%s: %s" % [label, str(errors)]).is_empty()
