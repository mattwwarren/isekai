extends GdUnitTestSuite

# Regression for the opening that never showed a player: `GameBootstrap`
# spawns the enemy before the local player, both under the server's peer id
# 1. `actor_for_peer` used to match any `Actor` with that id, so the enemy was
# returned as "peer 1's body" and `spawn_player` never created a `PlayerActor`.

var _net: TestSupport.NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_spawn_player_after_an_enemy_still_creates_a_player() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var server_id := _net.server_api.get_unique_id()
	_net.server_arena.floor_spawner.spawn_enemy(TestSupport.ENEMY_START_OFFSET)

	var spawned := _net.server_arena.floor_spawner.spawn_player(server_id)

	(
		assert_bool(spawned is PlayerActor)
		. override_failure_message(
			"spawn_player returned %s instead of a PlayerActor" % str(spawned)
		)
		. is_true()
	)
	var players := 0
	for child in _net.server_arena.actors.get_children():
		if child is PlayerActor:
			players += 1
	(
		assert_int(players)
		. override_failure_message("exactly one PlayerActor should exist after spawn_player")
		. is_equal(1)
	)
	(
		assert_object(_net.server_arena.actor_for_peer(server_id))
		. override_failure_message("actor_for_peer must resolve to the player, never the enemy")
		. is_same(spawned)
	)


func test_despawn_player_never_frees_an_enemy_at_the_same_peer_id() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var server_id := _net.server_api.get_unique_id()
	var enemy := _net.server_arena.floor_spawner.spawn_enemy(TestSupport.ENEMY_START_OFFSET)

	_net.server_arena.despawn_player(server_id)

	(
		assert_bool(is_instance_valid(enemy))
		. override_failure_message("despawn_player must not free an enemy that collides on peer id")
		. is_true()
	)


## A hosted-actor list that only grows crosses `MAX_HELLO_ACTORS` on a long
## server's connect/disconnect churn, and an over-cap hello is rejected whole —
## so a stale entry costs every body still hosted, not just itself.
func test_despawn_player_prunes_the_hosted_actor() -> void:
	# A clean slate whatever order the suites ran in (`--reverse`): a list left
	# at the cap by another suite would make the assertion below pass vacuously.
	OracleLink.shutdown()
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var server_id := _net.server_api.get_unique_id()
	var spawned := _net.server_arena.floor_spawner.spawn_player(server_id)
	OracleLink.add_hosted_actor(spawned.actor_id)
	assert_array(OracleLink._hosted_actors).contains([spawned.actor_id])

	_net.server_arena.despawn_player(server_id)

	(
		assert_bool(OracleLink._hosted_actors.has(spawned.actor_id))
		. override_failure_message("a disconnected body must not keep its room under the cap")
		. is_false()
	)
	OracleLink.shutdown()
