extends "res://autoload/contract_schema_enums.gd"

## Validates the five contract documents against the same golden fixtures the
## oracle validates (RFC 0001, Epic I).
##
## Every shared vocabulary is read out of contract/schema/common.json at
## startup rather than mirrored in a constant here: a hand-copied list would
## be a second source of truth, and the CI matrix diff would not notice it
## drifting until some fixture happened to cross the gap.
##
## Those vocabularies and their accessors live in the base script,
## contract_schema_enums.gd, which this one extends by path so the autoload
## parses without the class cache. The floor and rumor validators live in
## `ContractFloorChecks` and the decay ones in `ContractDecayChecks`, beside
## `ContractLinkChecks`, `ContractBacklashChecks` and `ContractRotationChecks`,
## and a typed condition leaf in `ContractConditionChecks`. This file owns the
## contract root, what a document type is, and the event, motif, effect and
## skill validators the link checks are bound to.

## Not in common.json's $defs — local to the convert-effect shape, not part
## of the shared cross-side vocabulary, so there is nothing to load here.
const CONVERT_POOLS := ["hp", "will"]
## A shape effect's own bounds (RFC 0012 proposal), inclusive: a radius in tiles,
## not an aura's pixels, and a duration in ticks, 700 being one turn. Also
## written in `effect.json` and the oracle's `contract/effect.py`. A shape's
## intensity reads `ContractFloorChecks`' world scale. The oracle raises error
## types of the same names.
const SHAPE_RADIUS_MIN := 1
const SHAPE_RADIUS_MAX := 12
const SHAPE_DURATION_TICKS_MIN := 700
const SHAPE_DURATION_TICKS_MAX := 14000
const SHAPE_RADIUS_OUTSIDE_RANGE := "shape_radius_outside_range (1..12)"
const SHAPE_DURATION_OUTSIDE_RANGE := "shape_duration_outside_range (700..14000)"
const SHAPE_INTENSITY_OUTSIDE_SCALE := "shape_intensity_outside_scale (1..100)"
## Effect time in the acting body's own turns (RFC 0012 A6; D-TICKS in
## ARCHITECTURE.md), inclusive. A timed `duration` is
## `{"turns": n}`; also written in `common.json#/$defs/duration` and the oracle's
## `contract/common.py`. A chain's `window_turns` has a minimum and no maximum,
## as `effect.json#/$defs/chain_effect` says.
const DURATION_TURNS_MIN := 1
const DURATION_TURNS_MAX := 100
const DURATION_TURNS_OUTSIDE_RANGE := "duration_turns_outside_range (1..100)"
const CHAIN_WINDOW_TURNS_MIN := 1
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
## Who a persona is (RFC 0019 S1). Floor-only, like PERSONA_SOURCES, so it is
## not in common.json.
const PERSONA_KINDS := ["adventurer", "lost"]
## The pool a red roll was rolled against (RFC 0015 S1, proposal D-POOLS). Named
## in three places that must agree: common.json's red_roll.pool, the oracle's
## RedPool (contract/common.py), and here. Absent on the wire means mana.
const RED_POOLS := ["body", "mana"]
const RUMOR_TEXT_MAX_LEN := 280
const EDGE_LEN := 2
## Restated by value, the same way `contract/decay.py` restates it rather than
## importing the domain tunable: a wire shape that reads a balance constant makes
## retuning the balance a breaking protocol change.
const DECAY_DEBT_CAP := 60.0
const CONTRACT_ROOT_SETTING := "isekai/contract_root"
const BUNDLED_CONTRACT_DIR := "res://contract"
const FLOOR_RESPAWN_AFTER_TICKS := "respawn_after_ticks"
const LINK_MESSAGE_DOC_TYPE := "link_message"

var _loaded := false
var _contract_dir := ""


func _ready() -> void:
	_ensure_loaded()


func contract_dir() -> String:
	_ensure_loaded()
	return _contract_dir


## The clash table (RFC 0020 proposal D-ODDS, not yet in ARCHITECTURE.md): reaction
## to `{target, striker}`, the attributes its chance is read off, common.json's
## `$defs/clash` `const`, read rather than restated. Here and not beside
## `opposition` in the base script, which is at gdlint's `max-public-methods`.
func clash_table() -> Dictionary:
	_ensure_loaded()
	return _clash


## Overrides the base script's hook; the lazy-load rationale is documented there.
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
	_load_vocabulary(schema)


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
	var clean: Variant = strip_underscore_keys(doc)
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
			ContractFloorChecks._validate_floor(
				clean,
				"floor",
				errors,
				_room_kinds,
				_actor_kinds,
				_rumor_abouts,
				_floor_event_kinds,
				_damage_types
			)
		"decay_debt":
			ContractDecayChecks._validate_decay_debt(clean, "decay_debt", errors)
		"decay_distribution":
			ContractDecayChecks._validate_decay_distribution(clean, "decay_distribution", errors)
		ContractLoader.LINK_MESSAGE_DOC_TYPE:
			(
				ContractLinkChecks
				. _validate_link_message(
					clean,
					ContractLoader.LINK_MESSAGE_DOC_TYPE,
					errors,
					_verbs,
					_backlash_ops,
					{
						ContractLinkChecks.PANEL_DOWNED_OPTIONS: _downed_options,
						ContractLinkChecks.PANEL_OUTCOMES: _outcomes,
						ContractLinkChecks.PANEL_PAID_WITH: _paid_with,
					},
					_damage_types,
					Callable(self, "_validate_event"),
					Callable(self, "_validate_skill"),
					Callable(self, "_validate_motif")
				)
			)
		"rumor":
			ContractFloorChecks._validate_rumor_doc(clean, "rumor", errors, _rumor_abouts)
		"backlash":
			ContractBacklashChecks._validate_backlash(
				clean, "backlash", errors, _backlash_ops, _verbs
			)
		"marks":
			ContractMarksChecks._validate_marks(clean, "marks", errors, _verbs)
		"rotation":
			ContractRotationChecks._validate_rotation(
				clean, "rotation", errors, _damage_types, _verbs
			)
		ContractLinkChecks.TYPE_DEATH:
			ContractLinkChecks._validate_link_death(
				clean, ContractLinkChecks.TYPE_DEATH, errors, _verbs, _damage_types
			)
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
		ContractLinkChecks.TYPE_WORLD_SHAPED:
			ContractLinkChecks._validate_link_world_shaped(
				clean, ContractLinkChecks.TYPE_WORLD_SHAPED, errors, _damage_types
			)
		ContractLinkChecks.TYPE_GRANT_REPORT:
			ContractLinkChecks._validate_link_grant_report(
				clean, ContractLinkChecks.TYPE_GRANT_REPORT, errors
			)
		ContractLinkChecks.TYPE_PLACEMENT:
			ContractAttributeChecks.validate_placement(
				clean, ContractLinkChecks.TYPE_PLACEMENT, errors
			)
		_:
			errors.append("unknown document type: %s" % doc_type)
	return errors


## Shared open-file/null-check/parse sequence for any JSON document under
## `contract/`. Public so callers like `MotifCatalog` read contract JSON the
## same way this loader does, rather than reimplementing it.
func read_json(path: String) -> Variant:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	return JSON.parse_string(file.get_as_text())


## The one annotation strip: drops every `_`-prefixed key, at any depth, from a
## copy of `value`. `validate` runs it before it checks a document, and the
## condition-vectors loader in tests runs it over the vectors file, so the game
## has one meaning of "annotation". Mirrors the oracle's `strip_underscore_keys`.
func strip_underscore_keys(value: Variant) -> Variant:
	if typeof(value) == TYPE_DICTIONARY:
		var out := {}
		for key in value.keys():
			if not str(key).begins_with("_"):
				out[key] = strip_underscore_keys(value[key])
		return out
	if typeof(value) == TYPE_ARRAY:
		var items: Array = []
		for item in value:
			items.append(strip_underscore_keys(item))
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
	# `skills_fired`, `actor_turn`, `damage_type` and `resist_applied` are
	# optional rather than required so every Event written before #75, #431 and
	# RFC 0012 S1 and B4 stays valid — the same reason `ctx.social_break` is. A
	# missing actor turn is unknown history, not turn 0; a missing damage type is
	# an untyped strike; a missing resistance is one that scaled nothing.
	if not (
		ContractChecks
		. shape(
			doc,
			required,
			[
				ContractVocabulary.EVENT_SKILLS_FIRED_FIELD,
				ContractVocabulary.EVENT_ACTOR_TURN_FIELD,
				ContractVocabulary.DAMAGE_TYPE_FIELD,
				ContractVocabulary.EVENT_RESIST_APPLIED_FIELD,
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
	_validate_resist_applied(doc, where, errors)
	_validate_event_ctx(doc[ContractVocabulary.EVENT_CTX_FIELD], "%s.ctx" % where, errors)


## The schema's `dependentRequired`, written out by hand because GDScript has
## none: a resistance is a resistance to a type. `ContractChecks.number` already
## refuses a present null, since a null is not a number.
func _validate_resist_applied(doc: Dictionary, where: String, errors: Array) -> void:
	var key := ContractVocabulary.EVENT_RESIST_APPLIED_FIELD
	ContractChecks.number(
		doc, key, ContractFloorChecks.RESIST_MIN, ContractFloorChecks.RESIST_MAX, where, errors
	)
	if doc.has(key) and not doc.has(ContractVocabulary.DAMAGE_TYPE_FIELD):
		errors.append("%s: %s needs the damage_type it resisted" % [where, key])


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
	var optional := [
		"social_break",
		"red",
		"body_pct",
		ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD,
		ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD,
		ContractConditionChecks.EVENT_CTX_STREAK_FIELD,
		ContractConditionChecks.EVENT_CTX_MET_BY_FIELD,
		ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD,
		ContractConditionChecks.EVENT_CTX_OPENING_FIELD,
	]
	if not ContractChecks.shape(ctx, required, optional, where, errors):
		return
	# Optional and nullable: only the event that actually broke a will carries
	# one, and every event written before C4 carries none at all.
	if ctx.has("social_break") and ctx["social_break"] != null:
		ContractChecks.enum_value(ctx, "social_break", _social_break_states, where, errors)
	# Mana alone floors at -PCT_MAX rather than 0: spending into the red (D-RED)
	# leaves the pool below empty, and the size of that hole prices the roll.
	ContractChecks.number(ctx, "mana_pct", -PCT_MAX, PCT_MAX, where, errors)
	# Body mirrors mana, optional: absent means the body pool is not reported (RFC 0015 S1).
	ContractChecks.number(ctx, "body_pct", -PCT_MAX, PCT_MAX, where, errors)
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
	_validate_event_ctx_resolution_extras(ctx, where, errors)
	_validate_event_ctx_clash(ctx, where, errors)


## RFC 0015 S3: three optional ctx fields, each absent-never-null. `infused_type`
## is a damage type (null is not in the list, so it is refused); `fallback` is
## `const true`, so false and a truthy number are refused; `streak` is a
## non-negative integer with no cap. The integer check accepts a whole-valued
## float such as 5.0, where the oracle is strict, so a stamper writes an int.
func _validate_event_ctx_resolution_extras(ctx: Dictionary, where: String, errors: Array) -> void:
	var infused_type := ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD
	var fallback := ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD
	var streak := ContractConditionChecks.EVENT_CTX_STREAK_FIELD
	ContractChecks.enum_value(ctx, infused_type, _damage_types, where, errors)
	if ctx.has(fallback) and not (typeof(ctx[fallback]) == TYPE_BOOL and ctx[fallback]):
		errors.append("%s.%s: expected true or absent" % [where, fallback])
	ContractChecks.integer(ctx, streak, 0.0, where, errors)


## RFC 0020 S2 (proposal D-CLASHFIELDS): three optional ctx fields, each
## absent-never-null. `met_by` is a reaction or `none`; `pressure` is a number at
## or above 0 with no cap; `opening` is `const true`, as `fallback` is.
func _validate_event_ctx_clash(ctx: Dictionary, where: String, errors: Array) -> void:
	var opening := ContractConditionChecks.EVENT_CTX_OPENING_FIELD
	ContractChecks.enum_value(
		ctx, ContractConditionChecks.EVENT_CTX_MET_BY_FIELD, _met_by_values, where, errors
	)
	ContractChecks.number(
		ctx, ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD, 0.0, INF, where, errors
	)
	if ctx.has(opening) and not (typeof(ctx[opening]) == TYPE_BOOL and ctx[opening]):
		errors.append("%s.%s: expected true or absent" % [where, opening])


## The roll a spend into the red bought (D-RED), absent whenever the pool covered
## the cost. `backlash_id` names the surge a successful roll backfired into, so it
## rides alongside `success` being true rather than standing in for it.
func _validate_red(ctx: Dictionary, where: String, errors: Array) -> void:
	if not ctx.has("red"):
		return
	var red: Variant = ctx["red"]
	var red_where := "%s.red" % where
	if not ContractChecks.shape(
		red, ["deficit_pct", "chance", "success"], ["backlash_id", "pool"], red_where, errors
	):
		return
	ContractChecks.enum_value(red, "pool", RED_POOLS, red_where, errors)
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
		_validate_condition(
			pattern["where"], "%s.where" % where, errors, ContractConditionChecks.PLACEMENT_WHERE
		)


func _validate_frequency_pattern(pattern: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(pattern, ["verb", "count", "span_turns"], [], where, errors):
		return
	ContractChecks.enum_value(pattern, "verb", _verbs, where, errors)
	ContractChecks.integer(pattern, "count", 1.0, where, errors)
	ContractChecks.integer(pattern, "span_turns", 0.0, where, errors)


## An effect's `when`, the only optional condition: evaluated before the verb
## resolves, so it takes the `when` placement (RFC 0012 S3).
func _validate_optional_condition(
	doc: Dictionary, key: String, where: String, errors: Array
) -> void:
	if doc.has(key) and doc[key] != null:
		_validate_condition(
			doc[key], "%s.%s" % [where, key], errors, ContractConditionChecks.PLACEMENT_WHEN
		)


## The all/any/not tree; each leaf goes to `ContractConditionChecks` with the
## placement it sits in, which decides whether `red`, `social_break` or a world
## field is legal there.
func _validate_condition(node: Variant, where: String, errors: Array, placement: String) -> void:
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
			_validate_condition(
				branch[index], "%s.%s[%d]" % [where, keys[0], index], errors, placement
			)
		return
	if keys == ["not"]:
		_validate_condition(node["not"], "%s.not" % where, errors, placement)
		return
	if keys == ["field", "op", "value"]:
		ContractConditionChecks._validate_leaf(
			node,
			placement,
			where,
			errors,
			_condition_ops,
			_verbs,
			_target_kinds,
			_social_break_states,
			_damage_types,
			_met_by_values
		)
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
		"shape":
			_validate_shape_effect(doc, where, errors)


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
	if not ContractChecks.shape(doc, ["form", "from", "to", "window_turns"], [], where, errors):
		return
	ContractChecks.enum_value(doc, "from", _verbs, where, errors)
	ContractChecks.enum_value(doc, "to", _verbs, where, errors)
	ContractChecks.integer(doc, "window_turns", float(CHAIN_WINDOW_TURNS_MIN), where, errors)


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


## A typed change to a floor's terrain that rides a verb (RFC 0012 proposal).
## Every key is required and none is optional, so a `when` reads `unexpected
## key`; `damage_type` is never null. The three bounds name their own codes.
func _validate_shape_effect(doc: Dictionary, where: String, errors: Array) -> void:
	var required := ["form", "verb", "damage_type", "radius", "intensity", "duration_ticks"]
	if not ContractChecks.shape(doc, required, [], where, errors):
		return
	ContractChecks.enum_value(doc, "verb", _verbs, where, errors)
	ContractChecks.enum_value(doc, "damage_type", _damage_types, where, errors)
	ContractFloorChecks.bounded_integer(
		doc,
		"radius",
		[SHAPE_RADIUS_MIN, SHAPE_RADIUS_MAX],
		SHAPE_RADIUS_OUTSIDE_RANGE,
		where,
		errors
	)
	ContractFloorChecks.bounded_integer(
		doc,
		"intensity",
		[ContractFloorChecks.WORLD_INTENSITY_MIN, ContractFloorChecks.WORLD_SCALE_MAX],
		SHAPE_INTENSITY_OUTSIDE_SCALE,
		where,
		errors
	)
	ContractFloorChecks.bounded_integer(
		doc,
		"duration_ticks",
		[SHAPE_DURATION_TICKS_MIN, SHAPE_DURATION_TICKS_MAX],
		SHAPE_DURATION_OUTSIDE_RANGE,
		where,
		errors
	)


func _check_duration(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("duration"):
		return
	var duration: Variant = doc["duration"]
	if typeof(duration) == TYPE_STRING:
		if not duration in _duration_strings:
			errors.append("%s.duration: %s is not a legal duration" % [where, duration])
		return
	if typeof(duration) == TYPE_DICTIONARY:
		var at := "%s.duration" % where
		if ContractChecks.shape(duration, ["turns"], [], at, errors):
			ContractFloorChecks.bounded_integer(
				duration,
				"turns",
				[DURATION_TURNS_MIN, DURATION_TURNS_MAX],
				DURATION_TURNS_OUTSIDE_RANGE,
				at,
				errors
			)
		return
	# A bare integer included: the last build read one as milliseconds (RFC 0012 A6).
	errors.append('%s.duration: expected instant, while, or {"turns": n}' % where)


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
