extends GdUnitTestSuite

# RFC 0018 B2 (proposal D-MARKS): what a skill's sigil is. `SkillSigil.compose` reads the skill
# document and `MotifCatalog`, and asks `MarkCatalog` whether a verb has a mark and `ContractLoader`
# for the form list. It makes no oracle request, and no verb or form name is restated here.
#
# Fixtures only, no model, no network (D-LLM).

const UI_FILES := [
	"res://ui/skill_sigil.gd",
	"res://ui/sigil_frames.gd",
	"res://ui/sigil_view.gd",
	"res://ui/sigil_button.gd",
]


func before_test() -> void:
	MotifCatalog.clear_mined()


func after_test() -> void:
	MotifCatalog.clear_mined()
	TestSupport.assert_input_flag_clear(self)


func _compose_trigger(trigger: String, effects: Array = []) -> Dictionary:
	var skill := TestSupport.make_skill({"trigger": trigger})
	if not effects.is_empty():
		skill["effects"] = effects
	return SkillSigil.compose(skill)


func _form_effect(form: String) -> Dictionary:
	match form:
		"chain":
			return EffectSupport.chain("dodge", "strike", 2)
		"convert":
			return EffectSupport.convert("heat", "cold", 0.5)
		"aura":
			return EffectSupport.aura(3.0, 1.0)
		"shape":
			return TestSupport.make_shape_effect()
	return EffectSupport.effect("verb.dodge.cooldown_turns", "add", 1)


func test_ten_shipped_motifs_compose_to_ten_distinct_sigils() -> void:
	var ids := MotifCatalog.motif_ids()
	assert_int(ids.size()).is_equal(10)
	var signatures := {}
	for id: String in ids:
		signatures[SkillSigil.signature(_compose_trigger(id))] = true
	assert_int(signatures.size()).is_equal(10)


func test_pinned_shipped_motif_sigils() -> void:
	var strike := _compose_trigger("dodge_then_strike")
	assert_array(strike["marks"]).is_equal(["dodge", "strike"])
	assert_str(strike["modifier"]).is_empty()
	assert_bool(strike["fallback"]).is_false()

	var burst := _compose_trigger("dodge_burst")
	assert_array(burst["marks"]).is_equal(["dodge"])
	assert_str(burst["modifier"]).is_equal(SkillSigil.COUNT)
	assert_int(burst["count"]).is_equal(3)

	for id: String in ["dodge_low_hp", "crowd_intimidate"]:
		assert_str(_compose_trigger(id)["modifier"]).is_equal(SkillSigil.CONDITION)
	var sweep := _compose_trigger("jump_over_sweep")
	assert_array(sweep["marks"]).is_equal(["jump"])
	assert_str(sweep["modifier"]).is_equal(SkillSigil.CONDITION)


func test_every_composed_mark_has_a_mark_of_its_own() -> void:
	for id: String in MotifCatalog.motif_ids():
		var sigil := _compose_trigger(id)
		for key: String in sigil["marks"]:
			assert_bool(MarkCatalog.has_mark(key)).is_true()
		if not str(sigil["modifier"]).is_empty():
			assert_array(MarkCatalog.modifier_keys()).contains([sigil["modifier"]])


func test_each_of_the_five_effect_forms_has_its_own_frame() -> void:
	var frames := {}
	for form: String in ["simple", "chain", "convert", "aura", "shape"]:
		var sigil := _compose_trigger("dodge_then_strike", [_form_effect(form)])
		frames[sigil["frame"]] = true
		assert_str(sigil["frame"]).is_equal(form)
	assert_int(frames.size()).is_equal(5)
	assert_array(SkillSigil.forms()).is_equal(["simple"] + ContractLoader.effect_forms())
	assert_int(SkillSigil.forms().size()).is_equal(5)


func test_a_skill_with_several_effects_uses_the_first_effects_frame() -> void:
	var paths := ContractFixtures.fixture_paths(self, "skill", "valid")
	var social := ""
	for path: String in paths:
		if path.ends_with("03_social.json"):
			social = path
	assert_str(social).is_not_empty()
	var doc := ContractFixtures.load_doc(self, social)
	var effects: Array = doc["effects"]
	var first_form := str(effects[0].get("form", SkillSigil.SIMPLE))
	assert_str(SkillSigil.compose(doc)["frame"]).is_equal(first_form)

	var reordered: Array = [_form_effect("convert"), _form_effect("simple")]
	assert_str(_compose_trigger("dodge_burst", reordered)["frame"]).is_equal("convert")
	var shape_first: Array = [_form_effect("shape"), _form_effect("aura")]
	assert_str(_compose_trigger("dodge_burst", shape_first)["frame"]).is_equal("shape")


func test_an_unresolvable_trigger_shows_the_fallback_and_never_an_empty_frame() -> void:
	var cases := ["motif:persuade-after-observe", "", "mined:never-registered"]
	for trigger: String in cases:
		var sigil := _compose_trigger(trigger)
		assert_bool(sigil["fallback"]).is_true()
		assert_array(sigil["marks"]).is_equal([SkillSigil.FALLBACK])
		assert_str(sigil["frame"]).is_not_empty()
		(
			assert_bool(
				(
					VerbMark
					. plan(MarkCatalog.strokes_for(sigil["marks"][0]), Vector2.ZERO, 16.0)
					. is_empty()
				)
			)
			. is_false()
		)

	var aura := _compose_trigger("", [_form_effect("aura")])
	assert_bool(aura["fallback"]).is_true()
	assert_str(aura["frame"]).is_equal("aura")


func test_a_registered_mined_motif_that_cannot_be_drawn_falls_back_too() -> void:
	# Each mined document is registered, so it resolves through MotifCatalog and only the composer
	# can refuse it. Registration checks the id prefix alone, so kind and steps are not screened.
	var frequency: Dictionary = MotifCatalog.document_for("dodge_burst").duplicate(true)
	frequency["id"] = "mined:unknown-verb"
	frequency["pattern"]["verb"] = "not_a_verb"
	var unknown_kind: Dictionary = MotifCatalog.document_for("dodge_burst").duplicate(true)
	unknown_kind["id"] = "mined:unknown-kind"
	unknown_kind["kind"] = "rhythm"
	var empty_steps: Dictionary = MotifCatalog.document_for("dodge_then_strike").duplicate(true)
	empty_steps["id"] = "mined:no-steps"
	empty_steps["pattern"]["steps"] = []
	for doc: Dictionary in [frequency, unknown_kind, empty_steps]:
		assert_bool(MotifCatalog.register_mined(doc)).is_true()
		var sigil := _compose_trigger(str(doc["id"]), [_form_effect("convert")])
		assert_bool(sigil["fallback"]).is_true()
		assert_array(sigil["marks"]).is_equal([SkillSigil.FALLBACK])
		assert_str(sigil["frame"]).is_equal("convert")


func test_a_malformed_or_missing_effects_array_defaults_to_the_simple_frame() -> void:
	var skill := TestSupport.make_skill({"trigger": "dodge_burst"})
	skill.erase("effects")
	assert_str(SkillSigil.compose(skill)["frame"]).is_equal(SkillSigil.SIMPLE)
	skill["effects"] = []
	assert_str(SkillSigil.compose(skill)["frame"]).is_equal(SkillSigil.SIMPLE)
	skill["effects"] = ["not a dictionary"]
	assert_str(SkillSigil.compose(skill)["frame"]).is_equal(SkillSigil.SIMPLE)
	skill["effects"] = [{"form": "zigzag"}]
	assert_str(SkillSigil.compose(skill)["frame"]).is_equal(SkillSigil.SIMPLE)


func test_compose_does_not_mutate_the_skill_or_the_catalogs() -> void:
	var skill := TestSupport.make_skill({"trigger": "dodge_then_strike"})
	var before := skill.duplicate(true)
	var marks_before := MarkCatalog.modifier_keys().duplicate(true)
	SkillSigil.compose(skill)
	assert_dict(skill).is_equal(before)
	assert_array(MarkCatalog.modifier_keys()).is_equal(marks_before)


func test_is_skill_needs_a_trigger_and_an_effects_array() -> void:
	assert_bool(SkillSigil.is_skill(TestSupport.make_skill())).is_true()
	var bare := TestSupport.make_skill()
	bare.erase("trigger")
	assert_bool(SkillSigil.is_skill(bare)).is_false()
	assert_bool(SkillSigil.is_skill({"name": "Bare"})).is_false()


func test_composer_sources_make_no_oracle_request_and_read_only_the_two_catalogues_and_the_loader(
) -> void:
	var forbidden := RegEx.create_from_string(
		"\\bOracleLink\\b|\\brpc(_id)?\\(|HTTPRequest|WebSocket|\\.request\\("
	)
	var autoloads := _autoload_names()
	for path: String in UI_FILES:
		var text := FileAccess.get_file_as_string(path)
		assert_str(text).is_not_empty()
		assert_array(SourceSweep.code_lines_matching(text, forbidden)).is_empty()
		for name: String in autoloads:
			if name in ["MotifCatalog", "MarkCatalog", "ContractLoader"]:
				continue
			var used := RegEx.create_from_string("\\b%s\\b" % name)
			assert_array(SourceSweep.code_lines_matching(text, used)).is_empty()

	# The self-check: the patterns do flag what they should and ignore a comment.
	(
		assert_array(SourceSweep.code_lines_matching("var x = OracleLink.ask()", forbidden))
		. is_not_empty()
	)
	(
		assert_array(
			SourceSweep.code_lines_matching("# OracleLink is named in a comment", forbidden)
		)
		. is_empty()
	)
	var sample := RegEx.create_from_string("\\bSkillLedger\\b")
	(
		assert_array(SourceSweep.code_lines_matching("var s = SkillLedger.skills_for(id)", sample))
		. is_not_empty()
	)


func test_no_verb_literal_is_restated_in_the_sigil_sources() -> void:
	var verbs: Array = ContractLoader.verbs()
	for path: String in UI_FILES:
		var text := FileAccess.get_file_as_string(path)
		for verb: String in verbs:
			var quoted := RegEx.create_from_string("\"%s\"|'%s'" % [verb, verb])
			assert_array(SourceSweep.code_lines_matching(text, quoted)).is_empty()


## Every autoload name in `res://project.godot`'s `[autoload]` section.
func _autoload_names() -> Array[String]:
	var names: Array[String] = []
	var in_section := false
	for line: String in FileAccess.get_file_as_string("res://project.godot").split("\n"):
		var trimmed := line.strip_edges()
		if trimmed.begins_with("["):
			in_section = trimmed == "[autoload]"
			continue
		if in_section and "=" in trimmed:
			names.append(trimmed.split("=")[0].strip_edges())
	return names
