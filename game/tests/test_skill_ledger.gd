extends GdUnitTestSuite

# SkillLedger holds what the oracle has granted and replicates it to every peer
# (RFC 0001 C1). Grants are idempotent by skill id because resend-on-hello can
# and will re-deliver one the ledger already applied.

## The autoload's own script, instantiated twice for the replication test: the
## singleton itself lives at one path, and replication resolves by path.
const SKILL_LEDGER_SCRIPT := "res://net/skill_ledger.gd"

var _net: NodeLoopback


func before_test() -> void:
	SkillLedger.clear()


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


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


func test_an_off_grammar_effect_target_is_rejected_with_the_field_named() -> void:
	# D-GEN: an effect outside the grammar is a validation failure, and the
	# rejection has to name the offending field rather than the whole document.
	var broken := (
		TestSupport
		. make_skill(
			{
				"effects":
				[
					{
						"target": "verb.dodge.nope",
						"op": "add",
						"value": 30,
						"when": null,
						"duration": "instant",
					}
				],
			}
		)
	)

	var errors: Array = ContractLoader.validate("skill", broken)

	assert_bool(SkillLedger.apply_grant("player:1", broken)).is_false()
	assert_array(SkillLedger.skills).is_empty()
	(
		assert_str(str(errors))
		. override_failure_message("the rejection must name effects[0].target")
		. contains("effects[0].target")
	)


func test_apply_grant_retains_the_full_skill_document() -> void:
	# EffectInterpreter folds `effects` at resolution time, so a ledger that kept
	# only {actor, id, name} would leave it nothing to read.
	var skill := TestSupport.make_skill()

	SkillLedger.apply_grant("player:1", skill)

	var stored: Dictionary = SkillLedger.skills_for("player:1")[0]
	assert_str(stored["actor"]).is_equal("player:1")
	assert_str(stored["id"]).is_equal("skill:test")
	assert_str(stored["trigger"]).is_equal("dodge_burst")
	assert_array(stored["effects"]).has_size(1)
	assert_dict(stored["costs"]).is_empty()
	assert_float(float(stored["proficiency"])).is_equal_approx(0.0, 0.001)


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


## A death keeps one named skill (D-DEATH, RFC 0007 B3): every other skill that
## body held is dropped, the kept one keeps the proficiency it had, and a second
## body's skills are not touched.
func test_keep_only_drops_every_other_skill_of_that_actor_alone() -> void:
	SkillLedger.apply_grant(
		"player:1", TestSupport.make_skill({"id": "skill:kept", "proficiency": 37.0})
	)
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:lost"}))
	SkillLedger.apply_grant("player:2", TestSupport.make_skill({"id": "skill:theirs"}))

	SkillLedger.keep_only("player:1", PackedStringArray(["skill:kept"]))

	var kept := SkillLedger.skills_for("player:1")
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal("skill:kept")
	assert_float(float(kept[0]["proficiency"])).is_equal_approx(37.0, 0.001)
	(
		assert_array(SkillLedger.skills_for("player:2"))
		. override_failure_message("another body's skills were dropped by this body's death")
		. has_size(1)
	)


func test_keep_only_twice_is_the_same_as_once() -> void:
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:kept"}))
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:lost"}))

	SkillLedger.keep_only("player:1", PackedStringArray(["skill:kept"]))
	SkillLedger.keep_only("player:1", PackedStringArray(["skill:kept"]))

	assert_array(SkillLedger.skills_for("player:1")).has_size(1)
	assert_str(String(SkillLedger.skills_for("player:1")[0]["id"])).is_equal("skill:kept")


## Nothing named is nothing kept: a body that died with nothing left is reborn
## from its origin holding no skill at all.
func test_keep_only_with_no_skill_named_empties_that_actor() -> void:
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:one"}))
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:two"}))
	SkillLedger.apply_grant("player:2", TestSupport.make_skill({"id": "skill:theirs"}))

	SkillLedger.keep_only("player:1", PackedStringArray())

	assert_array(SkillLedger.skills_for("player:1")).is_empty()
	assert_array(SkillLedger.skills_for("player:2")).has_size(1)


## A death keeps every named skill (RFC 0011): two named are two kept,
## each at the proficiency it had, and the rest of that body's skills go.
func test_keep_only_keeps_every_skill_named() -> void:
	SkillLedger.apply_grant(
		"player:1", TestSupport.make_skill({"id": "skill:tide", "proficiency": 12.0})
	)
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:lost"}))
	SkillLedger.apply_grant(
		"player:1", TestSupport.make_skill({"id": "skill:ember", "proficiency": 40.0})
	)

	SkillLedger.keep_only("player:1", PackedStringArray(["skill:tide", "skill:ember"]))

	var kept := SkillLedger.skills_for("player:1")
	assert_array(kept).has_size(2)
	assert_float(float(kept[0]["proficiency"])).is_equal_approx(12.0, 0.001)
	assert_float(float(kept[1]["proficiency"])).is_equal_approx(40.0, 0.001)


## The ledger keeps its own order, not the order the names came in.
func test_keep_only_keeps_the_ledger_order() -> void:
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:first"}))
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:middle"}))
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:last"}))

	SkillLedger.keep_only("player:1", PackedStringArray(["skill:last", "skill:first"]))

	var ids: Array = SkillLedger.skills_for("player:1").map(
		func(entry: Dictionary) -> String: return String(entry["id"])
	)
	assert_array(ids).is_equal(["skill:first", "skill:last"])


## A name the body does not hold keeps nothing extra: only held names survive.
func test_keep_only_ignores_a_name_the_body_does_not_hold() -> void:
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:kept"}))
	SkillLedger.apply_grant("player:1", TestSupport.make_skill({"id": "skill:lost"}))

	SkillLedger.keep_only("player:1", PackedStringArray(["skill:unknown", "skill:kept"]))

	var kept := SkillLedger.skills_for("player:1")
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal("skill:kept")


## The oracle refused a bought slot (#567): it kept the first `held` ids named,
## so the game forgets the named ids past them, and only those. What goes comes
## back in the order named; what stays keeps its proficiency and the ledger's own
## order, and another body holding the same ids is not touched.
func test_trim_keep_forgets_only_the_named_ids_past_held_and_returns_them_in_named_order() -> void:
	_grant_ids("player:1", {"skill:first": 11.0, "skill:middle": 22.0})
	_grant_ids("player:1", {"skill:last": 33.0, "skill:later": 44.0})
	_grant_ids("player:2", {"skill:first": 5.0, "skill:middle": 6.0})

	var removed := SkillLedger.trim_keep(
		"player:1", PackedStringArray(["skill:last", "skill:first", "skill:middle"]), 1
	)

	assert_array(Array(removed)).is_equal(["skill:first", "skill:middle"])
	var kept := SkillLedger.skills_for("player:1")
	assert_array(_ids(kept)).is_equal(["skill:last", "skill:later"])
	assert_float(float(kept[0]["proficiency"])).is_equal_approx(33.0, 0.001)
	assert_float(float(kept[1]["proficiency"])).is_equal_approx(44.0, 0.001)
	(
		assert_array(_ids(SkillLedger.skills_for("player:2")))
		. override_failure_message("another body's identical ids were forgotten")
		. is_equal(["skill:first", "skill:middle"])
	)


## An accepted buy (or a game whose own count was stale-low) forgets nothing, a
## name the body does not hold is skipped, and a second trim is a no-op.
func test_trim_keep_forgets_nothing_when_held_covers_the_names_or_the_body_lacks_them() -> void:
	_grant_ids("player:1", {"skill:a": 10.0, "skill:b": 20.0})
	var named := PackedStringArray(["skill:a", "skill:b"])

	assert_array(Array(SkillLedger.trim_keep("player:1", named, 2))).is_empty()
	assert_array(Array(SkillLedger.trim_keep("player:1", named, 3))).is_empty()
	assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a", "skill:b"])

	var with_unheld := PackedStringArray(["skill:a", "skill:unheld", "skill:b"])
	assert_array(Array(SkillLedger.trim_keep("player:1", with_unheld, 1))).is_equal(["skill:b"])
	assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a"])

	assert_array(Array(SkillLedger.trim_keep("player:1", with_unheld, 1))).is_empty()
	assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a"])


## The wire never sends `held` below one, and the trim errs toward keeping even
## if it did: the first name always stays.
func test_trim_keep_never_forgets_the_first_name_whatever_held_says() -> void:
	var named := PackedStringArray(["skill:a", "skill:b"])
	for held: int in [0, -3]:
		SkillLedger.clear()
		_grant_ids("player:1", {"skill:a": 10.0, "skill:b": 20.0})

		var removed := SkillLedger.trim_keep("player:1", named, held)

		assert_array(Array(removed)).override_failure_message("held %d" % held).is_equal(
			["skill:b"]
		)
		assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a"])


## Like `keep_only`, a trim announces nothing: nothing displays the ledger's
## standing, and every reader reads it at the point of use.
func test_trim_keep_emits_no_signal() -> void:
	_grant_ids("player:1", {"skill:a": 10.0, "skill:b": 20.0})
	monitor_signals(SkillLedger, false)

	SkillLedger.trim_keep("player:1", PackedStringArray(["skill:a", "skill:b"]), 1)

	assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a"])
	await assert_signal(SkillLedger).is_not_emitted("skill_granted")
	await assert_signal(SkillLedger).is_not_emitted("skill_changed")


func test_a_trim_replicates_to_a_second_peer() -> void:
	_net = NodeLoopback.new(
		get_tree(), func() -> Node: return load(SKILL_LEDGER_SCRIPT).new(), "SkillLedger"
	)
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NodeLoopback failed to connect peers").is_greater(0)
	_net.server_node.apply_grant("player:1", TestSupport.make_skill({"id": "skill:a"}))
	_net.server_node.apply_grant("player:1", TestSupport.make_skill({"id": "skill:b"}))
	await _net.pump_until(func() -> bool: return _net.client_node.skills.size() == 2)

	_net.server_node.trim_keep("player:1", PackedStringArray(["skill:a", "skill:b"]), 1)
	await _net.pump_until(func() -> bool: return _net.client_node.skills.size() == 1)

	(
		assert_array(_ids(_net.client_node.skills_for("player:1")))
		. override_failure_message("a trim never reached the second peer")
		. is_equal(["skill:a"])
	)


func test_the_trim_log_line_has_the_pinned_format() -> void:
	(
		assert_str(
			SkillLedger.trim_log_line("player:1", PackedStringArray(["skill:a", "skill:b"]), 1)
		)
		. is_equal("ledger: player:1 forgot skill:a,skill:b (oracle holds 1)")
	)


func test_a_grant_replicates_to_a_second_peer() -> void:
	_net = NodeLoopback.new(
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


## `apply_proficiencies` (#784): the oracle's absolute figures, applied
## update-only. A listed id the actor holds is set; an absent one keeps its
## value; an unheld one is ignored with a warning and never added.
func test_apply_proficiencies_updates_a_held_skill_and_replaces_the_array() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 0.0)
	var before: Array = SkillLedger.skills

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:tide", "proficiency": 90.9}]
	)

	assert_int(changed).is_equal(1)
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:tide")).is_equal(90.9)
	assert_bool(is_same(before, SkillLedger.skills)).is_false()


func test_apply_proficiencies_emits_skill_changed_once_per_changed_entry() -> void:
	_grant_ids("player:1", {"skill:a": 0.0, "skill:b": 10.0, "skill:c": 20.0})
	var changes: Array = []
	var record := func(actor: String, skill: Dictionary) -> void:
		changes.append([actor, skill["id"]])
	SkillLedger.skill_changed.connect(record)

	var changed := (
		SkillLedger
		. apply_proficiencies(
			"player:1",
			[
				{"id": "skill:a", "proficiency": 5.0},
				{"id": "skill:b", "proficiency": 10.0},
				{"id": "skill:c", "proficiency": 25.0},
			]
		)
	)
	SkillLedger.skill_changed.disconnect(record)

	assert_int(changed).is_equal(2)
	assert_array(changes).is_equal([["player:1", "skill:a"], ["player:1", "skill:c"]])


func test_apply_proficiencies_ignores_an_unheld_id_and_never_adds_it() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 12.0)

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:ghost", "proficiency": 50.0}]
	)

	assert_int(changed).is_equal(0)
	assert_array(SkillLedger.skills).has_size(1)
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:ghost")).is_equal(-1.0)
	assert_str(SkillLedger.unheld_proficiency_line("player:1", "skill:ghost")).is_equal(
		"skills: player:1 holds no skill:ghost; proficiency ignored"
	)


func test_apply_proficiencies_never_touches_another_actors_entry() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 12.0)
	LedgerSupport.grant_skill(self, "player:2", "skill:tide", 30.0)
	LedgerSupport.grant_skill(self, "player:2", "skill:other", 40.0)

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:tide", "proficiency": 60.0}]
	)
	var only_theirs := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:other", "proficiency": 99.0}]
	)

	assert_int(changed).is_equal(1)
	assert_int(only_theirs).is_equal(0)
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:tide")).is_equal(60.0)
	assert_float(LedgerSupport.proficiency_of("player:2", "skill:tide")).is_equal(30.0)
	assert_float(LedgerSupport.proficiency_of("player:2", "skill:other")).is_equal(40.0)


func test_a_bit_identical_resend_changes_nothing_and_emits_nothing() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 45.25)
	var before: Array = SkillLedger.skills
	monitor_signals(SkillLedger, false)

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:tide", "proficiency": 45.25}]
	)

	assert_int(changed).is_equal(0)
	assert_bool(is_same(before, SkillLedger.skills)).is_true()
	await assert_signal(SkillLedger).is_not_emitted("skill_changed")


## No tolerance near zero: the first fire after a sacrifice drains a skill lands
## at about 1.05e-6, which `is_equal_approx(0.0, ...)` calls unchanged.
func test_a_tiny_figure_off_zero_is_applied_exactly() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 0.0)
	assert_bool(is_equal_approx(0.0, 1.05e-6)).is_true()
	monitor_signals(SkillLedger, false)

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:tide", "proficiency": 1.05e-6}]
	)

	assert_int(changed).is_equal(1)
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:tide")).is_equal(1.05e-6)
	await assert_signal(SkillLedger).is_emitted("skill_changed", ["player:1", any_dictionary()])


func test_a_decrease_below_the_tolerance_is_applied_exactly() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 5.0e-6)
	assert_bool(is_equal_approx(5.0e-6, 0.0)).is_true()

	var changed := SkillLedger.apply_proficiencies(
		"player:1", [{"id": "skill:tide", "proficiency": 0.0}]
	)

	assert_int(changed).is_equal(1)
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:tide")).is_equal(0.0)


func test_a_held_skill_absent_from_the_list_keeps_its_value() -> void:
	_grant_ids("player:1", {"skill:a": 10.0, "skill:b": 20.0})

	SkillLedger.apply_proficiencies("player:1", [{"id": "skill:a", "proficiency": 15.0}])

	assert_array(_ids(SkillLedger.skills_for("player:1"))).is_equal(["skill:a", "skill:b"])
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:b")).is_equal(20.0)


func test_a_regrant_after_a_push_keeps_the_pushed_figure() -> void:
	LedgerSupport.grant_skill(self, "player:1", "skill:tide", 0.0)
	SkillLedger.apply_proficiencies("player:1", [{"id": "skill:tide", "proficiency": 33.0}])

	var regranted := SkillLedger.apply_grant(
		"player:1", TestSupport.make_skill({"id": "skill:tide", "proficiency": 0.0})
	)

	assert_bool(regranted).is_false()
	assert_float(LedgerSupport.proficiency_of("player:1", "skill:tide")).is_equal(33.0)


## Grants each id in `proficiencies` to `actor`, in the dictionary's order.
func _grant_ids(actor: String, proficiencies: Dictionary) -> void:
	for skill_id: String in proficiencies:
		LedgerSupport.grant_skill(self, actor, skill_id, proficiencies[skill_id])


func _ids(entries: Array) -> Array:
	return entries.map(func(entry: Dictionary) -> String: return String(entry["id"]))
