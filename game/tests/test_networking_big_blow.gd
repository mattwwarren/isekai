extends GdUnitTestSuite

## The big blow's tell on a client (RFC 0021 B2): each peer draws it from replicated
## state, and has it before its player may answer. Every read is of the client's copy.

const FLOOR_FIXTURE := "%s/fixtures/floor/valid/20_point_pool_full.json"
const UNIQUE_ID := "enemy:room:3:1:0"
const HOSTILE_ID := "enemy:blow"

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	_net = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## One strike has landed, so the hostile's next is the blow.
func test_a_client_sees_the_tell_when_its_turn_opens() -> void:
	await _assert_told_before_input(1.0, 1)


## Both strikes are in the coming beat, and the second is the blow.
func test_a_client_sees_a_fast_bodys_tell_when_its_turn_opens() -> void:
	await _assert_told_before_input(2.0, 0)


func test_a_cancelled_tell_clears_on_the_client() -> void:
	var fight := await _armed_fight(1.0, 1)
	if fight.is_empty():
		return
	var copy := await _client_copy(HOSTILE_ID, true)
	if copy == null:
		return
	assert_bool(copy.big_blow_tell).is_true()
	_net.server_arena.turn_controller._cancel_pending_attacks()
	copy = await _client_copy(HOSTILE_ID, false)
	assert_bool(copy.big_blow_tell).is_false()
	assert_array(_diamond(copy)).is_empty()


func test_a_late_joiner_sees_a_tell_already_up() -> void:
	var doc := TestSupport.make_floor_doc(FLOOR_FIXTURE % ContractLoader.contract_dir())
	var peer_id := await _net.late_join(
		func() -> void:
			_net.server_arena.build_floor(doc)
			var turns := _net.server_arena.turn_controller
			turns.enabled = true
			var unique := _net.server_arena.actor_for_id(UNIQUE_ID) as EnemySquare
			var host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
			host.collision_mask = 0
			host.global_position = unique.global_position + Vector2(40.0, 0.0)
			turns.begin_battle(host)
			assert_bool(unique.big_blow_tell).is_true()
	)
	assert_int(peer_id).override_failure_message("loopback never connected").is_greater(0)
	if peer_id <= 0:
		return
	var copy := await _client_copy(UNIQUE_ID, true)
	if copy == null:
		return
	assert_bool(copy.big_blow_tell).is_true()
	assert_array(_diamond(copy)).has_size(5)


func _assert_told_before_input(speed: float, strikes: int) -> void:
	var fight := await _armed_fight(speed, strikes)
	if fight.is_empty():
		return
	var client_remote: PlayerActor = fight[NetLoopback.CLIENT_REMOTE_KEY]
	await _net.pump_until(func() -> bool: return client_remote.turn_input_allowed)
	assert_bool(client_remote.turn_input_allowed).is_true()
	var copy := _net.client_arena.actor_for_id(HOSTILE_ID) as EnemySquare
	assert_object(copy).is_not_null()
	if copy == null:
		return
	assert_bool(copy.big_blow_tell).is_true()
	assert_array(_diamond(copy)).has_size(5)


## The loopback fight with the remote's turn just opened on the server, beside a hostile
## that has bought the blow and landed `strikes` strikes. The client's copy is known not
## to carry the tell, and not to have its turn, before it opens.
func _armed_fight(speed: float, strikes: int) -> Dictionary:
	var fight := await _net.fight(self)
	if fight.is_empty():
		return fight
	# The fixture's own hostile never reaches the client, so one from the spawner replaces it.
	_net.server_arena.actor_for_id("enemy:at-2000").free()
	var hostile := _net.server_arena.floor_spawner.spawn_enemy(
		NetLoopback.REMOTE_AT + Vector2(40.0, 0.0),
		0,
		HOSTILE_ID,
		"husk",
		{"spends": ["big_blow"], "speed": speed}
	)
	hostile.process_mode = Node.PROCESS_MODE_DISABLED
	hostile.big_blow.strikes = strikes
	var copy := await _client_copy(HOSTILE_ID, false)
	assert_object(copy).is_not_null()
	if copy == null:
		return {}
	assert_bool(copy.big_blow_tell).is_false()
	assert_bool((fight[NetLoopback.CLIENT_REMOTE_KEY] as PlayerActor).turn_input_allowed).is_false()
	# Connecting billed the two players different walks, so the clock is levelled: the
	# hostile, tracked at the current tick, is then due in the remote's beat.
	var server_host: PlayerActor = fight[NetLoopback.SERVER_HOST_KEY]
	var server_remote: PlayerActor = fight[NetLoopback.SERVER_REMOTE_KEY]
	server_remote.next_at = maxi(
		server_host.next_at, _net.server_arena.turn_controller.current_tick
	)
	_net.open_the_remotes_turn(self, fight)
	assert_bool(hostile.big_blow_tell).is_true()
	return fight


func _client_copy(actor_id: String, tell: bool) -> EnemySquare:
	var actor := await _net.client_actor_when(
		actor_id, func(body: Actor) -> bool: return (body as EnemySquare).big_blow_tell == tell
	)
	assert_object(actor).override_failure_message("no client copy of %s" % actor_id).is_not_null()
	return actor as EnemySquare


func _diamond(body: EnemySquare) -> PackedVector2Array:
	return (body.get_node("WindupPreview") as WindupPreview).big_blow_points()
