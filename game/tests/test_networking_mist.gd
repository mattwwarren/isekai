extends GdUnitTestSuite

# RFC 0013 B3 (#801, D-OVERKILL, D-AUTH): the mist reaches a remote client as the
# authority's verdict, one replicated bool on `EnemySquare`, and never as the
# overkill number: the client's `killing_blow` stays null and the client never
# decides the mist itself. Kept apart from `test_networking_authority.gd`, which
# is near gdlint's file-length ceiling. The loopback is the same `NetLoopback`.

const EPSILON := 0.000001
const KILLER := "player:1"
const ABOVE_THE_THRESHOLD := 4.0
const BELOW_THE_THRESHOLD := 2.0
## Frames a negative case keeps pumping after the death reached the client, so
## a verdict that would have ridden a later packet has had the chance to.
const SETTLE_FRAMES := 10

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	DamageNumbers.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	DamageNumbers.clear()
	HitStop.reset()
	TestSupport.assert_input_flag_clear(self)


func test_a_remote_client_sees_the_mist_verdict_and_never_the_number() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var server_hostile := await _connected_full_hp_hostile()
	if server_hostile == null:
		return

	server_hostile.take_damage(server_hostile.hp_max * ABOVE_THE_THRESHOLD, KILLER)

	assert_bool(server_hostile.dissolves_to_mist).is_true()
	assert_float(server_hostile.killing_blow.overkill).is_equal_approx(ABOVE_THE_THRESHOLD, EPSILON)
	var client_hostile := await _net.client_actor_when(
		TestSupport.ROOM_ONE_HOSTILE_ID,
		func(actor: Actor) -> bool: return actor.hp <= 0.0 and actor.dissolves_to_mist
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_bool(client_hostile.dissolves_to_mist).is_true()
	assert_object(client_hostile.killing_blow).is_null()
	await _net.pump_until(
		func() -> bool: return client_hostile.hit_feedback_component.active_mist() != null
	)
	assert_object(client_hostile.hit_feedback_component.active_mist()).is_not_null()


func test_a_remote_client_sees_no_mist_below_the_threshold() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var server_hostile := await _connected_full_hp_hostile()
	if server_hostile == null:
		return

	server_hostile.take_damage(server_hostile.hp_max * BELOW_THE_THRESHOLD, KILLER)

	assert_bool(server_hostile.dissolves_to_mist).is_false()
	var client_hostile := await _client_corpse()
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_bool(client_hostile.dissolves_to_mist).is_false()
	assert_object(client_hostile.killing_blow).is_null()
	assert_object(client_hostile.hit_feedback_component.active_mist()).is_null()


## The first-hit gate runs on the server: the client never saw the blow sizes,
## and a body struck before its huge finishing blow reads no mist there either.
func test_a_remote_client_sees_no_mist_for_a_damaged_body() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var server_hostile := await _connected_full_hp_hostile()
	if server_hostile == null:
		return

	server_hostile.take_damage(1.0, KILLER)
	server_hostile.take_damage(1.0e6, KILLER)

	assert_bool(server_hostile.dissolves_to_mist).is_false()
	var client_hostile := await _client_corpse()
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_bool(client_hostile.dissolves_to_mist).is_false()
	assert_object(client_hostile.hit_feedback_component.active_mist()).is_null()


## Connects the loopback, builds floor zero on the server with no events, and
## waits for the room-one hostile to reach the client at the server's maximum.
## Returns the server's copy, untouched and at full HP, or null on failure.
func _connected_full_hp_hostile() -> EnemySquare:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	if port <= 0:
		return null
	var peer_id := _net.client_api.get_unique_id()
	await _net.pump_until(func() -> bool: return _net.server_api.get_peers().has(peer_id))
	var floor_doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	floor_doc["events"] = []
	_net.server_arena.build_floor(floor_doc)
	var server_hostile := (
		_net.server_arena.actor_for_id(TestSupport.ROOM_ONE_HOSTILE_ID) as EnemySquare
	)
	assert_object(server_hostile).is_not_null()
	if server_hostile == null:
		return null
	assert_float(server_hostile.hp).is_equal(server_hostile.hp_max)
	var client_hostile := await _net.client_actor_when(
		TestSupport.ROOM_ONE_HOSTILE_ID,
		func(actor: Actor) -> bool: return is_equal_approx(actor.hp_max, server_hostile.hp_max)
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return null
	return server_hostile


## The client's copy once the death has reached it, after `SETTLE_FRAMES` more.
func _client_corpse() -> Actor:
	var client_hostile := await _net.client_actor_when(
		TestSupport.ROOM_ONE_HOSTILE_ID, func(actor: Actor) -> bool: return actor.hp <= 0.0
	)
	for _frame in SETTLE_FRAMES:
		await get_tree().process_frame
	# Ten frames sit well inside the 400 ms fade, so the corpse is still there.
	if client_hostile == null or not is_instance_valid(client_hostile):
		return null
	return client_hostile
