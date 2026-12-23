extends Node

## The closed vocabularies `contract/schema/common.json` defines, and their
## accessors: the verbs, target paths, outcomes and every other enum a contract
## document is checked against, read out of the schema rather than mirrored in
## a constant. One reason to change: common.json's set of vocabularies.
##
## Split out of `ContractLoader` because contract_loader.gd sat at gdlint's
## `max-public-methods` ceiling and near its `max-file-lines` one. Every caller
## still reaches these through `ContractLoader`, which extends this script by
## path, the way `Actor` extends `GuardedBody`; the split changes no behaviour.
## There is no `class_name`: nothing names this script but the loader.

var _verbs: Array = []
var _target_paths: Array = []
var _outcomes: Array = []
var _target_kinds: Array = []
var _decay_classes: Array = []
var _motif_kinds: Array = []
var _effect_ops: Array = []
var _condition_ops: Array = []
var _effect_forms: Array = []
var _backlash_ops: Array = []
var _duration_strings: Array = []
var _room_kinds: Array = []
var _floor_event_kinds: Array = []
var _actor_kinds: Array = []
var _rumor_abouts: Array = []
var _social_break_states: Array = []
var _downed_options: Array = []
var _paid_with: Array = []
var _damage_types: Array = []
var _opposition: Dictionary = {}
var _rider: Dictionary = {}
var _met_by_values: Array = []
var _clash: Dictionary = {}


func verbs() -> Array:
	_ensure_loaded()
	return _verbs


func target_paths() -> Array:
	_ensure_loaded()
	return _target_paths


func outcomes() -> Array:
	_ensure_loaded()
	return _outcomes


func target_kinds() -> Array:
	_ensure_loaded()
	return _target_kinds


func decay_classes() -> Array:
	_ensure_loaded()
	return _decay_classes


func motif_kinds() -> Array:
	_ensure_loaded()
	return _motif_kinds


func effect_ops() -> Array:
	_ensure_loaded()
	return _effect_ops


func condition_ops() -> Array:
	_ensure_loaded()
	return _condition_ops


func effect_forms() -> Array:
	_ensure_loaded()
	return _effect_forms


func backlash_ops() -> Array:
	_ensure_loaded()
	return _backlash_ops


func duration_strings() -> Array:
	_ensure_loaded()
	return _duration_strings


func room_kinds() -> Array:
	_ensure_loaded()
	return _room_kinds


func floor_event_kinds() -> Array:
	_ensure_loaded()
	return _floor_event_kinds


func actor_kinds() -> Array:
	_ensure_loaded()
	return _actor_kinds


func rumor_abouts() -> Array:
	_ensure_loaded()
	return _rumor_abouts


func downed_options() -> Array:
	_ensure_loaded()
	return _downed_options


func paid_with_values() -> Array:
	_ensure_loaded()
	return _paid_with


func damage_types() -> Array:
	_ensure_loaded()
	return _damage_types


## The opposition table (RFC 0013 proposal D-OPPOSE, not yet in ARCHITECTURE.md):
## governing attribute to opposing attribute, common.json's `$defs/opposition`
## `const`, read rather than restated. The strike (B1) reads it.
func opposition() -> Dictionary:
	_ensure_loaded()
	return _opposition


## The rider table (RFC 0014 proposal D-RIDERTABLE, not yet in ARCHITECTURE.md):
## damage type to the kind of rider a landed blow of that type attaches,
## common.json's `$defs/rider` `const`, read rather than restated. A type with no
## row (`dark`, `light`, a future type) is a silent lookup: `get` answers null, it
## never errors. `BlowRider` (B1) reads it.
func rider_table() -> Dictionary:
	_ensure_loaded()
	return _rider


## Every accessor calls this before it answers. `ContractLoader` overrides it to
## read common.json; on its own this script has no contract root to read from,
## so it says so rather than answering every accessor with an empty vocabulary.
##
## Lazy rather than _ready()-only: a `-s` headless script becomes the main loop
## and runs _initialize() before the autoload's _ready() is ever processed, so
## the matrix dump would otherwise see an empty vocabulary and reject everything.
func _ensure_loaded() -> void:
	push_error("contract_schema_enums.gd is not instantiated on its own; use ContractLoader")


func _load_vocabulary(schema: Dictionary) -> void:
	_verbs = _schema_enum(schema, "verb")
	_target_paths = _schema_enum(schema, "target_path")
	_outcomes = _schema_enum(schema, "outcome")
	_target_kinds = _schema_enum(schema, "target_kind")
	_decay_classes = _schema_enum(schema, "decay_class")
	_motif_kinds = _schema_enum(schema, "motif_kind")
	_effect_ops = _schema_enum(schema, "effect_op")
	_condition_ops = _schema_enum(schema, "condition_op")
	_effect_forms = _schema_enum(schema, "effect_form")
	_backlash_ops = _schema_enum(schema, "backlash_op")
	_room_kinds = _schema_enum(schema, "room_kind")
	_actor_kinds = _schema_enum(schema, "actor_kind")
	_rumor_abouts = _schema_enum(schema, "rumor_about")
	_social_break_states = _schema_enum(schema, "social_break_state")
	_downed_options = _schema_enum(schema, "downed_option")
	_paid_with = _schema_enum(schema, "paid_with")
	_damage_types = _schema_enum(schema, ContractVocabulary.DAMAGE_TYPE_FIELD)
	_duration_strings = _schema_oneof_enum(schema, "duration", 0)
	_floor_event_kinds = _schema_enum(schema, "floor_event_kind")
	_opposition = _schema_const_dict(schema, "opposition")
	_rider = _schema_const_dict(schema, "rider")
	_met_by_values = _schema_enum(schema, "met_by")
	_clash = _schema_const_dict(schema, "clash")


func _schema_enum(schema: Dictionary, defs_key: String) -> Array:
	var defs: Variant = schema["$defs"]
	if typeof(defs) != TYPE_DICTIONARY or not defs.has(defs_key):
		push_error("contract: common.json has no $defs.%s" % defs_key)
		return []
	var entry: Variant = defs[defs_key]
	if typeof(entry) != TYPE_DICTIONARY or not entry.has("enum"):
		push_error("contract: $defs.%s has no enum" % defs_key)
		return []
	return entry["enum"]


func _schema_const_dict(schema: Dictionary, defs_key: String) -> Dictionary:
	var defs: Variant = schema["$defs"]
	if typeof(defs) != TYPE_DICTIONARY or not defs.has(defs_key):
		push_error("contract: common.json has no $defs.%s" % defs_key)
		return {}
	var entry: Variant = defs[defs_key]
	if (
		typeof(entry) != TYPE_DICTIONARY
		or not entry.has("const")
		or typeof(entry["const"]) != TYPE_DICTIONARY
	):
		push_error("contract: $defs.%s has no object const" % defs_key)
		return {}
	return entry["const"]


func _schema_oneof_enum(schema: Dictionary, defs_key: String, branch_index: int) -> Array:
	var defs: Variant = schema["$defs"]
	if typeof(defs) != TYPE_DICTIONARY or not defs.has(defs_key):
		push_error("contract: common.json has no $defs.%s" % defs_key)
		return []
	var entry: Variant = defs[defs_key]
	if typeof(entry) != TYPE_DICTIONARY or not entry.has("oneOf"):
		push_error("contract: $defs.%s has no oneOf" % defs_key)
		return []
	var branches: Array = entry["oneOf"]
	if branch_index >= branches.size() or typeof(branches[branch_index]) != TYPE_DICTIONARY:
		push_error("contract: $defs.%s.oneOf has no branch %d" % [defs_key, branch_index])
		return []
	var branch: Dictionary = branches[branch_index]
	if not branch.has("enum"):
		push_error("contract: $defs.%s.oneOf[%d] has no enum" % [defs_key, branch_index])
		return []
	return branch["enum"]
