extends GdUnitTestSuite

## The oracle's `refresh.skills` push through `OracleLink` (#784): each skill's
## proficiency as the oracle credited or drained it, applied to `SkillLedger`
## update-only, so every reader of the ledger sees the real figure in connected
## play — the Build line, `effect_scale_for_proficiency`, `sacrificeable_skill_ids`
## and `DownedKeep`. A change that lands emits `proficiency_landed`, which the
## arena routes to the downed re-check (`test_downed_proficiency_recheck.gd`).
## Driven through `OracleLink.receive_frame`, the production seam, against a stub
## socket: no test opens a real one or reaches a model (D-LLM).

const ACTOR := "player:1"
## Fixture 73's two skills, at 0.0 and 90.9.
const TIDE := "skill:tide-step"
const ANSWERING := "skill:answering-step"
const SKILLS_FIXTURE := "73_refresh_with_skills.json"
## The figure the oracle pushes for a drained skill's first fire after a sacrifice.
const TINY := 1.05e-6

var _peer: LinkSupport.StubPeer
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()
	_player = auto_free(TestSupport.make_player(ACTOR))


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_fixture_73_sets_the_ledger_figures() -> void:
	_grant_fixture_skills()

	OracleLink.receive_frame(_fixture())

	assert_float(LedgerSupport.proficiency_of(ACTOR, ANSWERING)).is_equal(90.9)
	assert_float(LedgerSupport.proficiency_of(ACTOR, TIDE)).is_equal(0.0)


func test_the_effect_scale_reads_the_pushed_figure() -> void:
	_grant_fixture_skills()

	OracleLink.receive_frame(_fixture())

	var proficiency := LedgerSupport.proficiency_of(ACTOR, ANSWERING)
	assert_float(EffectInterpreter.effect_scale_for_proficiency(proficiency)).is_equal_approx(
		0.6 + 0.4 * 90.9 / 100.0, 1.0e-9
	)


func test_the_build_line_shows_the_pushed_percent() -> void:
	_grant_fixture_skills()
	var run: RunState = auto_free(RunState.new())

	OracleLink.receive_frame(_fixture())

	assert_array(run.build_summary(_player)).contains(["LLM: Tide Step (91%)"])


func test_the_pushed_skill_becomes_sacrificeable() -> void:
	_grant_fixture_skills()
	assert_array(_player.sacrificeable_skill_ids()).is_empty()

	OracleLink.receive_frame(_fixture())

	assert_array(_player.sacrificeable_skill_ids()).is_equal([ANSWERING])


func test_a_slot_buy_becomes_possible() -> void:
	_grant_fixture_skills()
	LedgerSupport.grant_skill(self, ACTOR, "skill:third", 0.0)
	var owned := SkillLedger.skills_for(ACTOR)
	assert_bool(DownedKeep.buy_possible(owned, 1, true, 40.0)).is_false()

	OracleLink.receive_frame(_fixture())

	assert_bool(DownedKeep.buy_possible(SkillLedger.skills_for(ACTOR), 1, true, 40.0)).is_true()


## R2.2: a skill the oracle holds above zero is payable however small the figure.
func test_a_sub_half_figure_is_payable_and_shows_zero_percent() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	var run: RunState = auto_free(RunState.new())

	OracleLink.receive_frame(_skills_frame([{"id": TIDE, "proficiency": 0.2}]))

	assert_float(LedgerSupport.proficiency_of(ACTOR, TIDE)).is_equal(0.2)
	assert_array(_player.sacrificeable_skill_ids()).contains([TIDE])
	assert_bool(_player.can_sacrifice_skill(TIDE)).is_true()
	assert_array(run.build_summary(_player)).contains(["LLM: Tide Step (0%)"])


## No tolerance: `is_equal_approx(0.0, 1.05e-6)` is true, so an approximate apply
## would leave the ledger at 0.0 and the skill unpayable.
func test_the_first_tiny_figure_after_a_drain_is_applied_exactly() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	monitor_signals(SkillLedger, false)

	OracleLink.receive_frame(_skills_frame([{"id": TIDE, "proficiency": TINY}]))

	assert_float(LedgerSupport.proficiency_of(ACTOR, TIDE)).is_equal(TINY)
	await assert_signal(SkillLedger).is_emitted("skill_changed", [ACTOR, any_dictionary()])
	assert_array(_player.sacrificeable_skill_ids()).contains([TIDE])
	assert_bool(_player.can_sacrifice_skill(TIDE)).is_true()


## Actor-level: the `skill_available` input `GameOverFlow._check_downed_afford_or_die`
## reads flips once the push lands. The death and stay cases live in
## `test_downed_proficiency_recheck.gd`.
func test_a_connected_downed_body_can_pay_with_the_pushed_skill() -> void:
	_grant_fixture_skills()
	assert_bool(_player.can_sacrifice_skill(ANSWERING)).is_false()

	OracleLink.receive_frame(_fixture())

	assert_bool(_player.can_sacrifice_skill(ANSWERING)).is_true()
	assert_array(_player.sacrificeable_skill_ids()).is_not_empty()


func test_a_landed_change_emits_proficiency_landed_with_the_changed_count() -> void:
	_grant_fixture_skills()
	monitor_signals(OracleLink, false)

	OracleLink.receive_frame(_fixture())

	await assert_signal(OracleLink).is_emitted("proficiency_landed", [ACTOR, 1])


func test_a_bit_identical_resend_emits_nothing() -> void:
	_grant_fixture_skills()
	OracleLink.receive_frame(_fixture())
	monitor_signals(OracleLink, false)

	OracleLink.receive_frame(_fixture())

	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")


func test_a_frame_naming_only_an_unheld_id_emits_nothing_and_adds_nothing() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 12.0)
	monitor_signals(OracleLink, false)

	OracleLink.receive_frame(_skills_frame([{"id": "skill:ghost", "proficiency": 40.0}]))

	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")
	assert_array(SkillLedger.skills_for(ACTOR)).has_size(1)
	assert_float(LedgerSupport.proficiency_of(ACTOR, "skill:ghost")).is_equal(-1.0)


func test_a_refresh_without_skills_emits_nothing() -> void:
	_grant_fixture_skills()
	monitor_signals(OracleLink, false)

	OracleLink.receive_frame(
		ContractFixtures.link_message_fixture(
			self, "valid", "15_refresh_with_vitals_and_verbs.json"
		)
	)

	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")


## Emitted after the slots block, so a death the re-check causes lands after every
## sibling application of the same frame.
func test_the_landing_signal_follows_slots_received_on_one_frame() -> void:
	_grant_fixture_skills()
	var order: Array = []
	var on_slots := func(_actor_id: String, _slots: Dictionary) -> void: order.append("slots")
	var on_landed := func(_actor_id: String, _changed: int) -> void: order.append("skills")
	OracleLink.slots_received.connect(on_slots)
	OracleLink.proficiency_landed.connect(on_landed)
	var frame := _fixture()
	frame["payload"][ContractLinkChecks.SLOTS_FIELD] = {
		"held": 2, "unlocked": true, "next_price": 40.0
	}

	OracleLink.receive_frame(frame)
	OracleLink.slots_received.disconnect(on_slots)
	OracleLink.proficiency_landed.disconnect(on_landed)

	assert_array(order).is_equal(["slots", "skills"])


func test_skills_without_an_actor_change_nothing() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	monitor_signals(OracleLink, false)
	var frame := LinkSupport.make_skills_refresh_frame(
		1, 3, "", [{"id": TIDE, "proficiency": 50.0}]
	)

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error(
			(
				"link: frame rejected: %s"
				% str(["link_message.payload: skills needs the actor it grew on"])
			)
		)
	)

	assert_float(LedgerSupport.proficiency_of(ACTOR, TIDE)).is_equal(0.0)
	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")


func test_a_repeated_id_changes_nothing() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	monitor_signals(OracleLink, false)
	var frame := ContractFixtures.skills_duplicate_id_fixture(
		self, ContractFixtures.SKILLS_DUPLICATE_ID_FILE
	)

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error(
			(
				"link: frame rejected: %s"
				% str(
					[
						(
							"link_message.payload.skills: %s (%s)"
							% [ContractLinkChecks.SKILLS_DUPLICATE_ID, TIDE]
						)
					]
				)
			)
		)
	)

	assert_float(LedgerSupport.proficiency_of(ACTOR, TIDE)).is_equal(0.0)
	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")


func test_a_grant_resend_after_a_push_keeps_the_pushed_figure() -> void:
	_grant_fixture_skills()
	OracleLink.receive_frame(_fixture())

	SkillLedger.apply_grant(ACTOR, TestSupport.make_skill({"id": ANSWERING, "proficiency": 0.0}))

	assert_float(LedgerSupport.proficiency_of(ACTOR, ANSWERING)).is_equal(90.9)


func test_a_frame_delivered_to_an_inactive_link_changes_nothing() -> void:
	_grant_fixture_skills()
	TestSupport.reset_oracle_link()
	assert_bool(OracleLink.is_active()).is_false()

	_peer.deliver(_fixture())
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_float(LedgerSupport.proficiency_of(ACTOR, ANSWERING)).is_equal(0.0)


func _grant_fixture_skills() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	LedgerSupport.grant_skill(self, ACTOR, ANSWERING, 0.0)


func _fixture() -> Dictionary:
	return ContractFixtures.link_message_fixture(self, "valid", SKILLS_FIXTURE)


func _skills_frame(skills: Array) -> Dictionary:
	return LinkSupport.make_skills_refresh_frame(1, 3, ACTOR, skills)
