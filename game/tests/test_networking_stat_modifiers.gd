extends GdUnitTestSuite

# Timed `attr.*` and `resource.*` modifiers (RFC 0012 B6) are applied and expired
# only on the authority and reach every client through the player's
# server-owned synchronizer (D-AUTH): `Actor.stat_modifiers` is the list, and
# `hp_max`, `will_max` and `ManaComponent:mana_params:max_mana` already carry
# the maxima it moves. A client never applies, expires or clears one itself
# (`ActorAttributes.is_replica`). Entries are keyed on the body, never on a
# peer (D-SAME in ARCHITECTURE.md). Player-scoped: the hostile scene now
# replicates `stat_modifiers` too (RFC 0014 B4, proven in
# `test_networking_hostile_rider.gd`), while its maxima ride `hp_max` and
# `will_max`; it still has no `max_mana` entry, which D-AUTH makes harmless.
#
# `_spawn` is a private copy of `test_networking_attributes.gd`'s, kept here
# deliberately.

const EPSILON := 0.0001
## The keys a stored entry may carry: none of them is a peer.
const ENTRY_KEYS := ["skill", "effect", "target", "delta", "until_turn"]
const BASE := {"dex": 41.5, "str": 33.0, "wis": 28.25, "cha": 52.0, "con": 19.75, "lck": 6.0}
const POOL := 100.0

var _net: NetLoopback
## The host body a late-join case spawns before any client exists.
var _host: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_host = null
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_server_modifier_reaches_the_clients_copy_and_its_effective_attribute() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	server_actor.attributes = BASE.duplicate()

	StatModifiers.apply(server_actor, [_prepared(0, "attr.str", -3.0, 3)])

	var client_actor := await _client_matching(server_actor)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	assert_array(client_actor.stat_modifiers).is_equal(server_actor.stat_modifiers)
	assert_float(ActorAttributes.effective(client_actor, "str")).is_equal_approx(30.0, EPSILON)
	assert_float((client_actor as PlayerActor).wis).is_equal_approx(28.25, EPSILON)


func test_expiry_on_the_server_restores_the_clients_effective_attribute() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	server_actor.attributes = BASE.duplicate()
	StatModifiers.apply(server_actor, [_prepared(0, "attr.str", -3.0, 1)])
	var client_actor := await _client_matching(server_actor)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	assert_float(ActorAttributes.effective(client_actor, "str")).is_equal_approx(30.0, EPSILON)

	TimelineClock.new().advance(server_actor)

	assert_array(server_actor.stat_modifiers).is_empty()
	await _net.pump_until(func() -> bool: return client_actor.stat_modifiers.is_empty())
	assert_array(client_actor.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(client_actor, "str")).is_equal_approx(33.0, EPSILON)


func test_a_resource_modifier_reaches_the_client_through_the_existing_max_properties() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]

	(
		StatModifiers
		. apply(
			server_actor,
			[
				_prepared(0, "resource.hp.max", -10.0, 3),
				_prepared(1, "resource.will.max", 10.0, 3),
				_prepared(2, "resource.mana.max", -20.0, 3),
			]
		)
	)

	var client_actor := await _net.client_actor_when(
		server_actor.actor_id,
		func(actor: Actor) -> bool:
			return (
				actor.stat_modifiers == server_actor.stat_modifiers
				and is_equal_approx(actor.hp_max, 90.0)
				and is_equal_approx(actor.will_max, 110.0)
				and is_equal_approx(actor.mana_component.mana_params.max_mana, 80.0)
			)
	)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	assert_float(client_actor.hp_max).is_equal_approx(90.0, EPSILON)
	assert_float(client_actor.will_max).is_equal_approx(110.0, EPSILON)
	assert_float(client_actor.mana_component.mana_params.max_mana).is_equal_approx(80.0, EPSILON)
	assert_int(client_actor.stat_modifiers.size()).is_equal(3)


## D-JOIN: the host's modifier is live before any client exists, so it reaches
## the joiner in the spawn itself, not in a later delta.
func test_a_late_joiner_sees_live_modifiers() -> void:
	var build := func() -> void:
		_host = _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
		_host.attributes = BASE.duplicate()
		StatModifiers.apply(
			_host, [_prepared(0, "attr.dex", -4.0, 5), _prepared(1, "resource.hp.max", -10.0, 5)]
		)

	var peer_id := await _net.late_join(build)
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	assert_int(_host.stat_modifiers.size()).is_equal(2)

	var client_host := await _client_matching(_host)
	assert_object(client_host).is_not_null()
	if client_host == null:
		return
	assert_array(client_host.stat_modifiers).is_equal(_host.stat_modifiers)
	assert_float(ActorAttributes.effective(client_host, "dex")).is_equal_approx(37.5, EPSILON)
	assert_float(client_host.hp_max).is_equal_approx(90.0, EPSILON)


## D-AUTH: every write is guarded, so a client's own apply, expiry or clear is a
## no-op. Asserted before any pump, since the next sync would heal a client
## write and hide it.
func test_a_client_never_applies_or_expires_a_modifier() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	StatModifiers.apply(server_actor, [_prepared(0, "resource.hp.max", -10.0, 1)])
	var client_actor := await _client_matching(server_actor)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	assert_bool(ActorAttributes.is_replica(client_actor)).is_true()
	var held: Array = client_actor.stat_modifiers.duplicate(true)
	var hp_max := client_actor.hp_max

	StatModifiers.apply(client_actor, [_prepared(1, "attr.str", -3.0, 3)])
	client_actor.turns_taken += 10
	StatModifiers.expire_due(client_actor)
	TimelineClock.new().advance(client_actor)
	StatModifiers.clear(client_actor)

	assert_array(client_actor.stat_modifiers).is_equal(held)
	assert_float(client_actor.hp_max).is_equal_approx(hp_max, EPSILON)
	assert_float(client_actor.hp_max).is_equal_approx(90.0, EPSILON)


## RFC 0012 proposal D-SAME: the list is the body's, so a peer leaving and a
## peer arriving change nothing in it.
func test_modifier_entries_carry_no_peer_keyed_field() -> void:
	var bodies := await _spawn()
	if bodies.is_empty():
		return
	var server_actor: PlayerActor = bodies["server"]
	StatModifiers.apply(
		server_actor, [_prepared(0, "attr.cha", -2.0, 4), _prepared(1, "resource.will.max", 5.0, 4)]
	)
	var client_actor := await _client_matching(server_actor)
	assert_object(client_actor).is_not_null()
	if client_actor == null:
		return
	for entry: Dictionary in server_actor.stat_modifiers:
		for key: Variant in entry.keys():
			assert_bool(ENTRY_KEYS.has(key)).override_failure_message(str(key)).is_true()
	var held: Array = server_actor.stat_modifiers.duplicate(true)
	var port := _net.server_peer.host.get_local_port()
	var leaving := _net.client_api.get_unique_id()

	# The client's bodies ask their closed peer for its id every frame; this case
	# reads only the server's list, so they stop processing first.
	_net.client_arena.process_mode = Node.PROCESS_MODE_DISABLED
	_net.client_peer.close()
	await _net.pump_until(func() -> bool: return not _net.server_api.get_peers().has(leaving))
	assert_bool(_net.server_api.get_peers().has(leaving)).is_false()
	assert_array(server_actor.stat_modifiers).is_equal(held)
	_net.client_peer = ENetMultiplayerPeer.new()
	assert_int(_net.client_peer.create_client("127.0.0.1", port)).is_equal(OK)
	_net.client_api.multiplayer_peer = _net.client_peer
	await _net.pump_until(
		func() -> bool:
			return _net.client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	var arriving := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(arriving))

	assert_bool(_net.server_api.get_peers().has(arriving)).is_true()
	assert_array(server_actor.stat_modifiers).is_equal(held)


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


## The client's copy of `server_actor` once its list and its store match the
## server's, or null if they never did.
func _client_matching(server_actor: Actor) -> Actor:
	return await _net.client_actor_when(
		server_actor.actor_id,
		func(actor: Actor) -> bool:
			return (
				actor.stat_modifiers == server_actor.stat_modifiers
				and actor.attributes == server_actor.attributes
				and is_equal_approx(actor.hp_max, server_actor.hp_max)
			)
	)


## A full-scale prepared modifier, as `EffectInterpreter.effective_spec` hands
## `VerbController` one.
func _prepared(index: int, target: String, value: float, turns: int) -> Dictionary:
	var effect := {"target": target, "op": "add", "value": value, "when": null}
	effect["duration"] = {"turns": turns}
	return StatModifiers.prepare("skill:net", index, effect, 1.0, {}, {})
