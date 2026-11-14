extends GdUnitTestSuite

## `FullRunLedger` (RFC 0016 T1, #1025): seeds the body's ledger from an export
## document, all or nothing, and the `--bot-ledger` oracle guard on a bare bot.
## The committed fixture is the operator's recorded export; its bytes are proven
## against the export's digest, so the documents are not hand-written here.

const FIXTURE := "res://tests/fixtures/ledger_2026-11-12_run.json"
const EXPORT_SHA256 := "a4dbab3a8e994554596d48c12fbeaae769b9b16a3f8ef3013e30a330906afb01"
const ACTOR := "player:bot-test"
const EXPORT_ACTOR := "player:1161734654"


func before_test() -> void:
	TestSupport.reset_oracle_link()
	SkillLedger.clear()
	EventSink.clear()


func after_test() -> void:
	TestSupport.reset_oracle_link()
	SkillLedger.clear()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _strike_motif() -> Dictionary:
	return (
		TestSupport
		. make_motif(
			{
				"id": "mined:test_striker",
				"kind": "frequency",
				"pattern": {"verb": "strike", "count": 1, "span_turns": 1},
			}
		)
	)


func _strike_skill(skill_id: String, trigger: String, proficiency: float) -> Dictionary:
	return TestSupport.make_effect_skill(
		[EffectSupport.strike_effect("heat", 1.25)],
		{"id": skill_id, "trigger": trigger, "proficiency": proficiency}
	)


func test_seeds_the_skills_in_doc_order_under_the_given_actor_not_the_export_actor() -> void:
	var a := _strike_skill("skill:a", "dodge_burst", 0.0)
	var b := _strike_skill("skill:b", "dodge_burst", 0.0)
	var doc := LedgerSupport.ledger_doc([a, b], [])
	doc["actor"] = EXPORT_ACTOR

	assert_str(FullRunLedger.seed_from_doc(ACTOR, doc)).is_empty()

	var held := SkillLedger.skills_for(ACTOR)
	assert_int(held.size()).is_equal(2)
	assert_str(str(held[0]["id"])).is_equal("skill:a")
	assert_str(str(held[1]["id"])).is_equal("skill:b")
	assert_array(SkillLedger.skills_for(EXPORT_ACTOR)).is_empty()


func test_mined_motifs_are_registered_before_their_skills_resolve() -> void:
	var skill := _strike_skill("skill:mined", "mined:test_striker", 0.0)
	var doc := LedgerSupport.ledger_doc([skill], [_strike_motif()])

	assert_str(FullRunLedger.seed_from_doc(ACTOR, doc)).is_empty()

	assert_dict(MotifCatalog.document_for("mined:test_striker")).is_not_empty()


func test_entry_proficiency_is_seeded_over_the_embedded_zero() -> void:
	var skill := _strike_skill("skill:p", "dodge_burst", 0.0)
	var doc := LedgerSupport.ledger_doc([skill], [], {"skill:p": 80.0})

	assert_str(FullRunLedger.seed_from_doc(ACTOR, doc)).is_empty()

	assert_float(LedgerSupport.proficiency_of(ACTOR, "skill:p")).is_equal(80.0)
	var held := LedgerSupport.skill_of(ACTOR, "skill:p")
	assert_float(float(held["proficiency"])).is_equal(80.0)


func test_a_shipped_trigger_needs_no_mined_motif_entry() -> void:
	var skill := _strike_skill("skill:shipped", "dodge_burst", 0.0)
	var doc := LedgerSupport.ledger_doc([skill], [])

	assert_str(FullRunLedger.seed_from_doc(ACTOR, doc)).is_empty()
	assert_bool(SkillLedger.has_skill_for(ACTOR, "skill:shipped")).is_true()


func test_a_dropped_motif_is_not_registered_and_its_skill_seeds_nothing() -> void:
	var skill := _strike_skill("skill:gone", "mined:test_striker", 0.0)
	var doc := LedgerSupport.ledger_doc([skill], [_strike_motif()])
	doc["mined_motifs"][0]["status"] = "dropped"

	var error := FullRunLedger.seed_from_doc(ACTOR, doc)

	assert_str(error).starts_with("unresolved-trigger:skill:gone")
	assert_dict(MotifCatalog.document_for("mined:test_striker")).is_empty()
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


func test_an_unresolved_trigger_seeds_nothing() -> void:
	var good := _strike_skill("skill:good", "dodge_burst", 0.0)
	var bad := _strike_skill("skill:bad", "no_such_motif", 0.0)
	var doc := LedgerSupport.ledger_doc([good, bad], [])

	var error := FullRunLedger.seed_from_doc(ACTOR, doc)

	assert_str(error).starts_with("unresolved-trigger:skill:bad")
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


func test_a_schema_invalid_skill_seeds_nothing() -> void:
	var good := _strike_skill("skill:good", "dodge_burst", 0.0)
	var invalid: Dictionary = TestSupport.make_effect_skill(
		[EffectSupport.strike_effect("heat")], {"id": "skill:invalid", "trigger": "dodge_burst"}
	)
	invalid["effects"] = "not-an-array"
	var doc := LedgerSupport.ledger_doc([good], [])
	(
		doc["skills"]
		. append(
			{
				"id": "skill:invalid",
				"motif_id": "dodge_burst",
				"granted_at": "test",
				"proficiency": 0.0,
				"skill": invalid,
			}
		)
	)

	var error := FullRunLedger.seed_from_doc(ACTOR, doc)

	assert_str(error).starts_with("invalid-skill:skill:invalid")
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


func test_a_missing_file_returns_an_error_and_seeds_nothing() -> void:
	var error := FullRunLedger.seed_from_file(ACTOR, "res://tests/fixtures/no_such_file.json")
	assert_str(error).starts_with("unreadable:")
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


func test_a_file_that_is_not_json_returns_an_error_and_seeds_nothing() -> void:
	var error := FullRunLedger.seed_from_file(ACTOR, "res://project.godot")
	assert_str(error).is_not_empty()
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


## The committed fixture is the recorded export's bytes behind one `_note` line.
## Rebuild the export from the fixture and check its digest against the constant
## the export was recorded with.
func test_the_fixture_bytes_are_the_recorded_exports_bytes() -> void:
	var bytes := FileAccess.get_file_as_bytes(FIXTURE)
	assert_int(bytes.size()).is_greater(0)
	var newline := bytes.find(0x0A)
	assert_int(newline).is_greater(0)
	var rebuilt := PackedByteArray([0x7B])
	rebuilt.append_array(bytes.slice(newline + 1))

	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(rebuilt)
	assert_str(hashing.finish().hex_encode()).is_equal(EXPORT_SHA256)


func test_the_fixture_note_records_the_provenance() -> void:
	var doc: Dictionary = ContractLoader.read_json(FIXTURE)
	var note := str(doc["_note"])
	assert_str(note).contains(EXPORT_SHA256)
	assert_str(note).contains("player:1161734654")
	assert_str(note).contains("2026-11-14T01:04:10.226228+00:00")
	assert_str(note).contains("oracle skills table, ledger order (granted_at, id)")


func test_the_fixture_holds_twenty_valid_skills_and_nine_active_motifs() -> void:
	var doc: Dictionary = ContractLoader.read_json(FIXTURE)
	var skills: Array = doc["skills"]
	var motifs: Array = doc["mined_motifs"]
	assert_int(skills.size()).is_equal(20)
	assert_int(motifs.size()).is_equal(9)

	var ids := {}
	var strikes := 0
	var tier0 := 0
	for entry: Dictionary in skills:
		ids[str(entry["id"])] = true
		var skill: Dictionary = entry["skill"]
		assert_array(ContractLoader.validate("skill", skill)).is_empty()
		for effect: Dictionary in skill["effects"]:
			if str(effect["target"]) == "verb.strike.power":
				strikes += 1
				break
		if str(skill["trigger"]) == "mined:tier0_striker":
			tier0 += 1
	assert_int(ids.size()).is_equal(20)
	assert_int(strikes).is_equal(18)
	assert_int(tier0).is_equal(5)
	for motif: Dictionary in motifs:
		assert_str(str(motif["status"])).is_equal("active")
		assert_array(ContractLoader.validate("motif", motif["document"])).is_empty()


func test_seeding_the_committed_fixture_loads_every_skill_at_its_recorded_proficiency() -> void:
	assert_str(FullRunLedger.seed_from_file(ACTOR, FIXTURE)).is_empty()

	var doc: Dictionary = ContractLoader.read_json(FIXTURE)
	var held := SkillLedger.skills_for(ACTOR)
	assert_int(held.size()).is_equal(20)
	for index: int in 20:
		assert_str(str(held[index]["id"])).is_equal(str(doc["skills"][index]["id"]))
	assert_float(LedgerSupport.proficiency_of(ACTOR, str(doc["skills"][0]["id"]))).is_equal_approx(
		99.99999999999973, 1e-9
	)
	for entry: Dictionary in doc["skills"]:
		assert_float(LedgerSupport.proficiency_of(ACTOR, str(entry["id"]))).is_equal(
			float(entry["proficiency"])
		)


## The `--bot-ledger` guard: with the oracle link live, the bot refuses the
## switch and seeds nothing, so a measurement fixture never reaches the oracle.
func test_a_bare_bot_refuses_the_ledger_while_the_oracle_link_is_live() -> void:
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD, "")

	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	var body := TestSupport.make_player(ACTOR)
	add_child(auto_free(body))
	bot.actor = body
	bot.ledger_path = FIXTURE
	add_child(bot)

	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()
	bot._physics_process(0.0)
	assert_str(str(bot.last_result["status"])).is_equal("failed")
	assert_str(str(bot.last_result["reason"])).is_equal("ledger:oracle-active")
	TestSupport.reset_oracle_link()


func test_a_bare_bot_seeds_the_ledger_while_the_oracle_link_is_inactive() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	var body := TestSupport.make_player(ACTOR)
	add_child(auto_free(body))
	bot.actor = body
	bot.ledger_path = FIXTURE
	add_child(bot)

	assert_int(SkillLedger.skills_for(ACTOR).size()).is_equal(20)
