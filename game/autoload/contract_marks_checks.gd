class_name ContractMarksChecks
extends RefCounted

## The verb marks document (RFC 0018 S1, proposal D-MARKS, not yet in
## ARCHITECTURE.md): a mark for each verb, the two modifiers and a fallback, each
## a list of line, arc and dot strokes in a unit box. Split out of
## `ContractLoader` the way `ContractBacklashChecks` was: the loader owns what a
## document type is and dispatches to here; this owns what a mark looks like.
## Stateless: the verb list is loader state, so it arrives as an argument and
## the thirteen are never restated here.
##
## The numbers the validators bound are each in the unit box. That a circle's
## whole extent stays inside it is a cross-field rule the schema cannot state, so
## the oracle's model and this one leave it to a test over the shipped document.

## Each spelling is defined once and mirrors a `kind` const in marks.json; a
## suite pins the set to the schema.
const KIND_LINE := "line"
const KIND_ARC := "arc"
const KIND_DOT := "dot"
const STROKE_KINDS := [KIND_LINE, KIND_ARC, KIND_DOT]
const MODIFIER_KEYS := ["count", "condition"]
const COORD_MIN := 0.0
const COORD_MAX := 1.0
## Exclusive at zero: a radius of nothing draws nothing.
const RADIUS_MAX := 0.5
const ANGLE_MIN := -360.0
const ANGLE_MAX := 360.0
const MIN_LINE_POINTS := 2


static func _validate_marks(doc: Variant, where: String, errors: Array, known_verbs: Array) -> void:
	if not ContractChecks.shape(doc, ["verbs", "modifiers", "fallback"], [], where, errors):
		return
	if doc.has("verbs"):
		_validate_mark_set(doc["verbs"], "%s.verbs" % where, errors, known_verbs)
	if doc.has("modifiers"):
		_validate_mark_set(doc["modifiers"], "%s.modifiers" % where, errors, MODIFIER_KEYS)
	if doc.has("fallback"):
		_validate_mark(doc["fallback"], "%s.fallback" % where, errors)


## A set of marks whose keys are exactly `keys`: a missing or extra one is an error.
static func _validate_mark_set(set_doc: Variant, where: String, errors: Array, keys: Array) -> void:
	if not ContractChecks.shape(set_doc, keys, [], where, errors):
		return
	for key: String in keys:
		if set_doc.has(key):
			_validate_mark(set_doc[key], "%s.%s" % [where, key], errors)


static func _validate_mark(mark: Variant, where: String, errors: Array) -> void:
	if typeof(mark) != TYPE_ARRAY:
		errors.append("%s: expected an array of strokes" % where)
		return
	if mark.is_empty():
		errors.append("%s: expected at least one stroke" % where)
		return
	for index in mark.size():
		_validate_stroke(mark[index], "%s[%d]" % [where, index], errors)


static func _validate_stroke(stroke: Variant, where: String, errors: Array) -> void:
	if typeof(stroke) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	if not stroke.has("kind"):
		errors.append("%s: missing required key kind" % where)
		return
	ContractChecks.enum_value(stroke, "kind", STROKE_KINDS, where, errors)
	match stroke["kind"]:
		KIND_LINE:
			_validate_line(stroke, where, errors)
		KIND_ARC:
			_validate_arc(stroke, where, errors)
		KIND_DOT:
			_validate_dot(stroke, where, errors)


static func _validate_line(stroke: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(stroke, ["kind", "points"], [], where, errors):
		return
	if not stroke.has("points"):
		return
	var points: Variant = stroke["points"]
	if typeof(points) != TYPE_ARRAY:
		errors.append("%s.points: expected an array" % where)
		return
	if points.size() < MIN_LINE_POINTS:
		errors.append("%s.points: expected at least %d points" % [where, MIN_LINE_POINTS])
	for index in points.size():
		_validate_point(points[index], "%s.points[%d]" % [where, index], errors)


static func _validate_arc(stroke: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		stroke, ["kind", "center", "radius", "from", "to"], [], where, errors
	):
		return
	_validate_circle(stroke, where, errors)
	ContractChecks.number(stroke, "from", ANGLE_MIN, ANGLE_MAX, where, errors)
	ContractChecks.number(stroke, "to", ANGLE_MIN, ANGLE_MAX, where, errors)


static func _validate_dot(stroke: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(stroke, ["kind", "center", "radius"], [], where, errors):
		return
	_validate_circle(stroke, where, errors)


## The centre and radius an arc and a dot share. `ContractChecks.number` is
## inclusive at both ends, so the radius's exclusive floor is checked by hand.
static func _validate_circle(stroke: Dictionary, where: String, errors: Array) -> void:
	if stroke.has("center"):
		_validate_point(stroke["center"], "%s.center" % where, errors)
	if not stroke.has("radius"):
		return
	var radius: Variant = stroke["radius"]
	if not ContractChecks.is_number(radius):
		errors.append("%s.radius: expected a number" % where)
	elif radius <= 0.0 or radius > RADIUS_MAX:
		errors.append("%s.radius: expected above 0 and at most %s" % [where, str(RADIUS_MAX)])


static func _validate_point(point: Variant, where: String, errors: Array) -> void:
	if typeof(point) != TYPE_ARRAY or point.size() != 2:
		errors.append("%s: expected [x, y]" % where)
		return
	for axis in 2:
		var value: Variant = point[axis]
		var at := "%s[%d]" % [where, axis]
		if not ContractChecks.is_number(value):
			errors.append("%s: expected a number" % at)
		elif value < COORD_MIN or value > COORD_MAX:
			errors.append("%s: outside [%s, %s]" % [at, str(COORD_MIN), str(COORD_MAX)])
