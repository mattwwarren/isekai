class_name NodeLoopback
extends RefCounted

## `TestSupport.NetLoopback` with the Arena taken out of it: `factory` builds one copy of
## the node under test per side, and both are added under the same `node_name`
## so the two share one path — which is the only thing replication resolves by.
## Lives apart from `TestSupport` so that file stays under gdlint's `max-file-lines`;
## `TestSupport.NetLoopback` carries the arena spawn/despawn helpers three suites depend on.

const MAX_POLL_FRAMES := 600

var server_root: Node
var client_root: Node
var server_node: Node
var client_node: Node
var server_peer: ENetMultiplayerPeer
var client_peer: ENetMultiplayerPeer
var server_api: SceneMultiplayer
var client_api: SceneMultiplayer

var _tree: SceneTree


func _init(tree: SceneTree, factory: Callable, node_name: String) -> void:
	_tree = tree
	server_root = Node.new()
	server_root.name = "NodeServerRoot"
	_tree.root.add_child(server_root)
	client_root = Node.new()
	client_root.name = "NodeClientRoot"
	_tree.root.add_child(client_root)

	# The API is installed on each root *before* the node under test enters
	# it: a MultiplayerSynchronizer registers with whichever API is live
	# when it enters the tree, and swapping the API afterwards leaves a
	# statically-placed one registered with the wrong one.
	# `TestSupport.NetLoopback` installs its APIs in the same order, for the arena's own.
	server_api = SceneMultiplayer.new()
	_tree.set_multiplayer(server_api, server_root.get_path())
	client_api = SceneMultiplayer.new()
	_tree.set_multiplayer(client_api, client_root.get_path())

	server_node = factory.call()
	server_node.name = node_name
	server_root.add_child(server_node)
	client_node = factory.call()
	client_node.name = node_name
	client_root.add_child(client_node)


## The bound port, or -1 on failure — the caller asserts, for the same
## reason `TestSupport.NetLoopback.connect_peers` leaves that to it.
func connect_peers() -> int:
	server_peer = ENetMultiplayerPeer.new()
	if server_peer.create_server(0, 4) != OK:
		push_error("NodeLoopback: server failed to bind")
		return -1
	var port := server_peer.host.get_local_port()
	server_api.multiplayer_peer = server_peer

	client_peer = ENetMultiplayerPeer.new()
	if client_peer.create_client("127.0.0.1", port) != OK:
		push_error("NodeLoopback: client failed to connect")
		return -1
	client_api.multiplayer_peer = client_peer

	await pump_until(
		func() -> bool:
			return client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)
	return port


func pump_until(predicate: Callable) -> void:
	for _frame in MAX_POLL_FRAMES:
		if predicate.call():
			return
		await _tree.process_frame


func teardown() -> void:
	server_node.free()
	client_node.free()
	server_api.multiplayer_peer = null
	client_api.multiplayer_peer = null
	if server_peer != null:
		server_peer.close()
	if client_peer != null:
		client_peer.close()
	_tree.set_multiplayer(null, server_root.get_path())
	_tree.set_multiplayer(null, client_root.get_path())
	server_root.free()
	client_root.free()
