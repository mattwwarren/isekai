extends GdUnitTestSuite

# A let go keeps a list of skills (RFC 0011 B1a): the one downed RPC
# carries the ids the body names and whether it buys one more slot, the
# authority checks them against the body's `slots` entry and its ledger, and the
# death frame and the ledger both read what was accepted. Every refused keep is
# a no-op, like any other invalid downed request. The rules themselves are
# `test_downed_keep.gd`; the slots entry's own life is `test_body_slots.gd`.
#
# `_grant`, `_record_panel`, `_record_death` and `_seed_slots` stay private to
# this suite: `test_body_slots.gd` and `test_downed_let_go.gd` keep sibling
# copies, and `TestSupport` is not where this change grows them.

const ACTOR := "player:1"
const OTHER := "player:other"
const SEED := 20261007
const KILLER := "enemy:downer"
const HELD_TWO := {"held": 2, "unlocked": true, "next_price": 10.0}
const HELD_TWO_LOCKED := {"held": 2, "unlocked": false, "next_price": 10.0}
const HELD_FIVE := {"held": 5, "unlocked": true, "next_price": 10.0}
const VALID_DIR := "%s/fixtures/link_message/valid/%s"

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _deaths: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_panel_frames = []
	_deaths = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	EventSink.death_submitted.connect(_record_death)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


# --- Accepted keeps ----------------------------------------------------------


## Two held, two named: the frame carries both in the order the body named them,
## buys nothing, and the ledger keeps exactly those two at their proficiency.
func test_a_let_go_keeps_every_skill_it_names_in_the_named_order() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	_grant("skill:lost", 7.0)
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_let_go(PackedStringArray(["skill:ember", "skill:tide"]))

	assert_bool(_player.is_dead).is_true()
	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[-1]
	assert_array(frame[ContractLinkChecks.KEPT_SKILLS_FIELD]).is_equal(
		["skill:ember", "skill:tide"]
	)
	assert_bool(frame.has(ContractLinkChecks.BOUGHT_SLOT_FIELD)).is_false()
	assert_array(ContractLoader.validate("death", frame)).is_empty()

	await TestSupport.finish_death(self, _arena)

	var kept := SkillLedger.skills_for(ACTOR)
	assert_array(kept).has_size(2)
	assert_str(String(kept[0]["id"])).is_equal("skill:tide")
	assert_float(float(kept[0]["proficiency"])).is_equal_approx(30.0, 0.001)
	assert_str(String(kept[1]["id"])).is_equal("skill:ember")
	assert_float(float(kept[1]["proficiency"])).is_equal_approx(12.0, 0.001)


## A buy the body can pay for: one more than it holds, unlocked, and the skills
## it leaves unnamed sum to the price. The frame says so; the slots entry is the
## oracle's to change, so the game never writes it ahead of the answer.
func test_a_let_go_that_buys_a_slot_keeps_one_more_and_says_so() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	_grant("skill:root", 4.0)
	_grant("skill:paid-a", 6.0)
	_grant("skill:paid-b", 4.0)
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_let_go(PackedStringArray(["skill:tide", "skill:ember", "skill:root"]), true)

	assert_bool(_player.is_dead).is_true()
	var frame: Dictionary = _deaths[-1]
	assert_array(frame[ContractLinkChecks.KEPT_SKILLS_FIELD]).has_size(3)
	assert_bool(frame[ContractLinkChecks.BOUGHT_SLOT_FIELD]).is_true()
	assert_array(ContractLoader.validate("death", frame)).is_empty()

	await TestSupport.finish_death(self, _arena)

	assert_array(SkillLedger.skills_for(ACTOR)).has_size(3)
	assert_int(RunSlots.held_for(_arena.run_state.body_slots, ACTOR)).is_equal(2)
	assert_dict(_arena.run_state.body_slots[ACTOR]).is_equal(HELD_TWO)


# --- Refused keeps -----------------------------------------------------------


func test_a_buy_that_is_locked_or_unaffordable_is_a_no_op() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	_grant("skill:root", 4.0)
	_grant("skill:paid", 9.99)
	RunSlots.store(_arena.run_state.body_slots, ACTOR, HELD_TWO_LOCKED)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)
	var three := PackedStringArray(["skill:tide", "skill:ember", "skill:root"])

	_assert_refused(three, true, "a locked buy")
	_seed_slots(ACTOR)
	_assert_refused(three, true, "an unaffordable buy")


func test_a_buy_of_the_wrong_size_is_a_no_op() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	_grant("skill:root", 4.0)
	_grant("skill:more", 4.0)
	_grant("skill:paid", 100.0)
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_assert_refused(PackedStringArray(["skill:tide", "skill:ember"]), true, "a buy naming held")
	var four := PackedStringArray(["skill:tide", "skill:ember", "skill:root", "skill:more"])
	_assert_refused(four, true, "a buy naming two more than held")


func test_six_names_at_five_held_are_a_no_op() -> void:
	var six := PackedStringArray()
	for index: int in 6:
		six.append("skill:%d" % index)
		_grant(six[index], 5.0)
	_grant("skill:paid", 100.0)
	RunSlots.store(_arena.run_state.body_slots, ACTOR, HELD_FIVE)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_assert_refused(six, true, "six names bought at five held")
	_assert_refused(six, false, "six names unbought at five held")


func test_names_the_body_cannot_keep_are_a_no_op() -> void:
	_grant("skill:tide", 30.0)
	SkillLedger.apply_grant(OTHER, TestSupport.make_skill({"id": "skill:theirs"}))
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_assert_refused(PackedStringArray(["skill:tide", "skill:tide"]), false, "a repeated name")
	_assert_refused(PackedStringArray(["skill:tide", "skill:unknown"]), false, "an unknown id")
	_assert_refused(PackedStringArray(["skill:theirs"]), false, "another body's skill")
	_assert_refused(PackedStringArray(["skill:tide", ""]), false, "an empty id")


# --- No slots object ---------------------------------------------------------


## Before any `slots` object the body holds one: two names are one too many.
func test_with_no_slots_two_names_are_a_no_op() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_assert_refused(PackedStringArray(["skill:tide", "skill:ember"]), false, "two at one held")


## One name with no slots object is today's let go, frame for frame: the
## captured `37_death_keeps_a_skill` shape, with no `bought_slot`.
func test_with_no_slots_one_name_sends_the_one_id_frame() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_let_go(PackedStringArray(["skill:tide"]))

	var frame: Dictionary = _deaths[-1]
	var captured: Dictionary = _fixture("37_death_keeps_a_skill.json")["payload"]
	var keys: Array = frame.keys()
	var captured_keys: Array = ContractFixtures.without_unsent_death_keys(captured.keys())
	keys.sort()
	captured_keys.sort()
	assert_array(keys).is_equal(captured_keys)
	assert_array(frame[ContractLinkChecks.KEPT_SKILLS_FIELD]).is_equal(["skill:tide"])
	assert_array(ContractLoader.validate("death", frame)).is_empty()


func test_with_no_slots_an_empty_list_keeps_nothing() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_let_go(PackedStringArray())

	assert_bool(_player.is_dead).is_true()
	assert_bool(_deaths[-1].has(ContractLinkChecks.KEPT_SKILLS_FIELD)).is_false()
	await TestSupport.finish_death(self, _arena)
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


## No shim: a let go keeps only what its list names. A skill id or a skill payer
## on the request without the list keeps nothing.
func test_a_skill_id_without_the_list_keeps_nothing() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_arena.turn_controller.request_downed_action(
		ACTOR, DownedResolver.LET_GO, ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)

	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	assert_bool(_deaths[-1].has(ContractLinkChecks.KEPT_SKILLS_FIELD)).is_false()
	await TestSupport.finish_death(self, _arena)
	assert_array(SkillLedger.skills_for(ACTOR)).is_empty()


# --- The death beat's window -------------------------------------------------


## The frame leaves at once and the ledger settles after the beat, both from the
## same stamped pair, which stays put across the window and is cleared once.
func test_the_keep_survives_the_death_beat_and_is_cleared_once_settled() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	_grant("skill:root", 4.0)
	_grant("skill:paid", 10.0)
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)
	var named := PackedStringArray(["skill:root", "skill:tide", "skill:ember"])

	_let_go(named, true)

	assert_int(_deaths.size()).is_equal(1)
	assert_array(_player._pending_death_kept_skill_ids).is_equal(named)
	assert_bool(_player._pending_death_bought_slot).is_true()

	await TestSupport.finish_death(self, _arena)

	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	assert_bool(_player._pending_death_bought_slot).is_false()
	assert_int(_deaths.size()).is_equal(1)


## A keep-nothing death still ends the body's slots (`test_body_slots.gd` owns
## the rest of that rule).
func test_a_let_go_keeping_nothing_clears_the_slots() -> void:
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_let_go(PackedStringArray())
	await TestSupport.finish_death(self, _arena)

	assert_bool(RunSlots.has_entry(_arena.run_state.body_slots, ACTOR)).is_false()


func _let_go(named: PackedStringArray, bought := false) -> void:
	_arena.turn_controller.request_downed_action(
		ACTOR, DownedResolver.LET_GO, ContractLinkChecks.PAID_WITH_DEFAULT, "", named, bought
	)


## A refused keep changes nothing: the body is still downed and alive, no frame
## of either kind left, and nothing is stamped for a death.
func _assert_refused(named: PackedStringArray, bought: bool, what: String) -> void:
	_let_go(named, bought)

	assert_bool(_player.is_downed).override_failure_message("%s stood up" % what).is_true()
	assert_bool(_player.is_dead).override_failure_message("%s died" % what).is_false()
	assert_array(_panel_frames).override_failure_message("%s sent a frame" % what).is_empty()
	assert_array(_deaths).override_failure_message("%s sent a death" % what).is_empty()
	(
		assert_array(_player._pending_death_kept_skill_ids)
		. override_failure_message("%s stamped a keep" % what)
		. is_empty()
	)
	(
		assert_bool(_player._pending_death_bought_slot)
		. override_failure_message("%s stamped a buy" % what)
		. is_false()
	)


func _fixture(file_name: String) -> Dictionary:
	var doc: Variant = ContractLoader.read_json(
		VALID_DIR % [ContractLoader.contract_dir(), file_name]
	)
	assert_bool(doc is Dictionary).override_failure_message("unreadable %s" % file_name).is_true()
	return doc if doc is Dictionary else {}


func _seed_slots(actor_id: String) -> void:
	RunSlots.store(_arena.run_state.body_slots, actor_id, HELD_TWO)


func _grant(skill_id: String, proficiency: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)
