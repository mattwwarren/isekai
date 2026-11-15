extends GdUnitTestSuite

## The game reports what it did with every grant it is sent (#786). It declares
## `grant_report` on its hello, so the oracle settles a grant only on an
## `applied` report and never on an ack: an ack is a received watermark, and the
## game's next accepted frame covers a frame it refused. A refused frame is
## reported `frame_invalid`, a grant whose mined document the catalogue refused
## `motif_refused`, an applied or resent one `applied`. The cumulative ack and
## `note_inbound` keep their old behavior, so a build modeled as predating the
## member reports nothing and acks exactly as before. Driven through
## `OracleLink.receive_frame` against a stub socket; reports are read through
## `LinkSupport.grant_reports`. No test opens a real socket or reaches a model.

const ACTOR := "player:1"
const GRANT_FIXTURE := "04_grant.json"
const MINED_FIXTURE := "68_grant_with_mined_motif.json"
const INVALID_FIXTURE := "106_grant_motif_unknown_kind.json"
const OLDER_BUILD := [
	ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
	ContractLinkChecks.CAPABILITY_MINED_MOTIF,
	ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
]
const REFUSED_SEQ := 40

var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	OracleLink._capabilities.advertised = LinkCapabilities.ADVERTISED.duplicate()
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_an_applied_grant_is_reported_applied() -> void:
	LinkSupport.connect_oracle_link()
	var frame := _grant(7, "skill:reported")

	OracleLink.receive_frame(frame)

	var reports := LinkSupport.grant_reports()
	assert_array(reports).is_equal([_applied(frame)])
	assert_bool((reports[0] as Dictionary).has("reason")).is_false()
	(
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, reports[0]))
		. is_empty()
	)
	assert_bool(SkillLedger.has_skill_for(ACTOR, "skill:reported")).is_true()


## `apply_grant` returns false for an already-held skill, so the report reads
## the ledger after the call instead: a resend is applied.
func test_a_resend_of_a_held_skill_is_still_applied() -> void:
	LinkSupport.connect_oracle_link()
	var first := _grant(7, "skill:reported")
	var resend := _grant(8, "skill:reported")

	OracleLink.receive_frame(first)
	OracleLink.receive_frame(resend)

	assert_array(LinkSupport.grant_reports()).is_equal([_applied(first), _applied(resend)])


func test_a_refused_frame_is_reported_and_the_next_frame_reports_itself() -> void:
	LinkSupport.connect_oracle_link()
	var refused := _invalid_grant(REFUSED_SEQ)
	var errors := ContractLoader.validate("link_message", refused)
	assert_array(errors).is_not_empty()

	await (
		assert_error(func() -> void: OracleLink.receive_frame(refused))
		. is_push_error("link: frame rejected: %s" % str(errors))
	)
	var after_refusal := LinkSupport.grant_reports().duplicate()
	var following := _grant(REFUSED_SEQ + 1, "skill:following")
	OracleLink.receive_frame(following)

	var refusal := _refusal(refused, ContractLinkChecks.REASON_FRAME_INVALID)
	assert_array(after_refusal).is_equal([refusal])
	assert_bool(SkillLedger.has_skill_for(ACTOR, _skill_id(refused))).is_false()
	assert_array(LinkSupport.grant_reports()).is_equal([refusal, _applied(following)])


func test_a_refused_motif_document_is_reported_while_the_skill_is_held() -> void:
	LinkSupport.connect_oracle_link()
	var frame := ContractFixtures.link_message_fixture(self, "valid", MINED_FIXTURE)
	frame["payload"]["skill"]["trigger"] = "dodge_burst"
	frame["payload"]["skill"]["provenance"]["motif_id"] = "dodge_burst"
	frame["payload"]["motif"]["id"] = "dodge_burst"

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("motif_catalog: refused runtime motif dodge_burst: not a mined: id")
	)

	assert_bool(SkillLedger.has_skill_for(ACTOR, _skill_id(frame))).is_true()
	assert_array(LinkSupport.grant_reports()).is_equal(
		[_refusal(frame, ContractLinkChecks.REASON_MOTIF_REFUSED)]
	)


func test_the_refusal_reason_covers_every_combination() -> void:
	assert_str(ContractLinkChecks.grant_refusal_reason(true, true)).is_empty()
	assert_str(ContractLinkChecks.grant_refusal_reason(true, false)).is_equal(
		ContractLinkChecks.REASON_MOTIF_REFUSED
	)
	assert_str(ContractLinkChecks.grant_refusal_reason(false, true)).is_equal(
		ContractLinkChecks.REASON_APPLY_FAILED
	)
	assert_str(ContractLinkChecks.grant_refusal_reason(false, false)).is_equal(
		ContractLinkChecks.REASON_APPLY_FAILED
	)


## Nothing names the grant, so nothing can be reported; the frame is still
## refused as before, and the oracle's no-report policy covers the gap.
func test_a_frame_that_cannot_name_its_grant_is_not_reported() -> void:
	LinkSupport.connect_oracle_link()
	var unnamed: Array = [
		{"type": "grant", "seq": 1, "payload": {"actor": ACTOR}},
		_without(_grant(2, "skill:x"), "seq"),
		_grant(0, "skill:x"),
		_grant(2, "skill:x", {"seq": 2.5}),
		_grant(3, "skill:x", {"actor": ""}),
		_grant(4, "skill:x", {"skill_id": 9}),
	]
	for frame: Dictionary in unnamed:
		assert_dict(ContractLinkChecks.grant_report_identity(frame)).is_empty()
		OracleLink.receive_frame(frame)
	OracleLink.receive_frame("not a frame")

	assert_dict(ContractLinkChecks.grant_report_identity("not a frame")).is_empty()
	assert_array(LinkSupport.grant_reports()).is_empty()


func test_a_build_that_predates_the_member_reports_nothing_and_acks_as_before() -> void:
	OracleLink._capabilities.advertised = OLDER_BUILD.duplicate()
	LinkSupport.connect_oracle_link()
	var hello := LinkSupport.first_of_type(_peer.sent, ContractLinkChecks.TYPE_HELLO)
	assert_array(hello["payload"]["capabilities"]).is_equal(OLDER_BUILD)

	var refused := _invalid_grant(REFUSED_SEQ)
	OracleLink.receive_frame(refused)
	var after_refusal := OracleLink.buffer().last_ack()
	OracleLink.receive_frame(_grant(REFUSED_SEQ + 1, "skill:following"))

	assert_int(after_refusal).is_less(REFUSED_SEQ)
	assert_int(OracleLink.buffer().last_ack()).is_equal(REFUSED_SEQ + 1)
	assert_array(LinkSupport.grant_reports()).is_empty()


func test_a_pending_report_replays_ahead_of_the_new_hello_until_an_ack_covers_it() -> void:
	LinkSupport.connect_oracle_link()
	OracleLink.receive_frame(_grant(7, "skill:replayed"))
	var report: Dictionary = LinkSupport.first_of_type(
		OracleLink.buffer().pending(), ContractLinkChecks.TYPE_GRANT_REPORT
	)

	_peer = LinkSupport.reconnect_link(_peer)

	var types: Array = _peer.sent.map(func(envelope: Dictionary) -> String: return envelope["type"])
	assert_int(types.find(ContractLinkChecks.TYPE_GRANT_REPORT)).is_greater_equal(0)
	assert_int(types.find(ContractLinkChecks.TYPE_GRANT_REPORT)).is_less(
		types.rfind(ContractLinkChecks.TYPE_HELLO)
	)
	assert_array(LinkSupport.grant_reports()).has_size(1)

	OracleLink.receive_frame(LinkSupport.make_ack_frame(8, int(report["seq"])))

	assert_array(LinkSupport.grant_reports()).is_empty()


func test_an_inbound_grant_report_is_refused_by_the_direction_guard() -> void:
	LinkSupport.connect_oracle_link()
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "77_grant_report_applied.json"
	)

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: the oracle does not send grant reports")
	)


func test_the_hello_lists_grant_report_entries_upgrade_and_skill_xp_in_order_and_stays_valid(
) -> void:
	LinkSupport.connect_oracle_link()

	var hello := LinkSupport.first_of_type(_peer.sent, ContractLinkChecks.TYPE_HELLO)
	var capabilities: Array = hello["payload"]["capabilities"]
	assert_str(str(capabilities[capabilities.size() - 4])).is_equal(
		ContractLinkChecks.CAPABILITY_GRANT_REPORT
	)
	assert_str(str(capabilities[capabilities.size() - 3])).is_equal(
		ContractLinkChecks.CAPABILITY_OFFER_ENTRIES
	)
	assert_str(str(capabilities[capabilities.size() - 2])).is_equal(
		ContractLinkChecks.CAPABILITY_OFFER_UPGRADE
	)
	assert_str(str(capabilities.back())).is_equal(ContractLinkChecks.CAPABILITY_SKILL_XP)
	assert_array(ContractLoader.validate("link_message", hello)).is_empty()
	assert_bool(OracleLink._capabilities.reports_grants()).is_true()


## The golden plain grant at `seq`, its skill renamed `skill_id`; `overrides`
## may replace `seq`, `actor` or the skill's `id` with a value that no longer names it.
func _grant(seq: int, skill_id: String, overrides: Dictionary = {}) -> Dictionary:
	var frame := ContractFixtures.link_message_fixture(self, "valid", GRANT_FIXTURE)
	frame["seq"] = overrides.get("seq", seq)
	frame["payload"]["actor"] = overrides.get("actor", ACTOR)
	frame["payload"]["skill"]["id"] = overrides.get("skill_id", skill_id)
	return frame


func _invalid_grant(seq: int) -> Dictionary:
	var frame := ContractFixtures.link_message_fixture(self, "invalid", INVALID_FIXTURE)
	frame["seq"] = seq
	return frame


func _without(frame: Dictionary, key: String) -> Dictionary:
	frame.erase(key)
	return frame


func _skill_id(frame: Dictionary) -> String:
	return str(frame["payload"]["skill"]["id"])


func _applied(frame: Dictionary) -> Dictionary:
	return {
		"actor": str(frame["payload"]["actor"]),
		"skill_id": _skill_id(frame),
		"grant_seq": int(frame["seq"]),
		"outcome": ContractLinkChecks.GRANT_REPORT_APPLIED,
	}


func _refusal(frame: Dictionary, reason: String) -> Dictionary:
	var report := _applied(frame)
	report["outcome"] = ContractLinkChecks.GRANT_REPORT_REFUSED
	report["reason"] = reason
	return report
