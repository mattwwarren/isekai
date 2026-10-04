class_name ContractBacklashChecks
extends RefCounted

## The backlash grammar's three shapes: panel_shuffle, verb_substitute,
## aim_drift (D-BACKLASH). Split out of `ContractLoader` the way
## `ContractLinkChecks` was (#177) — the loader owns what a document type
## is and dispatches to here; this owns what a backlash looks like.
## Stateless: the op enum and verb list are loader state, so they arrive
## as arguments rather than being reached back for.

## The backlash-op vocabulary mirrors `backlash_op` in common.json. Each spelling
## is defined exactly once here (#327) and every dispatch site elsewhere in the
## game references the constant identifier, the way `ContractLinkChecks.TYPE_*`
## does for the link envelope.
const OP_PANEL_SHUFFLE := "panel_shuffle"
const OP_VERB_SUBSTITUTE := "verb_substitute"
const OP_AIM_DRIFT := "aim_drift"
const BACKLASH_OPS := [OP_PANEL_SHUFFLE, OP_VERB_SUBSTITUTE, OP_AIM_DRIFT]
const MAX_BACKLASH_DURATION_TURNS := 5


static func _validate_backlash(
	doc: Variant, where: String, errors: Array, known_ops: Array, known_verbs: Array
) -> void:
	if typeof(doc) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	if not doc.has("op"):
		errors.append("%s: missing required key op" % where)
		return
	ContractChecks.enum_value(doc, "op", known_ops, where, errors)
	match doc["op"]:
		OP_PANEL_SHUFFLE:
			_validate_panel_shuffle_backlash(doc, where, errors)
		OP_VERB_SUBSTITUTE:
			_validate_verb_substitute_backlash(doc, where, errors, known_verbs)
		OP_AIM_DRIFT:
			_validate_aim_drift_backlash(doc, where, errors)


static func _validate_panel_shuffle_backlash(doc: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(doc, ["id", "op", "duration_turns"], [], where, errors):
		return
	ContractChecks.non_empty_string(doc, "id", where, errors)
	_validate_backlash_duration(doc, where, errors)


static func _validate_verb_substitute_backlash(
	doc: Dictionary, where: String, errors: Array, known_verbs: Array
) -> void:
	if not ContractChecks.shape(
		doc, ["id", "op", "from", "to", "duration_turns"], [], where, errors
	):
		return
	ContractChecks.non_empty_string(doc, "id", where, errors)
	ContractChecks.enum_value(doc, "from", known_verbs, where, errors)
	ContractChecks.enum_value(doc, "to", known_verbs, where, errors)
	_validate_backlash_duration(doc, where, errors)


static func _validate_aim_drift_backlash(doc: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		doc, ["id", "op", "magnitude", "duration_turns"], [], where, errors
	):
		return
	ContractChecks.non_empty_string(doc, "id", where, errors)
	if (
		doc.has("magnitude")
		and (not ContractChecks.is_number(doc["magnitude"]) or doc["magnitude"] <= 0.0)
	):
		errors.append("%s.magnitude: expected a positive number" % where)
	_validate_backlash_duration(doc, where, errors)


## `ContractChecks.integer` takes a floor and no ceiling, so the bound that
## makes a backlash *bounded* is checked here by hand.
static func _validate_backlash_duration(doc: Dictionary, where: String, errors: Array) -> void:
	ContractChecks.integer(doc, "duration_turns", 1.0, where, errors)
	if (
		doc.has("duration_turns")
		and ContractChecks.is_integer(doc["duration_turns"])
		and doc["duration_turns"] > MAX_BACKLASH_DURATION_TURNS
	):
		errors.append("%s.duration_turns: exceeds %d" % [where, MAX_BACKLASH_DURATION_TURNS])
