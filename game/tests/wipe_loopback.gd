class_name WipeLoopback
extends NodeLoopback

## A dedicated host and up to two clients over real ENet (#1322). The host is a
## real `--server` bootstrap; each client is a bare arena under a node named as
## the host's is, so every RPC resolves by the same path without the client's
## own launch renaming the shared `OracleLink`. A client that leaves loses its
## whole arena, which is what `GameOverScreen.restart`'s scene reload does.
## Not a test suite itself; `scripts/game-tests.sh` excludes it.

const CLIENTS := 2
## Every side's game node, so RPC paths match across the roots.
const GAME_NODE := "Main"

var bootstrap: GameBootstrap
var _roots: Array[Node] = []
var _apis: Array[SceneMultiplayer] = []
var _peers: Array[ENetMultiplayerPeer] = [null, null]
var _games: Array[Node] = [null, null]


func _init(tree: SceneTree) -> void:
	super(tree, Callable(), "", "Wipe", "WipeLoopback")
	var second_root := Node.new()
	second_root.name = "WipeSecondClientRoot"
	_tree.root.add_child(second_root)
	var second_api := SceneMultiplayer.new()
	_tree.set_multiplayer(second_api, second_root.get_path())
	_roots = [client_root, second_root]
	_apis = [client_api, second_api]


## Boots the host with `args` after an OS-chosen port and returns its arena.
func boot(suite: GdUnitTestSuite, args: PackedStringArray) -> Arena:
	bootstrap = TestSupport.boot_game(suite, server_root, 0, args)
	bootstrap.name = GAME_NODE
	return bootstrap.arena


func arena(client: int) -> Arena:
	return _games[client].get_node("Arena") as Arena if _games[client] != null else null


func peer_id(client: int) -> int:
	return _apis[client].get_unique_id()


## Client `client`'s own copy of its own body, or null.
func body(client: int) -> PlayerActor:
	return arena(client).actor_for_peer(peer_id(client))


## Starts a connection without waiting for it, so two can land together.
func dial(client: int) -> void:
	var game := Node2D.new()
	game.name = GAME_NODE
	game.add_child(TestSupport.make_arena())
	_roots[client].add_child(game)
	_games[client] = game
	var peer := ENetMultiplayerPeer.new()
	if peer.create_client("127.0.0.1", bootstrap.listen_port) != OK:
		push_error("%s: client %d failed to connect" % [_error_label, client])
		return
	_peers[client] = peer
	_apis[client].multiplayer_peer = peer


## Dials and waits until the host has the peer. Returns the peer id.
func join(client: int) -> int:
	dial(client)
	await connected(client)
	return peer_id(client)


func connected(client: int) -> void:
	await pump_until(func() -> bool: return server_api.get_peers().has(peer_id(client)))
	await pump_until(
		func() -> bool:
			return _peers[client].get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)


## `join`, then waits for the body the host admits it with.
func join_with_body(client: int) -> int:
	var id := await join(client)
	await admitted(client)
	return id


func admitted(client: int) -> void:
	await pump_until(func() -> bool: return body(client) != null)
	if body(client) == null:
		return
	# Every root shares one physics space, so the copies of a body would push each
	# other about and the host would read that as walking.
	for copy: PlayerActor in [body(client), bootstrap.arena.actor_for_peer(peer_id(client))]:
		copy.collision_mask = 0


## Drops client `client` and waits until the host has seen it go.
func leave(client: int) -> void:
	var id := peer_id(client)
	hang_up(client)
	await pump_until(func() -> bool: return not server_api.get_peers().has(id))


## The replicated bodies leave the tree while their API is still attached, then
## the peer closes.
func hang_up(client: int) -> void:
	if _games[client] != null:
		_games[client].free()
		_games[client] = null
	_apis[client].multiplayer_peer = null
	if _peers[client] != null:
		_peers[client].close()
		_peers[client] = null


func teardown() -> void:
	if is_instance_valid(bootstrap):
		bootstrap.free()
	for client: int in CLIENTS:
		hang_up(client)
	_tree.set_multiplayer(null, _roots[1].get_path())
	_roots[1].free()
	var bound := server_api.multiplayer_peer
	super()
	bound.close()
