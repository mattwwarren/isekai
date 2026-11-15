extends GdUnitTestSuite

# RFC 0007 B3: what a player's death reports and when it ends the run. A death
# ends only the dead body's life while anyone else in the party still stands;
# the shared run ends — once — only when no living player remains, whether the
# last body let go or had nothing left.

const _KILLER_ID := "enemy:downer"
const _KILLING_BLOW := 1.0e6
## A remote body's owner. Offline every request resolves to peer 1's body, so a
## second body moved off it is the joiner and the first stays the host.
const _JOINER_PEER := 2

var _arena: Arena
var _first: PlayerActor
var _second: PlayerActor
var _deaths: Array = []
var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_deaths = []
	EventSink.death_submitted.connect(_record_death)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(20260924)
	_first = auto_free(TestSupport.make_player("player:first"))
	_arena.actors.add_child(_first, true)
	_second = auto_free(TestSupport.make_player("player:second"))
	_arena.actors.add_child(_second, true)


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


## The death frame a let go sends names the kept skill as a one-id `kept_skills`
## list (RFC 0011 S1) and never `bought_slot`, and its killer is the
## body that downed it — the captured `37_death_keeps_a_skill` shape.
func test_a_let_go_death_frame_reports_the_kept_skill() -> void:
	_grant(_first, "skill:tide", 30.0)
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)

	_arena.turn_controller.request_downed_action(
		_first.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:tide"])
	)

	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[-1]
	assert_str(str(frame["actor"])).is_equal(_first.actor_id)
	assert_str(str(frame["killer"])).is_equal(_KILLER_ID)
	assert_array(frame[ContractLinkChecks.KEPT_SKILLS_FIELD]).is_equal(["skill:tide"])
	assert_bool(frame.has("kept_skill")).is_false()
	assert_bool(frame.has(ContractLinkChecks.BOUGHT_SLOT_FIELD)).is_false()
	assert_array(ContractLoader.validate("death", frame)).is_empty()


## Nothing left keeps nothing: the frame omits `kept_skills` entirely rather than
## sending an empty id or null, which the contract refuses — the captured
## `38_death_keeps_nothing` shape.
func test_a_nothing_left_death_frame_omits_the_kept_skill() -> void:
	_first.hp_max = 1.0
	_first.take_damage(_KILLING_BLOW, _KILLER_ID)

	assert_bool(_first.is_dead).is_true()
	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[-1]
	assert_bool(frame.has(ContractLinkChecks.KEPT_SKILLS_FIELD)).is_false()
	assert_str(str(frame["killer"])).is_equal(_KILLER_ID)
	assert_array(ContractLoader.validate("death", frame)).is_empty()


## A let go with nothing named also keeps nothing.
func test_a_let_go_naming_nothing_omits_the_kept_skill() -> void:
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)

	_arena.turn_controller.request_downed_action(_first.actor_id, DownedResolver.LET_GO)

	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[-1]
	assert_bool(frame.has(ContractLinkChecks.KEPT_SKILLS_FIELD)).is_false()
	assert_array(ContractLoader.validate("death", frame)).is_empty()


## The whole-party generalization: both bodies die in the same beat — one lets
## go, one has nothing left — and the run ends exactly once. The first end names
## why for everyone; a second `end_game` would have overwritten it with the other
## reason, so the shared reason is what shows it fired once.
func test_the_run_ends_once_when_the_last_two_bodies_die_in_one_beat() -> void:
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)
	_arena.turn_controller.request_downed_action(_first.actor_id, DownedResolver.LET_GO)
	_second.hp_max = 1.0
	_second.take_damage(_KILLING_BLOW, _KILLER_ID)
	assert_int(_arena.game_over._dying_players.size()).is_equal(2)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_false()
	for player: PlayerActor in [_first, _second]:
		assert_bool(player.is_game_over).is_true()
		(
			assert_str(player.game_over_reason)
			. override_failure_message("the run ended a second time with another reason")
			. is_equal(GameOverFlow.GAME_OVER_LET_GO)
		)


## The same beat with the order reversed: the body with nothing left fell first,
## so its reason is the one the whole party reads.
func test_the_run_ends_once_when_nothing_left_falls_before_the_let_go() -> void:
	# Offline, every body answers to peer 1 and the request resolves the first one
	# listed; moving that one off it lets the second body ask for itself.
	_first.owner_peer_id = _JOINER_PEER
	_first.hp_max = 1.0
	_first.take_damage(_KILLING_BLOW, _KILLER_ID)
	TestSupport.down_player(self, _second, TestSupport.ROOMY_CEILING, _KILLER_ID)
	_arena.turn_controller.request_downed_action(_second.actor_id, DownedResolver.LET_GO)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_false()
	for player: PlayerActor in [_first, _second]:
		assert_bool(player.is_game_over).is_true()
		assert_str(player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_NO_SACRIFICE)


## Two bodies fall in the one beat that ends the run — the host lets go keeping a
## skill, then a joiner with nothing left — and the run restarts. What each is
## offered next is decided per body from what it holds (D-BODY, D-LOAN): the host
## starts from its kept skill and is not offered its origin, the joiner kept
## nothing and is. Neither is decided by whichever death happened to settle last.
func test_a_terminal_beat_offers_each_body_its_own_next_origin_kept_first() -> void:
	_second.owner_peer_id = _JOINER_PEER
	_grant(_first, "skill:kept", 30.0)
	_grant(_first, "skill:lost", 20.0)
	_grant(_second, "skill:spent", 0.0)
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)
	_arena.turn_controller.request_downed_action(
		_first.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:kept"])
	)
	_second.hp_max = 1.0
	_second.take_damage(_KILLING_BLOW, _KILLER_ID)
	assert_int(_arena.game_over._dying_players.size()).is_equal(2)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_false()
	_assert_each_next_run_offer(TestSupport.relaunch_run(self, [_first, _second]))


## The same beat in the other order — the joiner with nothing left falls first,
## the host lets go keeping a skill last — and the same per-body offers.
func test_a_terminal_beat_offers_each_body_its_own_next_origin_kept_last() -> void:
	_second.owner_peer_id = _JOINER_PEER
	_grant(_first, "skill:kept", 30.0)
	_grant(_second, "skill:spent", 0.0)
	_second.hp_max = 1.0
	_second.take_damage(_KILLING_BLOW, _KILLER_ID)
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)
	_arena.turn_controller.request_downed_action(
		_first.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:kept"])
	)
	assert_int(_arena.game_over._dying_players.size()).is_equal(2)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_false()
	_assert_each_next_run_offer(TestSupport.relaunch_run(self, [_first, _second]))


## One death while another body stands ends only that body's life: it is reborn
## in place, the party's run is still active, and nobody is at game over.
func test_one_death_while_another_stands_is_reborn_in_place() -> void:
	_grant(_first, "skill:tide", 30.0)
	_grant(_first, "skill:lost", 20.0)
	_grant(_second, "skill:theirs", 15.0)
	TestSupport.down_player(self, _first, TestSupport.ROOMY_CEILING, _KILLER_ID)
	assert_int(_arena.run_state.downing_count(_first.actor_id)).is_equal(1)
	_arena.turn_controller.request_downed_action(
		_first.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:tide"])
	)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(_first.is_dead).is_false()
	assert_bool(_first.is_game_over).is_false()
	assert_bool(_second.is_game_over).is_false()
	assert_float(_first.hp).is_equal_approx(_first.hp_max, 0.001)
	assert_int(_arena.run_state.downing_count(_first.actor_id)).is_equal(0)
	var kept := SkillLedger.skills_for(_first.actor_id)
	assert_array(kept).has_size(1)
	assert_str(String(kept[0]["id"])).is_equal("skill:tide")
	assert_array(SkillLedger.skills_for(_second.actor_id)).has_size(1)
	assert_bool(_arena.run_state._origin_pending_for(_first)).is_false()


## Reborn in place with nothing kept, the body is owed its origin again (D-LOAN)
## — the First Loan re-armed for it alone, on the run the party is still in.
func test_a_co_op_nothing_left_rebirth_is_offered_the_origin() -> void:
	_grant(_first, "skill:spent", 0.0)
	_first.hp_max = 1.0
	_first.take_damage(_KILLING_BLOW, _KILLER_ID)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_first.is_dead).is_false()
	assert_bool(_first.is_game_over).is_false()
	assert_array(SkillLedger.skills_for(_first.actor_id)).is_empty()
	assert_bool(_arena.run_state._origin_pending_for(_first)).is_true()
	assert_bool(_arena.run_state._origin_pending_for(_second)).is_false()


## A death ends that body's run (D-DEATH), and with it the false bottom's question
## (D-BOTTOM, RFC 0008 B3): the reborn body's answer goes, so it is asked afresh,
## while the body still standing keeps its own.
func test_a_reborn_body_has_its_bottom_answer_erased() -> void:
	_arena.run_state.bottom_answers[_first.actor_id] = {
		"state": RunBottom.ON, "floor": 10, RunBottom.OFFLINE_KEY: false
	}
	_arena.run_state.bottom_answers[_second.actor_id] = {"state": RunBottom.BACK, "floor": 10}
	_first.hp_max = 1.0
	_first.take_damage(_KILLING_BLOW, _KILLER_ID)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_first.is_dead).is_false()
	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(_arena.run_state.bottom_answers.has(_first.actor_id)).is_false()
	assert_str(_arena.run_bottom.state_for(_second)).is_equal(RunBottom.BACK)


## R14 (#1066): a co-op death ends only the dying body's life, so its attribute
## points start over with it while the run-wide level and every other body's
## points go on. The ordinal is each body's own count since its own last death.
func test_a_reborn_body_has_its_attribute_points_erased_and_the_party_keeps_its_own() -> void:
	_arena.run_state.add_experience(300)
	var level_before := _arena.run_state.level
	var points := _arena.run_state.attribute_points
	LedgerSupport.grant_skill(self, _first.actor_id, "skill:kept", 0.0)
	_first._pending_death_kept_skill_ids = PackedStringArray(["skill:kept"])
	assert_dict(points[_first.actor_id]).is_equal({"ordinal": 2, "unspent": 6})
	assert_dict(points[_second.actor_id]).is_equal({"ordinal": 2, "unspent": 6})
	_first.hp_max = 1.0
	_first.take_damage(_KILLING_BLOW, _KILLER_ID)

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(_first.is_dead).is_false()
	assert_bool(points.has(_first.actor_id)).is_false()
	assert_dict(points[_second.actor_id]).is_equal({"ordinal": 2, "unspent": 6})
	assert_int(_arena.run_state.level).is_equal(level_before)
	(
		assert_array(
			_log.matching(
				AttributePoints.forgotten_log_line(
					_first.actor_id, {"ordinal": 2, "unspent": 6}, AttributePoints.REASON_DEATH
				)
			)
		)
		. has_size(1)
	)

	_arena.run_state.add_experience(RunLevelUp.xp_required_for_level(level_before))

	assert_dict(points[_first.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_dict(points[_second.actor_id]).is_equal({"ordinal": 3, "unspent": 9})


## `reborn` is `[host, joiner]` on the restarted run: the host kept `skill:kept`,
## the joiner kept nothing.
func _assert_each_next_run_offer(reborn: Array[PlayerActor]) -> void:
	var host := reborn[0]
	var joiner := reborn[1]
	var next_run := Arena.containing(host).run_state
	(
		assert_bool(next_run._origin_pending_for(host))
		. override_failure_message("the host kept a skill but is offered its origin on top of it")
		. is_false()
	)
	assert_object(host.get_node_or_null(PlayerLocalSurfaces.ORIGIN_LAYER)).is_null()
	# The per-body entry the snapshot carries to every peer agrees.
	assert_bool(next_run.origin_pending_players.has(host.actor_id)).is_false()
	var held := SkillLedger.skills_for(host.actor_id)
	assert_array(held).has_size(1)
	assert_str(String(held[0]["id"])).is_equal("skill:kept")
	(
		assert_bool(next_run._origin_pending_for(joiner))
		. override_failure_message("the joiner kept nothing but is not offered its origin")
		. is_true()
	)
	assert_array(SkillLedger.skills_for(joiner.actor_id)).is_empty()


func _grant(player: PlayerActor, skill_id: String, proficiency: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(player.actor_id, skill)).is_true()


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)
