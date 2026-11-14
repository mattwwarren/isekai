extends GdUnitTestSuite

## `grant.retires` (RFC 0015 S4, proposal D-FUSE): the one or two skill ids the game
## removes from the actor's ledger with a fused skill's grant. Optional, never
## null, unique, and never the granted skill's own id. JSON Schema cannot compare
## two fields, so the game's grant check refuses that last rule itself
## (`GRANT_RETIRES_SELF`), and its fixture lives in the flat
## `contract/fixtures/grant_retires_self/` directory, judged by name rather than
## by the matrix. The generic sweep in `test_contract_link_message.gd` already
## asserts every fixture's verdict; this suite pins why each one is judged as it is.

const SELF_HINT := "add the self-retiring grant frame; see contract/README.md"


func test_the_grant_that_retires_both_parents_is_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["138_grant_retires_both_parents.json"], true
	)


## RFC 0017 S1: the grant that answers the pick of an evolve upgrade retires its
## one parent, the last id of the child's lineage, never the child itself.
func test_the_grant_that_retires_one_evolved_parent_is_accepted() -> void:
	var file_name := "171_grant_retires_evolve_parent.json"
	ContractFixtures.assert_named_fixtures(self, "valid", [file_name], true)
	var payload: Dictionary = (
		ContractFixtures.link_message_fixture(self, "valid", file_name)["payload"]
	)
	var retires: Array = payload["retires"]
	var lineage: Array = payload["skill"]["lineage"]

	assert_array(retires).has_size(1)
	assert_str(retires[0]).is_equal(lineage[-1])
	assert_str(retires[0]).is_not_equal(payload["skill"]["id"])


func test_an_invalid_retires_is_refused_with_one_message_each() -> void:
	var expected := {
		"165_grant_retires_empty.json": ["link_message.payload.retires: between 1 and 2 skill ids"],
		"166_grant_retires_null.json": ["link_message.payload.retires: expected an array"],
		"167_grant_retires_three.json": ["link_message.payload.retires: between 1 and 2 skill ids"],
		"168_grant_retires_duplicate.json":
		["link_message.payload.retires: %s" % ContractLinkChecks.GRANT_RETIRES_DUPLICATE],
	}
	for file_name: String in expected:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", file_name)

		(
			assert_array(ContractLoader.validate("link_message", frame))
			. override_failure_message(file_name)
			. is_equal(expected[file_name])
		)


func test_a_grant_retiring_its_own_skill_is_refused() -> void:
	var frame := ContractFixtures.grant_retires_self_fixture(
		self, ContractFixtures.GRANT_RETIRES_SELF_FILE
	)

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.retires: %s" % ContractLinkChecks.GRANT_RETIRES_SELF]
	)


func test_a_grant_without_retires_is_unchanged() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", ["04_grant.json"], true)


func test_the_grant_retires_self_directory_holds_only_the_self_retire() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.GRANT_RETIRES_SELF_DIR,
		ContractFixtures.GRANT_RETIRES_SELF_FILE,
		SELF_HINT
	)


func test_the_codes_and_bounds_are_pinned() -> void:
	assert_str(ContractLinkChecks.GRANT_RETIRES_SELF).is_equal("grant_retires_self")
	assert_str(ContractLinkChecks.GRANT_RETIRES_DUPLICATE).is_equal("grant_retires_duplicate")
	assert_str(ContractLinkChecks.GRANT_RETIRES_FIELD).is_equal("retires")
	assert_int(ContractLinkChecks.MAX_GRANT_RETIRES).is_equal(2)


## The game never ships link_message.json, so this reads it from the repo like
## `test_contract_link_grant_motif.gd` does.
func test_the_schema_names_retires_as_an_optional_bounded_grant_key() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var grant: Dictionary = schema["$defs"]["grant"]
	var retires: Dictionary = grant["properties"][ContractLinkChecks.GRANT_RETIRES_FIELD]

	assert_int(int(retires["minItems"])).is_equal(1)
	assert_int(int(retires["maxItems"])).is_equal(ContractLinkChecks.MAX_GRANT_RETIRES)
	assert_bool(retires["uniqueItems"]).is_true()
	assert_array(grant["required"]).is_equal(["actor", "skill"])
	assert_bool(grant["additionalProperties"]).is_false()
