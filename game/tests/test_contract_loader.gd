extends GdUnitTestSuite

# The game side must reach the same verdict as the oracle on every golden
# fixture; CI diffs the two pass/fail matrices (RFC 0001, Epic I).

const MINIBOSS_KEYS := ["name", "will_max", "motif_id"]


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


func test_rotation_fixtures() -> void:
	_assert_fixture_verdicts("rotation")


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
	_assert_named_fixtures(
		"valid",
		[
			"20_refresh_with_calm.json",
			"21_refresh_vitals_omitting_calm.json",
			"22_refresh_vitals_calm_zero.json",
		],
		true
	)


## The other side of the same field: a negative bonus, a non-number, an explicit
## null, the near-miss key `calm`, and a vitals naming calm alone — making calm
## optional must not loosen the three pool bonuses that still travel together.
func test_the_vitals_fixtures_breaking_the_calm_grammar_are_rejected() -> void:
	_assert_named_fixtures(
		"invalid",
		[
			"16_refresh_vitals_calm_negative.json",
			"17_refresh_vitals_calm_not_a_number.json",
			"18_refresh_vitals_calm_null.json",
			"19_refresh_vitals_unknown_key.json",
			"20_refresh_vitals_calm_alone.json",
		],
		false
	)


## `kept_skills` names the skills a dying body keeps into its next run (D-DEATH,
## RFC 0011). Named beside the sweep for the calm fixtures' reason: a
## death naming kept skills and a death keeping nothing are both the ordinary
## death frame, and only a named test says the absent key is a legal answer.
func test_the_death_fixtures_carrying_kept_skills_are_accepted() -> void:
	_assert_named_fixtures(
		"valid", ["37_death_keeps_a_skill.json", "38_death_keeps_nothing.json"], true
	)


## The other side of the same field: an empty skill id in the list, and an
## explicit null — omission is the way to name nothing kept.
func test_the_death_fixtures_breaking_the_kept_skills_grammar_are_rejected() -> void:
	_assert_named_fixtures(
		"invalid",
		["37_death_kept_skills_item_empty_string.json", "38_death_kept_skills_null.json"],
		false
	)


## The bounds GDScript checks by hand (no `uniqueItems`, no `maxItems`): five ids
## pass, and six, a repeat, the retired single `kept_skill`, or a non-boolean
## `bought_slot` each fail naming the rule they broke.
func test_a_death_frame_is_held_to_the_kept_skills_bounds() -> void:
	var base := {"actor": "player:1", "floor": 3, "killer": "npc:persona:3:0", "t_ms": 428000}
	var five := ["skill:a", "skill:b", "skill:c", "skill:d", "skill:e"]
	(
		assert_array(
			ContractLoader.validate(
				"death", base.merged({ContractLinkChecks.KEPT_SKILLS_FIELD: five})
			)
		)
		. is_empty()
	)
	var cases := [
		[
			{ContractLinkChecks.KEPT_SKILLS_FIELD: five + ["skill:f"]},
			"death.%s: at most 5 skills" % ContractLinkChecks.KEPT_SKILLS_FIELD,
		],
		[
			{ContractLinkChecks.KEPT_SKILLS_FIELD: ["skill:a", "skill:a"]},
			"death.%s: expected unique skill ids" % ContractLinkChecks.KEPT_SKILLS_FIELD,
		],
		[{"kept_skill": "skill:a"}, "death: unexpected key kept_skill"],
		[
			{ContractLinkChecks.BOUGHT_SLOT_FIELD: "yes"},
			"death.%s: expected a boolean" % ContractLinkChecks.BOUGHT_SLOT_FIELD,
		],
	]
	for case: Array in cases:
		var errors: Array = ContractLoader.validate("death", base.merged(case[0]))
		(
			assert_array(errors)
			. override_failure_message("%s should fail with %s" % [str(case[0]), case[1]])
			. is_equal([case[1]])
		)


## `epoch` names the game process that sent a death or a panel resolution (#335),
## so the oracle can tell a restarted process's reused seq from a resend. Named
## beside the sweep for the kept_skills fixtures' reason: only a named test says
## the stamped frames are the ordinary ones, with one optional key more.
func test_the_death_and_panel_fixtures_carrying_epoch_are_accepted() -> void:
	_assert_named_fixtures(
		"valid", ["39_death_with_epoch.json", "40_panel_resolved_with_epoch.json"], true
	)


## The other side of the same field: an empty epoch, and an explicit null, on
## each frame — omission is the only way to say a game sent none.
func test_the_epoch_fixtures_breaking_the_absent_not_null_grammar_are_rejected() -> void:
	_assert_named_fixtures(
		"invalid",
		[
			"39_death_epoch_empty_string.json",
			"40_death_epoch_null.json",
			"41_panel_resolved_epoch_empty_string.json",
			"42_panel_resolved_epoch_null.json",
		],
		false
	)


## A body whose HP reached zero is downed, not dead (D-DOWNED, RFC 0006 S2).
## Named beside the sweep for the calm fixtures' reason: the sweep counts files,
## and what matters here is that the downed frame and the death that may follow
## it are two separate shapes the game accepts.
func test_the_downed_fixtures_are_accepted() -> void:
	_assert_named_fixtures(
		"valid",
		[
			"23_downed.json",
			"24_downed_by_self.json",
			"30_death_after_downed.json",
			"31_death_after_downed_by_self.json",
		],
		true
	)


## One valid frame per panel option, plus the ceiling that reads 0 after its
## spend — a legal figure the contract deliberately says nothing more about —
## one frame per payer (D-SACRIFICE, RFC 0007 S1), and a let go.
func test_the_panel_option_fixtures_are_accepted() -> void:
	_assert_named_fixtures(
		"valid",
		[
			"25_panel_struggle.json",
			"26_panel_aggress.json",
			"27_panel_escape.json",
			"28_panel_call_out.json",
			"29_panel_ceiling_spent.json",
			"33_panel_paid_with_hp_max.json",
			"34_panel_paid_with_skill.json",
			"35_panel_paid_with_scar.json",
			"36_panel_let_go.json",
		],
		true
	)


## The other side of the same grammar: a missing attribution, a negative
## ceiling, a killer on a body that has not been killed, four ways to spell an
## option wrong, a missing option, an outcome outside the vocabulary, a negative
## cost, a death that tried to grow a field, a skill payment naming no skill, a
## skill named on a payment no skill made, a payer outside the set, and a
## downing ordinal below the first downing.
func test_the_fixtures_breaking_the_downed_grammar_are_rejected() -> void:
	_assert_named_fixtures(
		"invalid",
		[
			"21_downed_missing_downed_by.json",
			"22_downed_negative_hp_max.json",
			"23_downed_unknown_key.json",
			"24_panel_option_outside_the_set.json",
			"25_panel_option_call_out_with_a_space.json",
			"26_panel_option_is_a_verb.json",
			"27_panel_missing_option.json",
			"28_panel_outcome_outside_the_set.json",
			"29_panel_negative_cost.json",
			"30_death_with_panel_option.json",
			"33_panel_skill_missing_skill_id.json",
			"34_panel_skill_id_without_skill_paid_with.json",
			"35_panel_paid_with_outside_the_set.json",
			"36_downed_downing_ordinal_zero.json",
		],
		false
	)


## A verdict says the frame was refused; only the message says it was refused
## for being outside the closed set of five rather than for some other key.
func test_an_option_outside_the_set_is_refused_with_the_error_naming_option() -> void:
	var file_names := [
		"24_panel_option_outside_the_set.json",
		"25_panel_option_call_out_with_a_space.json",
		"26_panel_option_is_a_verb.json",
	]

	for file_name in file_names:
		var path := (
			"%s/fixtures/link_message/invalid/%s" % [ContractLoader.contract_dir(), file_name]
		)
		var doc: Dictionary = _load_doc(path)

		var errors: Array = ContractLoader.validate("link_message", doc)

		var expected := (
			"link_message.payload.option: %s is not a legal value" % str(doc["payload"]["option"])
		)
		(
			assert_array(errors)
			. override_failure_message(
				"%s: expected [%s], got %s" % [file_name, expected, str(errors)]
			)
			. is_equal([expected])
		)


## A skill payment and the skill that paid travel together (D-SACRIFICE, RFC
## 0007 S1). Refused either way round — a skill payment naming no skill, a
## skill named on the ceiling's payment, and a skill named on a frame that
## names no payer at all, which is the ceiling by default — and refused for
## the pairing rather than for some other key.
func test_a_skill_id_rides_only_a_skill_payment() -> void:
	var dir := ContractLoader.contract_dir()
	var implicit_ceiling: Dictionary = _load_doc(
		"%s/fixtures/link_message/valid/25_panel_struggle.json" % dir
	)
	implicit_ceiling["payload"]["skill_id"] = "skill:answering-step"
	var docs := {
		"33_panel_skill_missing_skill_id.json":
		_load_doc("%s/fixtures/link_message/invalid/33_panel_skill_missing_skill_id.json" % dir),
		"34_panel_skill_id_without_skill_paid_with.json":
		_load_doc(
			"%s/fixtures/link_message/invalid/34_panel_skill_id_without_skill_paid_with.json" % dir
		),
		"25_panel_struggle.json with a skill_id": implicit_ceiling,
	}
	var expected := (
		"%s: %s"
		% [
			"link_message.payload",
			"skill_id names the skill that paid, exactly when paid_with is skill"
		]
	)

	for label: String in docs:
		var errors: Array = ContractLoader.validate("link_message", docs[label])

		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [label, expected, str(errors)])
			. is_equal([expected])
		)


## The payer is a closed set of three; an ember is not a general sacrifice
## (D-EMBER), and the refusal names `paid_with`.
func test_a_payer_outside_the_set_is_refused_naming_paid_with() -> void:
	var path := (
		"%s/fixtures/link_message/invalid/35_panel_paid_with_outside_the_set.json"
		% ContractLoader.contract_dir()
	)

	var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

	(
		assert_array(errors)
		. override_failure_message("expected the paid_with message, got %s" % str(errors))
		. is_equal(["link_message.payload.paid_with: ember is not a legal value"])
	)


## The downing ordinal counts from the first downing, and rides the downed frame
## both when named and when a game without the count leaves it out.
func test_the_downing_ordinal_is_optional_and_counts_from_one() -> void:
	var dir := ContractLoader.contract_dir()
	var without_ordinal: Dictionary = _load_doc(
		"%s/fixtures/link_message/valid/23_downed.json" % dir
	)
	without_ordinal["payload"].erase("downing_ordinal")
	assert_array(ContractLoader.validate("link_message", without_ordinal)).is_empty()

	var zero: Dictionary = _load_doc(
		"%s/fixtures/link_message/invalid/36_downed_downing_ordinal_zero.json" % dir
	)
	assert_array(ContractLoader.validate("link_message", zero)).is_equal(
		["link_message.payload.downing_ordinal: below 1.0"]
	)


## The three frames one downed state produces, for each of the five options.
## The death carries no option — its shape is frozen — so the only thing tying
## it to the downed frame is the killer, which is that frame's `downed_by`.
func test_a_downed_sequence_validates_for_every_option() -> void:
	for option in ContractLoader.downed_options():
		var frames := _downed_sequence(str(option))

		for frame in frames:
			var errors: Array = ContractLoader.validate("link_message", frame)
			(
				assert_array(errors)
				. override_failure_message(
					"%s (%s) should be accepted, got %s" % [frame["type"], str(option), str(errors)]
				)
				. is_empty()
			)

		(
			assert_str(str(frames[2]["payload"]["killer"]))
			. override_failure_message("the death's killer is the downed frame's downed_by")
			. is_equal(str(frames[0]["payload"]["downed_by"]))
		)


## Death did not grow a field: a death from downed is the ordinary death frame,
## and a `panel_option` on one is an unexpected key rather than a new column.
func test_the_death_frame_did_not_grow_a_panel_option() -> void:
	_assert_named_fixtures("valid", ["05_death.json"], true)
	_assert_named_fixtures("invalid", ["30_death_with_panel_option.json"], false)

	var path := (
		"%s/fixtures/link_message/invalid/30_death_with_panel_option.json"
		% ContractLoader.contract_dir()
	)

	var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

	(
		assert_array(errors)
		. override_failure_message("expected the unexpected-key message, got %s" % str(errors))
		. contains(["link_message.payload: unexpected key panel_option"])
	)


## Floor five's bravest (D-BRAVEST, RFC 0008 S1): a miniboss event may carry a
## name, a will pool and the shipped motif its rite is invented from. Named
## beside the floor sweep for the calm fixtures' reason — the sweep counts
## files, and only a named test says the three keys survived validation intact.
func test_floor_fives_bravest_is_accepted_with_its_fields_intact() -> void:
	var doc: Dictionary = _load_doc(_floor_fixture_path("05_miniboss_bravest.json"))

	var errors: Array = ContractLoader.validate("floor", doc)

	(
		assert_array(errors)
		. override_failure_message("floor five's bravest should be accepted, got %s" % str(errors))
		. is_empty()
	)
	var event: Dictionary = doc["events"][0]
	assert_str(str(event["kind"])).is_equal(ContractVocabulary.MINIBOSS_EVENT_KIND)
	assert_str(str(event["name"])).is_equal("Halbrec")
	assert_int(int(event["will_max"])).is_equal(90)
	assert_str(str(event["motif_id"])).is_equal("dodge_burst")


## The three miniboss keys belong to `kind: miniboss` and nothing else, and the
## refusal names the key rather than failing on some other ground.
func test_a_miniboss_field_on_another_kind_is_refused_naming_the_key() -> void:
	for key in MINIBOSS_KEYS:
		var doc := _floor_five_with_a_bare_event()
		var event: Dictionary = doc["events"][0]
		event["kind"] = "shop"
		event[key] = _bravest_event()[key]

		var errors: Array = ContractLoader.validate("floor", doc)

		var expected := "floor.events[0]: %s rides only a miniboss event" % key
		(
			assert_array(errors)
			. override_failure_message("%s: expected [%s], got %s" % [key, expected, str(errors)])
			. is_equal([expected])
		)


## Optional, never null — omission is the only way to say a miniboss has none.
func test_a_miniboss_field_is_optional_and_never_null() -> void:
	var bare := _floor_five_with_a_bare_event()
	assert_array(ContractLoader.validate("floor", bare)).is_empty()

	for key in MINIBOSS_KEYS:
		var doc: Dictionary = _load_doc(_floor_fixture_path("05_miniboss_bravest.json"))
		doc["events"][0][key] = null

		var errors: Array = ContractLoader.validate("floor", doc)

		(
			assert_array(errors)
			. override_failure_message("%s: an explicit null should be rejected" % key)
			. is_not_empty()
		)


## A boss entry may carry its own name (D-TAUNT, RFC 0008 S1), optional, never
## null, and bounded the way a persona's name is.
func test_a_boss_entry_carrying_its_name_is_accepted() -> void:
	var doc: Dictionary = _load_doc(_floor_fixture_path("02_deeper_floor.json"))

	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_str(str(doc["boss"]["name"])).is_equal("Ossery")

	doc["boss"]["name"] = null
	(
		assert_array(ContractLoader.validate("floor", doc))
		. override_failure_message("an explicit null boss name should be rejected")
		. contains(["floor.boss.name: expected a non-empty string"])
	)

	doc["boss"]["name"] = "N".repeat(ContractLoader.PERSONA_NAME_MAX_LEN + 1)
	assert_array(ContractLoader.validate("floor", doc)).is_equal(
		["floor.boss.name: longer than 40 characters"]
	)


## A hello may carry the taunts fired for the bodies it names (D-TAUNT, RFC 0008
## S1); a hello without the key is the ordinary one, as before.
func test_the_hello_fixtures_with_and_without_taunts_are_accepted() -> void:
	_assert_named_fixtures(
		"valid", ["01_hello.json", "19_hello_with_actors.json", "41_hello_with_taunts.json"], true
	)


## Each taunt is held to its own grammar, and the refusal names the key.
func test_a_taunt_breaking_its_grammar_is_refused_naming_the_key() -> void:
	var cases := {
		"boss_name": ["", "link_message.payload.taunts[0].boss_name: expected a non-empty string"],
		"floor": [-1, "link_message.payload.taunts[0].floor: below 0.0"],
		"text":
		[
			"x".repeat(ContractLoader.PERSONA_TEXT_MAX_LEN + 1),
			"link_message.payload.taunts[0].text: longer than 400 characters"
		],
	}
	for key: String in cases:
		var doc: Dictionary = _load_doc(
			(
				"%s/fixtures/link_message/valid/41_hello_with_taunts.json"
				% ContractLoader.contract_dir()
			)
		)
		doc["payload"]["taunts"][0][key] = cases[key][0]

		var errors: Array = ContractLoader.validate("link_message", doc)

		(
			assert_array(errors)
			. override_failure_message(
				"%s: expected [%s], got %s" % [key, cases[key][1], str(errors)]
			)
			. is_equal([cases[key][1]])
		)


## A refresh may carry the one taunt just stored, pushed once (D-TAUNT, RFC 0008
## A4). It names its own body, so it needs no `actor` beside it.
func test_a_refresh_carrying_a_taunt_is_accepted() -> void:
	_assert_named_fixtures("valid", ["45_refresh_with_taunt.json"], true)


## The refresh's taunt is held to the same grammar as the hello's, and the
## refusal names the missing key rather than the `taunts` key itself.
func test_a_refresh_taunt_missing_its_boss_name_is_refused_naming_the_key() -> void:
	var doc: Dictionary = _load_doc(
		(
			"%s/fixtures/link_message/invalid/54_refresh_taunt_missing_boss_name.json"
			% ContractLoader.contract_dir()
		)
	)

	var errors: Array = ContractLoader.validate("link_message", doc)

	assert_array(errors).is_equal(
		["link_message.payload.taunts[0]: missing required key boss_name"]
	)


## A body walked back up and ended its run alive (D-RETURN, RFC 0008 S1): the
## return frame with and without the sending process's epoch (#335).
func test_the_returned_fixtures_are_accepted() -> void:
	_assert_named_fixtures("valid", ["42_returned.json", "43_returned_with_epoch.json"], true)


## The other side of the same field: an empty epoch, and an explicit null.
func test_the_returned_fixtures_breaking_the_epoch_grammar_are_rejected() -> void:
	_assert_named_fixtures(
		"invalid", ["43_returned_epoch_empty_string.json", "44_returned_epoch_null.json"], false
	)


## Registered as a bare doc type too, the way `death` is, so a future sender
## can validate its payload on the way in.
func test_a_returned_payload_validates_as_its_own_doc_type() -> void:
	var doc: Dictionary = _load_doc(
		"%s/fixtures/link_message/valid/43_returned_with_epoch.json" % ContractLoader.contract_dir()
	)

	(
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RETURNED, doc["payload"]))
		. is_empty()
	)


## A bravest's death is worth reporting (D-BRAVEST, RFC 0008 S1): the ordinary
## death frame, with a body that carries no persona.
func test_a_death_whose_actor_is_a_miniboss_is_accepted() -> void:
	_assert_named_fixtures("valid", ["44_death_miniboss_actor.json"], true)


## A hello may name the run the game is in and carry the world's account (RFC
## 0010 S1); a run_ended closes a run however it ends. A hello without either
## key is the ordinary one, as before.
func test_the_hello_and_run_ended_fixtures_are_accepted() -> void:
	var names := ["01_hello.json", "46_hello_with_run.json", "47_hello_with_account.json"]
	names += ["48_hello_with_run_and_account.json", "49_run_ended_death.json"]
	names += ["50_run_ended_returned.json", "51_run_ended_eight_actors.json"]
	_assert_named_fixtures("valid", names, true)


## Every way the run, the account and run_ended can break their grammar,
## including the oracle-internal `abandoned` reason, which never travels. They
## are the invalid block 55-74; RFC 0011's fixtures follow from 75.
func test_the_fixtures_breaking_the_run_grammar_are_rejected() -> void:
	var names: Array = []
	for file_name in _fixture_paths("link_message", "invalid").map(
		func(path: String) -> String: return path.get_file()
	):
		var number := int(file_name.get_slice("_", 0))
		if number >= 55 and number <= 74:
			names.append(file_name)
	assert_int(names.size()).is_equal(20)
	_assert_named_fixtures("invalid", names, false)


## The refusals name the key: an account paragraph past 600 characters, a null
## run, and a run_ended holding no body or one more than a hello may name.
func test_a_run_or_account_breaking_its_grammar_is_refused_naming_the_key() -> void:
	var dir := "%s/fixtures/link_message/valid" % ContractLoader.contract_dir()
	var hello: Dictionary = _load_doc("%s/48_hello_with_run_and_account.json" % dir)
	hello["payload"]["account"]["text"] = "a".repeat(ContractLinkChecks.MAX_ACCOUNT_TEXT_LEN + 1)
	assert_array(ContractLoader.validate("link_message", hello)).is_equal(
		["link_message.payload.account.text: longer than 600 characters"]
	)
	hello["payload"].erase("account")
	hello["payload"]["run"] = null
	assert_array(ContractLoader.validate("link_message", hello)).is_equal(
		["link_message.payload.run: expected a non-empty string"]
	)
	for count in [0, ContractLinkChecks.MAX_HELLO_ACTORS + 1]:
		var ended: Dictionary = _load_doc("%s/49_run_ended_death.json" % dir)
		ended["payload"]["actors"] = range(count).map(
			func(i: int) -> String: return "player:%d" % i
		)
		assert_array(ContractLoader.validate("link_message", ended)).is_equal(
			["link_message.payload.actors: expected 1 to 8 actors"]
		)


## The rotation ops (RFC 0010 S1) are defined once on `ContractRotationChecks`,
## and they and the clamp must be the schema's — the game never ships
## rotation.json, so this reads it from the repo like the rest of the suite.
func test_rotation_ops_and_clamp_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/rotation.json" % ContractLoader.contract_dir()
	)
	var defs: Dictionary = schema["$defs"]
	var ops: Array = []
	for key: String in defs:
		if (defs[key] as Dictionary).has("properties"):
			ops.append(defs[key]["properties"]["op"]["const"])
	assert_array(ContractRotationChecks.ROTATION_OPS).contains_exactly_in_any_order(ops)
	var shift: Dictionary = defs["roster_mix"]["properties"]["shift"]
	assert_float(ContractRotationChecks.MAX_SHIFT).is_equal(float(shift["maximum"]))
	assert_float(-ContractRotationChecks.MAX_SHIFT).is_equal(float(shift["minimum"]))


## The `last_verbs` field name and width the game reads from `ContractLoader`
## are the ones `event.json` pins: a rename or a resize on either side fails
## here, not in some consumer that happened to restate one of them.
func test_last_verbs_field_name_and_width_match_the_event_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/event.json" % ContractLoader.contract_dir()
	)
	var ctx_def: Dictionary = {}
	for key: String in schema["$defs"]:
		var def: Dictionary = schema["$defs"][key]
		if def.has("properties") and (def["properties"] as Dictionary).has("last_verbs"):
			ctx_def = def
	(
		assert_bool(ctx_def.is_empty())
		. override_failure_message("no event.json $defs entry has a last_verbs property")
		. is_false()
	)
	var props: Dictionary = ctx_def["properties"]
	assert_str(ContractLoader.LAST_VERBS_FIELD).is_equal("last_verbs")
	assert_bool(props.has(ContractLoader.LAST_VERBS_FIELD)).is_true()
	assert_array(ctx_def["required"]).contains([ContractLoader.LAST_VERBS_FIELD])
	var prop: Dictionary = props[ContractLoader.LAST_VERBS_FIELD]
	assert_int(int(prop["minItems"])).is_equal(ContractLoader.LAST_VERBS_LEN)
	assert_int(int(prop["maxItems"])).is_equal(ContractLoader.LAST_VERBS_LEN)


## The refusal text names the field. These literals are deliberate: they pin
## the rendered message independently of the constant it is built from.
func test_a_ctx_last_verbs_of_the_wrong_width_is_refused_naming_the_field() -> void:
	var path := "%s/fixtures/event/valid/01_strike_hit.json" % ContractLoader.contract_dir()
	var doc: Dictionary = _load_doc(path)
	doc["ctx"]["last_verbs"] = [null, null]

	var errors: Array = ContractLoader.validate("event", doc)

	assert_array(errors).contains(["event.ctx.last_verbs: expected 3 entries"])


func test_a_ctx_last_verbs_that_is_not_an_array_or_names_a_non_verb_is_refused() -> void:
	var path := "%s/fixtures/event/valid/01_strike_hit.json" % ContractLoader.contract_dir()
	var not_array: Dictionary = _load_doc(path)
	not_array["ctx"]["last_verbs"] = "strike"
	var bogus: Dictionary = _load_doc(path)
	bogus["ctx"]["last_verbs"] = ["bogus", null, null]

	assert_array(ContractLoader.validate("event", not_array)).contains(
		["event.ctx.last_verbs: expected an array"]
	)
	assert_array(ContractLoader.validate("event", bogus)).contains(
		["event.ctx.last_verbs: bogus is not a verb"]
	)


## A rotation is an object holding a `moves` array; anything else is refused
## before a move is read, the way a backlash's `op` is.
func test_a_rotation_document_needs_its_moves_array() -> void:
	assert_array(ContractLoader.validate("rotation", {})).is_equal(
		["rotation: missing required key moves"]
	)
	assert_array(ContractLoader.validate("rotation", {"moves": {}})).is_equal(
		["rotation.moves: expected an array"]
	)


## A floor at rotation one names itself and its personas their kin and their
## text's source (RFC 0010 S1); each field is optional, never null, and bounded
## the way a persona's name is.
func test_a_rotation_one_floor_is_accepted_and_its_fields_are_held_to_grammar() -> void:
	var path := _floor_fixture_path("07_rotation_one_persona_ids.json")
	var doc: Dictionary = _load_doc(path)
	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	assert_int(int(doc["rotation"])).is_equal(1)
	assert_str(str(doc["name"])).is_equal("The Floor of Lamps")
	assert_str(str(doc["personas"][0]["lineage"])).is_equal("Oreni")
	assert_str(str(doc["personas"][1]["source"])).is_equal("recorded")
	var cases := [
		["rotation", null, "floor.rotation: expected an integer"],
		["name", null, "floor.name: expected a non-empty string"],
		["name", "N".repeat(41), "floor.name: longer than 40 characters"],
		["lineage", null, "floor.personas[0].lineage: expected a non-empty string"],
		["lineage", "L".repeat(41), "floor.personas[0].lineage: longer than 40 characters"],
		["source", null, "floor.personas[0].source: <null> is not a legal value"],
		["source", "hybrid", "floor.personas[0].source: hybrid is not a legal value"],
	]
	for case: Array in cases:
		var edited: Dictionary = _load_doc(path)
		var target: Dictionary = (
			edited if case[0] in ["rotation", "name"] else edited["personas"][0]
		)
		target[case[0]] = case[1]
		var errors: Array = ContractLoader.validate("floor", edited)
		assert_array(errors).override_failure_message("%s: got %s" % [case, errors]).contains(
			[case[2]]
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


## The consolidated definition (#278) must still produce the same 14 values in
## the same order — a pin against a future typo in a TYPE_* constant, or a
## future reviewer re-introducing a raw literal at a dispatch site.
func test_link_message_types_are_defined_once() -> void:
	(
		assert_array(ContractLinkChecks.LINK_MESSAGE_TYPES)
		. is_equal(
			[
				ContractLinkChecks.TYPE_HELLO,
				ContractLinkChecks.TYPE_EVENT,
				ContractLinkChecks.TYPE_ACK,
				ContractLinkChecks.TYPE_GRANT,
				ContractLinkChecks.TYPE_DEATH,
				ContractLinkChecks.TYPE_MEDITATE,
				ContractLinkChecks.TYPE_REFRESH,
				ContractLinkChecks.TYPE_OFFER_REQUEST,
				ContractLinkChecks.TYPE_OFFER,
				ContractLinkChecks.TYPE_OFFER_CHOICE,
				ContractLinkChecks.TYPE_DOWNED,
				ContractLinkChecks.TYPE_PANEL_RESOLVED,
				ContractLinkChecks.TYPE_RETURNED,
				ContractLinkChecks.TYPE_RUN_ENDED,
			]
		)
	)
	assert_str(ContractLinkChecks.TYPE_RUN_ENDED).is_equal("run_ended")
	assert_str(ContractLinkChecks.TYPE_DEATH).is_equal("death")
	assert_str(ContractLinkChecks.TYPE_RETURNED).is_equal("returned")
	assert_str(ContractLinkChecks.TYPE_DOWNED).is_equal("downed")
	assert_str(ContractLinkChecks.TYPE_PANEL_RESOLVED).is_equal("panel_resolved")
	assert_str(ContractLinkChecks.TYPE_MEDITATE).is_equal("meditate")


## The backlash ops (#327) are defined once on `ContractBacklashChecks`, and the
## list must be the schema's `backlash_op` enum — a pin against a typo in an
## `OP_*` constant, or a reviewer re-typing a raw literal at a dispatch site.
func test_backlash_ops_are_defined_once() -> void:
	(
		assert_array(ContractBacklashChecks.BACKLASH_OPS)
		. override_failure_message(
			(
				"BACKLASH_OPS %s should match the schema backlash_op enum %s"
				% [ContractBacklashChecks.BACKLASH_OPS, ContractLoader.backlash_ops()]
			)
		)
		. contains_exactly_in_any_order(ContractLoader.backlash_ops())
	)
	(
		assert_array(ContractBacklashChecks.BACKLASH_OPS)
		. is_equal(
			[
				ContractBacklashChecks.OP_PANEL_SHUFFLE,
				ContractBacklashChecks.OP_VERB_SUBSTITUTE,
				ContractBacklashChecks.OP_AIM_DRIFT,
			]
		)
	)
	assert_str(ContractBacklashChecks.OP_PANEL_SHUFFLE).is_equal("panel_shuffle")
	assert_str(ContractBacklashChecks.OP_VERB_SUBSTITUTE).is_equal("verb_substitute")
	assert_str(ContractBacklashChecks.OP_AIM_DRIFT).is_equal("aim_drift")


func test_verb_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.verbs()).has_size(13)


func test_target_path_enum_loaded_from_schema() -> void:
	assert_array(ContractLoader.target_paths()).has_size(63)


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
		["downed_option", ContractLoader.downed_options()],
		["paid_with", ContractLoader.paid_with_values()],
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


## Judges `link_message` fixtures named one by one, where the sweep above globs
## a whole directory. Every fixture-list test in this file is a link_message
## one — the floor tests each load a single document to edit — so the doc type
## is fixed rather than taken as an argument; a second doc type needing lists
## of names is what would earn the parameter.
func _assert_named_fixtures(kind: String, file_names: Array, expect_valid: bool) -> void:
	for file_name in file_names:
		var path := (
			"%s/fixtures/link_message/%s/%s" % [ContractLoader.contract_dir(), kind, file_name]
		)

		var errors: Array = ContractLoader.validate("link_message", _load_doc(path))

		if expect_valid:
			(
				assert_array(errors)
				. override_failure_message(
					"%s should be accepted, got %s" % [file_name, str(errors)]
				)
				. is_empty()
			)
		else:
			(
				assert_array(errors)
				. override_failure_message("%s should be rejected, got no errors" % file_name)
				. is_not_empty()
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


func _floor_fixture_path(file_name: String) -> String:
	return "%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]


func _bravest_event() -> Dictionary:
	var doc: Dictionary = _load_doc(_floor_fixture_path("05_miniboss_bravest.json"))
	return doc["events"][0]


## Floor five's document with its miniboss event stripped of the three optional
## keys, so a case can put back exactly the one it is about.
func _floor_five_with_a_bare_event() -> Dictionary:
	var doc: Dictionary = _load_doc(_floor_fixture_path("05_miniboss_bravest.json"))
	for key in MINIBOSS_KEYS:
		(doc["events"][0] as Dictionary).erase(key)
	return doc


## The three frames one downed state produces: downed, the panel resolution,
## and the death that ends it. The panel frame's option is replaced rather than
## a fixture being added per option, because the death carries no option and
## would be byte-identical four times over.
func _downed_sequence(option: String) -> Array:
	var dir := ContractLoader.contract_dir()
	var downed: Dictionary = _load_doc("%s/fixtures/link_message/valid/23_downed.json" % dir)
	var panel: Dictionary = _load_doc("%s/fixtures/link_message/valid/25_panel_struggle.json" % dir)
	var death: Dictionary = _load_doc(
		"%s/fixtures/link_message/valid/30_death_after_downed.json" % dir
	)
	panel["payload"]["option"] = option
	return [downed, panel, death]
