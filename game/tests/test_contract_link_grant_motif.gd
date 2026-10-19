extends GdUnitTestSuite

## `grant.motif` (#781): the document of a skill's mined trigger, an optional,
## never-null motif the contract accepts, whose `id` equals `skill.trigger`. JSON
## Schema cannot compare two fields, so the game's grant check refuses a mismatch
## itself (`GRANT_MOTIF_ID_MISMATCH`), and that fixture lives in the flat
## `contract/fixtures/grant_motif/` directory, judged by name rather than by the
## matrix. The generic sweep in `test_contract_link_message.gd` already asserts
## every fixture's verdict; this suite pins why each new one is judged as it is.

const MISMATCH_HINT := "add the id-mismatch grant frame; see contract/README.md"


func test_the_mined_grant_and_the_game_hello_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"valid",
		["68_grant_with_mined_motif.json", "69_hello_with_game_capabilities.json"],
		true
	)


func test_a_null_or_unknown_kind_motif_is_refused() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "invalid", ["105_grant_motif_null.json", "106_grant_motif_unknown_kind.json"], false
	)


func test_a_null_motif_is_refused_at_the_motif() -> void:
	var errors := _errors("105_grant_motif_null.json")

	assert_array(errors).is_not_empty()
	for error: String in errors:
		assert_str(error).starts_with("link_message.payload.motif")


func test_an_unknown_kind_is_refused_naming_it() -> void:
	assert_array(_errors("106_grant_motif_unknown_kind.json")).contains(
		["link_message.payload.motif.kind: telepathy is not a legal value"]
	)


func test_a_motif_whose_id_is_not_the_trigger_is_refused() -> void:
	var frame := ContractFixtures.grant_motif_fixture(
		self, ContractFixtures.GRANT_MOTIF_ID_MISMATCH_FILE
	)

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.motif.id: %s" % ContractLinkChecks.GRANT_MOTIF_ID_MISMATCH]
	)


func test_the_grant_motif_directory_holds_only_the_mismatch() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.GRANT_MOTIF_DIR,
		ContractFixtures.GRANT_MOTIF_ID_MISMATCH_FILE,
		MISMATCH_HINT
	)


func test_the_mismatch_code_is_pinned() -> void:
	assert_str(ContractLinkChecks.GRANT_MOTIF_ID_MISMATCH).is_equal("grant_motif_id_mismatch")
	assert_str(ContractLinkChecks.GRANT_MOTIF_FIELD).is_equal("motif")


## The game never ships link_message.json, so this reads it from the repo like
## `test_contract_link_capabilities.gd` does.
func test_the_schema_names_motif_as_an_optional_grant_key() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var grant: Dictionary = schema["$defs"]["grant"]
	assert_bool(grant["properties"].has(ContractLinkChecks.GRANT_MOTIF_FIELD)).is_true()
	assert_str(grant["properties"][ContractLinkChecks.GRANT_MOTIF_FIELD]["$ref"]).is_equal(
		"motif.json"
	)
	assert_array(grant["required"]).not_contains([ContractLinkChecks.GRANT_MOTIF_FIELD])
	assert_bool(grant["additionalProperties"]).is_false()
	assert_array(ContractLinkChecks.LINK_CAPABILITIES).is_equal(
		schema["$defs"]["capability"]["enum"]
	)


func _errors(invalid_file_name: String) -> Array:
	return ContractLoader.validate(
		"link_message", ContractFixtures.link_message_fixture(self, "invalid", invalid_file_name)
	)
