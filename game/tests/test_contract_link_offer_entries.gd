extends GdUnitTestSuite

## The `evolve` and `fuse` entries of a level-up offer and the four-way pick (RFC
## 0015 S4, proposals D-EVOLVEPICK and D-FUSE). An `offer` may carry `evolve`, the
## held skill ids the menu may evolve, and `fuse`, the held `[elder, younger]`
## pairs it may fuse; each is optional, never null, absent when empty, at most
## `MAX_OFFER_CANDIDATES` entries, with no repeated id or pair and no pair naming
## one skill twice. `exhausted` is true exactly when candidates, `evolve` and
## `fuse` are all empty or absent. An `offer_choice` names exactly one of
## `skill_id`, `evolve_id`, `fuse_ids` or `declined`. The generic sweep in
## `test_contract_link_message.gd` already asserts every fixture's verdict; this
## suite pins why each one is judged as it is.

const OFFER := "10_offer.json"
const PAIR := ["skill:riptide", "skill:answering-cut"]
const EXHAUSTED_MESSAGE := (
	"link_message.payload: exhausted is true exactly when "
	+ "candidates, evolve and fuse are all empty or absent"
)
const ONE_OUTCOME_MESSAGE := (
	"link_message.payload: names exactly one of " + "skill_id, evolve_id, fuse_ids or declined"
)
const VALID_OFFERS := [
	"130_offer_with_evolve.json",
	"131_offer_with_fuse.json",
	"132_offer_with_evolve_and_fuse.json",
	"133_offer_evolve_only_not_exhausted.json",
	"134_offer_fuse_only_not_exhausted.json",
]
const VALID_PICKS := ["135_offer_choice_evolve.json", "136_offer_choice_fuse.json"]


func test_the_offers_with_entries_and_the_entry_picks_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", VALID_OFFERS + VALID_PICKS, true)


func test_an_offer_with_no_entries_is_unchanged() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", [OFFER, "11_offer_exhausted.json"], true)


func test_an_entry_only_offer_has_no_candidates_and_is_not_exhausted() -> void:
	for file_name: String in [
		"133_offer_evolve_only_not_exhausted.json", "134_offer_fuse_only_not_exhausted.json"
	]:
		var payload: Dictionary = _fixture("valid", file_name)["payload"]

		assert_array(payload["candidates"]).is_empty()
		assert_bool(payload["exhausted"]).is_false()


func test_the_invalid_offers_are_refused_with_one_message_each() -> void:
	var expected := {
		"139_offer_evolve_empty.json": ["link_message.payload.evolve: between 1 and 3 skills"],
		"140_offer_fuse_empty.json": ["link_message.payload.fuse: between 1 and 3 pairs"],
		"141_offer_evolve_null.json": ["link_message.payload.evolve: expected an array"],
		"142_offer_fuse_null.json": ["link_message.payload.fuse: expected an array"],
		"143_offer_evolve_duplicate_id.json":
		["link_message.payload.evolve: %s" % ContractLinkChecks.OFFER_ENTRY_DUPLICATE],
		"144_offer_evolve_over_cap.json": ["link_message.payload.evolve: between 1 and 3 skills"],
		"145_offer_evolve_id_empty_string.json":
		["link_message.payload.evolve: expected non-empty strings"],
		"146_offer_fuse_pair_of_one.json":
		["link_message.payload.fuse[0]: expected exactly two skill ids"],
		"147_offer_fuse_pair_of_three.json":
		["link_message.payload.fuse[0]: expected exactly two skill ids"],
		"148_offer_fuse_self_pair.json":
		["link_message.payload.fuse[0]: %s" % ContractLinkChecks.FUSE_PAIR_REPEATS_SKILL],
		"149_offer_fuse_duplicate_pair.json":
		["link_message.payload.fuse: %s" % ContractLinkChecks.OFFER_ENTRY_DUPLICATE],
		"150_offer_fuse_over_cap.json": ["link_message.payload.fuse: between 1 and 3 pairs"],
		"151_offer_unknown_key.json": ["link_message.payload: unexpected key merge"],
		"152_offer_exhausted_true_with_evolve.json": [EXHAUSTED_MESSAGE],
		"153_offer_exhausted_false_nothing_offered.json": [EXHAUSTED_MESSAGE],
	}
	for file_name: String in expected:
		assert_array(_errors(file_name)).override_failure_message(file_name).is_equal(
			expected[file_name]
		)


func test_the_invalid_picks_are_refused_with_one_message_each() -> void:
	var expected := {
		"154_offer_choice_evolve_and_skill.json": [ONE_OUTCOME_MESSAGE],
		"155_offer_choice_fuse_and_evolve.json": [ONE_OUTCOME_MESSAGE],
		"156_offer_choice_evolve_and_declined.json": [ONE_OUTCOME_MESSAGE],
		"157_offer_choice_none.json": [ONE_OUTCOME_MESSAGE],
		"158_offer_choice_evolve_id_null.json":
		["link_message.payload.evolve_id: expected a non-empty string"],
		"159_offer_choice_fuse_ids_null.json": ["link_message.payload.fuse_ids: expected an array"],
		"160_offer_choice_evolve_id_empty.json":
		["link_message.payload.evolve_id: expected a non-empty string"],
		"161_offer_choice_fuse_ids_pair_of_one.json":
		["link_message.payload.fuse_ids: expected exactly two skill ids"],
		"162_offer_choice_fuse_ids_pair_of_three.json":
		["link_message.payload.fuse_ids: expected exactly two skill ids"],
		"163_offer_choice_fuse_ids_self_pair.json":
		["link_message.payload.fuse_ids: %s" % ContractLinkChecks.FUSE_PAIR_REPEATS_SKILL],
		"169_offer_choice_unknown_key.json": ["link_message.payload: unexpected key merge_ids"],
	}
	for file_name: String in expected:
		assert_array(_errors(file_name)).override_failure_message(file_name).is_equal(
			expected[file_name]
		)


func test_a_pair_repeated_in_reverse_order_is_not_a_repeat() -> void:
	var frame := _offer(0, false, false, false)
	frame["payload"]["fuse"] = [PAIR, [PAIR[1], PAIR[0]]]

	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


func test_exhausted_is_true_exactly_when_candidates_evolve_and_fuse_are_all_empty() -> void:
	for candidates: int in [0, 1, 3]:
		for evolve: bool in [false, true]:
			for fuse: bool in [false, true]:
				var empty: bool = candidates == 0 and not evolve and not fuse
				var label := "%d candidates, evolve %s, fuse %s" % [candidates, evolve, fuse]

				var right := _offer(candidates, evolve, fuse, empty)
				var wrong := _offer(candidates, evolve, fuse, not empty)

				(
					assert_array(ContractLoader.validate("link_message", right))
					. override_failure_message(label)
					. is_empty()
				)
				(
					assert_array(ContractLoader.validate("link_message", wrong))
					. override_failure_message(label)
					. is_equal([EXHAUSTED_MESSAGE])
				)


func test_the_pick_accepts_each_single_outcome_and_refuses_every_combination_of_two_or_more(
) -> void:
	var names := ["skill_id", "evolve_id", "fuse_ids", "declined"]
	for mask in range(1, 16):
		var keys: Array = []
		for index in names.size():
			if mask & (1 << index):
				keys.append(names[index])

		var errors := ContractLoader.validate("link_message", _pick(keys))

		if keys.size() == 1:
			assert_array(errors).override_failure_message(str(keys)).is_empty()
		else:
			assert_array(errors).override_failure_message(str(keys)).is_equal([ONE_OUTCOME_MESSAGE])


func test_a_pick_of_nothing_is_refused() -> void:
	assert_array(ContractLoader.validate("link_message", _pick([]))).is_equal([ONE_OUTCOME_MESSAGE])


func test_declined_false_beside_a_pick_key_stays_valid() -> void:
	for key: String in ["skill_id", "evolve_id", "fuse_ids"]:
		var frame := _pick([key])
		frame["payload"]["declined"] = false

		(
			assert_array(ContractLoader.validate("link_message", frame))
			. override_failure_message(key)
			. is_empty()
		)


func test_the_entry_cap_is_the_candidates_cap_and_the_schema_agrees() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var offer: Dictionary = schema["$defs"]["offer"]
	var properties: Dictionary = offer["properties"]

	assert_int(ContractLinkChecks.MAX_OFFER_CANDIDATES).is_equal(3)
	assert_int(int(properties["candidates"]["maxItems"])).is_equal(
		ContractLinkChecks.MAX_OFFER_CANDIDATES
	)
	assert_int(int(properties["evolve"]["maxItems"])).is_equal(
		ContractLinkChecks.MAX_OFFER_CANDIDATES
	)
	assert_int(int(properties["fuse"]["maxItems"])).is_equal(
		ContractLinkChecks.MAX_OFFER_CANDIDATES
	)
	assert_array(offer["required"]).is_equal(["offer_id", "candidates", "exhausted"])
	var pick: Dictionary = schema["$defs"]["offer_choice"]
	assert_array(pick["properties"].keys()).is_equal(
		["offer_id", "skill_id", "evolve_id", "fuse_ids", "declined"]
	)


## R5: a skill with two lineage ids, and a fused child whose last two lineage ids
## are the two held parents its grant retires.
func test_a_skill_with_two_lineage_ids_loads() -> void:
	var doc := ContractFixtures.load_doc(
		self, "%s/fixtures/skill/valid/02_with_lineage.json" % ContractLoader.contract_dir()
	)

	assert_array(ContractLoader.validate("skill", doc)).is_empty()
	assert_array(doc["lineage"]).has_size(2)


func test_the_fused_child_ends_its_lineage_with_the_two_parents_its_grant_retires() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["138_grant_retires_both_parents.json"], true
	)
	var payload: Dictionary = _fixture("valid", "138_grant_retires_both_parents.json")["payload"]
	var lineage: Array = payload["skill"]["lineage"]

	assert_array(lineage.slice(lineage.size() - 2)).is_equal(payload["retires"])
	assert_array(payload["retires"]).not_contains([payload["skill"]["id"]])


func _fixture(kind: String, file_name: String) -> Dictionary:
	return ContractFixtures.link_message_fixture(self, kind, file_name)


func _errors(invalid_file_name: String) -> Array:
	return ContractLoader.validate("link_message", _fixture("invalid", invalid_file_name))


## The golden `10_offer` frame reshaped: its first `candidates` skills, and the entries asked for.
func _offer(candidates: int, evolve: bool, fuse: bool, exhausted: bool) -> Dictionary:
	var frame := _fixture("valid", OFFER)
	var payload: Dictionary = frame["payload"]
	payload["candidates"] = payload["candidates"].slice(0, candidates)
	payload["exhausted"] = exhausted
	if evolve:
		payload["evolve"] = ["skill:riptide"]
	if fuse:
		payload["fuse"] = [PAIR]
	return frame


func _pick(keys: Array) -> Dictionary:
	var values := {
		"skill_id": "skill:tide-step",
		"evolve_id": "skill:riptide",
		"fuse_ids": PAIR,
		"declined": true
	}
	var payload := {"offer_id": "9b1f2c7a-0d64-4d1e-8a3b-5c7e2f409a11"}
	for key: String in keys:
		payload[key] = values[key]
	return {"type": "offer_choice", "seq": 45, "payload": payload}
