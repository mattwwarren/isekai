extends Node

## Validates the five contract documents against the same golden fixtures the
## oracle validates (RFC 0001, Epic I).
##
## Every shared vocabulary is read out of contract/schema/common.json at
## startup rather than mirrored in a constant here: a hand-copied list would
## be a second source of truth, and the CI matrix diff would not notice it
## drifting until some fixture happened to cross the gap.

## Not in common.json's $defs — local to the convert-effect shape, not part
## of the shared cross-side vocabulary, so there is nothing to load here.
const CONVERT_POOLS := ["hp", "will"]
## The `ctx` key holding the preceding-verb triple, as `event.json` names it.
const LAST_VERBS_FIELD := "last_verbs"
const LAST_VERBS_LEN := 3
const PCT_MAX := 100.0
const NAME_MAX_LEN := 40
const FLAVOR_MAX_LEN := 280
const PERSONA_NAME_MAX_LEN := 40
const PERSONA_TEXT_MAX_LEN := 400
## Where a persona's text came from (RFC 0010). Floor-only, like
## `CONVERT_POOLS`, so it is not in common.json and there is nothing to load.
const PERSONA_SOURCES := ["recorded", "model"]
const RUMOR_TEXT_MAX_LEN := 280
const EDGE_LEN := 2
## Restated by value, the same way `contract/decay.py` restates it rather than
## importing the domain tunable: a wire shape that reads a balance constant makes
## retuning the balance a breaking protocol change.
const DECAY_DEBT_CAP := 60.0
const CONTRACT_ROOT_SETTING := "isekai/contract_root"
const BUNDLED_CONTRACT_DIR := "res://contract"
const FLOOR_RESPAWN_AFTER_TICKS := "respawn_after_ticks"

var _loaded := false
var _contract_dir := ""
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


func _ready() -> void:
	_ensure_loaded()


func contract_dir() -> String:
	_ensure_loaded()
	return _contract_dir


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


## Lazy rather than _ready()-only: a `-s` headless script becomes the main loop
## and runs _initialize() before the autoload's _ready() is ever processed, so
## the matrix dump would otherwise see an empty vocabulary and reject everything.
func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	_contract_dir = _resolve_contract_dir()
	var schema_path := "%s/schema/common.json" % _contract_dir
	var schema: Variant = read_json(schema_path)
	if typeof(schema) != TYPE_DICTIONARY or not schema.has("$defs"):
		push_error("contract: cannot read the shared vocabulary at %s" % schema_path)
		return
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


func _resolve_contract_dir() -> String:
	var configured_root := String(ProjectSettings.get_setting(CONTRACT_ROOT_SETTING, ""))
	if not configured_root.is_empty():
		return ProjectSettings.globalize_path(configured_root)
	# globalize_path("res://") returns a trailing-slash path, so the first
	# get_base_dir() only strips that slash; the second climbs from the game/
	# project dir up to the repo root where contract/ lives.
	var fallback := (
		"%s/contract" % ProjectSettings.globalize_path("res://").get_base_dir().get_base_dir()
	)
	if not FileAccess.file_exists("%s/schema/common.json" % fallback):
		# Desktop and Android exports cannot reach the repository sibling. The
		# small runtime payload under res://contract is kept byte-for-byte in
		# sync with the canonical root contract by CI before it is packaged.
		return BUNDLED_CONTRACT_DIR
	var message := ContractSiblingFallback.message(CONTRACT_ROOT_SETTING, fallback)
	if ContractSiblingFallback.warns(OS.has_feature("editor"), OS.has_feature("template")):
		push_warning(message)
	else:
		print_verbose(message)
	return fallback


## Returns an empty array when the document is legal, one message per violation
## otherwise.
func validate(doc_type: String, doc: Variant) -> Array:
	_ensure_loaded()
	var errors: Array = []
	var clean: Variant = _strip_underscore_keys(doc)
	match doc_type:
		"event":
			_validate_event(clean, "event", errors)
		"motif":
			_validate_motif(clean, "motif", errors)
		"effect":
			_validate_effect(clean, "effect", errors)
		"skill":
			_validate_skill(clean, "skill", errors)
		"floor":
			_validate_floor(clean, "floor", errors)
		"decay_debt":
			_validate_decay_debt(clean, "decay_debt", errors)
		"decay_distribution":
			_validate_decay_distribution(clean, "decay_distribution", errors)
		"link_message":
			ContractLinkChecks._validate_link_message(
				clean,
				"link_message",
				errors,
				_verbs,
				_backlash_ops,
				_downed_options,
				_outcomes,
				_paid_with,
				Callable(self, "_validate_event"),
				Callable(self, "_validate_skill")
			)
		"rumor":
			_validate_rumor_doc(clean, "rumor", errors)
		"backlash":
			ContractBacklashChecks._validate_backlash(
				clean, "backlash", errors, _backlash_ops, _verbs
			)
		"rotation":
			ContractRotationChecks._validate_rotation(clean, "rotation", errors)
		ContractLinkChecks.TYPE_DEATH:
			ContractLinkChecks._validate_link_death(clean, ContractLinkChecks.TYPE_DEATH, errors)
		ContractLinkChecks.TYPE_DOWNED:
			ContractLinkChecks._validate_link_downed(clean, ContractLinkChecks.TYPE_DOWNED, errors)
		ContractLinkChecks.TYPE_PANEL_RESOLVED:
			ContractLinkChecks._validate_link_panel_resolved(
				clean,
				ContractLinkChecks.TYPE_PANEL_RESOLVED,
				errors,
				_downed_options,
				_outcomes,
				_paid_with
			)
		ContractLinkChecks.TYPE_MEDITATE:
			ContractLinkChecks._validate_link_meditate(
				clean, ContractLinkChecks.TYPE_MEDITATE, errors
			)
		ContractLinkChecks.TYPE_REFRESH:
			ContractLinkChecks._validate_link_refresh(
				clean, ContractLinkChecks.TYPE_REFRESH, errors, _verbs, _backlash_ops
			)
		ContractLinkChecks.TYPE_RETURNED:
			ContractLinkChecks._validate_link_returned(
				clean, ContractLinkChecks.TYPE_RETURNED, errors
			)
		ContractLinkChecks.TYPE_RUN_ENDED:
			ContractLinkChecks._validate_link_run_ended(
				clean, ContractLinkChecks.TYPE_RUN_ENDED, errors
			)
		_:
			errors.append("unknown document type: %s" % doc_type)
	return errors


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


## Shared open-file/null-check/parse sequence for any JSON document under
## `contract/`. Public so callers like `MotifCatalog` read contract JSON the
## same way this loader does, rather than reimplementing it.
func read_json(path: String) -> Variant:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	return JSON.parse_string(file.get_as_text())


func _strip_underscore_keys(value: Variant) -> Variant:
	if typeof(value) == TYPE_DICTIONARY:
		var out := {}
		for key in value.keys():
			if not str(key).begins_with("_"):
				out[key] = _strip_underscore_keys(value[key])
		return out
	if typeof(value) == TYPE_ARRAY:
		var items: Array = []
		for item in value:
			items.append(_strip_underscore_keys(item))
		return items
	return value


func _validate_event(doc: Variant, where: String, errors: Array) -> void:
	var required := [
		ContractVocabulary.EVENT_ID_FIELD,
		ContractVocabulary.EVENT_TICKS_FIELD,
		ContractVocabulary.EVENT_ACTOR_FIELD,
		ContractVocabulary.EVENT_VERB_FIELD,
		ContractVocabulary.EVENT_OUTCOME_FIELD,
		ContractVocabulary.EVENT_TARGET_FIELD,
		ContractVocabulary.EVENT_OBSERVERS_FIELD,
		ContractVocabulary.EVENT_CTX_FIELD,
	]
	# `skills_fired`, `actor_turn` and `damage_type` are optional rather than
	# required so every Event written before #75, #431 and RFC 0012 S1 stays
	# valid — the same reason `ctx.social_break` is. A missing actor turn is
	# unknown history, not turn 0; a missing damage type is an untyped strike.
	if not (
		ContractChecks
		. shape(
			doc,
			required,
			[
				ContractVocabulary.EVENT_SKILLS_FIRED_FIELD,
				ContractVocabulary.EVENT_ACTOR_TURN_FIELD,
				ContractVocabulary.DAMAGE_TYPE_FIELD
			],
			where,
			errors,
		)
	):
		return
	ContractChecks.non_empty_string(doc, ContractVocabulary.EVENT_ID_FIELD, where, errors)
	ContractChecks.integer(doc, ContractVocabulary.EVENT_TICKS_FIELD, 0.0, where, errors)
	if doc.has(ContractVocabulary.EVENT_ACTOR_TURN_FIELD):
		ContractChecks.integer(doc, ContractVocabulary.EVENT_ACTOR_TURN_FIELD, 0.0, where, errors)
	ContractChecks.non_empty_string(doc, ContractVocabulary.EVENT_ACTOR_FIELD, where, errors)
	ContractChecks.enum_value(doc, ContractVocabulary.EVENT_VERB_FIELD, _verbs, where, errors)
	ContractChecks.enum_value(doc, ContractVocabulary.EVENT_OUTCOME_FIELD, _outcomes, where, errors)
	if (
		doc.has(ContractVocabulary.EVENT_TARGET_FIELD)
		and doc[ContractVocabulary.EVENT_TARGET_FIELD] != null
	):
		ContractChecks.non_empty_string(doc, ContractVocabulary.EVENT_TARGET_FIELD, where, errors)
	ContractChecks.string_array(doc, ContractVocabulary.EVENT_OBSERVERS_FIELD, where, errors)
	if doc.has(ContractVocabulary.EVENT_SKILLS_FIRED_FIELD):
		ContractChecks.string_array(doc, ContractVocabulary.EVENT_SKILLS_FIRED_FIELD, where, errors)
	ContractChecks.enum_value(
		doc, ContractVocabulary.DAMAGE_TYPE_FIELD, _damage_types, where, errors
	)
	_validate_event_ctx(doc[ContractVocabulary.EVENT_CTX_FIELD], "%s.ctx" % where, errors)


func _validate_event_ctx(ctx: Variant, where: String, errors: Array) -> void:
	var required := [
		"hp_pct",
		"mana_pct",
		"exhaustion",
		"target_kind",
		"target_will_pct",
		"distance",
		"enemies_in_range",
		"ms_since_last_verb",
		LAST_VERBS_FIELD,
		"telegraph_tier",
		"floor",
	]
	if not ContractChecks.shape(ctx, required, ["social_break", "red"], where, errors):
		return
	# Optional and nullable: only the event that actually broke a will carries
	# one, and every event written before C4 carries none at all.
	if ctx.has("social_break") and ctx["social_break"] != null:
		ContractChecks.enum_value(ctx, "social_break", _social_break_states, where, errors)
	# Mana alone floors at -PCT_MAX rather than 0: spending into the red (D-RED)
	# leaves the pool below empty, and the size of that hole prices the roll.
	ContractChecks.number(ctx, "mana_pct", -PCT_MAX, PCT_MAX, where, errors)
	ContractChecks.number(ctx, "exhaustion", 0.0, PCT_MAX, where, errors)
	_validate_red(ctx, where, errors)
	ContractChecks.number(ctx, "hp_pct", 0.0, PCT_MAX, where, errors)
	ContractChecks.enum_value(ctx, "target_kind", _target_kinds, where, errors)
	if ctx.has("target_will_pct") and ctx["target_will_pct"] != null:
		ContractChecks.number(ctx, "target_will_pct", 0.0, PCT_MAX, where, errors)
	ContractChecks.number(ctx, "distance", 0.0, INF, where, errors)
	ContractChecks.integer(ctx, "enemies_in_range", 0.0, where, errors)
	ContractChecks.integer(ctx, "ms_since_last_verb", 0.0, where, errors)
	ContractChecks.integer(ctx, "telegraph_tier", 0.0, where, errors)
	ContractChecks.integer(ctx, "floor", 0.0, where, errors)
	_validate_last_verbs(ctx, where, errors)


## The roll a spend into the red bought (D-RED), absent whenever the pool covered
## the cost. `backlash_id` names the surge a successful roll backfired into, so it
## rides alongside `success` being true rather than standing in for it.
func _validate_red(ctx: Dictionary, where: String, errors: Array) -> void:
	if not ctx.has("red"):
		return
	var red: Variant = ctx["red"]
	var red_where := "%s.red" % where
	if not ContractChecks.shape(
		red, ["deficit_pct", "chance", "success"], ["backlash_id"], red_where, errors
	):
		return
	ContractChecks.number(red, "deficit_pct", 0.0, PCT_MAX, red_where, errors)
	ContractChecks.number(red, "chance", 0.0, 1.0, red_where, errors)
	ContractChecks.bool_value(red, "success", red_where, errors)
	if red.has("backlash_id"):
		ContractChecks.non_empty_string(red, "backlash_id", red_where, errors)


func _validate_last_verbs(ctx: Dictionary, where: String, errors: Array) -> void:
	if not ctx.has(LAST_VERBS_FIELD):
		return
	var last_verbs: Variant = ctx[LAST_VERBS_FIELD]
	if typeof(last_verbs) != TYPE_ARRAY:
		errors.append("%s.%s: expected an array" % [where, LAST_VERBS_FIELD])
		return
	if last_verbs.size() != LAST_VERBS_LEN:
		errors.append("%s.%s: expected %d entries" % [where, LAST_VERBS_FIELD, LAST_VERBS_LEN])
		return
	for entry in last_verbs:
		if entry != null and not entry in _verbs:
			errors.append("%s.%s: %s is not a verb" % [where, LAST_VERBS_FIELD, str(entry)])


## A motif carries no window of its own (#442): `MotifMatcher.window_turns`
## derives it from the pattern, and `shape` rejects a stored `window_ticks` as an
## unexpected key rather than ignoring it.
func _validate_motif(doc: Variant, where: String, errors: Array) -> void:
	var required := ["id", "kind", "threshold", "decay_half_life_s", "pattern"]
	if not ContractChecks.shape(doc, required, [], where, errors):
		return
	ContractChecks.non_empty_string(doc, "id", where, errors)
	ContractChecks.enum_value(doc, "kind", _motif_kinds, where, errors)
	ContractChecks.number(doc, "threshold", -INF, INF, where, errors)
	ContractChecks.number(doc, "decay_half_life_s", 0.0, INF, where, errors)
	if not doc.has("pattern") or not doc.has("kind"):
		return
	var pattern: Variant = doc["pattern"]
	var pattern_where := "%s.pattern" % where
	match doc["kind"]:
		"sequence":
			_validate_step_pattern(pattern, pattern_where, ["outcome"], false, errors)
		"social":
			_validate_step_pattern(pattern, pattern_where, [], true, errors)
		"context":
			_validate_context_pattern(pattern, pattern_where, errors)
		"frequency":
			_validate_frequency_pattern(pattern, pattern_where, errors)


func _validate_step_pattern(
	pattern: Variant, where: String, step_optional: Array, same_target: bool, errors: Array
) -> void:
	var required := ["steps", "max_gap_turns"]
	if same_target:
		required.append("same_target")
	if not ContractChecks.shape(pattern, required, [], where, errors):
		return
	ContractChecks.integer(pattern, "max_gap_turns", 0.0, where, errors)
	if same_target and pattern.has("same_target"):
		if typeof(pattern["same_target"]) != TYPE_BOOL:
			errors.append("%s.same_target: expected a boolean" % where)
	if not pattern.has("steps"):
		return
	var steps: Variant = pattern["steps"]
	if typeof(steps) != TYPE_ARRAY or steps.is_empty():
		errors.append("%s.steps: expected a non-empty array" % where)
		return
	for index in steps.size():
		var step_where := "%s.steps[%d]" % [where, index]
		if not ContractChecks.shape(steps[index], ["verb"], step_optional, step_where, errors):
			continue
		ContractChecks.enum_value(steps[index], "verb", _verbs, step_where, errors)
		ContractChecks.enum_value(steps[index], "outcome", _outcomes, step_where, errors)


func _validate_context_pattern(pattern: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(pattern, ["verb", "where"], ["outcome"], where, errors):
		return
	ContractChecks.enum_value(pattern, "verb", _verbs, where, errors)
	ContractChecks.enum_value(pattern, "outcome", _outcomes, where, errors)
	if pattern.has("where"):
		_validate_condition(pattern["where"], "%s.where" % where, errors)


func _validate_frequency_pattern(pattern: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(pattern, ["verb", "count", "span_turns"], [], where, errors):
		return
	ContractChecks.enum_value(pattern, "verb", _verbs, where, errors)
	ContractChecks.integer(pattern, "count", 1.0, where, errors)
	ContractChecks.integer(pattern, "span_turns", 0.0, where, errors)


func _validate_optional_condition(
	doc: Dictionary, key: String, where: String, errors: Array
) -> void:
	if doc.has(key) and doc[key] != null:
		_validate_condition(doc[key], "%s.%s" % [where, key], errors)


func _validate_condition(node: Variant, where: String, errors: Array) -> void:
	if typeof(node) != TYPE_DICTIONARY:
		errors.append("%s: expected a condition object" % where)
		return
	var keys: Array = node.keys()
	keys.sort()
	if keys == ["all"] or keys == ["any"]:
		var branch: Variant = node[keys[0]]
		if typeof(branch) != TYPE_ARRAY:
			errors.append("%s.%s: expected an array" % [where, keys[0]])
			return
		for index in branch.size():
			_validate_condition(branch[index], "%s.%s[%d]" % [where, keys[0], index], errors)
		return
	if keys == ["not"]:
		_validate_condition(node["not"], "%s.not" % where, errors)
		return
	if keys == ["field", "op", "value"]:
		ContractChecks.non_empty_string(node, "field", where, errors)
		ContractChecks.enum_value(node, "op", _condition_ops, where, errors)
		return
	errors.append("%s: not a legal condition node" % where)


func _validate_effect(doc: Variant, where: String, errors: Array) -> void:
	if typeof(doc) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	if not doc.has("form"):
		_validate_simple_effect(doc, where, errors)
		return
	ContractChecks.enum_value(doc, "form", _effect_forms, where, errors)
	match doc["form"]:
		"chain":
			_validate_chain_effect(doc, where, errors)
		"convert":
			_validate_convert_effect(doc, where, errors)
		"aura":
			_validate_aura_effect(doc, where, errors)


func _validate_simple_effect(doc: Dictionary, where: String, errors: Array) -> void:
	var required := ["target", "op", "value", "when", "duration"]
	if not ContractChecks.shape(
		doc, required, [ContractVocabulary.DAMAGE_TYPE_FIELD], where, errors
	):
		return
	ContractChecks.enum_value(doc, "target", _target_paths, where, errors)
	ContractChecks.enum_value(doc, "op", _effect_ops, where, errors)
	ContractChecks.enum_value(
		doc, ContractVocabulary.DAMAGE_TYPE_FIELD, _damage_types, where, errors
	)
	ContractChecks.number(doc, "value", -INF, INF, where, errors)
	_validate_optional_condition(doc, "when", where, errors)
	_check_duration(doc, where, errors)


func _validate_chain_effect(doc: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(doc, ["form", "from", "to", "window_ms"], [], where, errors):
		return
	ContractChecks.enum_value(doc, "from", _verbs, where, errors)
	ContractChecks.enum_value(doc, "to", _verbs, where, errors)
	ContractChecks.integer(doc, "window_ms", 0.0, where, errors)


func _validate_convert_effect(doc: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(doc, ["form", "from", "to", "ratio"], [], where, errors):
		return
	ContractChecks.enum_value(doc, "from", CONVERT_POOLS, where, errors)
	ContractChecks.enum_value(doc, "to", CONVERT_POOLS, where, errors)
	if doc.has("ratio") and (not ContractChecks.is_number(doc["ratio"]) or doc["ratio"] <= 0.0):
		errors.append("%s.ratio: expected a positive number" % where)


func _validate_aura_effect(doc: Dictionary, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		doc, ["form", "radius", "disposition_delta", "when"], [], where, errors
	):
		return
	ContractChecks.number(doc, "radius", 0.0, INF, where, errors)
	ContractChecks.number(doc, "disposition_delta", -INF, INF, where, errors)
	_validate_optional_condition(doc, "when", where, errors)


func _check_duration(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("duration"):
		return
	var duration: Variant = doc["duration"]
	if typeof(duration) == TYPE_STRING:
		if not duration in _duration_strings:
			errors.append("%s.duration: %s is not a legal duration" % [where, duration])
		return
	if not ContractChecks.is_integer(duration) or duration < 0.0:
		errors.append("%s.duration: expected instant, while, or a non-negative int" % where)


func _validate_skill(doc: Variant, where: String, errors: Array) -> void:
	var required := [
		"id",
		"name",
		"flavor",
		"lineage",
		"trigger",
		"effects",
		"costs",
		"decay_class",
		"provenance",
		"proficiency",
	]
	if not ContractChecks.shape(doc, required, [], where, errors):
		return
	ContractChecks.non_empty_string(doc, "id", where, errors)
	ContractChecks.non_empty_string(doc, "name", where, errors)
	ContractChecks.bounded_string(doc, "name", NAME_MAX_LEN, where, errors)
	ContractChecks.bounded_string(doc, "flavor", FLAVOR_MAX_LEN, where, errors)
	ContractChecks.string_array(doc, "lineage", where, errors)
	ContractChecks.non_empty_string(doc, "trigger", where, errors)
	ContractChecks.enum_value(doc, "decay_class", _decay_classes, where, errors)
	ContractChecks.number(doc, "proficiency", 0.0, INF, where, errors)
	_validate_skill_effects(doc, where, errors)
	if (
		doc.has("costs")
		and ContractChecks.shape(doc["costs"], [], ["mana"], "%s.costs" % where, errors)
	):
		ContractChecks.number(doc["costs"], "mana", 0.0, INF, "%s.costs" % where, errors)
	if doc.has("provenance"):
		_validate_provenance(doc["provenance"], "%s.provenance" % where, errors)


func _validate_skill_effects(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("effects"):
		return
	var effects: Variant = doc["effects"]
	if typeof(effects) != TYPE_ARRAY or effects.is_empty():
		errors.append("%s.effects: expected a non-empty array" % where)
		return
	for index in effects.size():
		_validate_effect(effects[index], "%s.effects[%d]" % [where, index], errors)


func _validate_provenance(provenance: Variant, where: String, errors: Array) -> void:
	var required := ["motif_id", "event_ids", "prompt_hash"]
	if not ContractChecks.shape(provenance, required, ["taught_by"], where, errors):
		return
	ContractChecks.non_empty_string(provenance, "motif_id", where, errors)
	ContractChecks.non_empty_string(provenance, "prompt_hash", where, errors)
	ContractChecks.string_array(provenance, "event_ids", where, errors)
	# Present only on a skill a broken persona taught (C4).
	if provenance.has("taught_by"):
		ContractChecks.non_empty_string(provenance, "taught_by", where, errors)


func _validate_floor(doc: Variant, where: String, errors: Array) -> void:
	var required := [
		"id",
		"world",
		"floor",
		"seed",
		"rooms",
		"edges",
		"spawns",
		"personas",
		"rumors",
		"checkpoint",
		"heal_on_kill",
		"stairs_room",
		FLOOR_RESPAWN_AFTER_TICKS,
	]
	# `boss` is optional: only a boss floor carries one (D-CADENCE). `rotation`
	# and `name` are optional and never null (RFC 0010).
	var optional := ["boss", "events", "rotation", "name"]
	if not ContractChecks.shape(doc, required, optional, where, errors):
		return
	ContractChecks.integer(doc, "rotation", 0.0, where, errors)
	ContractChecks.non_empty_string(doc, "name", where, errors)
	ContractChecks.bounded_string(doc, "name", PERSONA_NAME_MAX_LEN, where, errors)
	ContractChecks.non_empty_string(doc, "id", where, errors)
	ContractChecks.non_empty_string(doc, "world", where, errors)
	ContractChecks.integer(doc, "floor", 0.0, where, errors)
	ContractChecks.integer(doc, "seed", 0.0, where, errors)
	ContractChecks.non_empty_string(doc, "checkpoint", where, errors)
	ContractChecks.number(doc, "heal_on_kill", 0.0, 1.0, where, errors)
	# Checked as a bare room id, exactly like `checkpoint`: neither is verified
	# against `rooms`, here or in the oracle's own model.
	ContractChecks.non_empty_string(doc, "stairs_room", where, errors)
	ContractChecks.integer(doc, FLOOR_RESPAWN_AFTER_TICKS, 0.0, where, errors)
	_validate_rooms(doc, where, errors)
	_validate_edges(doc, where, errors)
	_validate_spawns(doc, where, errors)
	_validate_personas(doc, where, errors)
	_validate_rumors(doc, where, errors)
	_validate_floor_events(doc, where, errors)
	if doc.has("boss"):
		_validate_boss(doc["boss"], "%s.boss" % where, errors)


func _validate_rooms(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("rooms"):
		return
	var rooms: Variant = doc["rooms"]
	if typeof(rooms) != TYPE_ARRAY or rooms.is_empty():
		errors.append("%s.rooms: expected a non-empty array" % where)
		return
	for index in rooms.size():
		var room_where := "%s.rooms[%d]" % [where, index]
		if not ContractChecks.shape(
			rooms[index], ["id", "kind", "depth", "w", "h"], [], room_where, errors
		):
			continue
		ContractChecks.non_empty_string(rooms[index], "id", room_where, errors)
		ContractChecks.enum_value(rooms[index], "kind", _room_kinds, room_where, errors)
		ContractChecks.integer(rooms[index], "depth", 0.0, room_where, errors)
		ContractChecks.integer(rooms[index], "w", 1.0, room_where, errors)
		ContractChecks.integer(rooms[index], "h", 1.0, room_where, errors)


func _validate_edges(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("edges"):
		return
	var edges: Variant = doc["edges"]
	if typeof(edges) != TYPE_ARRAY:
		errors.append("%s.edges: expected an array" % where)
		return
	for index in edges.size():
		var edge_where := "%s.edges[%d]" % [where, index]
		var edge: Variant = edges[index]
		if typeof(edge) != TYPE_ARRAY or edge.size() != EDGE_LEN:
			errors.append("%s: expected exactly %d room ids" % [edge_where, EDGE_LEN])
			continue
		for room_id in edge:
			if typeof(room_id) != TYPE_STRING or room_id.is_empty():
				errors.append("%s: expected non-empty room ids" % edge_where)
				break


func _validate_spawns(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("spawns"):
		return
	var spawns: Variant = doc["spawns"]
	if typeof(spawns) != TYPE_ARRAY:
		errors.append("%s.spawns: expected an array" % where)
		return
	var required := [
		"room",
		"actor_kind",
		"archetype",
		"telegraph_tier",
		"count",
		"persona_id",
		"hp_max",
		"strike_power",
	]
	for index in spawns.size():
		var spawn_where := "%s.spawns[%d]" % [where, index]
		var spawn: Variant = spawns[index]
		if not ContractChecks.shape(spawn, required, [], spawn_where, errors):
			continue
		ContractChecks.non_empty_string(spawn, "room", spawn_where, errors)
		ContractChecks.enum_value(spawn, "actor_kind", _actor_kinds, spawn_where, errors)
		ContractChecks.non_empty_string(spawn, "archetype", spawn_where, errors)
		ContractChecks.integer(spawn, "telegraph_tier", 0.0, spawn_where, errors)
		ContractChecks.integer(spawn, "count", 1.0, spawn_where, errors)
		ContractChecks.integer(spawn, "hp_max", 0.0, spawn_where, errors)
		ContractChecks.integer(spawn, "strike_power", 0.0, spawn_where, errors)
		# Null is the ordinary case: only a persona's own spawn names one.
		if spawn.has("persona_id") and spawn["persona_id"] != null:
			ContractChecks.non_empty_string(spawn, "persona_id", spawn_where, errors)


func _validate_personas(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("personas"):
		return
	var personas: Variant = doc["personas"]
	if typeof(personas) != TYPE_ARRAY:
		errors.append("%s.personas: expected an array" % where)
		return
	var required := [
		"id",
		"name",
		"room",
		"archetype",
		"text",
		"rumors",
		"disposition",
		"will_max",
		"hp_max",
	]
	for index in personas.size():
		var persona_where := "%s.personas[%d]" % [where, index]
		var persona: Variant = personas[index]
		# `retired` is optional and nullable: a persona still standing carries
		# either no key at all or an explicit null (C4). `lineage` and `source`
		# are optional and never null (RFC 0010).
		var optional := ["retired", "lineage", "source"]
		if not ContractChecks.shape(persona, required, optional, persona_where, errors):
			continue
		ContractChecks.non_empty_string(persona, "lineage", persona_where, errors)
		ContractChecks.bounded_string(
			persona, "lineage", PERSONA_NAME_MAX_LEN, persona_where, errors
		)
		ContractChecks.enum_value(persona, "source", PERSONA_SOURCES, persona_where, errors)
		if persona.has("retired") and persona["retired"] != null:
			ContractChecks.bool_value(persona, "retired", persona_where, errors)
		ContractChecks.non_empty_string(persona, "id", persona_where, errors)
		ContractChecks.non_empty_string(persona, "name", persona_where, errors)
		ContractChecks.bounded_string(persona, "name", PERSONA_NAME_MAX_LEN, persona_where, errors)
		ContractChecks.non_empty_string(persona, "room", persona_where, errors)
		ContractChecks.non_empty_string(persona, "archetype", persona_where, errors)
		ContractChecks.non_empty_string(persona, "text", persona_where, errors)
		ContractChecks.bounded_string(persona, "text", PERSONA_TEXT_MAX_LEN, persona_where, errors)
		ContractChecks.string_array(persona, "rumors", persona_where, errors)
		ContractChecks.number(persona, "disposition", -1.0, 1.0, persona_where, errors)
		ContractChecks.integer(persona, "will_max", 0.0, persona_where, errors)
		ContractChecks.integer(persona, "hp_max", 0.0, persona_where, errors)


func _validate_rumors(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("rumors"):
		return
	var rumors: Variant = doc["rumors"]
	if typeof(rumors) != TYPE_ARRAY:
		errors.append("%s.rumors: expected an array" % where)
		return
	for index in rumors.size():
		_validate_rumor_doc(rumors[index], "%s.rumors[%d]" % [where, index], errors)


## One rumor, wherever it turns up. Reached both as a floor's own pool entry and
## as a public doc type, the same dual registration `_validate_event` has — a
## body carries one around after extracting it (R4), so it is a document in its
## own right.
func _validate_rumor_doc(rumor: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(rumor, ["id", "about", "subject", "text"], [], where, errors):
		return
	ContractChecks.non_empty_string(rumor, "id", where, errors)
	ContractChecks.enum_value(rumor, "about", _rumor_abouts, where, errors)
	ContractChecks.non_empty_string(rumor, "subject", where, errors)
	ContractChecks.non_empty_string(rumor, "text", where, errors)
	ContractChecks.bounded_string(rumor, "text", RUMOR_TEXT_MAX_LEN, where, errors)


## `name` is the boss's own name, a pure function of `(seed, floor)` (D-TAUNT,
## RFC 0008): optional, never null, and bounded the way a persona's name is.
func _validate_boss(boss: Variant, where: String, errors: Array) -> void:
	var required := ["room", "archetype", "telegraph_tier", "hp_max", "will_max"]
	if not ContractChecks.shape(boss, required, ["name"], where, errors):
		return
	ContractChecks.non_empty_string(boss, "name", where, errors)
	ContractChecks.bounded_string(boss, "name", PERSONA_NAME_MAX_LEN, where, errors)
	ContractChecks.non_empty_string(boss, "room", where, errors)
	ContractChecks.non_empty_string(boss, "archetype", where, errors)
	ContractChecks.integer(boss, "telegraph_tier", 0.0, where, errors)
	ContractChecks.integer(boss, "hp_max", 0.0, where, errors)
	ContractChecks.integer(boss, "will_max", 0.0, where, errors)


## `name`, `will_max` and `motif_id` describe floor five's bravest (D-BRAVEST,
## RFC 0008): optional and never null, and carried only by a miniboss event —
## written out by hand, as `_validate_link_panel_resolved`'s pairing is, since
## GDScript has no `if`/`then`.
func _validate_floor_events(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("events"):
		return
	var events: Variant = doc["events"]
	if typeof(events) != TYPE_ARRAY:
		errors.append("%s.events: expected an array" % where)
		return
	var required := ["id", "room", "kind", "title", "text"]
	var miniboss_keys := ["name", "will_max", "motif_id"]
	for index in events.size():
		var event_where := "%s.events[%d]" % [where, index]
		var event: Variant = events[index]
		if not ContractChecks.shape(event, required, miniboss_keys, event_where, errors):
			continue
		ContractChecks.non_empty_string(event, "id", event_where, errors)
		ContractChecks.non_empty_string(event, "room", event_where, errors)
		ContractChecks.enum_value(event, "kind", _floor_event_kinds, event_where, errors)
		ContractChecks.non_empty_string(event, "title", event_where, errors)
		ContractChecks.bounded_string(event, "title", 60, event_where, errors)
		ContractChecks.non_empty_string(event, "text", event_where, errors)
		ContractChecks.bounded_string(event, "text", 280, event_where, errors)
		ContractChecks.non_empty_string(event, "name", event_where, errors)
		ContractChecks.bounded_string(event, "name", PERSONA_NAME_MAX_LEN, event_where, errors)
		ContractChecks.integer(event, "will_max", 0.0, event_where, errors)
		ContractChecks.non_empty_string(event, "motif_id", event_where, errors)
		if event.get("kind") == ContractVocabulary.MINIBOSS_EVENT_KIND:
			continue
		for key in miniboss_keys:
			if event.has(key):
				errors.append("%s: %s rides only a miniboss event" % [event_where, key])


## What a death used to cost, and the skills the debt could be taken from. The
## game no longer receives one (RFC 0007 A2/B3); the validator stays while the
## contract still ships the schema and its fixtures.
func _validate_decay_debt(doc: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "floor", "pending_decay", "skills"]
	if not ContractChecks.shape(doc, required, [], where, errors):
		return
	ContractChecks.non_empty_string(doc, "actor", where, errors)
	ContractChecks.integer(doc, "floor", 0.0, where, errors)
	ContractChecks.number(doc, "pending_decay", 0.0, DECAY_DEBT_CAP, where, errors)
	_validate_skill_snapshots(doc, where, errors)


## An actor who dies before earning a skill still owes a debt, so an empty list
## is legal — a missing one is not.
func _validate_skill_snapshots(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("skills"):
		return
	var skills: Variant = doc["skills"]
	if typeof(skills) != TYPE_ARRAY:
		errors.append("%s.skills: expected an array" % where)
		return
	for index in skills.size():
		var skill_where := "%s.skills[%d]" % [where, index]
		var snapshot: Variant = skills[index]
		if not ContractChecks.shape(
			snapshot, ["skill_id", "name", "proficiency"], [], skill_where, errors
		):
			continue
		ContractChecks.non_empty_string(snapshot, "skill_id", skill_where, errors)
		ContractChecks.non_empty_string(snapshot, "name", skill_where, errors)
		ContractChecks.bounded_string(snapshot, "name", NAME_MAX_LEN, skill_where, errors)
		ContractChecks.number(snapshot, "proficiency", 0.0, INF, skill_where, errors)


## The player's answer: where the debt lands, or a request to start the tree
## over. `distribution` and `reset` are both optional, which is why they are
## `ContractChecks.shape`'s optional half rather than its required one.
func _validate_decay_distribution(doc: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(doc, ["actor"], ["distribution", "reset"], where, errors):
		return
	ContractChecks.non_empty_string(doc, "actor", where, errors)
	ContractChecks.bool_value(doc, "reset", where, errors)
	_validate_distribution_shares(doc, where, errors)
	# The two are alternatives; carrying both hides which one the oracle honoured.
	var shares: Variant = doc.get("distribution", {})
	if (
		doc.get("reset", false) == true
		and typeof(shares) == TYPE_DICTIONARY
		and not shares.is_empty()
	):
		errors.append("%s: reset and distribution are mutually exclusive" % where)


func _validate_distribution_shares(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("distribution"):
		return
	var shares: Variant = doc["distribution"]
	if typeof(shares) != TYPE_DICTIONARY:
		errors.append("%s.distribution: expected an object" % where)
		return
	for key: Variant in shares.keys():
		if typeof(key) != TYPE_STRING or key.is_empty():
			errors.append("%s.distribution: expected non-empty skill ids" % where)
			continue
		ContractChecks.number(shares, key, 0.0, INF, "%s.distribution" % where, errors)
