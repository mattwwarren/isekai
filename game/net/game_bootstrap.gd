class_name GameBootstrap
extends Node2D

## Attached to main.tscn's root, deliberately not an autoload: binding a socket
## is a side effect of running the game, and CI's other headless `-s` scripts
## must not pay it.

enum LaunchMode { HEADLESS_SERVER, LISTEN_SERVER_WITH_LOCAL_CLIENT, REMOTE_CLIENT }

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8
const ARENA_SCENE := "res://scenes/arena.tscn"
## Eight tiles down the arena's long axis — far enough that the opening is an
## approach rather than an ambush, close enough to stay on screen.
const ENEMY_START := Vector2(256.0, 0.0)

var arena: Arena = null

var _mode := LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT


## Pure so the three modes can be asserted without binding a socket.
## `--server` is headless; `--connect=<host>[:<port>]` joins an existing one;
## nothing at all is a listen server that also plays.
static func parse_launch_mode(args: PackedStringArray) -> Dictionary:
	var parsed := {
		"mode": LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT,
		"host": "127.0.0.1",
		"port": DEFAULT_PORT,
	}
	for arg in args:
		if arg == "--server":
			parsed["mode"] = LaunchMode.HEADLESS_SERVER
		elif arg.begins_with("--connect="):
			parsed["mode"] = LaunchMode.REMOTE_CLIENT
			_parse_endpoint(arg.trim_prefix("--connect="), parsed)
		elif arg.begins_with("--port="):
			parsed["port"] = int(arg.trim_prefix("--port="))
	return parsed


static func _parse_endpoint(endpoint: String, into: Dictionary) -> void:
	var colon := endpoint.rfind(":")
	if colon == -1:
		into["host"] = endpoint
		return
	into["host"] = endpoint.substr(0, colon)
	into["port"] = int(endpoint.substr(colon + 1))


func _ready() -> void:
	var parsed := parse_launch_mode(OS.get_cmdline_user_args())
	_mode = parsed["mode"]
	arena = load(ARENA_SCENE).instantiate()
	add_child(arena)
	if _mode == LaunchMode.REMOTE_CLIENT:
		_start_client(parsed["host"], parsed["port"])
		return
	_start_server(parsed["port"])


func is_headless_server() -> bool:
	return _mode == LaunchMode.HEADLESS_SERVER


func _start_server(port: int) -> void:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_server(port, MAX_CLIENTS)
	if error != OK:
		push_error("net: cannot listen on %d (%d)" % [port, error])
		return
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	arena.spawn_enemy(ENEMY_START)
	if _mode == LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT:
		arena.spawn_player(multiplayer.get_unique_id())


func _start_client(host: String, port: int) -> void:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_client(host, port)
	if error != OK:
		push_error("net: cannot reach %s:%d (%d)" % [host, port, error])
		return
	multiplayer.multiplayer_peer = peer


func _on_peer_connected(peer_id: int) -> void:
	arena.spawn_player(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	arena.despawn_player(peer_id)
