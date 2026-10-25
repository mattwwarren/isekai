extends GdUnitTestSuite

## A grant whose trigger is a model-mined motif carries that motif's document
## (#781), and the game registers it before applying the skill, so the skill can
## fire (D-PREDICT). Driven through `OracleLink.receive_frame`, the production
## seam, with the recorded fixture `68_grant_with_mined_motif.json`: its document
## is the repo's recorded placeholder mining reply after the oracle's prefix and
## compile dump. The peer is a stub socket; no test opens a real one or reaches a
## model (D-LLM).
##
## Each frame is also reported on (#786), read through `LinkSupport.grant_reports`:
## a refused frame `frame_invalid`, a shadowing document `motif_refused`.

const ACTOR := "player:1"
const ENEMY := "enemy:mined"
const GAP_PX := 20.0
const GRANT_FIXTURE := "68_grant_with_mined_motif.json"
const MINED_ID := "mined:strike_then_parry"

var _peer: LinkSupport.StubPeer
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_recorded_mined_grant_applies_and_its_fire_is_reported() -> void:
	var frame := _grant_frame()
	var skill_id := _skill_id(frame)

	OracleLink.receive_frame(frame)

	(
		assert_bool(SkillLedger.has_skill_for(ACTOR, skill_id))
		. override_failure_message(
			"the grant frame was refused, so the skill never reached the ledger"
		)
		. is_true()
	)
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_not_empty()
	var event := _strike_after_strike_then_parry()
	assert_array(event["skills_fired"]).is_equal([skill_id])
	assert_array(ContractLoader.validate("event", event)).is_empty()


## The baseline that isolates the registry: the same skill from an oracle that
## sent no document applies, but its trigger resolves to nothing, so it never fires.
func test_the_same_grant_without_its_motif_applies_but_never_fires() -> void:
	var frame := _grant_frame()
	frame["payload"].erase("motif")
	var skill_id := _skill_id(frame)

	OracleLink.receive_frame(frame)

	assert_bool(SkillLedger.has_skill_for(ACTOR, skill_id)).is_true()
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_empty()
	assert_array(_strike_after_strike_then_parry()["skills_fired"]).is_empty()


## The heal case: a ledger that holds the skill but lost the document gets it
## back from the oracle's resend, though the ledger keeps its one copy.
func test_a_duplicate_grant_registers_the_document_again() -> void:
	var granted: Array = []
	var on_granted := func(_actor: String, skill: Dictionary) -> void: granted.append(skill["id"])
	SkillLedger.skill_granted.connect(on_granted)
	var frame := _grant_frame()
	OracleLink.receive_frame(frame)
	MotifCatalog.clear_mined()
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_empty()

	OracleLink.receive_frame(_grant_frame())

	SkillLedger.skill_granted.disconnect(on_granted)
	assert_array(granted).is_equal([_skill_id(frame)])
	assert_array(SkillLedger.skills_for(ACTOR)).has_size(1)
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_equal(frame["payload"]["motif"])


func test_the_document_is_registered_before_the_skill_is_applied() -> void:
	var at_emit: Array = []
	var on_granted := func(_actor: String, skill: Dictionary) -> void:
		at_emit.append(MotifCatalog.document_for(str(skill["trigger"])))
	SkillLedger.skill_granted.connect(on_granted)

	OracleLink.receive_frame(_grant_frame())

	SkillLedger.skill_granted.disconnect(on_granted)
	assert_array(at_emit).has_size(1)
	assert_dict(at_emit[0]).is_not_empty()


## Both validators pass a frame whose motif and trigger are one shipped id; the
## registry refuses it, so the shipped document stands and the skill applies on it.
func test_a_frame_cannot_shadow_a_shipped_motif() -> void:
	var shipped := MotifCatalog.document_for("dodge_burst").duplicate(true)
	var frame := _grant_frame()
	frame["payload"]["skill"]["trigger"] = "dodge_burst"
	frame["payload"]["skill"]["provenance"]["motif_id"] = "dodge_burst"
	frame["payload"]["motif"]["id"] = "dodge_burst"
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("motif_catalog: refused runtime motif dodge_burst: not a mined: id")
	)

	assert_dict(MotifCatalog.document_for("dodge_burst")).is_equal(shipped)
	assert_bool(SkillLedger.has_skill_for(ACTOR, _skill_id(frame))).is_true()
	assert_array(LinkSupport.grant_reports()).is_equal(
		[_refusal(frame, ContractLinkChecks.REASON_MOTIF_REFUSED)]
	)


func test_a_registered_motif_is_never_a_shipped_motif_id() -> void:
	var before := MotifCatalog.motif_ids().duplicate()

	OracleLink.receive_frame(_grant_frame())

	assert_dict(MotifCatalog.document_for(MINED_ID)).is_not_empty()
	assert_array(MotifCatalog.motif_ids()).is_equal(before)
	for motif_id: String in MotifCatalog.motif_ids():
		assert_bool(motif_id.begins_with(MotifCatalog.MINED_ID_PREFIX)).is_false()


func test_clearing_the_ledger_empties_the_registry() -> void:
	OracleLink.receive_frame(_grant_frame())
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_not_empty()

	SkillLedger.clear()

	assert_dict(MotifCatalog.document_for(MINED_ID)).is_empty()


func test_a_motif_of_an_unknown_kind_refuses_the_whole_frame() -> void:
	await _assert_refused(
		ContractFixtures.link_message_fixture(self, "invalid", "106_grant_motif_unknown_kind.json")
	)


func test_a_motif_whose_id_is_not_the_trigger_refuses_the_whole_frame() -> void:
	await _assert_refused(
		ContractFixtures.grant_motif_fixture(self, ContractFixtures.GRANT_MOTIF_ID_MISMATCH_FILE)
	)


func _assert_refused(frame: Dictionary) -> void:
	var errors := ContractLoader.validate("link_message", frame)
	assert_array(errors).is_not_empty()

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: frame rejected: %s" % str(errors))
	)

	assert_bool(SkillLedger.has_skill_for(ACTOR, _skill_id(frame))).is_false()
	assert_dict(MotifCatalog.document_for(str(frame["payload"]["motif"]["id"]))).is_empty()
	assert_dict(MotifCatalog.document_for(MINED_ID)).is_empty()
	assert_array(LinkSupport.grant_reports()).is_equal(
		[_refusal(frame, ContractLinkChecks.REASON_FRAME_INVALID)]
	)


## The refused report the game owes for `frame`: its own actor, skill id and seq.
func _refusal(frame: Dictionary, reason: String) -> Dictionary:
	return {
		"actor": str(frame["payload"]["actor"]),
		"skill_id": _skill_id(frame),
		"grant_seq": int(frame["seq"]),
		"outcome": ContractLinkChecks.GRANT_REPORT_REFUSED,
		"reason": reason,
	}


func _grant_frame() -> Dictionary:
	return ContractFixtures.link_message_fixture(self, "valid", GRANT_FIXTURE)


func _skill_id(frame: Dictionary) -> String:
	return str(frame["payload"]["skill"]["id"])


## A player and an enemy in reach, placed as `test_typed_strikes.gd` places them,
## a strike then a parry in the player's history, then one real strike. Out of
## combat a verb costs no mana (D-MANA), so nothing but the trigger decides.
func _strike_after_strike_then_parry() -> Dictionary:
	_player = auto_free(TestSupport.make_player(ACTOR))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy(ENEMY))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)
	assert_bool(LinkSupport.submit_strike_then_parry(ACTOR)).is_true()
	return _player.verb_controller.resolve("strike", {"target": _enemy})
