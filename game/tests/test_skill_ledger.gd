extends GdUnitTestSuite

# SkillLedger holds what the oracle has granted and replicates it to every peer
# (RFC 0001 C1). Grants are idempotent by skill id because resend-on-hello can
# and will re-deliver one the ledger already applied.

## The autoload's own script, instantiated twice for the replication test: the
## singleton itself lives at one path, and replication resolves by path.
const SKILL_LEDGER_SCRIPT := "res://net/skill_ledger.gd"

var _net: TestSupport.NodeLoopback


func before_test() -> void:
	SkillLedger.clear()


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	SkillLedger.clear()


func test_a_valid_grant_is_applied() -> void:
	assert_bool(SkillLedger.apply_grant("player:1", TestSupport.make_skill())).is_true()
	assert_array(SkillLedger.skills_for("player:1")).has_size(1)


func test_a_valid_grant_emits_skill_granted_once_with_the_right_args() -> void:
	var skill := TestSupport.make_skill()
	monitor_signals(SkillLedger, false)

	SkillLedger.apply_grant("player:1", skill)

	await assert_signal(SkillLedger).is_emitted("skill_granted", ["player:1", skill])


func test_a_malformed_grant_is_rejected_and_never_stored() -> void:
	var broken := TestSupport.make_skill()
	broken.erase("trigger")
	monitor_signals(SkillLedger, false)

	(
		assert_bool(SkillLedger.apply_grant("player:1", broken))
		. override_failure_message("a skill missing a required field must not reach the ledger")
		. is_false()
	)
	assert_array(SkillLedger.skills).is_empty()
	await assert_signal(SkillLedger).is_not_emitted("skill_granted")


func test_an_off_contract_effect_is_rejected() -> void:
	var broken := TestSupport.make_skill({"effects": []})
	monitor_signals(SkillLedger, false)

	assert_bool(SkillLedger.apply_grant("player:1", broken)).is_false()
	assert_array(SkillLedger.skills).is_empty()
	await assert_signal(SkillLedger).is_not_emitted("skill_granted")


func test_a_duplicate_grant_for_a_known_skill_id_is_a_no_op() -> void:
	var skill := TestSupport.make_skill()
	SkillLedger.apply_grant("player:1", skill)
	monitor_signals(SkillLedger, false)

	(
		assert_bool(SkillLedger.apply_grant("player:1", skill))
		. override_failure_message("a resent grant is a no-op, not a second entry")
		. is_false()
	)
	assert_array(SkillLedger.skills).has_size(1)
	await assert_signal(SkillLedger).is_not_emitted("skill_granted")


func test_two_actors_keep_their_own_skills() -> void:
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:one"}))
	SkillLedger.apply_grant("player:2", TestSupport.make_skill({"id": "skill:two"}))

	assert_array(SkillLedger.skills_for("player:1")).has_size(1)
	assert_array(SkillLedger.skills_for("player:2")).has_size(1)


func test_a_grant_replicates_to_a_second_peer() -> void:
	_net = TestSupport.NodeLoopback.new(
		get_tree(), func() -> Node: return load(SKILL_LEDGER_SCRIPT).new(), "SkillLedger"
	)
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NodeLoopback failed to connect peers").is_greater(0)

	_net.server_node.apply_grant("player:1", TestSupport.make_skill({"id": "skill:replicated"}))
	await _net.pump_until(func() -> bool: return not _net.client_node.skills.is_empty())

	(
		assert_array(_net.client_node.skills_for("player:1"))
		. override_failure_message("a granted skill never reached the second peer")
		. has_size(1)
	)
