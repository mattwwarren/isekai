extends GdUnitTestSuite

# The game side must reach the same verdict as the oracle on every golden
# fixture; CI diffs the two pass/fail matrices (RFC 0001, Epic I).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_event_fixtures() -> void:
	_assert_fixture_verdicts("event")


func test_motif_fixtures() -> void:
	_assert_fixture_verdicts("motif")


func test_effect_fixtures() -> void:
	_assert_fixture_verdicts("effect")


func test_skill_fixtures() -> void:
	_assert_fixture_verdicts("skill")


func test_floor_fixtures() -> void:
	_assert_fixture_verdicts("floor")


func test_decay_debt_fixtures() -> void:
	_assert_fixture_verdicts("decay_debt")


func test_decay_distribution_fixtures() -> void:
	_assert_fixture_verdicts("decay_distribution")


func test_link_message_fixtures() -> void:
	_assert_fixture_verdicts("link_message")


func test_backlash_fixtures() -> void:
	_assert_fixture_verdicts("backlash")


## Named alongside the generic sweep above, not instead of it: 07_grant_no_optionals
## is the one fixture captured from the oracle's serializer rather than hand-written,
## so it is the only proof the game accepts what the oracle actually sends. Every
## grant frame was rejected here until #104 stopped emitting `taught_by: null` and
## an explicit null for the pool entry under `costs`; a sweep that says "one of
## twenty-nine files" would not
## name the frame that broke.
func test_a_grant_frame_with_absent_optionals_is_accepted() -> void:
	var path := (
		"%s/fixtures/link_message/valid/07_grant_no_optionals.json" % ContractLoader.contract_dir()
	)

	var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

	(
		assert_array(errors)
		. override_failure_message("captured grant frame should be accepted, got %s" % str(errors))
		. is_empty()
	)


## `calm_bonus` is the vitals object's one optional figure (D-CALM, RFC 0006 S1):
## a bonus over the base meditation depth, so an absent key and an explicit 0.0
## are the same answer and neither is zero depth. Named beside the sweep above
## for the grant frame's reason — a sweep that says "one of thirty-seven files"
## cannot say which distinction broke, and absent-versus-zero is precisely a
## distinction only a named test states.
func test_the_vitals_fixtures_carrying_calm_are_accepted() -> void:
	var file_names := [
		"20_refresh_with_calm.json",
		"21_refresh_vitals_omitting_calm.json",
		"22_refresh_vitals_calm_zero.json",
	]

	for file_name in file_names:
		var path := (
			"%s/fixtures/link_message/valid/%s" % [ContractLoader.contract_dir(), file_name]
		)

		var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

		(
			assert_array(errors)
			. override_failure_message("%s should be accepted, got %s" % [file_name, str(errors)])
			. is_empty()
		)


## The other side of the same field: a negative bonus, a non-number, an explicit
## null, the near-miss key `calm`, and a vitals naming calm alone — making calm
## optional must not loosen the three pool bonuses that still travel together.
func test_the_vitals_fixtures_breaking_the_calm_grammar_are_rejected() -> void:
	var file_names := [
		"16_refresh_vitals_calm_negative.json",
		"17_refresh_vitals_calm_not_a_number.json",
		"18_refresh_vitals_calm_null.json",
		"19_refresh_vitals_unknown_key.json",
		"20_refresh_vitals_calm_alone.json",
	]

	for file_name in file_names:
		var path := (
			"%s/fixtures/link_message/invalid/%s" % [ContractLoader.contract_dir(), file_name]
		)

		var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

		(
			assert_array(errors)
			. override_failure_message("%s should be rejected, got no errors" % file_name)
			. is_not_empty()
		)


## _validate_red's rejection branches (D-RED) have no coverage anywhere else:
## the fixture sweep above only ever feeds it well-formed `red` objects.
## Mutating a captured valid one keeps each case sparse and targeted instead
## of hand-inventing a whole event document per case.
func test_red_missing_a_required_key_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = _load_doc(path)
	(doc["ctx"]["red"] as Dictionary).erase("chance")

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red missing chance should be rejected, got no errors")
		. is_not_empty()
	)


func test_red_chance_above_one_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = _load_doc(path)
	doc["ctx"]["red"]["chance"] = 1.4

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red.chance above 1 should be rejected, got no errors")
		. is_not_empty()
	)


func test_red_deficit_pct_above_max_is_rejected() -> void:
	var path := "%s/fixtures/event/valid/07_red_success.json" % ContractLoader.contract_dir()
	var doc: Dictionary = _load_doc(path)
	doc["ctx"]["red"]["deficit_pct"] = 150.0

	var errors: Array = ContractLoader.validate("event", doc)

	(
		assert_array(errors)
		. override_failure_message("red.deficit_pct above 100 should be rejected, got no errors")
		. is_not_empty()
	)


func test_verb_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.verbs()).has_size(13)


func test_target_path_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.target_paths()).has_size(76)


func test_unknown_doc_type_is_rejected() -> void:
	assert_array(ContractLoader.validate("nonexistent", {})).is_not_empty()


func test_contract_root_defaults_to_the_sibling_contract_directory() -> void:
	var loader: Node = ContractLoader.get_script().new()
	var expected: String = (
		"%s/contract" % ProjectSettings.globalize_path("res://").get_base_dir().get_base_dir()
	)
	var resolved: String = String(loader.call("_resolve_contract_dir"))
	loader.free()
	assert_str(resolved).is_equal(expected)


func test_contract_root_setting_overrides_the_fallback() -> void:
	var previous: Variant = ProjectSettings.get_setting(ContractLoader.CONTRACT_ROOT_SETTING, "")
	var configured := "/tmp/isekai-contract-root"
	ProjectSettings.set_setting(ContractLoader.CONTRACT_ROOT_SETTING, configured)
	var loader: Node = ContractLoader.get_script().new()
	var resolved: String = String(loader.call("_resolve_contract_dir"))
	loader.free()
	ProjectSettings.set_setting(ContractLoader.CONTRACT_ROOT_SETTING, previous)
	assert_str(resolved).is_equal(configured)


## Game-side mirror of the oracle's MIRRORED_ENUMS parametrized test
## (test_fixtures.py): common.json's $defs is the source of truth, so every
## loaded vocabulary array must report the same member set as its schema enum.
func test_enums_mirror_the_schema() -> void:
	var schema_path := "%s/schema/common.json" % ContractLoader.contract_dir()
	var file := FileAccess.open(schema_path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % schema_path).is_true()
	if file == null:
		return
	var schema: Dictionary = JSON.parse_string(file.get_as_text())
	var defs: Dictionary = schema["$defs"]

	var cases := [
		["verb", ContractLoader.verbs()],
		["target_path", ContractLoader.target_paths()],
		["outcome", ContractLoader.outcomes()],
		["target_kind", ContractLoader.target_kinds()],
		["decay_class", ContractLoader.decay_classes()],
		["motif_kind", ContractLoader.motif_kinds()],
		["effect_op", ContractLoader.effect_ops()],
		["condition_op", ContractLoader.condition_ops()],
		["effect_form", ContractLoader.effect_forms()],
		["backlash_op", ContractLoader.backlash_ops()],
		["room_kind", ContractLoader.room_kinds()],
		["floor_event_kind", ContractLoader.floor_event_kinds()],
		["actor_kind", ContractLoader.actor_kinds()],
		["rumor_about", ContractLoader.rumor_abouts()],
	]
	for case in cases:
		var defs_key: String = case[0]
		var loaded: Array = case[1]
		var expected: Array = defs[defs_key]["enum"]
		(
			assert_array(loaded)
			. override_failure_message(
				"%s: expected %s, got %s" % [defs_key, str(expected), str(loaded)]
			)
			. contains_exactly_in_any_order(expected)
		)

	var expected_durations: Array = defs["duration"]["oneOf"][0]["enum"]
	(
		assert_array(ContractLoader.duration_strings())
		. override_failure_message(
			(
				"duration: expected %s, got %s"
				% [str(expected_durations), str(ContractLoader.duration_strings())]
			)
		)
		. contains_exactly_in_any_order(expected_durations)
	)


func _assert_fixture_verdicts(doc_type: String) -> void:
	var valid_paths := _fixture_paths(doc_type, "valid")
	assert_int(valid_paths.size()).is_greater(0)
	for path in valid_paths:
		var errors: Array = ContractLoader.validate(doc_type, _load_doc(path))
		(
			assert_array(errors)
			. override_failure_message(
				"%s should be accepted, got %s" % [path.get_file(), str(errors)]
			)
			. is_empty()
		)

	var invalid_paths := _fixture_paths(doc_type, "invalid")
	assert_int(invalid_paths.size()).is_greater(0)
	for path in invalid_paths:
		var errors: Array = ContractLoader.validate(doc_type, _load_doc(path))
		(
			assert_array(errors)
			. override_failure_message("%s should be rejected, got no errors" % path.get_file())
			. is_not_empty()
		)


func _fixture_paths(doc_type: String, kind: String) -> Array:
	var dir_path := "%s/fixtures/%s/%s" % [ContractLoader.contract_dir(), doc_type, kind]
	var dir := DirAccess.open(dir_path)
	assert_bool(dir != null).override_failure_message("no fixture dir at %s" % dir_path).is_true()
	if dir == null:
		return []
	var paths: Array = []
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			paths.append("%s/%s" % [dir_path, file_name])
	paths.sort()
	return paths


func _load_doc(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	(
		assert_bool(parsed is Dictionary)
		. override_failure_message("%s is not an object" % path)
		. is_true()
	)
	if not parsed is Dictionary:
		return {}
	return parsed
