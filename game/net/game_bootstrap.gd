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
## The C6 loop's defaults, restated here rather than reached for through
## `DodgeBot` so `parse_launch_mode` stays a pure function of its arguments and
## a suite can assert the defaults without loading the bot.
const DEFAULT_BOT_FRAMES := 3600
const DEFAULT_BOT_SEED := 1
const DEFAULT_RUN_SEED := 0
const BOT_SCRIPT := "res://tools/bot/dodge_bot.gd"
const FULL_RUN_BOT_SCRIPT := "res://tools/bot/full_run_bot.gd"
const DODGE_BOT := "dodge"
const FULL_RUN_BOT := "full-run"
const STRONGARM_BOT := "strongarm"
const DEFAULT_RUN_FLOORS := 3
const ORACLE_TOKEN_ENV := "ISEKAI_ORACLE_TOKEN"
const DEFAULT_CONNECT_HOST_SETTING := "isekai/default_connect_host"
const DEFAULT_CONNECT_PORT_SETTING := "isekai/default_connect_port"

## Set by a tool main before it hands control to `main.tscn` (see
## `tools/play/play_main.gd`). A static rather than an argument because the
## drivers cannot add to `OS.get_cmdline_user_args()`, and it has to survive the
## `change_scene_to_file` that creates this node.
static var suppress_intro := false

var arena: Arena = null

var _mode := LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
var _debug_categories: Array = []


## Pure so the three modes can be asserted without binding a socket.
## `--server` is headless; `--connect=<host>[:<port>]` joins an existing one;
## nothing at all is a listen server that also plays, unless the platform-aware
## `isekai/default_connect_host` setting supplies a host for a packaged client.
## `--oracle=<url>` points floor loading at a running oracle — with no oracle,
## floors come from the bundled offline sandbox instead — and
## `--oracle-token=<token>` carries the `X-Isekai-Token` both floor routes
## require. An empty token is the oracle's own "the check is disabled" value,
## which is its default locally.
##
## `ISEKAI_ORACLE_TOKEN` supplies the token when the CLI does not. It is passed
## in separately so this parser stays pure and deterministic in tests. A
## `--oracle-token=<token>` argument is applied afterward, so the CLI wins even
## when it is explicitly empty.
##
## `--touch` opts a desktop into the local touch-control overlay; a phone also
## enables that overlay from its display server's touchscreen capability.
##
## `--bot=<name>` attaches a scripted player to whatever mode was chosen rather
## than being a mode of its own — the C6 loop is a headless server that also
## drives its own body — with `--bot-frames=` and `--bot-seed=` fixing how long
## it plays and how it breaks its own ties. `--max-stats` is the local
## playground shortcut; `--max=` accepts a comma-separated subset, `--floor=`
## starts at a selected floor and `--seed=` makes an offline run reproducible.
## `--bot=full-run` (also `--bot=strongarm`) drives a bounded descent through
## the actual floor graph; `--run-floors=` controls how many floors it clears.
##
## `--skip-intro` drops the opening cards and the First Loan, for a launch that
## wants the mechanics playground and not the run's first decision.
static func parse_launch_mode(
	args: PackedStringArray,
	environment_token: String = "",
	default_connect_host: String = "",
	default_connect_port: int = DEFAULT_PORT
) -> Dictionary:
	var has_default_connect := not default_connect_host.is_empty()
	var parsed := {
		"mode":
		(
			LaunchMode.REMOTE_CLIENT
			if has_default_connect
			else LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
		),
		"host": default_connect_host if has_default_connect else "127.0.0.1",
		"port": default_connect_port,
		"oracle": "",
		"world": DEFAULT_WORLD_ID,
		"oracle_token": environment_token,
		"bot": "",
		"bot_frames": DEFAULT_BOT_FRAMES,
		"bot_frames_explicit": false,
		"bot_seed": DEFAULT_BOT_SEED,
		"run_floors": DEFAULT_RUN_FLOORS,
		"run_seed": DEFAULT_RUN_SEED,
		"max_categories": [],
		"floor": 0,
		"turn_based": true,
		"touch": false,
		"skip_intro": false,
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
		# Both tested before `--bot=`, the same prefix hazard `--oracle-token=`
		# has against `--oracle=`: the shorter one matched first would swallow
		# `-frames=900` into the bot's name.
		elif arg.begins_with("--bot-frames="):
			parsed["bot_frames"] = int(arg.trim_prefix("--bot-frames="))
			parsed["bot_frames_explicit"] = true
		elif arg.begins_with("--bot-seed="):
			parsed["bot_seed"] = int(arg.trim_prefix("--bot-seed="))
		elif arg.begins_with("--run-floors="):
			parsed["run_floors"] = maxi(1, int(arg.trim_prefix("--run-floors=")))
		elif arg.begins_with("--bot="):
			parsed["bot"] = arg.trim_prefix("--bot=")
		elif arg.begins_with("--seed="):
			parsed["run_seed"] = int(arg.trim_prefix("--seed="))
		elif arg == "--max-stats" or arg == "--chaos":
			parsed["max_categories"] = DebugLoadout.ALL_CATEGORIES.duplicate()
		elif arg.begins_with("--max="):
			parsed["max_categories"] = DebugLoadout.parse_categories(arg.trim_prefix("--max="))
		elif arg.begins_with("--floor="):
			parsed["floor"] = int(arg.trim_prefix("--floor="))
		elif arg == "--turn-based":
			parsed["turn_based"] = true
		elif arg == "--realtime":
			parsed["turn_based"] = false
		elif arg == "--touch":
			parsed["touch"] = true
		elif arg == "--skip-intro":
			parsed["skip_intro"] = true
	return parsed


## Whether this launch asks for the First Loan. Pure, and separate from
## `parse_launch_mode`, because three of the four conditions are not arguments:
## a scripted body, a server with no body at all, and a tool main that needs the
## game to start moving have nobody to answer the question, and an unanswered
## modal would hang each of them rather than stopping at a decision.
##
## The mode test is for the listen server specifically rather than "not
## headless". A remote client owns no run: the loan is the authority's to ask
## and its snapshot is what every peer reads, so a client that armed one would
## hold a true `origin_pending` -- and therefore an untargetable body -- for the
## window before the first run-state sync corrected it.
static func origin_armed(parsed: Dictionary, suppressed: bool) -> bool:
	var mode := int(parsed.get("mode", LaunchMode.HEADLESS_SERVER))
	return (
		not suppressed
		and not bool(parsed.get("skip_intro", false))
		and String(parsed.get("bot", "")).is_empty()
		and mode == LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
	)


static func _parse_endpoint(endpoint: String, into: Dictionary) -> void:
	var colon := endpoint.rfind(":")
	if colon == -1:
		into["host"] = endpoint
		return
	into["host"] = endpoint.substr(0, colon)
	into["port"] = int(endpoint.substr(colon + 1))


func _ready() -> void:
	var default_connect_host := (
		String(ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_HOST_SETTING))
		. strip_edges()
	)
	var default_connect_port := int(
		ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_PORT_SETTING)
	)
	var parsed := parse_launch_mode(
		OS.get_cmdline_user_args(),
		OS.get_environment(ORACLE_TOKEN_ENV),
		default_connect_host,
		default_connect_port
	)
	_mode = parsed["mode"]
	_debug_categories = parsed["max_categories"]
	arena = load(ARENA_SCENE).instantiate()
	add_child(arena)
	arena.turn_controller.enabled = bool(parsed["turn_based"])
	arena.run_state.start_run(int(parsed["run_seed"]), origin_armed(parsed, suppress_intro))
	arena.floor_index = maxi(0, int(parsed["floor"]))
	arena.floor_loader.configure(
		parsed["oracle"], parsed["world"], parsed["oracle_token"], arena.run_state.run_seed
	)
	# The same oracle, world and token: a floor and a decay debt are two questions
	# for one service, so a launch that reaches one reaches both.
	arena.decay_client.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
	arena.conversation_client.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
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
	# After the link, and never on a remote client (the early return above): the
	# bot's whole purpose is to make events the authority emits and sends up.
	if parsed["bot"] != "":
		_start_bot(parsed)


## The scripted player of the C6 first-loop demo. It drives a real body through
## the real input actions, so `--server --bot=dodge` has to spawn one — a
## headless server otherwise has no local player at all, which is exactly the
## difference between it and the listen server.
func _start_bot(parsed: Dictionary) -> void:
	var bot_name := String(parsed["bot"])
	var bot_script := ""
	var node_name := ""
	if bot_name == DODGE_BOT:
		bot_script = BOT_SCRIPT
		node_name = "DodgeBot"
	elif bot_name == FULL_RUN_BOT or bot_name == STRONGARM_BOT:
		bot_script = FULL_RUN_BOT_SCRIPT
		node_name = "FullRunBot"
	else:
		push_error("bot: %s is not a bot this build knows" % parsed["bot"])
		return
	var body := arena.spawn_player(multiplayer.get_unique_id())
	if body == null:
		push_error("bot: no body to drive")
		return
	OracleLink.add_hosted_actor(body.actor_id)
	_apply_debug_loadout(body)
	var bot: Node = load(bot_script).new()
	bot.name = node_name
	bot.actor = body
	bot.frame_count = int(parsed["bot_frames"])
	if bot is FullRunBot and not bool(parsed["bot_frames_explicit"]):
		bot.frame_count = FullRunBot.DEFAULT_FRAMES
	bot.seed_value = int(parsed["bot_seed"])
	if bot is FullRunBot:
		(bot as FullRunBot).floors_to_clear = int(parsed["run_floors"])
	add_child(bot)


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
		var body := arena.spawn_player(multiplayer.get_unique_id())
		if body != null:
			OracleLink.add_hosted_actor(body.actor_id)
		_apply_debug_loadout(body)


func _start_client(host: String, port: int) -> void:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_client(host, port)
	if error != OK:
		push_error("net: cannot reach %s:%d (%d)" % [host, port, error])
		return
	multiplayer.multiplayer_peer = peer


func _on_peer_connected(peer_id: int) -> void:
	# The playground loadout is a local host/bot convenience. Do not silently
	# grant it to a remote player whose client was not launched with the flag.
	var body := arena.spawn_player(peer_id)
	if body != null:
		OracleLink.add_hosted_actor(body.actor_id)
	arena.sync_floor_to_peer(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	arena.despawn_player(peer_id)


## Opt-in only. This is deliberately applied after the body has spawned, since
## each actor/component duplicates its resources in `_ready()` and a debug
## mutation before that point would be overwritten by the duplicate.
func _apply_debug_loadout(body: Actor) -> void:
	if body == null or _debug_categories.is_empty() or not body is PlayerActor:
		return
	var active := DebugLoadout.apply(body as PlayerActor, _debug_categories)
	print(
		(
			"PLAYGROUND_MAX categories=%s floor=%d"
			% [DebugLoadout.display_name(active), arena.floor_index]
		)
	)
