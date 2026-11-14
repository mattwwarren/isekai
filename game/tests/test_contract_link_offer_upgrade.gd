extends GdUnitTestSuite

## An offer candidate can be an evolution or a fusion (RFC 0017 S1, proposal
## D-OFFERGEN, not yet in ARCHITECTURE.md). A candidate is a Skill that may also
## carry `upgrade`, `{kind: evolve | fuse, parents: [...]}`: one parent for an
## evolve, an `[elder, younger]` pair for a fuse. `upgrade` is optional, never
## null, lives on offer candidates only (a grant's skill refuses it), counts as a
## candidate for `exhausted`, and is picked by an ordinary `skill_id`. The
## generic sweep in `test_contract_link_message.gd` already asserts every
## fixture's verdict; this suite pins why each one is judged as it is.

const UP := "link_message.payload.candidates[0].upgrade"
const EVOLVE_ONLY := "173_offer_with_evolve_upgrade_only.json"
const EXHAUSTED_MESSAGE := (
	"link_message.payload: exhausted is true exactly when "
	+ "candidates, evolve and fuse are all empty or absent"
)
const VALID := [
	"170_hello_with_game_capabilities_offer_upgrade.json",
	"171_grant_retires_evolve_parent.json",
	"172_offer_with_evolve_and_fuse_upgrades.json",
	EVOLVE_ONLY,
	"174_offer_with_fuse_upgrade_only.json",
	"175_offer_choice_upgrade_candidate.json",
]


func test_the_upgrade_offers_the_pick_and_the_evolve_grant_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", VALID, true)


func test_the_invalid_upgrades_are_refused_with_one_message_each() -> void:
	var expected := {
		"176_hello_capabilities_misspelt_offer_upgrade.json":
		["link_message.payload.capabilities: capability_unknown (offer_upgrades)"],
		"177_offer_upgrade_kind_unknown.json": [UP + ".kind: merge is not a legal value"],
		"178_offer_upgrade_kind_missing.json": [UP + ": missing required key kind"],
		"179_offer_upgrade_kind_null.json": [UP + ".kind: expected a string"],
		"180_offer_upgrade_evolve_two_parents.json":
		[UP + ".parents: expected exactly one skill id"],
		"181_offer_upgrade_evolve_no_parents.json":
		[UP + ".parents: expected exactly one skill id"],
		"182_offer_upgrade_fuse_one_parent.json": [UP + ".parents: expected exactly two skill ids"],
		"183_offer_upgrade_fuse_three_parents.json":
		[UP + ".parents: expected exactly two skill ids"],
		"184_offer_upgrade_fuse_self_pair.json":
		[UP + ".parents: %s" % ContractLinkChecks.FUSE_PAIR_REPEATS_SKILL],
		"185_offer_upgrade_parents_missing.json": [UP + ": missing required key parents"],
		"186_offer_upgrade_null.json": [UP + ": expected an object"],
		"187_offer_upgrade_unknown_key.json": [UP + ": unexpected key merge"],
		"188_offer_upgrade_parent_empty_string.json": [UP + ".parents: expected non-empty strings"],
		"189_offer_exhausted_true_with_upgrade_candidate.json": [EXHAUSTED_MESSAGE],
		"190_grant_skill_with_upgrade.json": ["link_message.payload.skill: unexpected key upgrade"],
	}
	for file_name: String in expected:
		var frame := ContractFixtures.link_message_fixture(self, "invalid", file_name)

		(
			assert_array(ContractLoader.validate("link_message", frame))
			. override_failure_message(file_name)
			. is_equal(expected[file_name])
		)


func test_an_upgrade_only_offer_is_not_exhausted() -> void:
	for file_name: String in [EVOLVE_ONLY, "174_offer_with_fuse_upgrade_only.json"]:
		var payload: Dictionary = (
			ContractFixtures.link_message_fixture(self, "valid", file_name)["payload"]
		)

		assert_array(payload["candidates"]).has_size(1)
		assert_bool(payload["exhausted"]).is_false()
		assert_bool(payload["candidates"][0].has(ContractOfferChecks.UPGRADE_FIELD)).is_true()


func test_a_candidate_with_upgrade_still_gets_full_skill_validation() -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", EVOLVE_ONLY)
	frame["payload"]["candidates"][0]["name"] = ""

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.candidates[0].name: expected a non-empty string"]
	)


func test_a_candidate_that_is_not_an_object_is_still_refused() -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", EVOLVE_ONLY)
	frame["payload"]["candidates"][0] = "skill:held-gaze"

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.candidates[0]: expected an object"]
	)


func test_validating_an_upgrade_candidate_does_not_edit_the_frame() -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", EVOLVE_ONLY)

	assert_array(ContractLoader.validate("link_message", frame)).is_empty()
	assert_dict(frame["payload"]["candidates"][0][ContractOfferChecks.UPGRADE_FIELD]).is_equal(
		{"kind": "evolve", "parents": ["skill:held-look"]}
	)


func test_the_parent_count_follows_the_kind() -> void:
	var cases := [
		[{"kind": "evolve", "parents": ["skill:held-look"]}, []],
		[{"kind": "fuse", "parents": ["skill:tide-step", "skill:answering-cut"]}, []],
		[
			{"kind": "evolve", "parents": "skill:held-look"},
			[UP + ".parents: expected an array"],
		],
		[
			{"kind": "evolve", "parents": ["skill:held-look", "skill:held-look"]},
			[UP + ".parents: expected exactly one skill id"],
		],
	]
	for case: Array in cases:
		var frame := ContractFixtures.link_message_fixture(self, "valid", EVOLVE_ONLY)
		frame["payload"]["candidates"][0]["upgrade"] = case[0]

		(
			assert_array(ContractLoader.validate("link_message", frame))
			. override_failure_message(str(case[0]))
			. is_equal(case[1])
		)


## The game never ships link_message.json, so this reads it from the repo like
## `test_contract_link_capabilities.gd` does.
func test_the_offer_candidate_restates_skill_and_the_kinds_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var skill: Variant = ContractLoader.read_json(
		"%s/schema/skill.json" % ContractLoader.contract_dir()
	)
	var candidate: Dictionary = schema["$defs"]["offer_candidate"]
	var properties: Array = candidate["properties"].keys()
	properties.erase(ContractOfferChecks.UPGRADE_FIELD)

	assert_array(properties).is_equal(skill["properties"].keys())
	assert_array(candidate["required"]).is_equal(skill["required"])
	assert_bool(candidate["additionalProperties"]).is_false()
	assert_dict(schema["$defs"]["offer"]["properties"]["candidates"]["items"]).is_equal(
		{"$ref": "#/$defs/offer_candidate"}
	)
	var upgrade: Dictionary = schema["$defs"]["upgrade"]
	assert_array(upgrade["properties"]["kind"]["enum"]).is_equal(
		ContractOfferChecks.UPGRADE_KINDS
	)
	assert_array(upgrade["required"]).is_equal(
		[ContractOfferChecks.UPGRADE_KIND_FIELD, ContractOfferChecks.UPGRADE_PARENTS_FIELD]
	)
