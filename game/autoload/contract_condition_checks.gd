class_name ContractConditionChecks
extends RefCounted

## Typed condition leaves (RFC 0012 S3): a closed set of fields, the ops each
## one holds and the type of value it compares against, in two placements. A
## motif's `where` is evaluated over a recorded event's ctx, so it admits the
## eleven pre-resolution event fields plus the seven resolution fields, `red`,
## `social_break`, `infused_type` and `streak` (RFC 0015 S3), and `met_by`,
## `pressure` and `opening` (RFC 0020 S2); an
## effect's `when` is evaluated before the verb resolves, so it admits the
## eleven plus the three world fields. Split out of `ContractLoader` the way
## `ContractRotationChecks` was: the loader owns the all/any/not tree and
## dispatches each leaf here with its placement; this owns what a leaf is.
##
## The per-field rule table is defined here, once, and a test pins its derived
## field sets to common.json's three `*_condition_field` enums. The value
## vocabularies (verbs, target kinds, damage types, break states, reactions, ops) are the
## loader's schema-loaded arrays, passed in rather than restated.

const PLACEMENT_WHERE := "where"
const PLACEMENT_WHEN := "when"
const ORDERING_OPS := ["lt", "le", "gt", "ge"]
const OP_IN := "in"

const KIND_NUMBER := "number"
const KIND_WILL_PCT := "will_pct"
const KIND_TARGET_KIND := "target_kind"
const KIND_LAST_VERBS := "last_verbs"
const KIND_SOCIAL_BREAK := "social_break"
const KIND_RED_ROLL := "red_roll"
const KIND_DAMAGE_TYPE := "damage_type"
const KIND_MET_BY := "met_by"
const KIND_TRUE := "true"
## EventCtx keys introduced by RFC 0015 S3. Keep validation tables and the
## event loader on the same wire identifiers.
const EVENT_CTX_INFUSED_TYPE_FIELD := "infused_type"
const EVENT_CTX_FALLBACK_FIELD := "fallback"
const EVENT_CTX_STREAK_FIELD := "streak"
## EventCtx keys introduced by RFC 0020 S2 (proposal D-CLASHFIELDS).
const EVENT_CTX_MET_BY_FIELD := "met_by"
const EVENT_CTX_PRESSURE_FIELD := "pressure"
const EVENT_CTX_OPENING_FIELD := "opening"
## The smallest non-zero threshold on `hp_pct` (D-PCT, RFC 0013 S3): a
## threshold is exactly 0 or at least this, with no upper bound. Restates
## common.json's `hp_pct_threshold` and the oracle's `PERCENT_THRESHOLD_MIN`.
const PERCENT_THRESHOLD_MIN := 1.0
## The rule table records whether a field holds an ordering op; every other
## field holds eq, ne and in. `percent_threshold`, when present, marks a field
## whose every compared number (each `in` item too) is a percent threshold.
const FIELD_RULES := {
	"hp_pct":
	{
		"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN],
		"kind": KIND_NUMBER,
		"ordered": true,
		"percent_threshold": true,
	},
	"mana_pct":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"exhaustion":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"distance":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"enemies_in_range":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"ms_since_last_verb":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"telegraph_tier":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"floor":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
	"target_kind":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_TARGET_KIND, "ordered": false},
	"last_verbs":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_LAST_VERBS, "ordered": false},
	"target_will_pct":
	{"placements": [PLACEMENT_WHERE, PLACEMENT_WHEN], "kind": KIND_WILL_PCT, "ordered": true},
	"red": {"placements": [PLACEMENT_WHERE], "kind": KIND_RED_ROLL, "ordered": false},
	"social_break": {"placements": [PLACEMENT_WHERE], "kind": KIND_SOCIAL_BREAK, "ordered": false},
	EVENT_CTX_INFUSED_TYPE_FIELD:
	{"placements": [PLACEMENT_WHERE], "kind": KIND_DAMAGE_TYPE, "ordered": false},
	EVENT_CTX_STREAK_FIELD: {"placements": [PLACEMENT_WHERE], "kind": KIND_NUMBER, "ordered": true},
	EVENT_CTX_MET_BY_FIELD:
	{"placements": [PLACEMENT_WHERE], "kind": KIND_MET_BY, "ordered": false},
	EVENT_CTX_PRESSURE_FIELD:
	{"placements": [PLACEMENT_WHERE], "kind": KIND_NUMBER, "ordered": true},
	EVENT_CTX_OPENING_FIELD: {"placements": [PLACEMENT_WHERE], "kind": KIND_TRUE, "ordered": false},
	"terrain": {"placements": [PLACEMENT_WHEN], "kind": KIND_DAMAGE_TYPE, "ordered": false},
	"last_damage_type":
	{"placements": [PLACEMENT_WHEN], "kind": KIND_DAMAGE_TYPE, "ordered": false},
	"opponents_in_reach": {"placements": [PLACEMENT_WHEN], "kind": KIND_NUMBER, "ordered": true},
}
const KIND_LABELS := {
	KIND_NUMBER: "a number",
	KIND_WILL_PCT: "a number from 0 to 100 or null",
	KIND_TARGET_KIND: "a target kind",
	KIND_LAST_VERBS: "three verbs or nulls",
	KIND_SOCIAL_BREAK: "a social break state or null",
	KIND_RED_ROLL: "a red roll or null",
	KIND_DAMAGE_TYPE: "a damage type",
	KIND_MET_BY: "a reaction or none",
	KIND_TRUE: "true",
}


static func _fields_for_placements(placements: Array) -> Array:
	var fields: Array = []
	for field: String in FIELD_RULES:
		if FIELD_RULES[field]["placements"] == placements:
			fields.append(field)
	return fields


static func event_fields() -> Array:
	return _fields_for_placements([PLACEMENT_WHERE, PLACEMENT_WHEN])


static func resolution_fields() -> Array:
	return _fields_for_placements([PLACEMENT_WHERE])


static func world_fields() -> Array:
	return _fields_for_placements([PLACEMENT_WHEN])


## Whether `field` reads the world rather than the event: the same predicate
## `world_fields` collects, asked of one field, so an evaluator can choose the
## mapping a leaf reads without walking the table each time.
static func is_world_field(field: String) -> bool:
	return world_fields().has(field)


static func kind_for_field(field: String) -> String:
	return FIELD_RULES[field]["kind"]


static func field_kinds() -> Dictionary:
	var kinds: Dictionary = {}
	for field: String in FIELD_RULES:
		kinds[field] = FIELD_RULES[field]["kind"]
	return kinds


## One `{field, op, value}` leaf. Checked in the oracle's order: the field is
## known, the op is one the field holds, the value is the field's type, a
## percent threshold is exactly 0 or at least 1 (D-PCT), and only then is the
## field's placement judged.
static func _validate_leaf(
	node: Dictionary,
	placement: String,
	where: String,
	errors: Array,
	condition_ops: Array,
	verbs: Array,
	target_kinds: Array,
	social_break_states: Array,
	damage_types: Array,
	met_by_values: Array
) -> void:
	var field: Variant = node["field"]
	if typeof(field) != TYPE_STRING or not FIELD_RULES.has(field):
		errors.append("%s.field: %s is not a legal condition field" % [where, str(field)])
		return
	var op: Variant = node["op"]
	if typeof(op) != TYPE_STRING or not op in condition_ops:
		errors.append("%s.op: %s is not a legal value" % [where, str(op)])
		return
	var rule: Dictionary = FIELD_RULES[field]
	var kind: String = rule["kind"]
	if op in ORDERING_OPS and not rule["ordered"]:
		errors.append("%s.op: %s is not legal for %s" % [where, op, field])
		return
	var vocabularies := {
		KIND_TARGET_KIND: target_kinds,
		KIND_LAST_VERBS: verbs,
		KIND_SOCIAL_BREAK: social_break_states,
		KIND_DAMAGE_TYPE: damage_types,
		KIND_MET_BY: met_by_values,
	}
	if not _value_holds(kind, op, node["value"], vocabularies):
		errors.append("%s.value: expected %s for %s" % [where, _label(kind, op), field])
		return
	if rule.get("percent_threshold", false) and not _percent_threshold_holds(op, node["value"]):
		errors.append(
			"%s.value: expected a percent, 0 or a number of at least 1, for %s" % [where, field]
		)
		return
	if placement == PLACEMENT_WHERE and not PLACEMENT_WHERE in rule["placements"]:
		errors.append("%s.field: %s reads the world and is legal under when only" % [where, field])
	elif placement == PLACEMENT_WHEN and not PLACEMENT_WHEN in rule["placements"]:
		errors.append(
			(
				"%s.field: %s is known only after the verb resolves and is legal under where only"
				% [where, field]
			)
		)


## `in` asks whether the whole actual value is one of a list of the field's
## values; an ordering op compares against a plain number, even on
## `target_will_pct`, whose eq, ne and in values are bounded or null.
static func _value_holds(
	kind: String, op: String, value: Variant, vocabularies: Dictionary
) -> bool:
	if op == OP_IN:
		if typeof(value) != TYPE_ARRAY:
			return false
		for item: Variant in value:
			if not _scalar_holds(kind, item, vocabularies):
				return false
		return true
	if op in ORDERING_OPS:
		return ContractChecks.is_number(value)
	return _scalar_holds(kind, value, vocabularies)


## Called once `_value_holds` has passed, so every compared value is a number.
static func _percent_threshold_holds(op: String, value: Variant) -> bool:
	var items: Array = value if op == OP_IN else [value]
	for item: Variant in items:
		if not (float(item) == 0.0 or float(item) >= PERCENT_THRESHOLD_MIN):
			return false
	return true


static func _scalar_holds(kind: String, value: Variant, vocabularies: Dictionary) -> bool:
	var is_null := typeof(value) == TYPE_NIL
	var holds := false
	match kind:
		KIND_NUMBER:
			holds = ContractChecks.is_number(value)
		KIND_WILL_PCT:
			holds = (
				is_null
				or (
					ContractChecks.is_number(value)
					and value >= 0.0
					and value <= ContractLoader.PCT_MAX
				)
			)
		KIND_TARGET_KIND, KIND_DAMAGE_TYPE, KIND_MET_BY:
			holds = _member(value, vocabularies[kind])
		KIND_SOCIAL_BREAK:
			holds = is_null or _member(value, vocabularies[kind])
		KIND_LAST_VERBS:
			holds = _is_verb_triple(value, vocabularies[kind])
		KIND_RED_ROLL:
			holds = is_null or _is_red_roll(value)
		KIND_TRUE:
			holds = typeof(value) == TYPE_BOOL and value
	return holds


static func _member(value: Variant, allowed: Array) -> bool:
	return typeof(value) == TYPE_STRING and value in allowed


static func _is_verb_triple(value: Variant, verbs: Array) -> bool:
	if typeof(value) != TYPE_ARRAY or value.size() != ContractLoader.LAST_VERBS_LEN:
		return false
	for entry: Variant in value:
		if typeof(entry) != TYPE_NIL and not _member(entry, verbs):
			return false
	return true


## The shape `event.json` gives `ctx.red`, which common.json's `red_roll`
## restates; the per-key checks run into a scratch list that only has to stay
## empty.
static func _is_red_roll(value: Variant) -> bool:
	var scratch: Array = []
	if not ContractChecks.shape(
		value, ["deficit_pct", "chance", "success"], ["backlash_id", "pool"], "red", scratch
	):
		return false
	ContractChecks.enum_value(value, "pool", ContractLoader.RED_POOLS, "red", scratch)
	ContractChecks.number(value, "deficit_pct", 0.0, ContractLoader.PCT_MAX, "red", scratch)
	ContractChecks.number(value, "chance", 0.0, 1.0, "red", scratch)
	ContractChecks.bool_value(value, "success", "red", scratch)
	ContractChecks.non_empty_string(value, "backlash_id", "red", scratch)
	return scratch.is_empty()


static func _label(kind: String, op: String) -> String:
	if op == OP_IN:
		return "an array whose items are each %s" % KIND_LABELS[kind]
	if op in ORDERING_OPS:
		return KIND_LABELS[KIND_NUMBER]
	return KIND_LABELS[kind]
