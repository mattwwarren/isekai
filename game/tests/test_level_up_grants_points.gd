extends GdUnitTestSuite

## A level-up awards attribute points and nothing else (RFC 0017 / 0019 B1,
## #1066): no menu, no pick, no oracle request. Each live body is awarded its own
## `{ordinal, unspent}` entry in `RunState.attribute_points`. The entry clears for
## one body when that body dies or leaves, and for all of them at `start_run`; a
## downing that stands back up clears nothing. The pure ledger rules are in
## `test_attribute_points.gd`, the co-op death-and-rebirth case in
## `test_let_go_and_rebirth.gd`.
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM).

const FAR := Vector2(4000.0, 0.0)

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _host: PlayerActor
var _guest: PlayerActor
var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_host = TestSupport.add_player_to_arena(self, _arena, "player:host")
	_guest = TestSupport.add_player_to_arena(self, _arena, "player:guest")


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_crossing_awards_each_live_body_points_and_raises_no_pick_menu_or_request() -> void:
	LinkSupport.connect_oracle_link()

	_arena.run_state.add_experience(100)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_int(_arena.run_state.level).is_equal(2)
	for player: PlayerActor in [_host, _guest]:
		assert_dict(_points()[player.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
		assert_bool(player._level_up_screen().is_open()).is_false()
		assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_dict(_arena.run_state.level_ups_pending).is_empty()
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)).is_empty()


func test_two_levels_in_one_award_give_ordinal_two_and_six_points() -> void:
	_arena.run_state.add_experience(300)

	assert_int(_arena.run_state.level).is_equal(3)
	for player: PlayerActor in [_host, _guest]:
		assert_dict(_points()[player.actor_id]).is_equal({"ordinal": 2, "unspent": 6})


func test_a_dead_or_game_over_body_is_not_awarded_and_a_downed_one_is() -> void:
	var over := TestSupport.add_player_to_arena(self, _arena, "player:over")
	over.is_game_over = true
	var dead := TestSupport.add_player_to_arena(self, _arena, "player:dead")
	dead.is_dead = true
	TestSupport.down_player(self, _guest, TestSupport.ROOMY_CEILING)

	_arena.run_state.add_experience(100)

	assert_bool(_points().has(over.actor_id)).is_false()
	assert_bool(_points().has(dead.actor_id)).is_false()
	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_dict(_points()[_guest.actor_id]).is_equal({"ordinal": 1, "unspent": 3})


func test_a_late_joiner_gets_nothing_for_a_missed_crossing_and_starts_at_ordinal_one() -> void:
	_arena.run_state.add_experience(100)
	var late := TestSupport.add_player_to_arena(self, _arena, "player:late")

	assert_bool(_points().has(late.actor_id)).is_false()

	_arena.run_state.add_experience(RunLevelUp.xp_required_for_level(_arena.run_state.level))

	assert_dict(_points()[late.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 2, "unspent": 6})


func test_a_kill_that_crosses_a_level_mid_fight_awards_points_and_opens_no_menu() -> void:
	_guest.global_position = FAR
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)
	(
		assert_bool(_arena.turn_controller._opponent_within_reach(_host, _host.global_position))
		. is_true()
	)

	_arena.run_state.add_experience(100)
	await TestSupport.advance_one_physics_frame(self)

	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_bool(_host._level_up_screen().is_open()).is_false()
	assert_dict(_arena.run_state.level_ups_pending).is_empty()
	assert_bool(LevelUpPickHolds.holds_world(_arena.run_level_up)).is_false()
	LinkSupport.end_hostile_fight(enemy)


## D-STAND: a downing that stands back up is not a death.
func test_a_downed_then_stood_up_body_keeps_its_entry() -> void:
	_arena.run_state.add_experience(100)
	TestSupport.down_player(self, _host, TestSupport.ROOMY_CEILING)

	_arena.run_state.add_experience(RunLevelUp.xp_required_for_level(_arena.run_state.level))
	_host.is_downed = false
	_host.downed_by = ""
	_host.hp = 10.0
	_arena.run_level_up._present_level_up_screens()

	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 2, "unspent": 6})


## R14: the per-body death settle is where the entry goes, solo and co-op alike.
func test_a_death_settle_erases_that_bodys_entry_and_its_next_level_up_is_ordinal_one() -> void:
	_arena.run_state.add_experience(300)
	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 2, "unspent": 6})

	_arena.game_over._settle_one_death(_host)

	assert_bool(_points().has(_host.actor_id)).is_false()
	assert_dict(_points()[_guest.actor_id]).is_equal({"ordinal": 2, "unspent": 6})
	assert_array(_log.matching("player:host death drops attribute points")).has_size(1)

	_arena.run_state.add_experience(RunLevelUp.xp_required_for_level(_arena.run_state.level))

	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 1, "unspent": 3})


func test_start_run_clears_every_body() -> void:
	_arena.run_state.add_experience(100)
	assert_dict(_points()).has_size(2)

	_arena.run_state.start_run(777)

	assert_dict(_points()).is_empty()
	assert_array(_log.matching("run start drops attribute points for 2 body(ies)")).has_size(1)


## R15: a rejoin arrives under a new actor id (#499), so a departing body's entry
## is erased with it and a body spawned afterwards starts at ordinal one.
func test_a_departing_body_takes_its_points_and_picks_with_it_and_a_new_body_starts_over() -> void:
	_guest.owner_peer_id = 7
	_arena.run_state.add_experience(100)
	TestSupport.owe_level_up(_arena, _guest)

	_arena.despawn_player(7)

	assert_bool(_points().has(_guest.actor_id)).is_false()
	assert_bool(_arena.run_state.level_ups_pending.has(_guest.actor_id)).is_false()
	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_array(_log.matching("player:guest left drops attribute points")).has_size(1)

	var rejoined := TestSupport.add_player_to_arena(self, _arena, "player:rejoined")
	_arena.run_state.add_experience(RunLevelUp.xp_required_for_level(_arena.run_state.level))

	assert_dict(_points()[rejoined.actor_id]).is_equal({"ordinal": 1, "unspent": 3})
	assert_dict(_points()[_host.actor_id]).is_equal({"ordinal": 2, "unspent": 6})


func test_the_summary_names_the_points_to_place_for_that_body_only() -> void:
	_arena.run_state.add_experience(100)
	var late := TestSupport.add_player_to_arena(self, _arena, "player:late")

	assert_array(_arena.run_state.build_summary(_host)).contains(["Attribute points to place: 3"])
	assert_array(_arena.run_state.build_summary(late)).not_contains(
		["Attribute points to place: 3"]
	)
	for line: String in _arena.run_state.build_summary(late):
		assert_str(line).not_contains("Attribute points")


func test_the_award_line_is_logged_once_per_awarded_body() -> void:
	_arena.run_state.add_experience(100)

	var entry := {"ordinal": 1, "unspent": 3}
	assert_array(_log.matching(AttributePoints.award_log_line(_host.actor_id, entry))).has_size(1)
	assert_array(_log.matching(AttributePoints.award_log_line(_guest.actor_id, entry))).has_size(1)
	assert_array(_log.matching("attribute point(s)")).has_size(2)


func test_no_placement_frame_is_ever_sent() -> void:
	LinkSupport.connect_oracle_link()

	_arena.run_state.add_experience(300)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)).is_empty()
	(
		assert_array(
			LinkSupport.all_of_type(
				OracleLink.buffer().pending(), ContractLinkChecks.TYPE_PLACEMENT
			)
		)
		. is_empty()
	)


func _points() -> Dictionary:
	return _arena.run_state.attribute_points
