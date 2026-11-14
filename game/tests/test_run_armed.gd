extends GdUnitTestSuite

## The armed list's request (RFC 0016 B2, proposal D-ARMED and D-ARMCAP): the
## owner sends the whole ordered list, and the authority decides it against the
## cap, the held skills, the fight and the body's state. The authority applies,
## refuses with a reason, and replies with the run snapshot. A request equal to
## the stored list is accepted and changes nothing: no log line, no sync (so a
## peer cannot drive full-snapshot broadcasts at will). The remote cases use the
## NetLoopback pair; `_open_net` and `_rpc_barrier` mirror `test_run_account.gd`'s.

const ACTOR := "player:armer"
const SEED := 20261114
const SKILL_A := "skill:a"
const SKILL_B := "skill:b"
const SKILL_C := "skill:c"
const FAR := Vector2(9000.0, 0.0)

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null


func before_test() -> void:
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)


func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	await get_tree().process_frame
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Holds a hand of two (cap 2 at level 1) with `skill:c` held unarmed.
func _seeded_hand() -> void:
	_arena.run_state._seed_armed_for(_player)
	for skill_id: String in [SKILL_A, SKILL_B, SKILL_C]:
		LedgerSupport.grant_skill(self, ACTOR, skill_id, 0.0)


func _hand() -> Array:
	return ArmedHand.ids_for(_arena.run_state.armed_hands, ACTOR)


func test_the_authority_applies_a_valid_reordered_subset() -> void:
	_seeded_hand()
	var reason := _arena.run_armed.apply(_player, [SKILL_B, SKILL_A])
	assert_str(reason).is_empty()
	assert_array(_hand()).is_equal([SKILL_B, SKILL_A])
	(
		assert_array(
			ArmedHand.fireable(_player, SkillLedger.skills_for(ACTOR)).map(
				func(skill: Dictionary) -> String: return str(skill["id"])
			)
		)
		. is_equal([SKILL_B, SKILL_A])
	)


func test_a_request_over_the_cap_is_refused_and_changes_nothing() -> void:
	_seeded_hand()
	var before := _hand()
	var reason := _arena.run_armed.apply(_player, [SKILL_A, SKILL_B, SKILL_C])
	assert_str(reason).is_equal(ArmedHand.REFUSE_OVER_CAP)
	assert_array(_hand()).is_equal(before)


func test_an_id_the_body_does_not_hold_is_refused() -> void:
	_seeded_hand()
	var before := _hand()
	assert_str(_arena.run_armed.apply(_player, [SKILL_A, "skill:missing"])).is_equal(
		ArmedHand.REFUSE_NOT_HELD
	)
	assert_array(_hand()).is_equal(before)


func test_a_non_string_element_is_refused_as_not_held() -> void:
	_seeded_hand()
	assert_str(_arena.run_armed.apply(_player, [SKILL_A, 7])).is_equal(ArmedHand.REFUSE_NOT_HELD)


func test_a_duplicate_id_is_refused() -> void:
	_seeded_hand()
	assert_str(_arena.run_armed.apply(_player, [SKILL_A, SKILL_A])).is_equal(
		ArmedHand.REFUSE_DUPLICATE
	)


func test_a_body_with_no_hand_is_refused() -> void:
	# No seed: the body holds skills but has no hand.
	LedgerSupport.grant_skill(self, ACTOR, SKILL_A, 0.0)
	assert_str(_arena.run_armed.apply(_player, [SKILL_A])).is_equal(ArmedHand.REFUSE_NO_HAND)


func test_an_arm_during_a_fight_is_refused_and_allowed_once_the_fight_ends() -> void:
	_seeded_hand()
	_arena.turn_controller.enabled = true
	var fight := TestSupport.make_combat_arena(_arena, _player)
	var enemy := auto_free(fight["enemy"]) as EnemySquare
	var before := _hand()
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_equal(RunArmed.REASON_IN_FIGHT)
	assert_array(_hand()).is_equal(before)
	enemy.global_position = FAR
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_empty()
	assert_array(_hand()).is_equal([SKILL_B])


func test_a_dead_downed_or_game_over_body_is_refused_as_unavailable() -> void:
	_seeded_hand()
	_player.is_dead = true
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_equal(RunArmed.REASON_UNAVAILABLE)
	_player.is_dead = false
	_player.is_downed = true
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_equal(RunArmed.REASON_UNAVAILABLE)
	_player.is_downed = false
	_player.is_game_over = true
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_equal(RunArmed.REASON_UNAVAILABLE)


func test_an_inactive_run_is_refused_as_unavailable() -> void:
	_seeded_hand()
	_arena.run_state.active = false
	assert_str(_arena.run_armed.apply(_player, [SKILL_B])).is_equal(RunArmed.REASON_UNAVAILABLE)


func test_the_cap_follows_the_run_level() -> void:
	_seeded_hand()
	_arena.run_state.level = 6
	assert_str(_arena.run_armed.apply(_player, [SKILL_A, SKILL_B, SKILL_C])).is_empty()
	assert_array(_hand()).is_equal([SKILL_A, SKILL_B, SKILL_C])


func test_a_request_equal_to_the_stored_list_is_accepted_without_a_sync() -> void:
	_seeded_hand()
	var syncs := [0]
	_arena.run_armed._sync = func() -> void: syncs[0] += 1
	assert_str(_arena.run_armed.apply(_player, [SKILL_A, SKILL_B])).is_empty()
	assert_int(syncs[0]).is_equal(0)


func test_an_accepted_change_syncs_once_and_a_refusal_does_not() -> void:
	_seeded_hand()
	var syncs := [0]
	_arena.run_armed._sync = func() -> void: syncs[0] += 1
	_arena.run_armed.apply(_player, [SKILL_B])
	assert_int(syncs[0]).is_equal(1)
	_arena.run_armed.apply(_player, [SKILL_A, SKILL_A])
	assert_int(syncs[0]).is_equal(1)


func test_the_change_log_line_names_the_order_and_the_cap() -> void:
	assert_str(RunArmed.change_log_line("p1", ["skill:a", "skill:b"], 2)).is_equal(
		"armed: p1 set skill:a,skill:b (cap 2)"
	)
	assert_str(RunArmed.change_log_line("p1", [], 2)).is_equal("armed: p1 set none (cap 2)")


func test_a_local_rpc_call_on_the_authority_with_no_sender_is_ignored() -> void:
	_seeded_hand()
	var before := _hand()
	_arena.run_armed._request_armed_hand(ACTOR, [])
	assert_array(_hand()).is_equal(before)


func test_a_non_authority_rpc_node_does_not_apply_or_send() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_state._seed_armed_for(_guest)
	LedgerSupport.grant_skill(self, _client_body.actor_id, SKILL_A, 0.0)
	await _net.pump_until(
		func() -> bool:
			return (
				ArmedHand
				. ids_for(_net.client_arena.run_state.armed_hands, _client_body.actor_id)
				. has(SKILL_A)
			)
	)
	_net.client_arena.run_armed._request_armed_hand(_client_body.actor_id, [])
	await _net.sentinel(self, {"server_remote": _guest, "client_remote": _client_body})
	(
		assert_array(ArmedHand.ids_for(_net.server_arena.run_state.armed_hands, _guest.actor_id))
		. is_equal([SKILL_A])
	)


func test_each_refusal_reason_reads_as_its_plain_line() -> void:
	assert_str(RunArmed.refusal_text(RunArmed.REASON_IN_FIGHT, 2)).is_equal(
		RunArmed.REFUSAL_IN_FIGHT_TEXT
	)
	assert_str(RunArmed.refusal_text(ArmedHand.REFUSE_OVER_CAP, 2)).is_equal(
		"You can arm at most 2."
	)
	assert_str(RunArmed.refusal_text("unknown_code", 2)).is_equal(RunArmed.REFUSAL_UNAVAILABLE_TEXT)


## The remote cases: one server, one joined client whose body the client drives.
func test_a_remote_request_is_applied_and_replicated_to_the_client() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_state._seed_armed_for(_guest)
	for skill_id: String in [SKILL_A, SKILL_B]:
		LedgerSupport.grant_skill(self, _client_body.actor_id, skill_id, 0.0)
	await _net.pump_until(func() -> bool: return _net.client_arena.run_state.armed_hands.size() > 0)
	_net.client_arena.run_armed._request_armed_hand.rpc_id(
		1, _client_body.actor_id, [SKILL_B, SKILL_A]
	)
	await _net.pump_until(
		func() -> bool:
			return (
				ArmedHand.ids_for(_net.client_arena.run_state.armed_hands, _client_body.actor_id)
				== [SKILL_B, SKILL_A]
			)
	)
	(
		assert_array(ArmedHand.ids_for(_net.server_arena.run_state.armed_hands, _guest.actor_id))
		. is_equal([SKILL_B, SKILL_A])
	)


func test_a_remote_refusal_replies_with_the_authoritys_list() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_state._seed_armed_for(_guest)
	for skill_id: String in [SKILL_A, SKILL_B, SKILL_C]:
		LedgerSupport.grant_skill(self, _client_body.actor_id, skill_id, 0.0)
	var authority := ArmedHand.ids_for(_net.server_arena.run_state.armed_hands, _guest.actor_id)
	_net.client_arena.run_armed._request_armed_hand.rpc_id(
		1, _client_body.actor_id, [SKILL_A, SKILL_B, SKILL_C]
	)
	await _rpc_barrier()
	(
		assert_array(
			ArmedHand.ids_for(_net.client_arena.run_state.armed_hands, _client_body.actor_id)
		)
		. is_equal(authority)
	)


## Opens a server and one joined client; the authority's run begins and the
## client's floor is marked loaded. False (after failing) if the pair never came up.
func _open_net() -> bool:
	_net = NetLoopback.new(get_tree())
	_client_body = await _net.spawn_client_owned_player() as PlayerActor
	assert_object(_client_body).override_failure_message("the client never spawned").is_not_null()
	if _client_body == null:
		return false
	_guest = _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(_guest).is_not_null()
	_net.client_arena._floor_loaded = true
	_net.server_arena.run_state.start_run(SEED)
	return _guest != null


## Waits until everything the authority sent before this call has landed on the
## client: reliable RPCs share one ordered channel.
func _rpc_barrier() -> void:
	var marker := _net.server_arena.run_state.experience + 37
	_net.server_arena.run_state.experience = marker
	_net.server_arena._sync_run_state_to(_guest)
	await _net.pump_until(func() -> bool: return _net.client_arena.run_state.experience >= marker)
	assert_int(_net.client_arena.run_state.experience).is_greater_equal(marker)
