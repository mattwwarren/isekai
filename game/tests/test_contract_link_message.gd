extends GdUnitTestSuite

# The `link_message` envelope against its golden fixtures: the directory sweep
# first, then the frames a sweep cannot name (the captured grant, and the calm,
# kept_skills, epoch, taunt, return and run grammars) and the one definition of
# the frame types. Split out of `test_contract_loader.gd` by document (#712);
# the downed state's frames live in `test_contract_link_downed.gd`.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_link_message_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "link_message")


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

	var errors: Array = ContractLoader.validate(
		"link_message", ContractFixtures.load_doc(self, path)
	)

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
## RFC 0015 S1: vitals.body_max_bonus is optional, never null, never negative.
func test_the_vitals_fixture_carrying_body_max_bonus_is_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["81_refresh_vitals_body_max_bonus.json"], true
	)


func test_the_vitals_fixtures_breaking_the_body_max_bonus_grammar_are_rejected() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"invalid",
		[
			"128_refresh_vitals_body_max_bonus_negative.json",
			"129_refresh_vitals_body_max_bonus_null.json"
		],
		false
	)


func test_the_vitals_fixtures_carrying_calm_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"20_refresh_with_calm.json",
				"21_refresh_vitals_omitting_calm.json",
				"22_refresh_vitals_calm_zero.json",
			],
			true
		)
	)


## The other side of the same field: a negative bonus, a non-number, an explicit
## null, the near-miss key `calm`, and a vitals naming calm alone — making calm
## optional must not loosen the three pool bonuses that still travel together.
func test_the_vitals_fixtures_breaking_the_calm_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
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
	)


## `kept_skills` names the skills a dying body keeps into its next run (D-DEATH,
## RFC 0011). Named beside the sweep for the calm fixtures' reason: a
## death naming kept skills and a death keeping nothing are both the ordinary
## death frame, and only a named test says the absent key is a legal answer.
func test_the_death_fixtures_carrying_kept_skills_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["37_death_keeps_a_skill.json", "38_death_keeps_nothing.json"], true
	)


## The other side of the same field: an empty skill id in the list, and an
## explicit null — omission is the way to name nothing kept.
func test_the_death_fixtures_breaking_the_kept_skills_grammar_are_rejected() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"invalid",
		["37_death_kept_skills_item_empty_string.json", "38_death_kept_skills_null.json"],
		false
	)


## The bounds GDScript checks by hand (no `uniqueItems`, no `maxItems`): five ids
## pass, and six, a repeat, the retired single `kept_skill`, or a non-boolean
## `bought_slot` each fail naming the rule they broke.
func test_a_death_frame_is_held_to_the_kept_skills_bounds() -> void:
	var base := {
		"actor": "player:1",
		"floor": 3,
		"killer": "npc:persona:3:0",
		"t_ms": 428000,
		"overkill": 1.0,
		"verb": "strike",
	}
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
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["39_death_with_epoch.json", "40_panel_resolved_with_epoch.json"], true
	)


## The other side of the same field: an empty epoch, and an explicit null, on
## each frame — omission is the only way to say a game sent none.
func test_the_epoch_fixtures_breaking_the_absent_not_null_grammar_are_rejected() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"invalid",
			[
				"39_death_epoch_empty_string.json",
				"40_death_epoch_null.json",
				"41_panel_resolved_epoch_empty_string.json",
				"42_panel_resolved_epoch_null.json",
			],
			false
		)
	)


## A hello may carry the taunts fired for the bodies it names (D-TAUNT, RFC 0008
## S1); a hello without the key is the ordinary one, as before.
func test_the_hello_fixtures_with_and_without_taunts_are_accepted() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"valid",
		["01_hello.json", "19_hello_with_actors.json", "41_hello_with_taunts.json"],
		true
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
		var doc: Dictionary = ContractFixtures.load_doc(
			self,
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
	ContractFixtures.assert_named_fixtures(self, "valid", ["45_refresh_with_taunt.json"], true)


## The refresh's taunt is held to the same grammar as the hello's, and the
## refusal names the missing key rather than the `taunts` key itself.
func test_a_refresh_taunt_missing_its_boss_name_is_refused_naming_the_key() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(
		self,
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
	ContractFixtures.assert_named_fixtures(
		self, "valid", ["42_returned.json", "43_returned_with_epoch.json"], true
	)


## The other side of the same field: an empty epoch, and an explicit null.
func test_the_returned_fixtures_breaking_the_epoch_grammar_are_rejected() -> void:
	ContractFixtures.assert_named_fixtures(
		self,
		"invalid",
		["43_returned_epoch_empty_string.json", "44_returned_epoch_null.json"],
		false
	)


## Registered as a bare doc type too, the way `death` is, so a future sender
## can validate its payload on the way in.
func test_a_returned_payload_validates_as_its_own_doc_type() -> void:
	var doc: Dictionary = ContractFixtures.load_doc(
		self,
		"%s/fixtures/link_message/valid/43_returned_with_epoch.json" % ContractLoader.contract_dir()
	)

	(
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RETURNED, doc["payload"]))
		. is_empty()
	)


## A bravest's death is worth reporting (D-BRAVEST, RFC 0008 S1): the ordinary
## death frame, with a body that carries no persona.
func test_a_death_whose_actor_is_a_miniboss_is_accepted() -> void:
	ContractFixtures.assert_named_fixtures(self, "valid", ["44_death_miniboss_actor.json"], true)


## A hello may name the run the game is in and carry the world's account (RFC
## 0010 S1); a run_ended closes a run however it ends. A hello without either
## key is the ordinary one, as before.
func test_the_hello_and_run_ended_fixtures_are_accepted() -> void:
	var names := ["01_hello.json", "46_hello_with_run.json", "47_hello_with_account.json"]
	names += ["48_hello_with_run_and_account.json", "49_run_ended_death.json"]
	names += ["50_run_ended_returned.json", "51_run_ended_eight_actors.json"]
	ContractFixtures.assert_named_fixtures(self, "valid", names, true)


## Every way the run, the account and run_ended can break their grammar,
## including the oracle-internal `abandoned` reason, which never travels. They
## are the invalid block 55-74; RFC 0011's fixtures follow from 75.
func test_the_fixtures_breaking_the_run_grammar_are_rejected() -> void:
	var names: Array = []
	for file_name in ContractFixtures.fixture_paths(self, "link_message", "invalid").map(
		func(path: String) -> String: return path.get_file()
	):
		var number := int(file_name.get_slice("_", 0))
		if number >= 55 and number <= 74:
			names.append(file_name)
	assert_int(names.size()).is_equal(20)
	ContractFixtures.assert_named_fixtures(self, "invalid", names, false)


## The refusals name the key: an account paragraph past 600 characters, a null
## run, and a run_ended holding no body or one more than a hello may name.
func test_a_run_or_account_breaking_its_grammar_is_refused_naming_the_key() -> void:
	var dir := "%s/fixtures/link_message/valid" % ContractLoader.contract_dir()
	var hello: Dictionary = ContractFixtures.load_doc(
		self, "%s/48_hello_with_run_and_account.json" % dir
	)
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
		var ended: Dictionary = ContractFixtures.load_doc(self, "%s/49_run_ended_death.json" % dir)
		ended["payload"]["actors"] = range(count).map(
			func(i: int) -> String: return "player:%d" % i
		)
		assert_array(ContractLoader.validate("link_message", ended)).is_equal(
			["link_message.payload.actors: expected 1 to 8 actors"]
		)


## The consolidated definition (#278) must still produce the same 18 values in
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
				ContractLinkChecks.TYPE_OFFER_STATUS,
				ContractLinkChecks.TYPE_DOWNED,
				ContractLinkChecks.TYPE_PANEL_RESOLVED,
				ContractLinkChecks.TYPE_RETURNED,
				ContractLinkChecks.TYPE_RUN_ENDED,
				ContractLinkChecks.TYPE_WORLD_SHAPED,
				ContractLinkChecks.TYPE_GRANT_REPORT,
				ContractLinkChecks.TYPE_PLACEMENT,
			]
		)
	)
	assert_str(ContractLinkChecks.TYPE_GRANT_REPORT).is_equal("grant_report")
	assert_str(ContractLinkChecks.TYPE_RUN_ENDED).is_equal("run_ended")
	assert_str(ContractLinkChecks.TYPE_WORLD_SHAPED).is_equal("world_shaped")
	assert_str(ContractLinkChecks.TYPE_DEATH).is_equal("death")
	assert_str(ContractLinkChecks.TYPE_RETURNED).is_equal("returned")
	assert_str(ContractLinkChecks.TYPE_DOWNED).is_equal("downed")
	assert_str(ContractLinkChecks.TYPE_PANEL_RESOLVED).is_equal("panel_resolved")
	assert_str(ContractLinkChecks.TYPE_MEDITATE).is_equal("meditate")
