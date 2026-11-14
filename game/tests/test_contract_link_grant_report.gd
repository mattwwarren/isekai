extends GdUnitTestSuite

## The `grant_report` frame (#786) on the game's side of the contract: what the
## game says it did with one `grant`. Its payload names the grant (`actor`,
## `skill_id`, `grant_seq`), says `applied` or `refused`, and carries a closed
## `reason` exactly when refused, never null. JSON Schema states that rule with
## `if`/`then`/`else`; both validators name its two breaks the same
## (`grant_report_reason_missing`, `grant_report_reason_unexpected`). The game
## never ships `link_message.json`, so the schema is read from the repo.

const VALID_FRAMES := [
	"76_hello_with_game_capabilities_grant_report.json",
	"77_grant_report_applied.json",
	"78_grant_report_refused_frame_invalid.json",
	"79_grant_report_refused_motif_refused.json",
	"80_grant_report_refused_apply_failed.json",
]
const INVALID_FRAMES := [
	"117_hello_capabilities_misspelt_grant_report.json",
	"118_grant_report_outcome_unknown.json",
	"119_grant_report_refused_without_reason.json",
	"120_grant_report_applied_with_reason.json",
	"121_grant_report_reason_unknown.json",
	"122_grant_report_reason_null.json",
	"123_grant_report_actor_missing.json",
	"124_grant_report_skill_id_empty.json",
	"125_grant_report_grant_seq_zero.json",
	"126_grant_report_grant_seq_missing.json",
	"127_grant_report_unknown_key.json",
]
const FIELDS := ["actor", "grant_seq", "outcome", "reason", "skill_id"]
const REQUIRED := ["actor", "skill_id", "grant_seq", "outcome"]


func test_the_link_message_fixtures_still_split_by_directory() -> void:
	ContractFixtures.assert_fixture_verdicts(self, ContractLoader.LINK_MESSAGE_DOC_TYPE)


func test_the_new_valid_frames_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", VALID_FRAMES, true)


func test_the_new_invalid_frames_are_refused() -> void:
	ContractFixtures.assert_named_fixtures(self, "invalid", INVALID_FRAMES, false)


## `ContractLoader.validate("grant_report", ...)` is what `OracleLink` checks a
## report with before it enqueues one, so it must judge each payload the way the
## whole frame is judged.
func test_the_payload_doc_type_agrees_with_the_frames() -> void:
	for file_name: String in VALID_FRAMES.slice(1):
		var payload := _payload("valid", file_name)
		(
			assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, payload))
			. override_failure_message("%s payload should be accepted" % file_name)
			. is_empty()
		)
	for file_name: String in INVALID_FRAMES.slice(1):
		var payload := _payload("invalid", file_name)
		(
			assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, payload))
			. override_failure_message("%s payload should be refused" % file_name)
			. is_not_empty()
		)


func test_the_reason_rule_is_named_as_the_oracle_names_it() -> void:
	assert_str(ContractLinkChecks.GRANT_REPORT_REASON_MISSING).is_equal(
		"grant_report_reason_missing"
	)
	assert_str(ContractLinkChecks.GRANT_REPORT_REASON_UNEXPECTED).is_equal(
		"grant_report_reason_unexpected"
	)
	var missing := _payload("invalid", "119_grant_report_refused_without_reason.json")
	var unexpected := _payload("invalid", "120_grant_report_applied_with_reason.json")

	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, missing)).is_equal(
		["grant_report: grant_report_reason_missing"]
	)
	(
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, unexpected))
		. is_equal(["grant_report: grant_report_reason_unexpected"])
	)


func test_the_vocabularies_and_fields_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var definition: Dictionary = schema["$defs"]["grant_report"]
	var properties: Dictionary = definition["properties"]
	var names: Array = properties.keys()
	names.sort()

	assert_array(names).is_equal(FIELDS)
	assert_array(definition["required"]).is_equal(REQUIRED)
	assert_bool(definition["additionalProperties"]).is_false()
	assert_array(properties["outcome"]["enum"]).is_equal(ContractLinkChecks.GRANT_REPORT_OUTCOMES)
	assert_array(properties["reason"]["enum"]).is_equal(ContractLinkChecks.GRANT_REPORT_REASONS)
	assert_array(ContractLinkChecks.GRANT_REPORT_OUTCOMES).is_equal(["applied", "refused"])
	assert_array(ContractLinkChecks.GRANT_REPORT_REASONS).is_equal(
		["frame_invalid", "apply_failed", "motif_refused"]
	)
	var types: Array = schema["properties"]["type"]["enum"]
	assert_str(str(types[types.find(ContractLinkChecks.TYPE_GRANT_REPORT) + 1])).is_equal(
		ContractLinkChecks.TYPE_PLACEMENT
	)
	assert_array(ContractLinkChecks.LINK_MESSAGE_TYPES).is_equal(types)


func _payload(kind: String, file_name: String) -> Dictionary:
	var frame := ContractFixtures.link_message_fixture(self, kind, file_name)
	return frame["payload"] if frame.get("payload") is Dictionary else {}
