extends GdUnitTestSuite

## RFC 0018 A3 (#1080): the plain effect-line wording, checked three ways. A walk
## over every shipped effect and skill fixture; the multiplier matrix (R2) across
## every duration form; and an enumeration of `common.json`'s enums, so a new
## member without a phrase fails here. The glossary's "Effect lines, stat names
## and status wording" tables must match the code tables row for row.
##
## Pure static suite, no arena and no model call (D-LLM). The literals are the
## plan's, written out rather than echoed from the renderer.

const PlainSweep = preload("res://tests/test_plain_words.gd")
const SECTION := "## Effect lines, stat names and status wording"
## A sample value per condition field, for the enumeration below.
const SAMPLE_VALUES := {
	"hp_pct": 30,
	"mana_pct": 50,
	"exhaustion": 1,
	"distance": 120,
	"enemies_in_range": 2,
	"ms_since_last_verb": 1000,
	"telegraph_tier": 2,
	"floor": 3,
	"target_kind": "hostile",
	"last_verbs": [["dodge", "strike", null]],
	"target_will_pct": 40,
	"social_break": "yield",
	"red": null,
	"infused_type": "heat",
	"streak": 2,
	"terrain": "heat",
	"last_damage_type": "chill",
	"opponents_in_reach": 1,
}
const DUMP_CHARS: Array[String] = ["[", "]", "{", "}", '"', "<null>", "=", "×", "\\"]
const MULTIPLIER_CASES := [
	[1.15, "Increases strike power by 15%"],
	[1.05, "Increases strike power by 5%"],
	[1.1, "Increases strike power by 10%"],
	[1.5, "Increases strike power by 50%"],
	[2.0, "Increases strike power by 100%"],
	[0.85, "Reduces strike power by 15%"],
	[0.4, "Reduces strike power by 60%"],
	[0.0, "Reduces strike power by 100%"],
	[1.0, "Leaves strike power unchanged"],
	[1.004, "Increases strike power by 0.4%"],
	[0.996, "Reduces strike power by 0.4%"],
	[1.0004, "Leaves strike power unchanged"],
	[-0.5, "Changes strike power"],
]
const DURATION_FORMS := [
	["instant", ""],
	["while", " while held"],
	[{"turns": 1}, " for 1 turn"],
	[{"turns": 4}, " for 4 turns"],
]
## The motif fixtures that read `met_by`, `pressure` and `opening` (RFC 0020 S2,
## #1225). Those fields are `where`-only and no screen renders a `where`, so
## ConditionText has no phrase for them, and one leaf without a phrase sends the
## whole compound to the fallback. Named in full, so no other fixture is excused.
const CLASH_MOTIF_FIXTURES: Array[String] = [
	"05_context_every_where_field.json",
	"11_context_clash.json",
]


## One simple `mul` effect on `verb.strike.power`, as the matrix varies it.
func _mul_effect(value: float, duration: Variant) -> Dictionary:
	return {"target": "verb.strike.power", "op": "mul", "value": value, "duration": duration}


func test_multiplier_matrix_reads_a_percentage_across_every_duration() -> void:
	for case: Array in MULTIPLIER_CASES:
		for form: Array in DURATION_FORMS:
			var text := EffectsSummary.summarize([_mul_effect(case[0], form[0])])
			assert_str(text).is_equal(String(case[1]) + String(form[1]))
			_assert_clean(text)


func test_cooldown_multiplier_has_no_turn_unit_and_add_and_set_do() -> void:
	(
		assert_str(
			EffectsSummary.summarize(
				[
					{
						"target": "verb.dodge.cooldown_turns",
						"op": "mul",
						"value": 0.5,
						"duration": "instant"
					}
				]
			)
		)
		. is_equal("Reduces dodge cooldown by 50%")
	)
	(
		assert_str(
			EffectsSummary.summarize(
				[
					{
						"target": "verb.dodge.cooldown_turns",
						"op": "add",
						"value": -1,
						"duration": "instant"
					}
				]
			)
		)
		. is_equal("Reduces dodge cooldown by 1 turn")
	)
	(
		assert_str(
			EffectsSummary.summarize(
				[
					{
						"target": "verb.dodge.cooldown_turns",
						"op": "set",
						"value": 2,
						"duration": "instant"
					}
				]
			)
		)
		. is_equal("Sets dodge cooldown to 2 turns")
	)


## `convert` keeps its rate and `aura` its additive delta. Neither is a
## multiplier, and the enumeration over the forms fails on any new one.
func test_convert_and_aura_are_not_multipliers() -> void:
	(
		assert_str(
			EffectsSummary.summarize(
				[{"form": "convert", "from": "will", "to": "hp", "ratio": 0.35}]
			)
		)
		. is_equal("Turns will into HP at a rate of 0.35")
	)
	(
		assert_str(
			EffectsSummary.summarize(
				[{"form": "aura", "radius": 120, "disposition_delta": 0.3, "when": null}]
			)
		)
		. is_equal("Makes every enemy and NPC within 120 pixels 0.30 more hostile")
	)


func test_every_shipped_effect_fixture_reads_as_a_clean_sentence() -> void:
	var seen := 0
	for path: String in ContractFixtures.fixture_paths(self, "effect", "valid"):
		var doc := ContractFixtures.load_doc(self, path)
		var text := EffectsSummary.summarize([doc])
		assert_str(text).override_failure_message("%s reads blank" % path.get_file()).is_not_empty()
		_assert_clean(text)
		_assert_plain_sentence(text)
		seen += 1
	assert_int(seen).override_failure_message("found %d effect fixtures" % seen).is_greater_equal(
		19
	)


func test_every_shipped_skill_effect_reads_as_a_clean_sentence() -> void:
	var skills := 0
	for path: String in ContractFixtures.fixture_paths(self, "skill", "valid"):
		var doc := ContractFixtures.load_doc(self, path)
		var effects: Array = doc.get("effects", [])
		var text := EffectsSummary.summarize(effects)
		assert_str(text).override_failure_message("%s reads blank" % path.get_file()).is_not_empty()
		_assert_clean(text)
		_assert_plain_sentence(text)
		skills += 1
	assert_int(skills).is_greater_equal(5)


func test_every_motif_pattern_where_renders_plainly() -> void:
	var leaves := 0
	for path: String in ContractFixtures.fixture_paths(self, "motif", "valid"):
		var doc := ContractFixtures.load_doc(self, path)
		var where: Variant = (doc.get("pattern", {}) as Dictionary).get("where", null)
		if where == null:
			continue
		var text := EffectsSummary.condition_text(where)
		assert_str(text).is_not_empty()
		_assert_clean(text)
		# 08 is `red ne <red_roll object>`: a roll object is no plain reading, so it
		# falls back by design (ConditionText._red_phrase). The clash fixtures fall
		# back too (see CLASH_MOTIF_FIXTURES).
		if path.get_file().begins_with("08_") or path.get_file() in CLASH_MOTIF_FIXTURES:
			assert_str(text).is_equal(ConditionText.WORDS["fallback"])
		else:
			assert_str(text).not_contains(ConditionText.WORDS["fallback"])
		leaves += 1
	assert_int(leaves).is_greater_equal(1)


func test_every_target_path_renders_a_name_with_no_schema_token() -> void:
	var targets: Array = _enum("common.json", "target_path")
	assert_int(targets.size()).is_equal(64)
	for target: String in targets:
		var text := EffectsSummary.summarize(
			[{"target": target, "op": "add", "value": 1, "duration": "instant"}]
		)
		assert_str(text).override_failure_message("no name for %s" % target).is_not_empty()
		assert_str(text).not_contains("_")
		assert_bool(RegEx.create_from_string("[a-z]\\.[a-z]").search(text) == null).is_true()


## Every condition field, every comparison, renders a real phrase and no digit
## for the exhaustion leaf (D-NUMERIC).
func test_every_condition_field_and_op_renders_a_phrase() -> void:
	var ops: Array = _enum("common.json", "condition_op")
	for field: String in ConditionText.FIELDS.keys():
		assert_bool(SAMPLE_VALUES.has(field)).override_failure_message(field).is_true()
		for op: String in _ops_for(field, ops):
			var text := ConditionText.text(
				{"field": field, "op": op, "value": SAMPLE_VALUES[field]}
			)
			assert_str(text).override_failure_message("%s %s" % [field, op]).is_not_empty()
			assert_str(text).not_contains(ConditionText.WORDS["fallback"])
			_assert_clean(text)
			if field == "exhaustion":
				assert_bool(RegEx.create_from_string("[0-9]").search(text) == null).is_true()


func test_every_social_break_and_damage_type_and_target_kind_value_renders() -> void:
	for state: String in _enum("common.json", "social_break_state"):
		var text := ConditionText.text({"field": "social_break", "op": "eq", "value": state})
		assert_str(text).not_contains(ConditionText.WORDS["fallback"])
		_assert_clean(text)
	for damage: String in _enum("common.json", "damage_type"):
		var text := ConditionText.text({"field": "last_damage_type", "op": "eq", "value": damage})
		assert_str(text).is_equal("the type of the last hit is %s" % damage)
	for kind: String in _enum("common.json", "target_kind"):
		var text := ConditionText.text({"field": "target_kind", "op": "eq", "value": kind})
		assert_str(text).not_contains(ConditionText.WORDS["fallback"])
		_assert_clean(text)


func test_nested_trees_read_plainly_and_a_malformed_leaf_falls_back() -> void:
	var leaf := {"field": "hp_pct", "op": "lt", "value": 30}
	assert_str(ConditionText.lead({"not": leaf})).is_equal("Unless your HP is below 30%")
	assert_str(ConditionText.text({"all": [leaf, {"not": leaf}]})).is_equal(
		"your HP is below 30% and (your HP is below 30%) is not true"
	)
	assert_str(ConditionText.text({"any": [leaf, leaf]})).is_equal(
		"your HP is below 30% or your HP is below 30%"
	)
	for bad: Variant in [{"field": "not_a_field", "op": "lt", "value": 1}, {"k": "v"}, {"all": []}]:
		assert_str(ConditionText.text(bad)).is_equal(ConditionText.WORDS["fallback"])
		assert_str(ConditionText.lead(bad)).is_equal("When %s" % ConditionText.WORDS["fallback"])


func test_social_break_null_reads_has_or_has_not_broken() -> void:
	assert_str(ConditionText.text({"field": "social_break", "op": "eq", "value": null})).is_equal(
		"the target has not broken"
	)
	assert_str(ConditionText.text({"field": "social_break", "op": "ne", "value": null})).is_equal(
		"the target has broken"
	)


func test_a_nested_not_never_reads_it_is_not_the_case() -> void:
	var leaf := {"field": "hp_pct", "op": "lt", "value": 30}
	var text := ConditionText.text({"all": [leaf, {"not": leaf}]})
	assert_str(text).not_contains("it is not the case")
	assert_str(text).contains("is not true")


## The glossary's tables and the code tables agree, row for row, both ways.
func test_glossary_names_table_matches_name_for() -> void:
	var rows := _table(["Contract name", "Say"])
	var ids: Array = []
	for row: Array in rows:
		ids.append(row[0])
		assert_str(EffectsSummary.name_for(row[0])).override_failure_message(row[0]).is_equal(
			row[1]
		)
	assert_array(_sorted(ids)).override_failure_message("names table row set").is_equal(
		_sorted(EffectsSummary.NAMES.keys())
	)
	assert_int(rows.size()).is_equal(18)


func test_every_target_path_resolves_to_a_glossary_name_or_a_verb_stat() -> void:
	for target: String in _enum("common.json", "target_path"):
		assert_str(EffectsSummary.name_for(target)).is_not_empty()


func test_glossary_condition_fields_table_matches_fields() -> void:
	var rows := _table(["Field", "Say", "Unit"])
	var fields: Array = []
	for row: Array in rows:
		fields.append(row[0])
		assert_str(ConditionText.FIELDS[row[0]]["say"]).is_equal(row[1])
		assert_str(ConditionText.FIELDS[row[0]]["unit"]).is_equal(row[2])
	assert_array(_sorted(fields)).is_equal(_sorted(ConditionText.FIELDS.keys()))
	assert_int(rows.size()).is_equal(18)


func test_glossary_comparisons_table_matches_ops() -> void:
	var rows := _table(["Op", "Say"])
	var ops: Array = []
	for row: Array in rows:
		ops.append(row[0])
		assert_str(ConditionText.OPS[row[0]]).is_equal(row[1])
	assert_array(_sorted(ops)).is_equal(_sorted(ConditionText.OPS.keys()))


func test_glossary_words_table_matches_words() -> void:
	var rows := _table(["Key", "Say"])
	var keys: Array = []
	for row: Array in rows:
		keys.append(row[0])
		assert_str(ConditionText.WORDS[row[0]]).is_equal(row[1])
	assert_array(_sorted(keys)).is_equal(_sorted(ConditionText.WORDS.keys()))


## Every new literal, and every glossary row, carries no retired word (the S3 sweep).
func test_plain_register_has_no_retired_word() -> void:
	var retired := PlainSweep.retired_entries()
	for case: Array in MULTIPLIER_CASES:
		var text := EffectsSummary.summarize([_mul_effect(case[0], "instant")])
		assert_array(PlainSweep.retired_hits(text, retired)).is_empty()


# --- helpers ---------------------------------------------------------------


## The ops a field takes by design: `red` and `social_break` compare with eq or
## ne only, and `terrain` and `last_verbs` take eq, ne or in. Any other op on
## them falls back, which is the designed reading, not a gap.
func _ops_for(field: String, ops: Array) -> Array:
	if field == "red":
		return ["eq", "ne"]
	if field == "social_break":
		return ["eq", "ne", "in"]
	if field == "terrain" or field == "last_verbs":
		return ["eq", "ne", "in"]
	return ops


## The enum `name` (a `common.json` `$defs` key) as a list, read at runtime so a
## new member the code does not render fails the enumeration above.
func _enum(file: String, key: String) -> Array:
	var doc: Variant = ContractLoader.read_json(
		"%s/schema/%s" % [ContractLoader.contract_dir(), file]
	)
	var def: Dictionary = (doc as Dictionary)["$defs"][key]
	if def.has("enum"):
		return def["enum"]
	if def.has("items") and (def["items"] as Dictionary).has("enum"):
		return def["items"]["enum"]
	var members: Array = []
	for option: Variant in def.get("oneOf", []):
		members.append(option)
	return members


## The rows of the first glossary table in the section whose header starts with
## `header`, each row as its cells.
func _table(header: Array) -> Array:
	var section := PlainSweep.section_text(PlainSweep.glossary_source(), SECTION)
	for table: Dictionary in PlainSweep.glossary_tables(section):
		var cells: Array = table["header"]
		if cells.size() >= header.size() and cells.slice(0, header.size()) == header:
			return table["rows"]
	return []


func _sorted(values: Array) -> Array:
	var copy := values.duplicate()
	copy.sort()
	return copy


func _assert_clean(text: String) -> void:
	for dump: String in DUMP_CHARS:
		(
			assert_str(text)
			. override_failure_message("summary leaks %s: %s" % [dump, text])
			. not_contains(dump)
		)


## A clause is a sentence: sentence case, and no raw field name or operator word.
func _assert_plain_sentence(text: String) -> void:
	for raw: String in [
		" lt ", " ge ", " le ", " gt ", " eq ", " ne ", "Multipl", "x1", "it is not the case"
	]:
		assert_str(text).override_failure_message("raw token '%s': %s" % [raw, text]).not_contains(
			raw
		)
	assert_bool(text.substr(0, 1) == text.substr(0, 1).to_upper()).is_true()
	assert_bool(PlainSweep.retired_hits(text, PlainSweep.retired_entries()).is_empty()).is_true()
