extends GdUnitTestSuite

# The attribute store (RFC 0012 B2, D-ATTR) is written only on the authority and
# reaches the owning client through the player's server-owned synchronizer
# (D-AUTH). A client never applies a frame itself, and a client that re-applies
# a level-up from its run snapshot must not add the delta a second time on top
# of the replicated value (R5). The same holds for the replicated `hp_max` and
# `max_mana` (and the `hp` and mana `current` written beside them): the survival
# level-up and the scar cut are applied on the authority only (#723). Kept apart
# from `test_networking_authority.gd`, which is at gdlint's file-length ceiling;
# the loopback is the same `NetLoopback`.
#
# `_client_actor_when` is a private copy of `test_networking_enemy_maxima.gd`'s,
# kept here deliberately; its promotion into `link_support.gd` is owed to #721.

const EPSILON := 0.0001
## The frame's wis, kept off `ActorAttributes.NEUTRAL` so a client that never
## received the store cannot pass by reading the default.
const FRAME_WIS := 28.25
## `run_state.gd`'s `"social"` arm: one Silver Tongue level raises wis by this.
const SILVER_TONGUE_WIS := 4.0
## `run_state.gd`'s `"survival"` arm, one Second Wind level: the maxima it adds.
const SECOND_WIND_UPGRADE_ID := "second_wind"
const SECOND_WIND_HP_MAX := 20.0
const SECOND_WIND_MAX_MANA := 15.0
## A wounded, partly spent server body, so a client write of `hp_max` (heal) or of
## `max_mana` (refill) lands on a value the server's own never equals.
const WOUNDED_HP := 50.0
const SPENT_MANA := 40.0

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_refresh_carrying_attributes_reaches_every_peer() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var attrs := _attrs(FRAME_WIS)

	_net.server_arena._on_attributes_received(server_actor.actor_id, attrs)

	var client_actor := await _client_actor_when(
		server_actor.actor_id,
		func(actor: Actor) -> bool: return is_equal_approx((actor as PlayerActor).wis, FRAME_WIS)
	)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	assert_dict(client_actor.attributes).is_equal(attrs)
	assert_float((client_actor as PlayerActor).wis).is_equal_approx(FRAME_WIS, EPSILON)


## D-AUTH: the handler opens with the authority guard, so a frame a client's own
## link somehow relayed never lands there.
func test_a_client_never_applies_a_frame_itself() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var client_actor: PlayerActor = bodies["client"]

	_net.client_arena._on_attributes_received(client_actor.actor_id, _attrs(FRAME_WIS))

	assert_dict(client_actor.attributes).is_empty()
	assert_float(client_actor.wis).is_equal(ActorAttributes.NEUTRAL)


## The level-up write reassigns the store, so the synchronizer carries it.
func test_a_server_level_up_replicates_to_the_owning_client() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	await _frame_on_both(server_actor, client_actor)

	_net.server_arena.run_state.upgrade_levels[RunState.SILVER_TONGUE_UPGRADE_ID] = 1
	_net.server_arena.run_state.apply_to_player(server_actor)

	var expected := FRAME_WIS + SILVER_TONGUE_WIS
	assert_float(server_actor.wis).is_equal_approx(expected, EPSILON)
	await _net.pump_until(func() -> bool: return is_equal_approx(client_actor.wis, expected))
	assert_float(client_actor.wis).is_equal_approx(expected, EPSILON)


## R5, the worst order: replication has already carried the server's bump when
## the client re-applies the same level from its snapshot (`_apply_run_snapshot`
## ends with `apply_to_player`, and a client's `run_upgrade_levels` meta starts
## empty). The first assertion comes before any pump: an unguarded client-local
## value would self-heal on the next sync, so only it tells the two apart.
func test_a_client_apply_to_player_ends_at_the_servers_value_with_no_local_delta() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	var expected := await _server_level_up_landed(server_actor, client_actor)
	_forget_applied_levels(client_actor)
	var power_before := _social_power(client_actor)

	_net.client_arena.run_state.upgrade_levels[RunState.SILVER_TONGUE_UPGRADE_ID] = 1
	_net.client_arena.run_state.apply_to_player(client_actor)

	(
		assert_float(_social_power(client_actor))
		. override_failure_message("the client never ran the level's social arm")
		. is_greater(power_before)
	)
	(
		assert_float(client_actor.wis)
		. override_failure_message("the client added the level-up delta to its replicated store")
		. is_equal_approx(expected, EPSILON)
	)
	assert_float(float(client_actor.attributes[ActorAttributes.WIS])).is_equal_approx(
		expected, EPSILON
	)
	assert_dict(client_actor.attributes).is_equal(server_actor.attributes)
	await _net.advance_frames(self, 4)
	assert_float(client_actor.wis).is_equal_approx(expected, EPSILON)
	assert_dict(client_actor.attributes).is_equal(server_actor.attributes)


## R5 through the server's own run-snapshot sync: the snapshot RPC reaches the
## client's `_apply_run_snapshot`, which re-applies the level there. Checked on
## the first frame the snapshot has landed (its `run_upgrade_levels` meta), so
## an unguarded delta is read before a later sync could heal it.
func test_a_run_snapshot_sync_leaves_the_client_at_the_servers_value() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	var expected := await _server_level_up_landed(server_actor, client_actor)
	_forget_applied_levels(client_actor)
	var power_before := _social_power(client_actor)
	var seen := [-1.0]

	_net.server_arena._sync_run_state_to(server_actor)

	await _net.pump_until(
		func() -> bool:
			var levels: Dictionary = client_actor.get_meta("run_upgrade_levels", {})
			if int(levels.get(RunState.SILVER_TONGUE_UPGRADE_ID, 0)) != 1:
				return false
			seen[0] = client_actor.wis
			return true
	)
	(
		assert_float(_social_power(client_actor))
		. override_failure_message("the snapshot never ran the level's social arm on the client")
		. is_greater(power_before)
	)
	(
		assert_float(float(seen[0]))
		. override_failure_message("the snapshot re-applied the level-up on the client")
		. is_equal_approx(expected, EPSILON)
	)
	assert_float(client_actor.wis).is_equal_approx(expected, EPSILON)


## The survival arm's non-suppression pin: on the authority the level raises both
## maxima and heals, and the four replicated values reach the owning client.
func test_a_server_survival_level_up_raises_the_maxima_and_replicates() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	var hp_max_before := server_actor.hp_max
	var max_mana_before := server_actor.mana_component.mana_params.max_mana

	await _server_survival_landed(server_actor, client_actor)

	assert_float(server_actor.hp_max).is_equal_approx(hp_max_before + SECOND_WIND_HP_MAX, EPSILON)
	assert_float(server_actor.mana_component.mana_params.max_mana).is_equal_approx(
		max_mana_before + SECOND_WIND_MAX_MANA, EPSILON
	)
	assert_float(server_actor.hp).is_equal_approx(WOUNDED_HP + SECOND_WIND_HP_MAX, EPSILON)
	assert_float(client_actor.hp_max).is_equal_approx(server_actor.hp_max, EPSILON)
	assert_float(client_actor.hp).is_equal_approx(server_actor.hp, EPSILON)
	assert_float(client_actor.mana_component.mana_params.max_mana).is_equal_approx(
		server_actor.mana_component.mana_params.max_mana, EPSILON
	)
	assert_float(client_actor.mana_component.current).is_equal_approx(SPENT_MANA, EPSILON)


## The `hp_max` twin of the R5 case above. The client re-applies the survival
## level from its snapshot after replication has carried the server's raise; the
## first assertions come before any pump, since the next sync would heal a
## client-local value and hide it.
func test_a_client_apply_to_player_leaves_hp_max_at_the_servers_value() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	await _server_survival_landed(server_actor, client_actor)
	_forget_applied_levels(client_actor)
	(
		assert_str(
			String(
				_net.client_arena.run_state._upgrade_definition(SECOND_WIND_UPGRADE_ID)["category"]
			)
		)
		. is_equal("survival")
	)

	_net.client_arena.run_state.upgrade_levels[SECOND_WIND_UPGRADE_ID] = 1
	_net.client_arena.run_state.apply_to_player(client_actor)

	(
		assert_float(client_actor.hp_max)
		. override_failure_message("the client added the survival delta to its replicated hp_max")
		. is_equal_approx(server_actor.hp_max, EPSILON)
	)
	(
		assert_float(client_actor.hp)
		. override_failure_message("the client healed its replicated hp a second time")
		. is_equal_approx(server_actor.hp, EPSILON)
	)
	await _net.advance_frames(self, 4)
	assert_float(client_actor.hp_max).is_equal_approx(server_actor.hp_max, EPSILON)
	assert_float(client_actor.hp).is_equal_approx(server_actor.hp, EPSILON)


## The `max_mana` half of the same arm, and the pool `current` it refills.
func test_a_client_apply_to_player_leaves_max_mana_at_the_servers_value() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	await _server_survival_landed(server_actor, client_actor)
	_forget_applied_levels(client_actor)
	var server_mana := server_actor.mana_component

	_net.client_arena.run_state.upgrade_levels[SECOND_WIND_UPGRADE_ID] = 1
	_net.client_arena.run_state.apply_to_player(client_actor)

	(
		assert_float(client_actor.mana_component.mana_params.max_mana)
		. override_failure_message("the client added the survival delta to its replicated max_mana")
		. is_equal_approx(server_mana.mana_params.max_mana, EPSILON)
	)
	(
		assert_float(client_actor.mana_component.current)
		. override_failure_message("the client refilled the pool the server had spent")
		. is_equal_approx(server_mana.current, EPSILON)
	)
	await _net.advance_frames(self, 4)
	assert_float(client_actor.mana_component.mana_params.max_mana).is_equal_approx(
		server_mana.mana_params.max_mana, EPSILON
	)
	assert_float(client_actor.mana_component.current).is_equal_approx(SPENT_MANA, EPSILON)


## The scar cut writes the same replicated `hp_max`: a client that re-applies a
## scar its snapshot carries must not cut a second time on top of the server's.
func test_a_client_scar_cut_is_not_applied_twice() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	var client_actor: PlayerActor = bodies["client"]
	var hp_max_before := server_actor.hp_max
	_net.server_arena.run_state.scars = 1
	_net.server_arena.run_state.apply_to_player(server_actor)
	assert_float(server_actor.hp_max).is_equal_approx(
		maxf(RunState.SCAR_FLOOR_HP, hp_max_before - RunState.SCAR_HP_CUT), EPSILON
	)
	await _net.pump_until(
		func() -> bool: return is_equal_approx(client_actor.hp_max, server_actor.hp_max)
	)
	assert_float(client_actor.hp_max).is_equal_approx(server_actor.hp_max, EPSILON)
	client_actor.set_meta("run_scars", 0)

	_net.client_arena.run_state.scars = 1
	_net.client_arena.run_state.apply_to_player(client_actor)

	(
		assert_float(client_actor.hp_max)
		. override_failure_message("the client cut its replicated hp_max a second time")
		. is_equal_approx(server_actor.hp_max, EPSILON)
	)
	assert_int(int(client_actor.get_meta("run_scars", 0))).is_equal(1)


## The client-owned body and the server's copy of it, or `{}` after failing the
## case when the loopback never connected.
func _spawn() -> Dictionary:
	var client_actor := await _net.spawn_client_owned_player() as PlayerActor
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback never spawned the client's body")
		. is_not_null()
	)
	if client_actor == null:
		return {}
	var server_actor := _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	assert_object(server_actor).is_not_null()
	if server_actor == null:
		return {}
	return {"server": server_actor, "client": client_actor}


## A frame applied on the server, and waited for on the client.
func _frame_on_both(server_actor: PlayerActor, client_actor: PlayerActor) -> void:
	_net.server_arena._on_attributes_received(server_actor.actor_id, _attrs(FRAME_WIS))
	await _net.pump_until(func() -> bool: return is_equal_approx(client_actor.wis, FRAME_WIS))
	assert_float(client_actor.wis).is_equal_approx(FRAME_WIS, EPSILON)


## The frame, then one Silver Tongue level on the server, replicated to the
## client. Returns the wis both copies should now hold.
func _server_level_up_landed(server_actor: PlayerActor, client_actor: PlayerActor) -> float:
	await _frame_on_both(server_actor, client_actor)
	_net.server_arena.run_state.upgrade_levels[RunState.SILVER_TONGUE_UPGRADE_ID] = 1
	_net.server_arena.run_state.apply_to_player(server_actor)
	var expected := FRAME_WIS + SILVER_TONGUE_WIS
	await _net.pump_until(func() -> bool: return is_equal_approx(client_actor.wis, expected))
	assert_float(client_actor.wis).is_equal_approx(expected, EPSILON)
	return expected


## One Second Wind level on the server, on a wounded body that has spent mana,
## replicated to the client. Wound and spend matter: with full pools the
## dependent `hp` and `current` writes land on the server's value by accident.
func _server_survival_landed(server_actor: PlayerActor, client_actor: PlayerActor) -> void:
	server_actor.hp = WOUNDED_HP
	_net.server_arena.run_state.upgrade_levels[SECOND_WIND_UPGRADE_ID] = 1
	_net.server_arena.run_state.apply_to_player(server_actor)
	server_actor.mana_component.current = SPENT_MANA
	await _net.pump_until(
		func() -> bool:
			return (
				is_equal_approx(client_actor.hp_max, server_actor.hp_max)
				and is_equal_approx(client_actor.hp, server_actor.hp)
				and is_equal_approx(
					client_actor.mana_component.mana_params.max_mana,
					server_actor.mana_component.mana_params.max_mana
				)
				and is_equal_approx(client_actor.mana_component.current, SPENT_MANA)
			)
	)


## The client has not yet applied any level, the state a body's run snapshot
## finds it in (`run_upgrade_levels` starts empty). Set explicitly because the
## spawn's own snapshot, sent on the client's request, can land after the
## server's level-up and apply it first, leaving nothing for the case to apply.
func _forget_applied_levels(client_actor: PlayerActor) -> void:
	client_actor.set_meta("run_upgrade_levels", {})


## Intimidate's power on `actor`: the unguarded sibling of the `wis` bump in the
## level's `"social"` arm, so its rise proves the arm ran on that process.
func _social_power(actor: PlayerActor) -> float:
	return actor.verb_controller.verb_params.get_spec("intimidate").power


## Six values with `wis` varied, each off neutral so none can pass by default.
func _attrs(wis: float) -> Dictionary:
	return {
		ActorAttributes.DEX: 41.5,
		ActorAttributes.STR: 33.0,
		ActorAttributes.WIS: wis,
		ActorAttributes.CHA: 52.0,
		ActorAttributes.CON: 19.75,
		ActorAttributes.LCK: 6.0,
	}


## Waits for `actor_id` to reach the client, then for `done` to hold of the
## client's copy. Returns that copy (null if it never arrived).
func _client_actor_when(actor_id: String, done: Callable) -> Actor:
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_id(actor_id) != null)
	await _net.pump_until(
		func() -> bool:
			var actor := _net.client_arena.actor_for_id(actor_id)
			return actor != null and done.call(actor)
	)
	return _net.client_arena.actor_for_id(actor_id)
