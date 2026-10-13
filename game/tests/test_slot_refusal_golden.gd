extends GdUnitTestSuite

## The death-to-refresh pair (#587, RFC 0011 (proposed) A2) on the game side.
## `contract/fixtures/death_to_refresh/` holds a refused and an accepted bought
## slot, each with the skills the body holds, the death it reports, the refresh
## the oracle answers with and the ids the oracle kept. The oracle side pins that
## its keep rule produces that refresh and that `kept`
## (`test_skill_keep_golden.py`, `test_link_slots.py`'s `TestGoldenDeathToRefresh`);
## this suite delivers the same refresh and pins that the game forgets exactly
## what the oracle no longer keeps. The game infers a refusal from `held` not
## rising (`SkillLedger.trim_keep`), so the two sides cannot be allowed to drift.
## Link-only, no arena, the way `test_oracle_link_account.gd` runs. Every helper
## is private here: `TestSupport` is at its line ceiling.

const REFUSED := "01_buy_refused.json"
const ACCEPTED := "02_buy_accepted.json"
const SCENARIO_DIR := "%s/fixtures/death_to_refresh"
const RETUNE := "retune: update contract/fixtures/death_to_refresh/"

var _peer: LinkSupport.StubPeer
var _slots_seen: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_slots_seen = []
	OracleLink.slots_received.connect(_record_slots)
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()


## `OracleLink` is an autoload that outlives the suite, so the recording handler
## is disconnected first, before the link is reset and the idle check runs.
func after_test() -> void:
	OracleLink.slots_received.disconnect(_record_slots)
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A missing or stray scenario fails here rather than shrinking the suite. It is
## also why a fallback to the bundled `res://contract`, which carries no such
## directory, fails loudly.
func test_the_directory_holds_exactly_the_refused_and_accepted_scenarios() -> void:
	var dir_path := SCENARIO_DIR % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	(
		assert_object(dir)
		. override_failure_message("no scenario directory at %s; %s" % [dir_path, RETUNE])
		. is_not_null()
	)
	if dir == null:
		return
	var names: Array = Array(dir.get_files())
	names.sort()

	assert_array(names).override_failure_message("no scenario at %s" % dir_path).is_not_empty()
	(
		assert_array(names)
		. override_failure_message("%s holds %s; %s" % [dir_path, str(names), RETUNE])
		. is_equal([REFUSED, ACCEPTED])
	)


func test_the_link_prunes_what_the_oracle_pruned_refused() -> void:
	_assert_link_prunes_as_the_oracle(REFUSED)


func test_the_link_prunes_what_the_oracle_pruned_accepted() -> void:
	_assert_link_prunes_as_the_oracle(ACCEPTED)


func test_trim_keep_driven_from_the_refresh_names_the_pruned_ids_refused() -> void:
	_assert_trim_keep_names_the_pruned(REFUSED)


func test_trim_keep_driven_from_the_refresh_names_the_pruned_ids_accepted() -> void:
	_assert_trim_keep_names_the_pruned(ACCEPTED)


## The scenario's death reported the way `GameOverFlow` reports it, acked, then
## its refresh delivered verbatim. Two assertions, each pinning a different
## thing:
## 1. `trim_keep` alone (what the refresh's reconcile left): it forgot exactly
##    the named ids the oracle did not keep and nothing else, so an unnamed or
##    reborn grant survives it.
## 2. The settled ledger: after `SkillLedger.keep_only(actor, named)`, the step
##    `GameOverFlow._settle_one_death` runs with the same list, the actor's whole
##    ledger is the oracle's `kept`. It runs last because `keep_only` drops the
##    unnamed skill the first block reads.
func _assert_link_prunes_as_the_oracle(name: String) -> void:
	var scenario := _scenario(name)
	if scenario.is_empty():
		return
	var death: Dictionary = scenario["death"]
	var refresh: Dictionary = scenario["refresh"]
	var death_payload: Dictionary = death["payload"]
	var actor := String(death_payload["actor"])
	var named := PackedStringArray(death_payload[ContractLinkChecks.KEPT_SKILLS_FIELD])
	var kept := PackedStringArray(scenario["kept"])
	var skills: Dictionary = scenario["skills"]
	var slots: Dictionary = (refresh["payload"] as Dictionary)["slots"]
	for frame: Dictionary in [death, refresh]:
		(
			assert_array(ContractLoader.validate("link_message", frame))
			. override_failure_message(_why(name, "the %s frame is off-contract" % frame["type"]))
			. is_empty()
		)
	(
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_DEATH, death_payload))
		. override_failure_message(_why(name, "the death payload is off-contract"))
		. is_empty()
	)
	_grant_all(name, actor, skills)

	assert_bool(EventSink.submit_death(death_payload.duplicate(true))).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	var death_seq := _sent_death_seq()
	(
		assert_bool(OracleLink._bought_keeps.has(actor))
		. override_failure_message(_why(name, "the bought death left no record"))
		. is_true()
	)
	_deliver({"type": "ack", "seq": 1, "payload": {"seq": death_seq}})
	_deliver(refresh)

	# 1. `trim_keep` alone: the named ids still held are exactly the oracle's
	# `kept`, in named order, and every other skill is untouched.
	var ledger := _ledger_ids(actor)
	var named_held := PackedStringArray()
	for skill_id: String in named:
		if ledger.has(skill_id):
			named_held.append(skill_id)
	(
		assert_array(named_held)
		. override_failure_message(_why(name, "the link left %s of the named" % str(named_held)))
		. is_equal(kept)
	)
	for skill_id: String in skills:
		if named.has(skill_id) and not kept.has(skill_id):
			continue
		(
			assert_float(_proficiency(actor, skill_id))
			. override_failure_message(_why(name, "%s lost or changed" % skill_id))
			. is_equal_approx(float(skills[skill_id]), 0.001)
		)
	(
		assert_dict(OracleLink._bought_keeps)
		. override_failure_message(_why(name, "the refresh did not consume the record"))
		. is_empty()
	)
	if name == REFUSED:
		assert_int(kept.size()).override_failure_message(_why(name, "nothing refused")).is_less(
			named.size()
		)
	else:
		assert_array(kept).override_failure_message(_why(name, "not all kept")).is_equal(named)
	_assert_slots_seen(name, actor, slots)

	# 2. The settled ledger: the whole ledger, as an id set, is the oracle's `kept`.
	SkillLedger.keep_only(actor, named)
	var settled := Array(_ledger_ids(actor))
	settled.sort()
	var expected := Array(kept)
	expected.sort()
	(
		assert_array(settled)
		. override_failure_message(_why(name, "the settled ledger is %s" % str(settled)))
		. is_equal(expected)
	)


## `trim_keep` driven from the refresh's `held` returns, in named order, exactly
## the named ids the oracle did not keep: nothing for the accepted buy.
func _assert_trim_keep_names_the_pruned(name: String) -> void:
	var scenario := _scenario(name)
	if scenario.is_empty():
		return
	var death_payload: Dictionary = (scenario["death"] as Dictionary)["payload"]
	var actor := String(death_payload["actor"])
	var named := PackedStringArray(death_payload[ContractLinkChecks.KEPT_SKILLS_FIELD])
	var kept := PackedStringArray(scenario["kept"])
	var slots: Dictionary = ((scenario["refresh"] as Dictionary)["payload"] as Dictionary)["slots"]
	_grant_all(name, actor, scenario["skills"])
	var pruned := PackedStringArray()
	for skill_id: String in named:
		if not kept.has(skill_id):
			pruned.append(skill_id)

	var removed := SkillLedger.trim_keep(actor, named, int(slots["held"]))

	(
		assert_array(removed)
		. override_failure_message(_why(name, "trim_keep removed %s" % str(removed)))
		. is_equal(pruned)
	)


func _assert_slots_seen(name: String, actor: String, slots: Dictionary) -> void:
	assert_array(_slots_seen).override_failure_message(_why(name, "slots relayed")).has_size(1)
	if _slots_seen.size() != 1:
		return
	var seen: Array = _slots_seen[0]
	var relayed: Dictionary = seen[1]
	assert_str(String(seen[0])).is_equal(actor)
	assert_int(int(relayed["held"])).is_equal(int(slots["held"]))
	assert_bool(bool(relayed["unlocked"])).is_equal(bool(slots["unlocked"]))
	assert_float(float(relayed["next_price"])).is_equal_approx(float(slots["next_price"]), 0.001)


func _scenario(name: String) -> Dictionary:
	var path := "%s/%s" % [SCENARIO_DIR % ContractLoader.contract_dir(), name]
	var doc: Variant = ContractLoader.read_json(path)
	(
		assert_bool(doc is Dictionary)
		. override_failure_message("unreadable %s; %s" % [path, RETUNE])
		. is_true()
	)
	return doc if doc is Dictionary else {}


## Grants every scenario skill in order. `apply_grant` returns false for an
## off-contract skill or a held id, so each grant is asserted.
func _grant_all(name: String, actor: String, skills: Dictionary) -> void:
	for skill_id: String in skills:
		var skill := TestSupport.make_skill({"id": skill_id, "proficiency": skills[skill_id]})
		(
			assert_bool(SkillLedger.apply_grant(actor, skill))
			. override_failure_message(_why(name, "%s was not granted" % skill_id))
			. is_true()
		)


func _deliver(frame: Dictionary) -> void:
	_peer.deliver(frame)
	OracleLink.poll(TestSupport.LINK_TICK)


## The seq the link sent the death under: the link's own, not the scenario's.
func _sent_death_seq() -> int:
	var frames := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_DEATH)
	assert_array(frames).override_failure_message("no death was sent").is_not_empty()
	return int(frames[-1]["seq"]) if not frames.is_empty() else -1


func _ledger_ids(actor: String) -> PackedStringArray:
	var ids := PackedStringArray()
	for skill: Dictionary in SkillLedger.skills_for(actor):
		ids.append(String(skill["id"]))
	return ids


## The proficiency `actor` holds `skill_id` at, or -1 when it does not hold it.
func _proficiency(actor: String, skill_id: String) -> float:
	for skill: Dictionary in SkillLedger.skills_for(actor):
		if String(skill["id"]) == skill_id:
			return float(skill["proficiency"])
	return -1.0


func _why(name: String, what: String) -> String:
	return "%s: %s; %s" % [name, what, RETUNE]


func _record_slots(actor_id: String, slots: Dictionary) -> void:
	_slots_seen.append([actor_id, slots])
