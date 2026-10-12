class_name NetLoopback
extends NodeLoopback

## A real ENet loopback, not a mock: two independent SceneMultiplayer instances
## on disjoint roots of one SceneTree, so CI exercises the same replication path
## a second Godot instance would (D-AUTH). The port is whatever the OS hands
## back, never a literal, so a parallel run cannot collide with the game's 7777.
## To boot the game itself under test, add it to `server_root` through
## `TestSupport.boot_game`, which does the same for `GameBootstrap`'s own bind.
## Lives apart from `TestSupport` so that file stays under gdlint's
## `max-file-lines`, beside `NodeLoopback`, which it extends.

var server_arena: Arena
var client_arena: Arena


func _init(tree: SceneTree) -> void:
	super(tree, Callable(), "", "Net", "NetLoopback")

	# The shared base puts the API on each root before the arena enters it;
	# the arena carries a statically-placed
	# synchronizer (the run clock's, under `TurnBasedCombat`), which
	# registers with whichever API is live when it enters the tree.
	server_arena = TestSupport.make_arena()
	server_root.add_child(server_arena)
	client_arena = TestSupport.make_arena()
	client_root.add_child(client_arena)


## The client's own copy of its own body, once the spawn has replicated.
## Shared rather than kept private to one suite: every test of a node that
## exists only on the owning peer needs this same connect-spawn-poll
## sequence. Returns null if `connect_peers()` never bound, for the same
## reason that method returns -1 — the assertion methods live on
## `GdUnitTestSuite`, which this class deliberately does not extend, so the
## caller is the one that asserts.
func spawn_client_owned_player() -> Actor:
	var port := await connect_peers()
	if port <= 0:
		return null
	var peer_id := client_api.get_unique_id()
	server_arena.floor_spawner.spawn_player(peer_id)
	await pump_until(func() -> bool: return client_arena.actor_for_peer(peer_id) != null)
	return client_arena.actor_for_peer(peer_id)


## The host at the origin and one client-owned remote body 2000 px off, on a
## built server floor with the turn clock on, each beside its own hostile (the
## remote's only when `remote_hostile`) and both joined, so the host holds turn
## 1. The floor comes first so the remote step audit is live. `{}` when the
## peers never connected; the caller asserts and tears down.
func spawn_two_body_fight(remote_hostile := true) -> Dictionary:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["spawns"] = []
	doc["events"] = []
	server_arena.build_floor(doc)
	var client_remote := await spawn_client_owned_player() as PlayerActor
	if client_remote == null:
		return {}
	var server_remote := server_arena.actor_for_peer(client_remote.owner_peer_id)
	var server_host := server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await pump_until(func() -> bool: return client_arena.actor_for_peer(1) != null)
	var turns := server_arena.turn_controller
	turns.enabled = true
	server_arena.run_state.embers = 0
	server_host.global_position = Vector2.ZERO
	var remote_at := Vector2(2000.0, 0.0)
	client_remote.position = remote_at
	await pump_until(
		func() -> bool:
			return (
				server_remote.global_position.distance_to(remote_at) < TestSupport.POSITION_EPSILON
			)
	)
	# The audit takes the jump as a warp before any hostile is near it.
	await TestSupport.advance_one_physics_frame(server_arena)
	var fights := [Vector2.ZERO, remote_at] if remote_hostile else [Vector2.ZERO]
	for at: Vector2 in fights:
		var enemy := TestSupport.add_enemy_to_arena(
			server_arena, "enemy:at-%d" % int(at.x), at + Vector2(40.0, 0.0)
		)
		enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns._begin_or_join_battle(server_host)
	turns._begin_or_join_battle(server_remote)
	return {
		"client_remote": client_remote, "server_remote": server_remote, "server_host": server_host
	}


## Order matters: the replicated actors have to leave the tree while their
## multiplayer API is still attached, or the interface tries to build despawn
## packets for nodes that are already gone.
func teardown() -> void:
	server_arena.free()
	client_arena.free()
	super()
