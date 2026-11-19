extends GdUnitTestSuite
# RFC 0016 B3 over the real ENet loopback (D-HOLD, D-AUTH, R1): a client's held press rides in
# `aim` and the authority honours it, so the server Event reports `skills_fired == []`. A
# malformed hold resolves as an unheld press. The fire preview is hidden on a remote guest's
# replica (`FirePreview.available`, R1): the authority's event window is not replicated there,
# so a guest cannot predict its own fires. The replicated preview is #1121. This loopback
# shares the `EventSink` autoload across peers, so it cannot prove a guest's preview is right;
# it proves only the availability gate.

const DODGE_EFFECT_VALUE := 1.0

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


## Connects, spawns the peer's player on the server and waits for its mirror on the client.
## Returns [server_actor, client_actor].
func _join() -> Array:
	var joined: Array = await _net.join_player_pair()
	(
		assert_object(joined[1])
		. override_failure_message("NetLoopback failed to connect peers")
		. is_not_null()
	)
	return joined


## Grants the server body a dodge skill that fires on its primed dodge burst. The Event window
## is kept: the burst is the trigger history, and clearing it would leave nothing to fire on.
func _arm_dodge_skill(server_actor: Actor) -> void:
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				server_actor, [EffectSupport.range_effect(DODGE_EFFECT_VALUE)]
			)
		)
		. is_true()
	)


func test_a_client_held_press_fires_nothing_on_the_server() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	_arm_dodge_skill(server_actor)

	var before := EventSink.events().size()
	client_actor.verb_controller.request_verb.rpc_id(1, "dodge", {"hold": true}, 0)

	await _net.pump_until(func() -> bool: return EventSink.events().size() > before)
	var event: Dictionary = EventSink.events()[-1]
	assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal([])
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_client_malformed_hold_resolves_as_an_unheld_press() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	_arm_dodge_skill(server_actor)

	var before := EventSink.events().size()
	client_actor.verb_controller.request_verb.rpc_id(1, "dodge", {"hold": "yes"}, 0)

	await _net.pump_until(func() -> bool: return EventSink.events().size() > before)
	var event: Dictionary = EventSink.events()[-1]
	assert_int((event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD] as Array).size()).is_equal(1)


func test_the_preview_is_hidden_on_a_remote_guest_and_shown_on_the_server() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]

	assert_bool(FirePreview.available(client_actor)).is_false()
	assert_bool(FirePreview.available(server_actor)).is_true()


## #1172 (D-SELF): the reason reads only the local player's own body. The listen-server host
## holds every body, so `not is_replica` alone would let it read a guest's held skills.
func test_the_reason_is_read_only_for_the_hosts_own_body() -> void:
	var joined := await _join()
	var server_actor: Actor = joined[0]
	var client_actor: Actor = joined[1]
	(
		assert_bool(
			EffectSupport.grant_costed(
				server_actor, "skill:guest", [EffectSupport.range_effect(1.0)]
			)
		)
		. is_true()
	)
	var host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	(
		assert_bool(
			EffectSupport.grant_costed(host, "skill:host", [EffectSupport.range_effect(1.0)])
		)
		. is_true()
	)
	var boss: Actor = auto_free(Actor.new())
	boss.actor_id = FloorSpawner.BOSS_ACTOR_ID

	assert_array(FirePreview.why(client_actor)).is_empty()
	assert_bool(FirePreview.available(server_actor)).is_true()
	assert_array(FirePreview.why(server_actor)).is_empty()
	assert_array(FirePreview.why(boss)).is_empty()
	var rows := FirePreview.why(host)
	assert_int(rows.size()).is_equal(1)
	assert_str(rows[0]["id"]).is_equal("skill:host")
	assert_str(rows[0]["reason"]).is_equal(FirePreview.NOT_YET)


func test_a_guest_hold_toggle_still_flips_the_selector() -> void:
	var joined := await _join()
	var client_actor: Actor = joined[1]
	var selector := InfusionSelector.new()

	assert_str(TouchHold.press(selector, client_actor as PlayerActor, true)).is_equal("HOLD: ON")
	assert_bool(selector.is_holding()).is_true()
