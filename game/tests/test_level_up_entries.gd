extends GdUnitTestSuite

## Pure cases for `LevelUpEntries` (RFC 0015 B6): the entry pseudo-choices, the
## presented-entries lookup, the pick shape checks and the grant match. No
## oracle, no arena, no model (D-LLM). Fixtures 130 to 134 supply the offer
## shapes and 138 the fuse lineage.

const FIXTURE_DIR := "%s/fixtures/link_message/valid/%s"
const MECHANICS_SOURCE := "res://tests/test_level_up_alive_wait.gd"


func _candidate(id: String) -> Dictionary:
	return {"id": id, "name": id, "lineage": []}


func test_merge_appends_evolve_then_fuse_after_candidates() -> void:
	var candidates := [_candidate("skill:tide-step")]
	var merged := (
		LevelUpEntries
		. merge(
			candidates,
			{
				"evolve": ["skill:riptide"],
				"fuse": [["skill:riptide", "skill:answering-cut"]],
			}
		)
	)
	assert_int(merged.size()).is_equal(3)
	assert_str(merged[0]["id"]).is_equal("skill:tide-step")
	assert_str(merged[1]["id"]).is_equal(LevelUpEntries.ENTRY_EVOLVE_ID)
	assert_str(merged[2]["id"]).is_equal(LevelUpEntries.ENTRY_FUSE_ID)


func test_merge_without_entries_is_the_candidates_unchanged() -> void:
	var candidates := [_candidate("skill:tide-step")]
	assert_array(LevelUpEntries.merge(candidates, {})).is_equal(candidates)


func test_merge_entry_only_offer_yields_entry_choices_only() -> void:
	var merged := LevelUpEntries.merge([], {"evolve": ["skill:riptide"]})
	assert_int(merged.size()).is_equal(1)
	assert_bool(LevelUpEntries.is_entry(merged[0])).is_true()
	assert_bool(LevelUpEntries.only_entries(merged)).is_true()


func test_listed_has_both_keys_and_keeps_pair_order() -> void:
	var merged := LevelUpEntries.merge([], {"fuse": [["skill:riptide", "skill:answering-cut"]]})
	var listed := LevelUpEntries.listed(merged)
	assert_array(listed["evolve"]).is_empty()
	assert_array(listed["fuse"]).is_equal([["skill:riptide", "skill:answering-cut"]])


func test_listed_of_candidates_only_is_empty_on_both_keys() -> void:
	assert_dict(LevelUpEntries.listed([_candidate("skill:tide-step")])).is_equal(
		{"evolve": [], "fuse": []}
	)


func test_listed_round_trips_merge_for_fixtures_130_to_132() -> void:
	for file_name: String in ["130_offer_with_evolve.json", "131_offer_with_fuse.json"]:
		var payload: Dictionary = LinkSupport.read_fixture(self, FIXTURE_DIR, file_name)["payload"]
		var entries := {}
		if payload.has("evolve"):
			entries["evolve"] = payload["evolve"]
		if payload.has("fuse"):
			entries["fuse"] = payload["fuse"]
		var listed := LevelUpEntries.listed(LevelUpEntries.merge(payload["candidates"], entries))
		if payload.has("evolve"):
			assert_array(listed["evolve"]).is_equal(payload["evolve"])
		if payload.has("fuse"):
			assert_array(listed["fuse"]).is_equal(payload["fuse"])


func test_options_for_evolve_are_the_offered_ids_with_names() -> void:
	var entry: Dictionary = LevelUpEntries.merge([], {"evolve": ["skill:riptide"]})[0]
	var options := LevelUpEntries.options(entry, {"skill:riptide": "Riptide"})
	assert_int(options.size()).is_equal(1)
	assert_str(options[0]["label"]).is_equal("Riptide")
	assert_array(options[0]["ids"]).is_equal(["skill:riptide"])


func test_options_for_evolve_label_an_unknown_id_as_the_id() -> void:
	var entry: Dictionary = LevelUpEntries.merge([], {"evolve": ["skill:ghost"]})[0]
	var options := LevelUpEntries.options(entry, {})
	assert_str(options[0]["label"]).is_equal("skill:ghost")


func test_options_for_fuse_are_pairs_elder_first_labelled_a_plus_b() -> void:
	var entry: Dictionary = (
		LevelUpEntries.merge([], {"fuse": [["skill:riptide", "skill:answering-cut"]]})[0]
	)
	var options := LevelUpEntries.options(
		entry, {"skill:riptide": "Riptide", "skill:answering-cut": "Answering Cut"}
	)
	assert_int(options.size()).is_equal(1)
	assert_str(options[0]["label"]).is_equal("Riptide + Answering Cut")
	assert_array(options[0]["ids"]).is_equal(["skill:riptide", "skill:answering-cut"])
	assert_str(options[0]["id"]).is_not_empty()


func test_well_formed_rejects_bad_kind_ids_and_arity() -> void:
	assert_bool(LevelUpEntries.well_formed("evolve", ["skill:riptide"])).is_true()
	assert_bool(LevelUpEntries.well_formed("fuse", ["skill:a", "skill:b"])).is_true()
	assert_bool(LevelUpEntries.well_formed("learn", ["skill:a"])).is_false()
	assert_bool(LevelUpEntries.well_formed("evolve", [])).is_false()
	assert_bool(LevelUpEntries.well_formed("evolve", ["skill:a", "skill:b"])).is_false()
	assert_bool(LevelUpEntries.well_formed("fuse", ["skill:a"])).is_false()
	assert_bool(LevelUpEntries.well_formed("fuse", ["skill:a", "skill:a"])).is_false()
	assert_bool(LevelUpEntries.well_formed("evolve", [""])).is_false()
	assert_bool(LevelUpEntries.well_formed("evolve", [7])).is_false()
	assert_bool(LevelUpEntries.well_formed("fuse", ["skill:a", null])).is_false()


func test_is_listed_matches_evolve_ids_and_ordered_pairs_only() -> void:
	var listed := {
		"evolve": ["skill:riptide"],
		"fuse": [["skill:riptide", "skill:answering-cut"]],
	}
	assert_bool(LevelUpEntries.is_listed(listed, "evolve", ["skill:riptide"])).is_true()
	assert_bool(LevelUpEntries.is_listed(listed, "evolve", ["skill:other"])).is_false()
	(
		assert_bool(
			LevelUpEntries.is_listed(listed, "fuse", ["skill:riptide", "skill:answering-cut"])
		)
		. is_true()
	)
	# A reversed pair is refused: the order is the elder first.
	(
		assert_bool(
			LevelUpEntries.is_listed(listed, "fuse", ["skill:answering-cut", "skill:riptide"])
		)
		. is_false()
	)
	assert_bool(LevelUpEntries.is_listed({}, "evolve", ["skill:riptide"])).is_false()


func test_choice_frame_names_exactly_one_outcome() -> void:
	assert_dict(LevelUpEntries.choice_frame("evolve", ["skill:riptide"])).is_equal(
		{"evolve_id": "skill:riptide"}
	)
	assert_dict(LevelUpEntries.choice_frame("fuse", ["skill:a", "skill:b"])).is_equal(
		{"fuse_ids": ["skill:a", "skill:b"]}
	)


func test_grant_completes_evolve_by_last_lineage_id() -> void:
	var entry := {"kind": "evolve", "ids": ["skill:riptide"]}
	var child := {"id": "skill:riptide-2", "lineage": ["skill:wave-sense", "skill:riptide"]}
	assert_bool(LevelUpEntries.grant_completes(entry, child)).is_true()
	var unrelated := {"id": "skill:x", "lineage": ["skill:other"]}
	assert_bool(LevelUpEntries.grant_completes(entry, unrelated)).is_false()


func test_grant_completes_fuse_by_last_two_lineage_ids_in_order() -> void:
	var fixture: Dictionary = LinkSupport.read_fixture(
		self, FIXTURE_DIR, "138_grant_retires_both_parents.json"
	)
	var skill: Dictionary = fixture["payload"]["skill"]
	var entry := {"kind": "fuse", "ids": ["skill:tide-step", "skill:answering-cut"]}
	assert_bool(LevelUpEntries.grant_completes(entry, skill)).is_true()
	var swapped := {"kind": "fuse", "ids": ["skill:answering-cut", "skill:tide-step"]}
	assert_bool(LevelUpEntries.grant_completes(swapped, skill)).is_false()


func test_grant_completes_is_false_for_an_empty_entry() -> void:
	assert_bool(LevelUpEntries.grant_completes({}, {"id": "skill:x", "lineage": ["a"]})).is_false()


func test_refusal_line_names_kind_ids_and_sender() -> void:
	assert_str(LevelUpEntries.refusal_line("fuse", ["skill:a", "skill:b"], 4)).is_equal(
		"entry_pick_refused kind=fuse ids=skill:a,skill:b sender=4"
	)


func test_refusal_line_escapes_and_truncates_hostile_input() -> void:
	var hostile := "x\n" + "y".repeat(200)
	var line := LevelUpEntries.refusal_line("evolve", [hostile], 0)
	assert_bool(line.contains("\n")).is_false()
	assert_bool(line.length() < 300).is_true()


func test_is_entry_and_only_entries_as_the_bot_relies_on() -> void:
	assert_bool(LevelUpEntries.is_entry(_candidate("skill:a"))).is_false()
	assert_bool(LevelUpEntries.only_entries([])).is_false()
	var mixed := [_candidate("skill:a")] + LevelUpEntries.merge([], {"evolve": ["skill:b"]})
	assert_bool(LevelUpEntries.only_entries(mixed)).is_false()


func test_copy_is_verbatim_and_free_of_mechanics_words() -> void:
	assert_str(LevelUpEntries.LABEL_EVOLVE).is_equal("Evolve a skill")
	assert_str(LevelUpEntries.LABEL_FUSE).is_equal("Fuse two skills")
	assert_str(LevelUpEntries.HEADING_EVOLVE).is_equal("Choose a skill to evolve")
	assert_str(LevelUpEntries.HEADING_FUSE).is_equal("Choose two skills to fuse")
	assert_str(LevelUpEntries.LABEL_BACK).is_equal("Back")
	assert_str(LevelUpEntries.PAIR_FORMAT).is_equal("%s + %s")
	assert_str(LevelUpEntries.STATUS_FORGING).is_equal("The oracle is forging your new skill…")
	var mechanics := RegEx.create_from_string(preload(MECHANICS_SOURCE).MECHANICS_WORDS)
	for text: String in [
		LevelUpEntries.STATUS_FORGING,
		LevelUpEntries.LABEL_EVOLVE,
		LevelUpEntries.LABEL_FUSE,
		LevelUpEntries.HEADING_EVOLVE,
		LevelUpEntries.HEADING_FUSE,
		LevelUpEntries.LABEL_BACK,
		LevelUpEntries.PAIR_FORMAT % ["Riptide", "Answering Cut"],
	]:
		assert_object(mechanics.search(text)).is_null()


## The fallback reason an entry-only menu logs (RFC 0015 B6), beside the others.
func test_entries_only_fallback_names_its_reason() -> void:
	assert_str(RunLevelUp.REASON_ENTRIES_ONLY).is_equal("entries_only")
	(
		assert_str(
			RunLevelUp.canned_fallback_log_line("player:1", RunLevelUp.REASON_ENTRIES_ONLY, -1)
		)
		. is_equal("level-up: player:1 canned fallback reason=entries_only elapsed_ms=none")
	)
