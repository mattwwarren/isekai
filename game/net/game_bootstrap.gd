class_name GameBootstrap
extends Node2D

## Attached to main.tscn's root, deliberately not an autoload: binding a socket
## is a side effect of running the game, and CI's other headless `-s` scripts
## must not pay it.

enum LaunchMode { HEADLESS_SERVER, LISTEN_SERVER_WITH_LOCAL_CLIENT, REMOTE_CLIENT }

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8
const ARENA_SCENE := "res://scenes/arena.tscn"
## Matches the oracle's own `world_id` default, so the offline sandbox and a
## locally-run oracle agree about which world they are talking about.
const DEFAULT_WORLD_ID := "world-1"

var arena: Arena = null

var _mode := LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT


## Pure so the three modes can be asserted without binding a socket.
## `--server` is headless; `--connect=<host>[:<port>]` joins an existing one;
## nothing at all is a listen server that also plays. `--oracle=<url>` points
## floor loading at a running oracle — with no oracle, floors come from the
## bundled offline sandbox instead — and `--oracle-token=<token>` carries the
## `X-Isekai-Token` both floor routes require. An empty token is the oracle's
## own "the check is disabled" value, which is its default locally.
static func parse_launch_mode(args: PackedStringArray) -> Dictionary:
	var parsed := {
		"mode": LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT,
		"host": "127.0.0.1",
		"port": DEFAULT_PORT,
		"oracle": "",
		"world": DEFAULT_WORLD_ID,
		"oracle_token": "",
	}
	for arg in args:
		if arg == "--server":
			parsed["mode"] = LaunchMode.HEADLESS_SERVER
		elif arg.begins_with("--connect="):
			parsed["mode"] = LaunchMode.REMOTE_CLIENT
			_parse_endpoint(arg.trim_prefix("--connect="), parsed)
		elif arg.begins_with("--port="):
			parsed["port"] = int(arg.trim_prefix("--port="))
		# Tested before `--oracle=`, which is its own prefix: matching the
		# shorter one first would swallow the token into the base URL.
		elif arg.begins_with("--oracle-token="):
			parsed["oracle_token"] = arg.trim_prefix("--oracle-token=")
		elif arg.begins_with("--oracle="):
			parsed["oracle"] = arg.trim_prefix("--oracle=")
		elif arg.begins_with("--world="):
			parsed["world"] = arg.trim_prefix("--world=")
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
	arena.floor_loader.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
	# The same oracle, world and token: a floor and a decay debt are two questions
	# for one service, so a launch that reaches one reaches both.
	arena.decay_client.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
	if _mode == LaunchMode.REMOTE_CLIENT:
		_start_client(parsed["host"], parsed["port"])
		return
	_start_server(parsed["port"])
	# The floor the server builds is the floor every peer receives by
	# replication, so only the authority asks for one.
	arena.floor_loader.load_floor(arena.floor_index)
	# After the server is committed to serving, and never on a remote client:
	# only the authority emits events (D-AUTH), and a joining peer receives
	# granted skills by replication rather than over a socket of its own.
	OracleLink.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])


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
