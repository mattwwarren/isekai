extends GdUnitTestSuite

## `refresh.skills` (#784): the absolute proficiency of the skills a body holds,
## a list of `{id, proficiency}` objects with at least one entry, each
## proficiency a percent in [0, 100], requiring the refresh's `actor`. Each id
## appears at most once; JSON Schema cannot compare items by a key, so the
## game's refresh check refuses a repeat itself (`SKILLS_DUPLICATE_ID`), and
## that fixture lives in the flat `contract/fixtures/skills_duplicate_id/`
## directory, judged by name rather than by the matrix. The generic sweep in
## `test_contract_link_message.gd` already asserts every fixture's verdict; this
## suite pins why each new one is judged as it is.

const DUPLICATE_HINT := "add the duplicate-id refresh frame; see contract/README.md"
const WHERE := "link_message.payload"


func test_the_skills_refreshes_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["73_refresh_with_skills.json", "75_refresh_skills_at_bounds.json"], true
	)


func test_the_invalid_skills_refreshes_are_refused() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"108_refresh_skills_without_actor.json",
				"109_refresh_skills_null.json",
				"110_refresh_skills_empty.json",
				"111_refresh_skills_entry_missing_proficiency.json",
				"112_refresh_skills_proficiency_above_100.json",
				"113_refresh_skills_proficiency_negative.json",
				"114_refresh_skills_entry_unknown_key.json",
				"115_refresh_skills_entry_id_empty.json",
			],
			false
		)
	)


func test_skills_without_an_actor_needs_the_actor() -> void:
	assert_array(_errors("108_refresh_skills_without_actor.json")).is_equal(
		["%s: skills needs the actor it grew on" % WHERE]
	)


func test_a_null_skills_is_not_an_array() -> void:
	assert_array(_errors("109_refresh_skills_null.json")).is_equal(
		["%s.skills: expected an array" % WHERE]
	)


func test_an_empty_skills_is_refused() -> void:
	assert_array(_errors("110_refresh_skills_empty.json")).is_equal(
		["%s.skills: expected at least one entry" % WHERE]
	)


func test_an_entry_missing_its_proficiency_is_refused() -> void:
	assert_array(_errors("111_refresh_skills_entry_missing_proficiency.json")).is_equal(
		["%s.skills[0]: missing required key proficiency" % WHERE]
	)


func test_a_proficiency_outside_the_percent_range_is_refused() -> void:
	for file_name: String in [
		"112_refresh_skills_proficiency_above_100.json",
		"113_refresh_skills_proficiency_negative.json",
	]:
		assert_array(_errors(file_name)).is_equal(
			["%s.skills[0].proficiency: outside [0.0, 100.0]" % WHERE]
		)


func test_an_entry_with_an_unknown_key_is_refused() -> void:
	assert_array(_errors("114_refresh_skills_entry_unknown_key.json")).is_equal(
		["%s.skills[0]: unexpected key name" % WHERE]
	)


func test_an_entry_with_an_empty_id_is_refused() -> void:
	assert_array(_errors("115_refresh_skills_entry_id_empty.json")).is_equal(
		["%s.skills[0].id: expected a non-empty string" % WHERE]
	)


func test_a_repeated_id_is_refused_naming_it() -> void:
	var frame := ContractFixtures.skills_duplicate_id_fixture(
		self, ContractFixtures.SKILLS_DUPLICATE_ID_FILE
	)

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["%s.skills: %s (skill:tide-step)" % [WHERE, ContractLinkChecks.SKILLS_DUPLICATE_ID]]
	)


func test_the_skills_duplicate_id_directory_holds_only_the_one_frame() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.SKILLS_DUPLICATE_ID_DIR,
		ContractFixtures.SKILLS_DUPLICATE_ID_FILE,
		DUPLICATE_HINT
	)


func test_the_duplicate_code_and_the_field_name_are_pinned() -> void:
	assert_str(ContractLinkChecks.SKILLS_DUPLICATE_ID).is_equal("skills_duplicate_id")
	assert_str(ContractLinkChecks.SKILLS_FIELD).is_equal("skills")


## The game never ships link_message.json, so this reads it from the repo like
## `test_contract_link_grant_motif.gd` does.
func test_the_schema_names_skills_as_an_optional_refresh_key() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var refresh: Dictionary = schema["$defs"]["refresh"]
	assert_bool(refresh["properties"].has(ContractLinkChecks.SKILLS_FIELD)).is_true()
	assert_int(int(refresh["properties"][ContractLinkChecks.SKILLS_FIELD]["minItems"])).is_equal(1)
	assert_array(refresh["required"]).not_contains([ContractLinkChecks.SKILLS_FIELD])
	assert_array(refresh["dependentRequired"][ContractLinkChecks.SKILLS_FIELD]).is_equal(["actor"])


func _errors(invalid_file_name: String) -> Array:
	return ContractLoader.validate(
		"link_message", ContractFixtures.link_message_fixture(self, "invalid", invalid_file_name)
	)
