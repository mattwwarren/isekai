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
		(
			"When your last three verbs were dodge then strike then anything or "
			+ "dodge then strike then strike, increases dodge power by 1"
		)
	)
	_assert_clean(text)


func test_in_on_last_verbs_single_triple() -> void:
	var text := _with_when(
		{"field": "last_verbs", "op": "in", "value": [["strike", "strike", "strike"]]}
	)

	assert_str(text).is_equal(
		"When your last three verbs were strike then strike then strike, increases dodge power by 1"
	)
	_assert_clean(text)


func test_eq_on_last_verbs_with_a_nested_list_including_null() -> void:
	var text := _with_when(
		{"field": "last_verbs", "op": "eq", "value": [["strike", null, "strike"]]}
	)

	assert_str(text).contains("strike then anything then strike")
	_assert_clean(text)


func test_eq_on_last_verbs_with_a_flat_triple() -> void:
	var text := _with_when({"field": "last_verbs", "op": "eq", "value": ["dodge", "strike", null]})

	(
		assert_str(text)
		. is_equal(
			"When your last three verbs were dodge then strike then anything, increases dodge power by 1"
		)
	)
	_assert_clean(text)


func test_scalar_leaf_values_render_unchanged() -> void:
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 30})).is_equal(
		"When your HP is below 30%, increases dodge power by 1"
	)
	# The oracle wire delivers JSON numbers as floats, so this is the real shape.
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 30.0})).is_equal(
		"When your HP is below 30%, increases dodge power by 1"
	)
	assert_str(_with_when({"field": "target_kind", "op": "eq", "value": "hostile"})).is_equal(
		"When the target is an enemy, increases dodge power by 1"
	)
	assert_str(_with_when({"field": "hp_pct", "op": "lt", "value": 12.5})).is_equal(
		"When your HP is below 12.50%, increases dodge power by 1"
	)
	assert_str(_with_when({"field": "in_combat", "op": "eq", "value": true})).is_equal(
		"When certain conditions hold, increases dodge power by 1"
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
		assert_str(text).is_equal("When certain conditions hold, increases dodge power by 1")
		_assert_clean(text)

	var other_field := _with_when(
		{"field": "target_kind", "op": "in", "value": ["hostile", "neutral"]}
	)
	assert_str(other_field).is_equal(
		"When the target is an enemy or an NPC, increases dodge power by 1"
	)
	_assert_clean(other_field)


## Deliberate: a blank `field op ` clause reads worse than the word
## "conditional", so the empty string is the one scalar that does not render
## unchanged.
func test_empty_string_scalar_falls_back_to_conditional() -> void:
	var text := _with_when({"field": "target_kind", "op": "eq", "value": ""})

	assert_str(text).is_equal("When certain conditions hold, increases dodge power by 1")
	_assert_clean(text)


func test_tree_conditions_still_read_conditional() -> void:
	var leaf := {"field": "hp_pct", "op": "lt", "value": 30}
	var plain := "When your HP is below 30%, increases dodge power by 1"
	assert_str(_with_when({"all": [leaf]})).is_equal(plain)
	assert_str(_with_when({"any": [leaf]})).is_equal(plain)
	assert_str(_with_when({"not": leaf})).is_equal(
		"Unless your HP is below 30%, increases dodge power by 1"
	)


func test_no_when_adds_no_parenthetical() -> void:
	assert_str(_with_when(null)).is_equal("Increases dodge power by 1")


## RFC 0012 A6: a chain's window and a timed duration read in whole turns, "1
## turn" for one and "N turns" otherwise. Stated literally, as above.
func test_a_chain_window_reads_in_turns() -> void:
	assert_str(_chain(1)).is_equal("Dodge chains into strike within 1 turn")
	assert_str(_chain(3)).is_equal("Dodge chains into strike within 3 turns")
	_assert_clean(_chain(1))


func test_a_timed_duration_reads_in_turns() -> void:
	assert_str(_with_duration({"turns": 1})).is_equal("Increases dodge power by 1 for 1 turn")
	assert_str(_with_duration({"turns": 3})).is_equal("Increases dodge power by 1 for 3 turns")
	_assert_clean(_with_duration({"turns": 3}))


func test_while_and_instant_read_as_before() -> void:
	assert_str(_with_duration("while")).is_equal("Increases dodge power by 1 while held")
	assert_str(_with_duration("instant")).is_equal("Increases dodge power by 1")


## #751: a `shape` effect has no `target`, so it used to read as nothing and a
## shape-only offer's button ended `[]`. It now names the verb it rides and the
## damage type it marks, with no figures. Stated literally, as above.
func test_a_shape_reads_the_type_and_the_verb_it_rides() -> void:
	var cases: Array = [
		["persuade", "shock", "Persuade marks the tiles around it with shock"],
		["strike", "heat", "Strike marks the tiles around it with heat"],
		["dodge", "chill", "Dodge marks the tiles around it with chill"],
	]
	for case: Array in cases:
		var shape := TestSupport.make_shape_effect({"verb": case[0], "damage_type": case[1]})
		var text := EffectsSummary.summarize([shape])

		assert_str(text).is_equal(case[2])
		_assert_plain(text)


## `dark` and `light` are valid but reserved: they print as stored, no mapping.
func test_reserved_dark_and_light_render_verbatim_without_a_crash() -> void:
	var dark := EffectsSummary.summarize(
		[TestSupport.make_shape_effect({"verb": "parry", "damage_type": "dark"})]
	)
	var light := EffectsSummary.summarize(
		[TestSupport.make_shape_effect({"verb": "block", "damage_type": "light"})]
	)

	assert_str(dark).is_equal("Parry marks the tiles around it with dark")
	assert_str(light).is_equal("Block marks the tiles around it with light")
	_assert_plain(dark)
	_assert_plain(light)


## Loops the contract's own set, so a sixth damage type cannot fall silent.
func test_every_contract_damage_type_gets_a_clause() -> void:
	var damage_types: Array = ContractLoader.damage_types()
	assert_array(damage_types).is_not_empty()
	for damage_type: String in damage_types:
		var shape := TestSupport.make_shape_effect({"damage_type": damage_type})
		var text := EffectsSummary.summarize([shape])

		assert_str(text).is_not_empty()
		assert_str(text).contains(damage_type)
		assert_str(text.to_lower()).contains("dodge")
		_assert_plain(text)


func test_a_shape_reads_the_same_from_every_shape_fixture() -> void:
	var shapes := 0
	for path: String in ContractFixtures.fixture_paths(self, "effect", "valid"):
		var doc := ContractFixtures.load_doc(self, path)
		# The simple fixtures carry no `form` key, so `doc["form"]` would error.
		if doc.get("form", "") != "shape":
			continue
		shapes += 1
		var text := EffectsSummary.summarize([doc])

		assert_str(text).override_failure_message("%s reads blank" % path.get_file()).is_not_empty()
		assert_str(text.to_lower()).contains(String(doc["verb"]))
		assert_str(text).contains(String(doc["damage_type"]))
		_assert_plain(text)
	(
		assert_int(shapes)
		. override_failure_message("the sweep found %d shape fixtures, expected 5+" % shapes)
		. is_greater_equal(5)
	)


## D-VITALS: there is no stat screen. A shape's radius, intensity and duration
## are tuning, not the identity of the effect, so none of them reaches the line.
func test_a_shape_line_has_no_digits_and_no_stat_words() -> void:
	var shape := (
		TestSupport
		. make_shape_effect(
			{
				"verb": "strike",
				"damage_type": "heat",
				"radius": 12,
				"intensity": 100,
				"duration_ticks": 14000,
			}
		)
	)
	var text := EffectsSummary.summarize([shape])

	assert_str(text).is_not_empty()
	assert_str(text).contains("heat")
	for figure: String in ["12", "100", "14000"]:
		assert_str(text).not_contains(figure)
	for stat_word: String in ["radius", "intensity", "duration", "tick"]:
		assert_str(text.to_lower()).not_contains(stat_word)
	_assert_plain(text)


## D-TRUTH: a damage type is a closed tag, not a magic category.
func test_a_shape_line_avoids_magic_element_and_spell() -> void:
	var pairs: Array = [
		["persuade", "shock"],
		["strike", "heat"],
		["dodge", "chill"],
		["parry", "dark"],
		["block", "light"],
	]
	var texts: Array[String] = []
	for pair: Array in pairs:
		var shape := TestSupport.make_shape_effect({"verb": pair[0], "damage_type": pair[1]})
		texts.append(EffectsSummary.summarize([shape]))
	texts.append(EffectsSummary.summarize([{"form": "shape"}]))

	for text: String in texts:
		assert_str(text).is_not_empty()
		assert_str(text.to_lower()).contains("marks the tiles around")
		for banned: String in ["magic", "element", "spell"]:
			assert_str(text.to_lower()).not_contains(banned)


## A real offer cannot reach the fallback (the link validates the schema), but a
## partial effect in a test or a fixture must neither blank the line nor leak.
func test_a_malformed_shape_never_blanks_or_leaks() -> void:
	var no_verb := TestSupport.make_shape_effect()
	no_verb.erase("verb")
	var no_type := TestSupport.make_shape_effect()
	no_type.erase("damage_type")
	var effects: Array = [
		{"form": "shape"},
		no_verb,
		no_type,
		TestSupport.make_shape_effect({"verb": null}),
		TestSupport.make_shape_effect({"damage_type": null}),
		TestSupport.make_shape_effect({"verb": ""}),
		TestSupport.make_shape_effect({"verb": 5}),
		TestSupport.make_shape_effect({"damage_type": {"k": "v"}}),
		TestSupport.make_shape_effect({"damage_type": ["heat"]}),
	]
	for effect: Dictionary in effects:
		var text := EffectsSummary.summarize([effect])

		assert_str(text).is_equal("Marks the tiles around where it lands")
		_assert_clean(text)
		_assert_plain(text)


func test_a_shape_joins_with_other_clauses() -> void:
	var shape := TestSupport.make_shape_effect({"verb": "persuade", "damage_type": "shock"})
	var chain := {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1}

	assert_str(EffectsSummary.summarize([shape, chain])).is_equal(
		"Persuade marks the tiles around it with shock. " + "Dodge chains into strike within 1 turn"
	)

	var alone := EffectsSummary.summarize([shape])
	assert_str(alone).is_equal("Persuade marks the tiles around it with shock")
	assert_str(alone).not_contains(",")
	assert_str(alone).is_equal(alone.strip_edges())


## RFC 0015 B5 (#984): the chain, convert and aura forms are applied now, so the
## card reads them plainly and promises nothing the game does not deliver. The
## clauses carry none of `[ ] { } "`.
func test_chain_convert_and_aura_read_plainly() -> void:
	var convert := {"form": "convert", "from": "will", "to": "hp", "ratio": 0.35}
	var aura := {"form": "aura", "radius": 120, "disposition_delta": -0.3}

	var convert_text := EffectsSummary.summarize([convert])
	var aura_text := EffectsSummary.summarize([aura])

	assert_str(convert_text).is_equal("Turns will into HP at a rate of 0.35")
	assert_str(aura_text).is_equal("Makes every enemy and NPC within 120 pixels 0.30 friendlier")
	_assert_clean(convert_text)
	_assert_clean(aura_text)


## No form's clause carries the old "not applied" marker, so the assertion can fail
## for a chain, a convert or an aura as well as for the simple and shape clauses.
func test_no_form_carries_a_not_applied_marker() -> void:
	var simple := {"target": "verb.dodge.power", "op": "add", "value": 1, "duration": "instant"}
	var with_when := simple.duplicate()
	with_when["when"] = {"field": "hp_pct", "op": "lt", "value": 30}
	var shape := TestSupport.make_shape_effect()
	var chain := {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1}
	var convert := {"form": "convert", "from": "will", "to": "hp", "ratio": 0.35}
	var aura := {"form": "aura", "radius": 120, "disposition_delta": -0.3}

	for effect: Dictionary in [simple, with_when, shape, chain, convert, aura]:
		assert_str(EffectsSummary.summarize([effect])).not_contains("not applied")


## A chain clause joins a simple clause plainly, with no marker.
func test_a_mixed_summary_joins_a_simple_and_a_chain_clause_plainly() -> void:
	var simple := {"target": "verb.dodge.power", "op": "add", "value": 1, "duration": "instant"}
	var chain := {"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1}

	assert_str(EffectsSummary.summarize([simple, chain])).is_equal(
		"Increases dodge power by 1. Dodge chains into strike within 1 turn"
	)


## #771: a card states what a skill costs as well as what it does. `{}` and
## `{"mana": 0}` read the same, as `EffectInterpreter._mana_cost` treats them.
func test_summarize_skill_appends_a_positive_mana_cost() -> void:
	var simple := {"target": "verb.dodge.power", "op": "add", "value": 1, "duration": "instant"}

	(
		assert_str(EffectsSummary.summarize_skill({"effects": [simple], "costs": {"mana": 12}}))
		. is_equal("Increases dodge power by 1  •  12 mana")
	)
	(
		assert_str(EffectsSummary.summarize_skill({"effects": [simple], "costs": {"mana": 6.5}}))
		. is_equal("Increases dodge power by 1  •  6.50 mana")
	)
	for costs: Variant in [{}, {"mana": 0}, null, "mana", 12]:
		assert_str(EffectsSummary.summarize_skill({"effects": [simple], "costs": costs})).is_equal(
			"Increases dodge power by 1"
		)
	assert_str(EffectsSummary.summarize_skill({"effects": [simple]})).is_equal(
		"Increases dodge power by 1"
	)
	assert_str(EffectsSummary.summarize_skill({"effects": [], "costs": {"mana": 3}})).is_equal(
		"3 mana"
	)


func test_summarize_skill_with_no_readable_effects_is_empty() -> void:
	assert_str(EffectsSummary.summarize_skill({"effects": [{"target": ""}]})).is_empty()
	assert_str(EffectsSummary.summarize_skill({})).is_empty()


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


## A shape line is `_assert_clean` and also plain: no figure, no stat word and
## none of the words D-TRUTH keeps off a damage type.
func _assert_plain(text: String) -> void:
	_assert_clean(text)
	var digit := RegEx.create_from_string("[0-9]")
	(
		assert_bool(digit.search(text) == null)
		. override_failure_message("summary carries a digit: %s" % text)
		. is_true()
	)
	for word: String in ["radius", "intensity", "duration", "tick", "magic", "element", "spell"]:
		(
			assert_str(text.to_lower())
			. override_failure_message("summary names '%s': %s" % [word, text])
			. not_contains(word)
		)
