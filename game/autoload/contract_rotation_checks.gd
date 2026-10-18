class_name ContractRotationChecks
extends RefCounted

## The rotation grammar (RFC 0010): the only vocabulary a turn of the
## wheel may use to grow the stair. A reply is `{"moves": [...]}`, each move an
## enumerated `op` with clamped parameters. Split out of `ContractLoader` the way
## `ContractBacklashChecks` was — the loader owns what a document type is and
## dispatches to here; this owns what a rotation looks like. The game never
## ships rotation.json (sync-game-contract.sh copies only what it reads at
## runtime), so the ops and the clamp are defined here, once, and a test pins
## them to the schema from the repo.

const OP_ROSTER_MIX := "roster_mix"
const OP_ADD_STANDING := "add_standing"
const OP_LEAN := "lean"
const ROTATION_OPS := [OP_ROSTER_MIX, OP_ADD_STANDING, OP_LEAN]
## `roster_mix.shift` is clamped to the inclusive range -0.25 to +0.25.
const MAX_SHIFT := 0.25
## A lean's clamps (RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md):
## tuning, strict subsets of the floor's 1..100 ambient intensity and 0..100
## resilience, both inclusive. A test pins them to rotation.json.
const LEAN_INTENSITY_MIN := 1
const LEAN_INTENSITY_MAX := 40
const LEAN_RESILIENCE_MIN := 0
const LEAN_RESILIENCE_MAX := 70
const LEAN_INTENSITY_OUTSIDE_CLAMP := "lean_intensity_outside_clamp (1..40)"
const LEAN_RESILIENCE_OUTSIDE_CLAMP := "lean_resilience_outside_clamp (0..70)"
const LEAN_NEEDS_A_HALF := "a lean needs ambient or resilience"


static func _validate_rotation(
	doc: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	if not ContractChecks.shape(doc, ["moves"], [], where, errors):
		return
	if not doc.has("moves"):
		return
	var moves: Variant = doc["moves"]
	if typeof(moves) != TYPE_ARRAY:
		errors.append("%s.moves: expected an array" % where)
		return
	for index in moves.size():
		_validate_move(moves[index], "%s.moves[%d]" % [where, index], errors, damage_types)


static func _validate_move(
	move: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	if typeof(move) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	if not move.has("op"):
		errors.append("%s: missing required key op" % where)
		return
	ContractChecks.enum_value(move, "op", ROTATION_OPS, where, errors)
	match move["op"]:
		OP_ROSTER_MIX:
			_validate_roster_mix(move, where, errors)
		OP_ADD_STANDING:
			_validate_add_standing(move, where, errors)
		OP_LEAN:
			_validate_lean(move, where, errors, damage_types)


## Positive shifts the floor's roster toward hostile; negative toward standing.
## `number` refuses a string or a boolean `shift`, as the schema does.
static func _validate_roster_mix(move: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(move, ["op", "floor", "shift"], [], where, errors):
		return
	ContractChecks.integer(move, "floor", 0.0, where, errors)
	ContractChecks.number(move, "shift", -MAX_SHIFT, MAX_SHIFT, where, errors)


## `lineage` is bounded the way a persona's own name is; whether it names anyone
## in the record is checked against the record, not here.
static func _validate_add_standing(move: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(move, ["op", "floor", "lineage"], [], where, errors):
		return
	ContractChecks.integer(move, "floor", 0.0, where, errors)
	ContractChecks.non_empty_string(move, "lineage", where, errors)
	ContractChecks.bounded_string(
		move, "lineage", ContractLoader.PERSONA_NAME_MAX_LEN, where, errors
	)


## Set a later floor's standing ambient and its resilience (RFC 0012 proposal
## D-LEAN, not yet in ARCHITECTURE.md). At least one half is present and
## neither is null: a null `ambient` is not an object, a null `resilience` not
## an integer. The ambient type is any of the vocabulary's, reserved ones
## included, as the schema's is; which of them a reply may carry is the
## oracle's validator's. That the floor was shaped is checked against the record.
static func _validate_lean(
	move: Dictionary, where: String, errors: Array, damage_types: Array
) -> void:
	if not ContractChecks.shape(move, ["op", "floor"], ["ambient", "resilience"], where, errors):
		return
	ContractChecks.integer(move, "floor", 0.0, where, errors)
	if not move.has("ambient") and not move.has("resilience"):
		errors.append("%s: %s" % [where, LEAN_NEEDS_A_HALF])
	if move.has("ambient"):
		_validate_lean_ambient(move["ambient"], "%s.ambient" % where, errors, damage_types)
	ContractFloorChecks.bounded_integer(
		move,
		"resilience",
		[LEAN_RESILIENCE_MIN, LEAN_RESILIENCE_MAX],
		LEAN_RESILIENCE_OUTSIDE_CLAMP,
		where,
		errors
	)


## Both keys together, as a floor's ambient, with the intensity narrowed to the lean's clamp.
static func _validate_lean_ambient(
	value: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	if not ContractChecks.shape(value, ContractFloorChecks.AMBIENT_KEYS, [], where, errors):
		return
	ContractChecks.enum_value(value, "damage_type", damage_types, where, errors)
	ContractFloorChecks.bounded_integer(
		value,
		"intensity",
		[LEAN_INTENSITY_MIN, LEAN_INTENSITY_MAX],
		LEAN_INTENSITY_OUTSIDE_CLAMP,
		where,
		errors
	)
