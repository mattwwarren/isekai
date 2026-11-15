extends GdUnitTestSuite

# RFC 0018 B1 (proposal D-MARKS, not yet in ARCHITECTURE.md): the one control that draws a
# verb mark from the stroke data of `contract/marks/shipped.json`, and the catalog that
# reads that document. Headless Godot has no pixels, so the drawing is checked as data:
# `VerbMark.plan()` returns one primitive per stroke and every number a draw call would
# take. Whether the marks look like P1's accepted drawings is the operator's call off the
# dated captures (D-PROOF); the geometry half of that is test 9.

const SIZES := [16, 24, 32]
const TOLERANCE := 0.0001
const DRAWING_SCRIPTS := [
	"res://ui/verb_mark.gd",
	"res://ui/verb_mark_button.gd",
	"res://ui/touch_verb_marks.gd",
	"res://autoload/mark_catalog.gd",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _shipped_document() -> Dictionary:
	var path := "%s/marks/shipped.json" % ContractLoader.contract_dir()
	return ContractLoader.read_json(path)


func _every_key() -> Array:
	var keys: Array = ContractLoader.verbs().duplicate()
	keys.append_array(MarkCatalog.modifier_keys())
	return keys


func test_every_verb_in_the_enum_has_a_mark_the_control_can_draw() -> void:
	var verbs: Array = ContractLoader.verbs()
	assert_int(verbs.size()).is_greater(0)
	for verb: String in verbs:
		assert_bool(VerbMark.can_draw(verb)).override_failure_message(verb).is_true()
		var strokes := MarkCatalog.strokes_for(verb)
		assert_array(VerbMark.plan(strokes, Vector2.ZERO, 16.0)).is_not_empty()
		# A verb with no mark of its own would draw the fallback and pass the lines above.
		assert_array(strokes).is_not_equal(MarkCatalog.fallback_strokes())


func test_a_verb_with_no_mark_is_reported_not_papered_over() -> void:
	var verbs: Array = ContractLoader.verbs()
	var asked: Array = verbs.duplicate()
	asked.append("levitate")
	assert_array(MarkCatalog.undrawn_verbs(asked)).is_equal(["levitate"])
	assert_bool(VerbMark.can_draw("levitate")).is_false()
	assert_array(MarkCatalog.strokes_for("levitate")).is_equal(MarkCatalog.fallback_strokes())
	# A document missing a verb is refused whole, not loaded with a hole in it.
	var doc := _shipped_document()
	(doc["verbs"] as Dictionary).erase(verbs[verbs.size() - 1])
	var errors: Array = ContractLoader.validate("marks", doc)
	assert_array(errors).is_not_empty()
	var catalog: Node = auto_free(load("res://autoload/mark_catalog.gd").new())
	var adopted := [true]
	(
		assert_error(func() -> void: adopted[0] = catalog.adopt_document(doc))
		. is_push_error("mark_catalog: not a valid marks document: %s" % str(errors))
	)
	assert_bool(adopted[0]).is_false()
	assert_array(catalog.undrawn_verbs(verbs)).is_equal(verbs)
	assert_bool(catalog.has_mark(verbs[0])).is_false()
	# A path that cannot be read is reported by name, and nothing is loaded from it.
	var missing := "res://contract/marks/absent.json"
	var read := [true]
	(
		assert_error(func() -> void: read[0] = catalog.adopt_path(missing))
		. is_push_error("mark_catalog: cannot read %s" % missing)
	)
	assert_bool(read[0]).is_false()
	var shipped_path := "%s/marks/shipped.json" % ContractLoader.contract_dir()
	assert_bool(catalog.adopt_path(shipped_path)).is_true()
	assert_array(catalog.undrawn_verbs(verbs)).is_empty()


func test_both_modifier_marks_and_the_fallback_draw() -> void:
	var path := "%s/schema/marks.json" % ContractLoader.contract_dir()
	var schema: Variant = ContractLoader.read_json(path)
	assert_bool(schema is Dictionary).override_failure_message("cannot read %s" % path).is_true()
	var required: Array = (schema as Dictionary)["properties"]["modifiers"]["required"]
	var keys := MarkCatalog.modifier_keys()
	assert_array(keys).contains_exactly_in_any_order(required)
	for key: String in keys:
		assert_bool(VerbMark.can_draw(key)).override_failure_message(key).is_true()
		assert_array(VerbMark.plan(MarkCatalog.strokes_for(key), Vector2.ZERO, 16.0)).is_not_empty()
	assert_array(VerbMark.plan(MarkCatalog.fallback_strokes(), Vector2.ZERO, 16.0)).is_not_empty()
	assert_bool(VerbMark.can_draw("fallback")).is_false()


func test_the_shipped_document_is_the_only_source() -> void:
	var doc := _shipped_document()
	for verb: String in ContractLoader.verbs():
		assert_array(MarkCatalog.strokes_for(verb)).is_equal((doc["verbs"] as Dictionary)[verb])
	for modifier: String in MarkCatalog.modifier_keys():
		assert_array(MarkCatalog.strokes_for(modifier)).is_equal(
			(doc["modifiers"] as Dictionary)[modifier]
		)
	assert_array(MarkCatalog.fallback_strokes()).is_equal(doc["fallback"])


func test_no_script_that_draws_marks_spells_a_verb_id() -> void:
	var spelled := RegEx.create_from_string('"([^"\\\\]|\\\\.)*"')
	var forbidden := _every_key()
	forbidden.append_array(ContractMarksChecks.STROKE_KINDS)
	var offenders: Array[String] = []
	var read := 0
	for path: String in DRAWING_SCRIPTS:
		var text := FileAccess.get_file_as_string(path)
		assert_str(text).override_failure_message("cannot read %s" % path).is_not_empty()
		read += 1
		var line_number := 0
		for line: String in text.split("\n"):
			line_number += 1
			var code := SourceSweep.split_comment(line)[0]
			for found in spelled.search_all(code):
				var literal := found.get_string()
				var inner := literal.substr(1, literal.length() - 2)
				if forbidden.has(inner):
					offenders.append("%s:%d %s" % [path, line_number, literal])
	assert_int(read).is_equal(DRAWING_SCRIPTS.size())
	assert_array(offenders).override_failure_message("\n".join(offenders)).is_empty()


func test_plan_has_one_primitive_per_stroke_and_the_p1_parameters() -> void:
	var origin := Vector2(10.0, 20.0)
	for key: String in _every_key():
		var strokes := MarkCatalog.strokes_for(key)
		for px: int in SIZES:
			var plan := VerbMark.plan(strokes, origin, float(px))
			assert_int(plan.size()).is_equal(strokes.size())
			for i: int in strokes.size():
				_assert_primitive(strokes[i], plan[i], origin, float(px))
	# A dot never drops under the smallest radius, however small the mark is drawn.
	var tiny := {"kind": ContractMarksChecks.KIND_DOT, "center": [0.5, 0.5], "radius": 0.02}
	var dot := VerbMark.plan([tiny], Vector2.ZERO, 16.0)[0]
	assert_float(dot["radius"]).is_equal_approx(1.2, TOLERANCE)
	# The draw origin is rounded to whole pixels, as P1's cells were.
	var rounded := VerbMark.plan(MarkCatalog.strokes_for("strike"), Vector2(3.4, 5.6), 16.0)
	var first: PackedVector2Array = rounded[0]["points"]
	var stroke: Dictionary = MarkCatalog.strokes_for("strike")[0]
	var point: Array = stroke["points"][0]
	assert_vector(first[0]).is_equal_approx(
		Vector2(3.0, 6.0) + Vector2(point[0], point[1]) * 16.0, Vector2.ONE * TOLERANCE
	)


func _assert_primitive(stroke: Dictionary, op: Dictionary, origin: Vector2, px: float) -> void:
	var width := VerbMark.stroke_width(px)
	var unit := Vector2.ONE * TOLERANCE
	match stroke["kind"]:
		ContractMarksChecks.KIND_LINE:
			assert_str(op["op"]).is_equal(VerbMark.OP_POLYLINE)
			var points: PackedVector2Array = op["points"]
			var source: Array = stroke["points"]
			assert_int(points.size()).is_equal(source.size())
			for i: int in source.size():
				var pair: Array = source[i]
				assert_vector(points[i]).is_equal_approx(
					origin + Vector2(pair[0], pair[1]) * px, unit
				)
			assert_float(op["width"]).is_equal_approx(width, TOLERANCE)
		ContractMarksChecks.KIND_ARC:
			assert_str(op["op"]).is_equal(VerbMark.OP_ARC)
			var center: Array = stroke["center"]
			assert_vector(op["center"]).is_equal_approx(
				origin + Vector2(center[0], center[1]) * px, unit
			)
			assert_float(op["radius"]).is_equal_approx(float(stroke["radius"]) * px, TOLERANCE)
			assert_float(op["from"]).is_equal_approx(deg_to_rad(float(stroke["from"])), TOLERANCE)
			assert_float(op["to"]).is_equal_approx(deg_to_rad(float(stroke["to"])), TOLERANCE)
			assert_int(op["segments"]).is_equal(24)
			assert_float(op["width"]).is_equal_approx(width, TOLERANCE)
		ContractMarksChecks.KIND_DOT:
			assert_str(op["op"]).is_equal(VerbMark.OP_DOT)
			var dot_center: Array = stroke["center"]
			assert_vector(op["center"]).is_equal_approx(
				origin + Vector2(dot_center[0], dot_center[1]) * px, unit
			)
			assert_float(op["radius"]).is_equal_approx(
				maxf(1.2, float(stroke["radius"]) * px), TOLERANCE
			)


func test_stroke_width_scales_with_size() -> void:
	assert_float(VerbMark.stroke_width(16.0)).is_equal_approx(1.1, TOLERANCE)
	assert_float(VerbMark.stroke_width(24.0)).is_equal_approx(1.65, TOLERANCE)
	assert_float(VerbMark.stroke_width(32.0)).is_equal_approx(2.2, TOLERANCE)
	assert_float(VerbMark.stroke_width(8.0)).is_equal(1.0)
	var last := 0.0
	for px: int in range(4, 65):
		var width := VerbMark.stroke_width(float(px))
		assert_float(width).is_greater_equal(last)
		last = width


func test_every_plan_stays_inside_its_box_plus_half_a_stroke() -> void:
	var origin := Vector2(10.0, 20.0)
	for key: String in _every_key():
		for px: int in SIZES:
			var half := VerbMark.stroke_width(float(px)) * 0.5 + TOLERANCE
			var box := Rect2(origin, Vector2.ONE * px).grow(half)
			for op: Dictionary in VerbMark.plan(MarkCatalog.strokes_for(key), origin, float(px)):
				for point: Vector2 in _extent_points(op):
					(
						assert_bool(box.has_point(point))
						. override_failure_message(
							"%s at %d px: %s outside %s" % [key, px, point, box]
						)
						. is_true()
					)


## The points a primitive reaches: polyline vertices, arc samples across its sweep, and a
## dot's four compass edges.
func _extent_points(op: Dictionary) -> Array[Vector2]:
	var found: Array[Vector2] = []
	match op["op"]:
		VerbMark.OP_POLYLINE:
			for point: Vector2 in op["points"]:
				found.append(point)
		VerbMark.OP_ARC:
			for i: int in range(0, 25):
				var angle := lerpf(float(op["from"]), float(op["to"]), i / 24.0)
				found.append(
					Vector2(op["center"]) + Vector2.from_angle(angle) * float(op["radius"])
				)
		VerbMark.OP_DOT:
			var radius := float(op["radius"])
			for edge: Vector2 in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
				found.append(Vector2(op["center"]) + edge * radius)
	return found


func test_the_geometry_matches_the_p1_accepted_drawing() -> void:
	var proof: Node2D = auto_free(load("res://tools/marks_proof/marks_proof.gd").new())
	add_child(proof)
	var accepted: Dictionary = proof._marks
	for key: String in _every_key():
		assert_bool(accepted.has(key)).override_failure_message(key).is_true()
		var theirs: Array = accepted[key]
		var ours := MarkCatalog.strokes_for(key)
		assert_int(ours.size()).override_failure_message(key).is_equal(theirs.size())
		for i: int in ours.size():
			_assert_same_stroke(key, i, ours[i], theirs[i])


func _assert_same_stroke(key: String, index: int, ours: Dictionary, theirs: Dictionary) -> void:
	var where := "%s stroke %d" % [key, index]
	var expected: Array = []
	match ours["kind"]:
		ContractMarksChecks.KIND_LINE:
			assert_bool(theirs.has("l")).override_failure_message(where).is_true()
			for pair: Array in ours["points"]:
				expected.append_array(pair)
			_assert_numbers(where, expected, theirs["l"])
		ContractMarksChecks.KIND_ARC:
			assert_bool(theirs.has("a")).override_failure_message(where).is_true()
			expected = [ours["center"][0], ours["center"][1], ours["radius"]]
			expected.append_array([ours["from"], ours["to"]])
			_assert_numbers(where, expected, theirs["a"])
		ContractMarksChecks.KIND_DOT:
			assert_bool(theirs.has("d")).override_failure_message(where).is_true()
			expected = [ours["center"][0], ours["center"][1], ours["radius"]]
			_assert_numbers(where, expected, theirs["d"])


func _assert_numbers(where: String, expected: Array, actual: Array) -> void:
	assert_int(actual.size()).override_failure_message(where).is_equal(expected.size())
	for i: int in expected.size():
		assert_float(float(actual[i])).override_failure_message(where).is_equal_approx(
			float(expected[i]), TOLERANCE
		)


func test_the_control_defaults() -> void:
	var mark: VerbMark = auto_free(VerbMark.new())
	assert_object(mark.ink).is_equal(UITokens.INK)
	assert_int(mark.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
	assert_bool(mark.set_mark(ContractLoader.verbs()[0], 24)).is_true()
	assert_vector(mark.custom_minimum_size).is_equal(Vector2(24.0, 24.0))
	assert_str(mark.mark_key).is_equal(ContractLoader.verbs()[0])
	assert_int(mark.mark_px).is_equal(24)
	# The same arguments again ask for no new draw; a different key or size does.
	assert_bool(mark.set_mark(ContractLoader.verbs()[0], 24)).is_false()
	assert_bool(mark.set_mark(ContractLoader.verbs()[1], 24)).is_true()
	assert_bool(mark.set_mark(ContractLoader.verbs()[1], 32)).is_true()
	# An unknown key still has something to draw: the fallback.
	assert_bool(mark.set_mark("levitate", 16)).is_true()
	assert_str(mark.mark_key).is_equal("levitate")
	assert_array(MarkCatalog.strokes_for(mark.mark_key)).is_equal(MarkCatalog.fallback_strokes())


func test_a_disabled_parent_dims_the_mark() -> void:
	var button: Button = auto_free(Button.new())
	button.text = "word"
	var mark := VerbMark.new()
	mark.set_mark(ContractLoader.verbs()[0], 16)
	mark.dim_with_parent = true
	button.add_child(mark)
	add_child(button)
	assert_bool(mark.is_processing()).is_true()
	mark._process(0.0)
	assert_object(mark.ink).is_equal(UITokens.INK)
	button.disabled = true
	mark._process(0.0)
	assert_object(mark.ink).is_equal(UITokens.INK_DISABLED)
	button.disabled = false
	mark._process(0.0)
	assert_object(mark.ink).is_equal(UITokens.INK)


func test_a_mark_that_does_not_follow_its_parent_keeps_its_ink() -> void:
	var button: Button = auto_free(Button.new())
	var plain := VerbMark.new()
	button.add_child(plain)
	add_child(button)
	button.disabled = true
	plain._process(0.0)
	assert_bool(plain.is_processing()).is_false()
	assert_object(plain.ink).is_equal(UITokens.INK)
	# With no button above it there is nothing to follow, and nothing to fail on.
	var loose: VerbMark = auto_free(VerbMark.new())
	loose.dim_with_parent = true
	loose._process(0.0)
	assert_object(loose.ink).is_equal(UITokens.INK)
