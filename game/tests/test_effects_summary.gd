extends GdUnitTestSuite

## `EffectsSummary` reads a leaf condition for the level-up menu without the
## player seeing the wire shape (#660). A `last_verbs` value is a list of verb
## triples, and the menu used to print that list verbatim, brackets, quotes and
## `<null>` included.
##
## Pure static suite: no arena, no link. The expected strings are written out
## literally, so this is a second reading of the grammar rather than an echo of
## the renderer.

const _DUMP_CHARS: Array[String] = ["[", "]", "{", "}", '"', "<null>"]


func test_in_on_last_verbs_spells_alternatives_as_sequences() -> void:
	var text := _with_when(
		{
			"field": "last_verbs",
			"op": "in",
			"value": [["dodge", "strike", null], ["dodge", "strike", "strike"]],
		}
	)

	assert_str(text).is_equal(
		"verb.dodge.power +1 (last_verbs in dodge > strike > _ or dodge > strike > strike)"
	)
	_assert_clean(text)


func test_in_on_last_verbs_single_triple() -> void:
	var text := _with_when(
		{"field": "last_verbs", "op": "in", "value": [["strike", "strike", "strike"]]}
	)

	assert_str(text).is_equal("verb.dodge.power +1 (last_verbs in strike > strike > strike)")
	_assert_clean(text)


func test_eq_on_last_verbs_with_a_nested_list_including_null() -> void:
	var text := _with_when(
		{"field": "last_verbs", "op": "eq", "value": [["strike", null, "strike"]]}
	)

	assert_str(text).contains("strike > _ > strike")
	_assert_clean(text)


func test_eq_on_last_verbs_with_a_flat_triple() -> void:
	var text := _with_when({"field": "last_verbs", "op": "eq", "value": ["dodge", "strike", null]})

	assert_str(text).is_equal("verb.dodge.power +1 (last_verbs eq dodge > strike > _)")
	_assert_clean(text)


func test_scalar_leaf_values_render_unchanged() -> void:
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 30})).is_equal(
		"verb.dodge.power +1 (hp_pct lt 30)"
	)
	# The oracle wire delivers JSON numbers as floats, so this is the real shape.
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 30.0})).is_equal(
		"verb.dodge.power +1 (hp_pct lt 30.0)"
	)
	assert_str(_with_when({"field": "target_kind", "op": "eq", "value": "hostile"})).is_equal(
		"verb.dodge.power +1 (target_kind eq hostile)"
	)
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 0.5})).is_equal(
		"verb.dodge.power +1 (hp_pct lt %s)" % str(0.5)
	)
	assert_str(_with_when({"field": "in_combat", "op": "eq", "value": true})).is_equal(
		"verb.dodge.power +1 (in_combat eq true)"
	)


func test_non_scalar_values_fall_back_to_conditional() -> void:
	var values: Array = [
		{"k": "v"},
		null,
		[["strike", "strike"]],
		# All-or-nothing: one bad alternative makes the whole value unrenderable,
		# never a partial `last_verbs in strike > strike > strike`.
		[["strike", "strike", "strike"], ["strike"]],
		[1, 2, 3],
		[],
	]
	for value: Variant in values:
		var text := _with_when({"field": "last_verbs", "op": "in", "value": value})
		assert_str(text).is_equal("verb.dodge.power +1 (conditional)")
		_assert_clean(text)

	var other_field := _with_when(
		{"field": "target_kind", "op": "in", "value": ["hostile", "neutral"]}
	)
	assert_str(other_field).is_equal("verb.dodge.power +1 (conditional)")
	_assert_clean(other_field)


## Deliberate: a blank `field op ` clause reads worse than the word
## "conditional", so the empty string is the one scalar that does not render
## unchanged.
func test_empty_string_scalar_falls_back_to_conditional() -> void:
	var text := _with_when({"field": "target_kind", "op": "eq", "value": ""})

	assert_str(text).is_equal("verb.dodge.power +1 (conditional)")
	_assert_clean(text)


func test_tree_conditions_still_read_conditional() -> void:
	var leaf := {"field": "hp_pct", "op": "lt", "value": 30}
	for tree: Dictionary in [{"all": [leaf]}, {"any": [leaf]}, {"not": leaf}]:
		assert_str(_with_when(tree)).is_equal("verb.dodge.power +1 (conditional)")


func test_no_when_adds_no_parenthetical() -> void:
	assert_str(_with_when(null)).is_equal("verb.dodge.power +1")


## RFC 0012 A6: a chain's window and a timed duration read in whole turns, "1
## turn" for one and "N turns" otherwise. Stated literally, as above.
func test_a_chain_window_reads_in_turns() -> void:
	assert_str(_chain(1)).is_equal("dodge chains into strike within 1 turn")
	assert_str(_chain(3)).is_equal("dodge chains into strike within 3 turns")
	_assert_clean(_chain(1))


func test_a_timed_duration_reads_in_turns() -> void:
	assert_str(_with_duration({"turns": 1})).is_equal("verb.dodge.power +1 for 1 turn")
	assert_str(_with_duration({"turns": 3})).is_equal("verb.dodge.power +1 for 3 turns")
	_assert_clean(_with_duration({"turns": 3}))


func test_while_and_instant_read_as_before() -> void:
	assert_str(_with_duration("while")).is_equal("verb.dodge.power +1 while held")
	assert_str(_with_duration("instant")).is_equal("verb.dodge.power +1")


## `EffectsSummary.VERB_TRIPLE_LEN` aliases the contract's width; this guards
## the alias. The next test pins the width itself to `event.json`.
func test_verb_triple_width_matches_the_contract_loader() -> void:
	assert_int(EffectsSummary.VERB_TRIPLE_LEN).is_equal(ContractLoader.LAST_VERBS_LEN)


## The `last_verbs` field name and width the game reads from `ContractLoader`
## are the ones `event.json` pins: a rename or a resize on either side fails
## here, not in some consumer that happened to restate one of them. (Lives in
## this suite because `test_contract_loader.gd` once sat at the 1000-line gdlint cap.)
func test_last_verbs_field_name_and_width_match_the_event_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/event.json" % ContractLoader.contract_dir()
	)
	var ctx_def: Dictionary = {}
	for key: String in schema["$defs"]:
		var def: Dictionary = schema["$defs"][key]
		if def.has("properties") and (def["properties"] as Dictionary).has("last_verbs"):
			ctx_def = def
	(
		assert_bool(ctx_def.is_empty())
		. override_failure_message("no event.json $defs entry has a last_verbs property")
		. is_false()
	)
	var props: Dictionary = ctx_def["properties"]
	assert_str(ContractLoader.LAST_VERBS_FIELD).is_equal("last_verbs")
	assert_bool(props.has(ContractLoader.LAST_VERBS_FIELD)).is_true()
	assert_array(ctx_def["required"]).contains([ContractLoader.LAST_VERBS_FIELD])
	var prop: Dictionary = props[ContractLoader.LAST_VERBS_FIELD]
	assert_int(int(prop["minItems"])).is_equal(ContractLoader.LAST_VERBS_LEN)
	assert_int(int(prop["maxItems"])).is_equal(ContractLoader.LAST_VERBS_LEN)


## The refusal text names the field. These literals are deliberate: they pin
## the rendered message independently of the constant it is built from.
func test_a_ctx_last_verbs_of_the_wrong_width_is_refused_naming_the_field() -> void:
	var doc: Dictionary = _strike_hit_event()
	doc["ctx"]["last_verbs"] = [null, null]

	var errors: Array = ContractLoader.validate("event", doc)

	assert_array(errors).contains(["event.ctx.last_verbs: expected 3 entries"])


func test_a_ctx_last_verbs_that_is_not_an_array_or_names_a_non_verb_is_refused() -> void:
	var not_array: Dictionary = _strike_hit_event()
	not_array["ctx"]["last_verbs"] = "strike"
	var bogus: Dictionary = _strike_hit_event()
	bogus["ctx"]["last_verbs"] = ["bogus", null, null]

	assert_array(ContractLoader.validate("event", not_array)).contains(
		["event.ctx.last_verbs: expected an array"]
	)
	assert_array(ContractLoader.validate("event", bogus)).contains(
		["event.ctx.last_verbs: bogus is not a verb"]
	)


func _strike_hit_event() -> Dictionary:
	var path := "%s/fixtures/event/valid/01_strike_hit.json" % ContractLoader.contract_dir()
	var parsed: Variant = ContractLoader.read_json(path)
	assert_bool(parsed is Dictionary).override_failure_message("cannot read %s" % path).is_true()
	return parsed if parsed is Dictionary else {}


func _with_when(when: Variant) -> String:
	return (
		EffectsSummary
		. summarize(
			[
				{
					"target": "verb.dodge.power",
					"op": "add",
					"value": 1,
					"duration": "instant",
					"when": when,
				}
			]
		)
	)


func _assert_clean(text: String) -> void:
	for dump_char in _DUMP_CHARS:
		(
			assert_str(text)
			. override_failure_message("summary leaks %s: %s" % [dump_char, text])
			. not_contains(dump_char)
		)


func _chain(window_turns: int) -> String:
	return EffectsSummary.summarize(
		[{"form": "chain", "from": "dodge", "to": "strike", "window_turns": window_turns}]
	)


func _with_duration(duration: Variant) -> String:
	return (
		EffectsSummary
		. summarize(
			[
				{
					"target": "verb.dodge.power",
					"op": "add",
					"value": 1,
					"duration": duration,
					"when": null,
				}
			]
		)
	)
