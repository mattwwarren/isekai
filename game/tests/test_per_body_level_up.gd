extends GdUnitTestSuite

## One level-up pick per body, not one shared counter (#610). The run still
## levels once per threshold, and every live body is raised a pick of its own.
## A body's count, menu, offer and grant wait belong to it alone, so one
## player's pick, idle menu or disconnect never spends, closes or freezes
## another's.
##
## Oracle traffic goes through the peer-factory seam against
## `LinkSupport.StubPeer`, as `test_level_up_offers.gd` does: no test here opens
## a real socket or reaches a model (D-LLM). The listening and grant deadlines
## stay on the wall clock (`RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)`
## marks), so these cases back-date those stamps rather than waiting them out.

const TICK := 1.0 / 60.0
## Where the host's fight sits once moved off the spawn point (the origin).
const HOSTS_FIGHT_AT := Vector2(0.0, 3000.0)

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _host: PlayerActor
var _guest: PlayerActor


func before_test() -> void:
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
	# Mode changes detach `LevelUpScreen` panels with `queue_free`; flush them so
	# the run reports no orphans (see `test_level_up_offers.gd`).
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_crossing_awards_points_to_each_live_body_and_raises_one_run_level() -> void:
	_arena.run_state.add_experience(100)

	assert_int(_arena.run_state.level).is_equal(2)
	assert_int(_pending(_host)).is_equal(0)
	assert_int(_pending(_guest)).is_equal(0)
	assert_dict(_arena.run_state.attribute_points[_host.actor_id]).is_equal(
		{"ordinal": 1, "unspent": 3}
	)
	assert_dict(_arena.run_state.attribute_points[_guest.actor_id]).is_equal(
		{"ordinal": 1, "unspent": 3}
	)


func test_two_levels_in_one_award_give_each_body_two_ordinals_of_points() -> void:
	_arena.run_state.add_experience(300)

	assert_int(_arena.run_state.level).is_equal(3)
	assert_dict(_arena.run_state.attribute_points[_host.actor_id]).is_equal(
		{"ordinal": 2, "unspent": 6}
	)
	assert_dict(_arena.run_state.attribute_points[_guest.actor_id]).is_equal(
		{"ordinal": 2, "unspent": 6}
	)


func test_a_dead_or_game_over_body_is_not_awarded_points() -> void:
	var over := TestSupport.add_player_to_arena(self, _arena, "player:over")
	over.is_game_over = true
	_guest.is_dead = true

	_arena.run_state.add_experience(100)

	assert_bool(_arena.run_state.attribute_points.has(_host.actor_id)).is_true()
	assert_bool(_arena.run_state.attribute_points.has(_guest.actor_id)).is_false()
	assert_bool(_arena.run_state.attribute_points.has(over.actor_id)).is_false()


## R1 and playtest failure 1: one body's pick no longer zeroes a shared count
## that every other body's menu was reconciled against.
func test_one_players_canned_pick_spends_only_its_own_count() -> void:
	_present_after(1)
	var host_screen := _host._level_up_screen()
	var guest_screen := _guest._level_up_screen()

	assert_bool(host_screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_int(_pending(_host)).is_equal(0)
	assert_bool(host_screen.is_open()).is_false()
	assert_int(_pending(_guest)).is_equal(1)
	(
		assert_bool(guest_screen.is_open())
		. override_failure_message("another body's pick closed this body's menu")
		. is_true()
	)
	assert_dict(guest_screen._buttons).is_not_empty()


func test_an_idle_bodys_open_menu_survives_the_others_pick_and_is_still_pickable() -> void:
	_present_after(1)
	var host_screen := _host._level_up_screen()

	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()

	assert_bool(host_screen.is_open()).is_true()
	assert_int(_pending(_host)).is_equal(1)
	assert_bool(host_screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()
	assert_int(_pending(_host)).is_equal(0)


func test_a_pick_cannot_be_made_for_a_body_that_owes_none() -> void:
	TestSupport.owe_level_up(_arena, _host)
	var choice_id := String(TestSupport.canned_ids(_arena)[0])

	assert_bool(_arena.run_level_up.choose_level_up(choice_id, _guest)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_dict(_arena.run_state.upgrade_levels).is_empty()


func test_an_idle_body_keeps_its_pick_while_the_other_levels_through() -> void:
	_present_after(1)
	assert_bool(_guest._level_up_screen().choose(TestSupport.canned_ids(_arena)[0])).is_true()

	_present_after(1)

	assert_int(_pending(_host)).is_equal(2)
	assert_int(_pending(_guest)).is_equal(1)
	assert_bool(_host._level_up_screen().is_open()).is_true()


## R1, R5: an oracle pick is checked, granted and spent for the picker alone.
func test_an_oracle_pick_leaves_the_other_listening_menu_and_offer_alone() -> void:
	LinkSupport.connect_oracle_link()
	_present_after(1)
	OracleLink.poll(TICK)
	var level_up := _arena.run_level_up
	var host_offer := TestSupport.live_offer_id(level_up, _host.actor_id)
	var guest_offer := TestSupport.live_offer_id(level_up, _guest.actor_id)
	assert_str(host_offer).is_not_empty()
	assert_str(guest_offer).is_not_empty()
	assert_str(host_offer).is_not_equal(guest_offer)
	var skill := TestSupport.make_skill({"id": "skill:host-only"})
	LinkSupport.deliver_offer(_peer, {"offer_id": host_offer, "candidates": [skill]})
	var host_screen := _host._level_up_screen()
	var guest_screen := _guest._level_up_screen()

	assert_bool(host_screen.choose("skill:host-only")).is_true()
	assert_bool(SkillLedger.apply_grant(_host.actor_id, skill)).is_true()

	assert_int(_pending(_host)).is_equal(0)
	assert_bool(host_screen.is_open()).is_false()
	assert_bool(guest_screen.is_open()).is_true()
	assert_int(guest_screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)
	assert_str(TestSupport.live_offer_id(level_up, _guest.actor_id)).is_equal(guest_offer)
	assert_int(int(level_up._offer_state[_guest.actor_id]["listening_until_ms"])).is_greater(0)
	assert_int(_pending(_guest)).is_equal(1)

	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": guest_offer,
				"candidates": [TestSupport.make_skill({"id": "skill:guest-only"})],
			}
		)
	)

	assert_array(guest_screen._buttons.keys()).contains(["skill:guest-only"])


func test_oracle_requests_and_choices_name_only_the_owing_actor() -> void:
	LinkSupport.connect_oracle_link()
	TestSupport.owe_level_up(_arena, _host)
	var level_up := _arena.run_level_up

	level_up._present_level_up_screens()
	OracleLink.poll(TICK)

	var requested: Array = []
	for frame: Dictionary in LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST):
		requested.append(String(frame["payload"]["actor"]))
	assert_array(requested).contains_exactly([_host.actor_id])
	var host_offer := TestSupport.live_offer_id(level_up, _host.actor_id)
	LinkSupport.deliver_offer(
		_peer, {"offer_id": host_offer, "candidates": [TestSupport.make_skill({"id": "skill:h"})]}
	)

	level_up._request_oracle_offer_choice(_host.actor_id, "offer:player:guest:1", "skill:h")
	OracleLink.poll(TICK)
	(
		assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE))
		. override_failure_message("a choice naming an offer this body was not shown went out")
		. is_empty()
	)

	assert_bool(_host._level_up_screen().choose("skill:h")).is_true()
	OracleLink.poll(TICK)

	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
	assert_array(choices).has_size(1)
	assert_str(String(choices[0]["payload"]["offer_id"])).is_equal(host_offer)


## R6: the 60 s listening deadline is unchanged and runs per body.
func test_the_listening_deadline_stays_sixty_seconds_and_is_per_body() -> void:
	assert_int(RunLevelUp.LISTENING_DEADLINE_MS).is_equal(60_000)
	LinkSupport.connect_oracle_link()
	_present_after(1)
	OracleLink.poll(TICK)

	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_host._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_int(_guest._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.LISTENING)
	(
		assert_int(int(_arena.run_level_up._offer_state[_guest.actor_id]["listening_until_ms"]))
		. is_greater(Time.get_ticks_msec())
	)


func test_a_grant_timeout_falls_back_only_for_the_stalled_body() -> void:
	LinkSupport.connect_oracle_link()
	_present_after(1)
	OracleLink.poll(TICK)
	var level_up := _arena.run_level_up
	var guest_offer := TestSupport.live_offer_id(level_up, _guest.actor_id)
	for player: PlayerActor in [_host, _guest]:
		var skill_id := "skill:%s" % player.actor_id
		(
			LinkSupport
			. deliver_offer(
				_peer,
				{
					"offer_id": TestSupport.live_offer_id(level_up, player.actor_id),
					"candidates": [TestSupport.make_skill({"id": skill_id})],
				}
			)
		)
	assert_bool(_host._level_up_screen().choose("skill:%s" % _host.actor_id)).is_true()
	# Both offline bodies are owned by peer 1, so the guest's own click would be
	# resolved to the host's body; plant the wait its choice RPC leaves instead.
	level_up._awaiting_oracle_grant[_guest.actor_id] = {
		"skill_id": "skill:%s" % _guest.actor_id, "requested_at_ms": Time.get_ticks_msec()
	}

	TestSupport.back_date_grant(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_host._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_bool(level_up._awaiting_oracle_grant.has(_host.actor_id)).is_false()
	assert_bool(level_up._awaiting_oracle_grant.has(_guest.actor_id)).is_true()
	assert_int(_guest._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.ORACLE)
	assert_str(String(level_up._offer_state[_guest.actor_id]["presented_offer_id"])).is_equal(
		guest_offer
	)
	assert_int(_pending(_guest)).is_equal(1)


## R3 and playtest failure 2: a departing body takes all of its own level-up
## state with it, and nothing of anyone else's.
func test_a_departing_body_drops_its_own_pick_offer_and_grant_wait() -> void:
	LinkSupport.connect_oracle_link()
	var guest_id := _guest.actor_id
	_guest.owner_peer_id = 7
	_present_after(1)
	AttributePoints.award(_arena.run_state.attribute_points, guest_id)
	OracleLink.poll(TICK)
	var level_up := _arena.run_level_up
	var live_id := TestSupport.live_offer_id(level_up, guest_id)
	assert_str(live_id).is_not_empty()
	var late_id := "offer:%s:late" % guest_id
	OracleLink._offer_actors[late_id] = guest_id
	level_up._offer_state[guest_id]["late_offer"] = {"offer_id": late_id, "candidates": []}
	level_up._presented_menu[guest_id] = {"choices": [], "mode": 0, "offer_id": ""}
	level_up._awaiting_oracle_grant[guest_id] = {"skill_id": "skill:g", "requested_at_ms": 0}

	_arena.despawn_player(7)

	assert_bool(_arena.run_state.level_ups_pending.has(guest_id)).is_false()
	assert_bool(_arena.run_state.attribute_points.has(guest_id)).is_false()
	assert_bool(level_up._presented_menu.has(guest_id)).is_false()
	assert_bool(level_up._offer_state.has(guest_id)).is_false()
	assert_bool(level_up._awaiting_oracle_grant.has(guest_id)).is_false()
	assert_bool(OracleLink._offer_actors.has(live_id)).is_false()
	assert_bool(OracleLink._offer_actors.has(late_id)).is_false()
	assert_int(_pending(_host)).is_equal(1)
	assert_bool(_host._level_up_screen().is_open()).is_true()


func test_a_rejoining_body_is_not_frozen_by_the_departed_bodys_pick() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight(false)
	assert_bool(fight.is_empty()).override_failure_message("loopback never connected").is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server := net.server_arena
	var turns := server.turn_controller
	var protocol := turns._remote_player_protocol
	var server_remote: PlayerActor = fight["server_remote"]
	var actor_id := server_remote.actor_id
	var peer_id := server_remote.owner_peer_id
	TestSupport.owe_level_up(server, server_remote)
	assert_bool(protocol._audit_context(server_remote)[RemoteStepAudit.CTX_FROZEN]).is_true()

	# The spawn is at the origin, beside the fixture's hostile (40 px away), so a
	# rejoined body there is in the host's live fight and its jump is judged as a
	# step and reverted (over_leash). Move the host and its hostile clear of the
	# spawn, together in the same frame, so the host's fight stays live and the
	# rejoined body is out of combat at both the spawn and the stale anchor. The
	# 4000 px jump then takes _judge_walk's warp rebase in every ordering.
	var server_host: PlayerActor = fight["server_host"]
	server_host.global_position = HOSTS_FIGHT_AT
	server.actor_for_id("enemy:at-0").global_position = HOSTS_FIGHT_AT + Vector2(40.0, 0.0)

	var rejoined := await net.rejoin_player(peer_id) as PlayerActor
	assert_bool(rejoined != null).is_true()
	if rejoined == null:
		net.teardown()
		return
	var spawn_at := rejoined.global_position
	# Force the audit's first sight before the jump. The wait compares against
	# spawn_at, so the departed body's stale anchor cannot satisfy it early.
	await net.pump_until(
		func() -> bool:
			return net.anchor_of(rejoined).distance_to(spawn_at) < TestSupport.POSITION_EPSILON
	)
	assert_vector(net.anchor_of(rejoined)).is_equal_approx(spawn_at, NetLoopback.NEAR)
	var away := Vector2(4000.0, 0.0)
	net.client_arena.actor_for_peer(peer_id).position = away
	# The audit accepts the jump as a warp: the anchor moves to the new position.
	await net.pump_until(
		func() -> bool:
			return net.anchor_of(rejoined).distance_to(away) < TestSupport.POSITION_EPSILON
	)
	assert_vector(net.anchor_of(rejoined)).is_equal_approx(away, NetLoopback.NEAR)
	await TestSupport.advance_one_physics_frame(server)

	assert_str(rejoined.actor_id).is_equal(actor_id)
	assert_int(server.run_level_up.pending_for(actor_id)).is_equal(0)
	assert_bool(protocol._audit_context(rejoined)[RemoteStepAudit.CTX_FROZEN]).is_false()
	assert_bool(turns.can_player_act(rejoined)).is_true()
	net.teardown()


## Pin for the race in the rejoin case above: a rejoined body that spawns inside
## a live hostile's reach is out of combat at its anchor only once the host's
## fight moves away, so a jump from the spawn with a hostile beside it is judged
## as a step and reverted (over_leash), never rebased as a warp. The anchor
## must not move on the refusal, so this does not depend on packet timing.
func test_a_jump_from_a_spawn_inside_a_hostiles_reach_is_reverted_not_warped() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight(false)
	assert_bool(fight.is_empty()).override_failure_message("loopback never connected").is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server := net.server_arena
	var protocol := server.turn_controller._remote_player_protocol
	var server_remote: PlayerActor = fight["server_remote"]
	var peer_id := server_remote.owner_peer_id
	TestSupport.owe_level_up(server, server_remote)
	var rejoined := await net.rejoin_player(peer_id) as PlayerActor
	assert_bool(rejoined != null).is_true()
	if rejoined == null:
		net.teardown()
		return
	var spawn_at := rejoined.global_position
	# Force the audit's first sight of the body before the jump. The wait compares
	# against spawn_at, so a stale anchor left by the departed body cannot satisfy it.
	await net.pump_until(
		func() -> bool:
			return net.anchor_of(rejoined).distance_to(spawn_at) < TestSupport.POSITION_EPSILON
	)
	assert_vector(net.anchor_of(rejoined)).is_equal_approx(spawn_at, NetLoopback.NEAR)
	var client_body := net.client_arena.actor_for_peer(peer_id)
	client_body.position = Vector2(4000.0, 0.0)
	# The client's copy snaps back to the spawn once _correct_remote_position lands.
	await net.pump_until(
		func() -> bool:
			return client_body.global_position.distance_to(spawn_at) < TestSupport.POSITION_EPSILON
	)
	assert_vector(client_body.global_position).is_equal_approx(spawn_at, NetLoopback.NEAR)
	await TestSupport.advance_one_physics_frame(server)
	assert_vector(net.anchor_of(rejoined)).is_equal_approx(spawn_at, NetLoopback.NEAR)
	assert_bool(protocol._audit_context(rejoined)[RemoteStepAudit.CTX_FROZEN]).is_false()
	net.teardown()


## R4 and playtest failure 3: a joiner is owed nothing for a crossing it was not
## there for, and is frozen by nobody else's pick.
func test_a_late_joiner_is_neither_frozen_nor_given_a_retroactive_pick() -> void:
	_arena.run_state.add_experience(300)
	TestSupport.owe_level_up(_arena, _host)
	var late := TestSupport.add_player_to_arena(self, _arena, "player:late")
	var turns := _arena.turn_controller

	_arena.run_level_up._present_level_up_screens()

	assert_int(_pending(late)).is_equal(0)
	assert_bool(late._level_up_screen().is_open()).is_false()
	assert_bool(turns.is_player_turn(late)).is_true()
	assert_bool(turns.can_player_act(late)).is_true()
	assert_bool(turns.can_player_act(_host)).is_false()
	assert_int(_arena.run_state.level).is_equal(3)
	assert_bool(_arena.run_state.attribute_points.has(late.actor_id)).is_false()
	for body: PlayerActor in [_host, _guest]:
		assert_dict(_arena.run_state.attribute_points[body.actor_id]).is_equal(
			{"ordinal": 2, "unspent": 6}
		)


func test_pending_counts_ride_the_snapshot_per_body() -> void:
	TestSupport.owe_level_up(_arena, _host, 2)
	TestSupport.owe_level_up(_arena, _guest, 1)
	var snapshot := _arena.run_state.snapshot()
	_arena.run_state.level_ups_pending[_host.actor_id] = 9
	(
		assert_int(int((snapshot["level_ups_pending"] as Dictionary)[_host.actor_id]))
		. override_failure_message("the snapshot shares the live dictionary")
		. is_equal(2)
	)

	_arena.run_state.level_ups_pending = {}
	_arena.run_state.apply_snapshot(snapshot)

	assert_int(_pending(_host)).is_equal(2)
	assert_int(_pending(_guest)).is_equal(1)


func test_a_snapshot_without_the_key_leaves_the_counts_alone() -> void:
	TestSupport.owe_level_up(_arena, _host)
	var snapshot := _arena.run_state.snapshot()
	snapshot.erase("level_ups_pending")
	snapshot["pending_level_ups"] = 3

	_arena.run_state.apply_snapshot(snapshot)

	assert_int(_pending(_host)).is_equal(1)
	assert_int(_pending(_guest)).is_equal(0)


func test_start_run_clears_every_bodys_pick() -> void:
	_present_after(1)
	var level_up := _arena.run_level_up
	LevelUpPickHolds._poll_pick_holds(level_up)
	level_up._presented_menu[_guest.actor_id] = {"choices": [], "mode": 0, "offer_id": ""}

	_arena.run_state.start_run(999)

	assert_bool(_arena.run_state.level_ups_pending.is_empty()).is_true()
	LevelUpPickHolds._poll_pick_holds(level_up)
	assert_bool(level_up._presented_menu.is_empty()).is_true()


func test_build_summary_and_status_line_report_this_bodys_own_count() -> void:
	var idle := TestSupport.add_player_to_arena(self, _arena, "player:idle")
	TestSupport.owe_level_up(_arena, _host, 2)
	TestSupport.owe_level_up(_arena, _guest, 1)
	_arena.run_level_up._present_level_up_screens()

	var run_state := _arena.run_state
	assert_str("\n".join(run_state.build_summary(_host))).contains("Choose 2 skill offer(s)")
	assert_str("\n".join(run_state.build_summary(_guest))).contains("Choose 1 skill offer(s)")
	assert_str("\n".join(run_state.build_summary(idle))).not_contains("skill offer")
	assert_str(_host._level_up_screen()._status_text()).contains("2 waiting")


func test_another_bodys_pick_does_not_close_this_bodys_battle_menu_gate() -> void:
	var turns := _arena.turn_controller
	turns.enabled = true
	_guest.global_position = Vector2.ZERO
	_host.global_position = Vector2(5000.0, 0.0)
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:menu", Vector2(40.0, 0.0))
	)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns.begin_battle(_guest)
	var menu := auto_free(BattleActionMenu.new()) as BattleActionMenu
	menu.arena = _arena
	menu.player = _guest
	add_child(menu)
	TestSupport.owe_level_up(_arena, _host)

	menu._process(0.0)

	assert_bool(menu.is_open()).is_true()
	assert_bool(_guest._can_request_battle_action("dodge")).is_true()
	assert_bool(_host._can_request_battle_action("dodge")).is_false()


## A grant that lands after its own timeout is reconciled against the granted
## body's count only, floored at zero, never against another body's pick.
func test_a_late_grant_never_spends_another_bodys_pick() -> void:
	LinkSupport.connect_oracle_link()
	_present_after(1)
	OracleLink.poll(TICK)
	var candidate := TestSupport.make_skill({"id": "skill:late"})
	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id),
				"candidates": [candidate],
			}
		)
	)
	var host_screen := _host._level_up_screen()
	assert_bool(host_screen.choose("skill:late")).is_true()
	TestSupport.back_date_grant(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(host_screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()
	assert_int(_pending(_host)).is_equal(0)

	assert_bool(SkillLedger.apply_grant(_host.actor_id, candidate)).is_true()

	assert_int(_pending(_host)).is_equal(0)
	(
		assert_int(_pending(_guest))
		. override_failure_message("the host's late grant spent the guest's pick")
		. is_equal(1)
	)


## `picks` more owed to every body, then the menus. A level-up awards points, not
## picks, so a skill offer is owed through `TestSupport.owe_level_up`.
func _present_after(picks: int) -> void:
	for child in _arena.actors.get_children():
		if child is PlayerActor:
			var player := child as PlayerActor
			TestSupport.owe_level_up(_arena, player, _pending(player) + picks)
	_arena.run_level_up._present_level_up_screens()


func _pending(player: PlayerActor) -> int:
	return _arena.run_level_up.pending_for(player.actor_id)
