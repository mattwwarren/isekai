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
##
## The two-body fight helpers below take the calling suite wherever they assert:
## the assertion methods live on `GdUnitTestSuite`, which this class does not
## extend.

## One board step along x: from the fixture's remote at `REMOTE_AT`, still well
## inside the reach of its hostile 40 px away.
const STEP := Vector2(32.0, 0.0)
const REMOTE_AT := Vector2(2000.0, 0.0)
const NEAR := Vector2(TestSupport.POSITION_EPSILON, TestSupport.POSITION_EPSILON)
const SERVER_REMOTE_KEY := "server_remote"
const SERVER_HOST_KEY := "server_host"
const CLIENT_REMOTE_KEY := "client_remote"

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
	return (await join_player_pair())[1]


## The same connect-spawn-poll sequence, returning both copies of the peer's body:
## [server_actor, client_actor]. Both are null if `connect_peers()` never bound.
## Shared with `spawn_client_owned_player()`, so there is one copy of the sequence.
func join_player_pair() -> Array:
	var port := await connect_peers()
	if port <= 0:
		return [null, null]
	var peer_id := client_api.get_unique_id()
	server_arena.floor_spawner.spawn_player(peer_id)
	await pump_until(func() -> bool: return client_arena.actor_for_peer(peer_id) != null)
	return [server_arena.actor_for_peer(peer_id), client_arena.actor_for_peer(peer_id)]


## Despawns `peer_id`'s body on both copies, then respawns it on the server and
## waits for the client copy to arrive. Returns the server's new body, or null
## when the client copy never arrived. Shared by every case that rejoins a peer.
func rejoin_player(peer_id: int) -> Actor:
	server_arena.despawn_player(peer_id)
	await pump_until(
		func() -> bool:
			return (
				server_arena.actor_for_peer(peer_id) == null
				and client_arena.actor_for_peer(peer_id) == null
			)
	)
	server_arena.floor_spawner.spawn_player(peer_id)
	await pump_until(func() -> bool: return client_arena.actor_for_peer(peer_id) != null)
	if client_arena.actor_for_peer(peer_id) == null:
		return null
	return server_arena.actor_for_peer(peer_id)


## `join_player_pair`, failing `suite` when either copy never arrived. Promoted
## from `test_networking_momentum.gd`, whose private copy every networking suite
## that needs the pair would otherwise repeat.
func joined(suite: GdUnitTestSuite) -> Array:
	var pair: Array = await join_player_pair()
	(
		suite
		. assert_object(pair[0])
		. override_failure_message("NetLoopback failed to join")
		. is_not_null()
	)
	suite.assert_object(pair[1]).is_not_null()
	return pair


## Both copies of the joined player by role. An empty result lets callers
## stop after the join assertion has already reported a failure.
func joined_players(suite: GdUnitTestSuite) -> Dictionary:
	var pair := await joined(suite)
	if pair[0] == null or pair[1] == null:
		return {}
	return {"server": pair[0], "client": pair[1]}


## Waits for `actor_id` to reach the client, then for `done` to hold of the
## client's copy. Returns that copy (null if it never arrived). The caller
## asserts, as with `spawn_client_owned_player`.
func client_actor_when(actor_id: String, done: Callable) -> Actor:
	await pump_until(func() -> bool: return client_arena.actor_for_id(actor_id) != null)
	await pump_until(
		func() -> bool:
			var actor := client_arena.actor_for_id(actor_id)
			return actor != null and done.call(actor)
	)
	return client_arena.actor_for_id(actor_id)


## `spawn_client_owned_player()`, then the server builds `doc`, so the floor
## reaches a client that is already connected. False if the loopback never
## connected; the caller asserts, as with `spawn_client_owned_player`.
func build_after_connect(doc: Dictionary) -> bool:
	if await spawn_client_owned_player() == null:
		return false
	server_arena.build_floor(doc)
	return true


## Whether the client's floor overlay (RFC 0012 B8) holds what the server's
## does, on the same floor. A predicate for `pump_until`; the caller asserts.
func overlay_synced() -> bool:
	return (
		client_arena.floor_index == server_arena.floor_index
		and client_arena.floor_overlay.snapshot() == server_arena.floor_overlay.snapshot()
	)


## Whether the client's wanderer roster (RFC 0019 B2) holds what the server's
## does, on the same floor. A predicate for `pump_until`; the caller asserts.
func wanderers_synced() -> bool:
	return (
		client_arena.floor_index == server_arena.floor_index
		and client_arena.wanderer_roster.snapshot() == server_arena.wanderer_roster.snapshot()
	)


## The late-join sequence (D-JOIN): bind the server, let `build_floor` build
## the floor before any client exists, then connect one client, spawn its body
## and sync the floor to it. Returns the client's peer id, or -1 if the server
## never bound or the client never connected; the caller asserts.
func late_join(build_floor: Callable) -> int:
	server_peer = ENetMultiplayerPeer.new()
	if server_peer.create_server(0, 4) != OK:
		return -1
	var port := server_peer.host.get_local_port()
	server_api.multiplayer_peer = server_peer
	build_floor.call()
	client_peer = ENetMultiplayerPeer.new()
	if client_peer.create_client("127.0.0.1", port) != OK:
		return -1
	client_api.multiplayer_peer = client_peer
	await pump_until(
		func() -> bool:
			return client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	if client_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return -1
	var peer_id := client_api.get_unique_id()
	await pump_until(func() -> bool: return server_api.get_peers().has(peer_id))
	server_arena.floor_spawner.spawn_player(peer_id)
	server_arena.sync_floor_to_peer(peer_id)
	return peer_id


## The host at the origin and one client-owned remote body 2000 px off, on a
## built server floor with the turn clock on, each beside its own hostile (the
## remote's only when `remote_hostile`) and both joined, so the host holds turn
## 1. The floor comes first so the remote step audit is live. The host's
## collision mask is zero, so it is never pushed off its client copy. `{}` when
## the peers never connected; the caller asserts and tears down.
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
	# One shared physics space: the host must not be pushed off the client's
	# copy of it and walk, out of its hostile's strike range and charging the
	# run clock the cases here assert on.
	server_host.collision_mask = 0
	client_remote.position = REMOTE_AT
	await pump_until(
		func() -> bool:
			return (
				server_remote.global_position.distance_to(REMOTE_AT) < TestSupport.POSITION_EPSILON
			)
	)
	# The audit takes the jump as a warp before any hostile is near it.
	await TestSupport.advance_one_physics_frame(server_arena)
	var fights := [Vector2.ZERO, REMOTE_AT] if remote_hostile else [Vector2.ZERO]
	for at: Vector2 in fights:
		var enemy := TestSupport.add_enemy_to_arena(
			server_arena, "enemy:at-%d" % int(at.x), at + Vector2(40.0, 0.0)
		)
		enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns._begin_or_join_battle(server_host)
	turns._begin_or_join_battle(server_remote)
	return {
		CLIENT_REMOTE_KEY: client_remote,
		SERVER_REMOTE_KEY: server_remote,
		SERVER_HOST_KEY: server_host
	}


## `spawn_two_body_fight`, asserted; an empty result already failed the case.
func fight(suite: GdUnitTestSuite, remote_hostile := true) -> Dictionary:
	var spawned := await spawn_two_body_fight(remote_hostile)
	(
		suite
		. assert_bool(spawned.is_empty())
		. override_failure_message("loopback never connected")
		. is_false()
	)
	return spawned


## The host spends its turn, which opens the remote's.
func open_the_remotes_turn(suite: GdUnitTestSuite, spawned: Dictionary) -> void:
	var turns := server_arena.turn_controller
	turns.request_player_move((spawned[SERVER_HOST_KEY] as PlayerActor).actor_id)
	suite.assert_int(turns.turn_index).is_equal(2)
	suite.assert_object(turns._turn_player).is_same(spawned[SERVER_REMOTE_KEY])


## The remote's move RPC, sent from the client arena.
func request_move(server_remote: PlayerActor) -> void:
	client_arena.turn_controller.request_player_move.rpc_id(1, server_remote.actor_id)


## Stops or restarts the server's turn clock: audit ticks, the move-RPC credit
## countdown and the idle count. RPC handlers still run while it is held.
func hold_audit(held: bool) -> void:
	server_arena.turn_controller.set_physics_process(not held)


## Moves the remote client's body by `delta` and pumps until the server's copy
## shows it, with the audit held so no tick runs first however slow a frame is.
## The caller advances a frame to get a judgement.
func displace(spawned: Dictionary, delta: Vector2) -> void:
	var client_remote: PlayerActor = spawned[CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	var to := client_remote.position + delta
	hold_audit(true)
	client_remote.position = to
	await pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(to) < TestSupport.POSITION_EPSILON
	)
	hold_audit(false)


## One `STEP` that the audit holds for its move RPC.
func hold_step(suite: GdUnitTestSuite, spawned: Dictionary) -> void:
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	await displace(spawned, STEP)
	await advance_frames(suite, 1)
	(
		suite
		. assert_bool(server_arena.turn_controller._step_audit.is_held(server_remote.actor_id))
		. override_failure_message("the step was not held for its move RPC")
		. is_true()
	)


## A hostile 16 px past the remote's reach along x, so one step crosses into it.
func add_hostile_beside_reach(suite: GdUnitTestSuite, spawned: Dictionary) -> EnemySquare:
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	var hostile := TestSupport.add_enemy_to_arena(server_arena, "enemy:beside-reach", Vector2.ZERO)
	hostile.process_mode = Node.PROCESS_MODE_DISABLED
	var gap := (
		TurnBasedCombat.reach_px(server_remote)
		+ server_remote.half_extent()
		+ hostile.half_extent()
		+ 16.0
	)
	hostile.global_position = server_remote.global_position + Vector2(gap, 0.0)
	suite.assert_bool(server_arena.turn_controller.is_combat_for(server_remote)).is_false()
	return hostile


## The client-to-server ordering sentinel: the remote owner's own
## `release_block`, sent after a forged RPC. It emits no Event, and once the
## server has run it every RPC the client sent before it has run too (the
## reliable channel is ordered), so a case asserts the forged one had no effect
## only after this returns.
func sentinel(suite: GdUnitTestSuite, spawned: Dictionary) -> void:
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	server_remote.blocking = true
	(spawned[CLIENT_REMOTE_KEY] as PlayerActor).verb_controller.release_block.rpc_id(1)
	await pump_until(func() -> bool: return not server_remote.blocking)
	(
		suite
		. assert_bool(server_remote.blocking)
		. override_failure_message("the owner's own sentinel never landed")
		. is_false()
	)


## The remote at its anchor with the turn index and its turns taken unchanged.
func assert_refused_at_the_anchor(
	suite: GdUnitTestSuite, spawned: Dictionary, turn: int, taken: int
) -> void:
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	assert_at(suite, spawned, REMOTE_AT)
	suite.assert_int(server_arena.turn_controller.turn_index).is_equal(turn)
	suite.assert_int(server_remote.turns_taken).is_equal(taken)


## Pumps until both copies of the remote are at `at`.
func settled_at(spawned: Dictionary, at: Vector2) -> void:
	var client_remote: PlayerActor = spawned[CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	await pump_until(
		func() -> bool:
			return (
				client_remote.position.distance_to(at) < TestSupport.POSITION_EPSILON
				and server_remote.global_position.distance_to(at) < TestSupport.POSITION_EPSILON
			)
	)


## Both copies of the remote at `at`, within `NEAR`.
func assert_at(suite: GdUnitTestSuite, spawned: Dictionary, at: Vector2) -> void:
	var client_remote: PlayerActor = spawned[CLIENT_REMOTE_KEY]
	var server_remote: PlayerActor = spawned[SERVER_REMOTE_KEY]
	suite.assert_vector(client_remote.position).is_equal_approx(at, NEAR)
	suite.assert_vector(server_remote.global_position).is_equal_approx(at, NEAR)


## The server's accepted position for the remote, or `Vector2.INF` with none.
func anchor_of(server_remote: PlayerActor) -> Vector2:
	var turns := server_arena.turn_controller
	return turns._step_audit.anchor_of(server_remote.actor_id, Vector2.INF)


## `count` complete physics frames.
func advance_frames(suite: Node, count: int) -> void:
	for _frame: int in count:
		await TestSupport.advance_one_physics_frame(suite)


## Order matters: the replicated actors have to leave the tree while their
## multiplayer API is still attached, or the interface tries to build despawn
## packets for nodes that are already gone.
func teardown() -> void:
	server_arena.free()
	client_arena.free()
	super()
