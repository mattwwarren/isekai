class_name GameBootstrap
extends Node2D

## Attached to main.tscn's root, deliberately not an autoload: binding a socket
## is a side effect of running the game, and CI's other headless `-s` scripts
## must not pay it.

enum LaunchMode { HEADLESS_SERVER, LISTEN_SERVER_WITH_LOCAL_CLIENT, REMOTE_CLIENT }

const DEFAULT_PORT := 7777
const HEADLESS_DISPLAY_SERVER := "headless"
const CONNECT_ARGUMENT_PREFIX := "--connect="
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
const RECORD_PATH_KEY := "record_path"
const LEVEL_UP_WAIT_S_KEY := "level_up_wait_s"
const SPAWN_ATTRIBUTES_KEY := "spawn_attributes"
const CLIENT_CONNECT_TIMEOUT_S := 8.0
const CLIENT_SPAWN_TIMEOUT_S := 8.0
## The most a connected client waits for the host to spawn its player (D-AUTH,
## D-JOIN); `CLIENT_SPAWN_TIMEOUT_S` above is only where the notice appears. The
## fallback is to drop the connection and reconnect through
## `_schedule_client_reconnect`: a fresh connect arrives on a new peer id and so
## fires the host's `_on_peer_connected`, which spawns the body again. This is
## shorter than the 29 s worst-case host floor load
## (`FloorLoader.ORACLE_LOAD_TIMEOUT_S`), so a client may drop and reconnect once
## or twice while the host is still retrying that load; harmless, the client has
## no body yet. Tuning, not contract.
## wall-clock: round-trip (D-AUTH)
const CLIENT_SPAWN_GIVE_UP_S := 20.0
## ENet already retransmits reliable packets. These bounds keep a temporary
## Wi-Fi gap from looking like a dead host while still eventually surfacing a
## real outage to the player.
## ENet requires timeout_limit < timeout_minimum < timeout_maximum. The
## limit is not the total outage window; it seeds ENet's timeout calculation.
const ENET_TIMEOUT_LIMIT_MS := 5_000
const ENET_TIMEOUT_MIN_MS := 10_000
const ENET_TIMEOUT_MAX_MS := 120_000
const ENET_HEARTBEAT_INTERVAL_S := 2.0
const CLIENT_RECONNECT_INITIAL_DELAY_S := 1.0
const CLIENT_RECONNECT_MAX_DELAY_S := 8.0

## Set by a tool main before it hands control to `main.tscn` (see
## `tools/play/play_main.gd`). A static rather than an argument because the
## drivers cannot add to `OS.get_cmdline_user_args()`, and it has to survive the
## `change_scene_to_file` that creates this node. It is a launch's switch, not a
## death's: whether a body reborn into the next run is owed the First Loan is
## decided per body from what it kept (`RunState._holds_a_skill`, D-BODY), never
## by writing this for every body at once.
static var suppress_intro := false
## Whether this process has already acted on `--fresh-record`. A static for
## `suppress_intro`'s reason: `GameOverScreen.restart` reloads the scene, so
## `_ready` runs again in the same process, and a second clear would delete the
## record the death that ended the last run just wrote. Tests reset it as they
## reset `suppress_intro`.
static var fresh_record_applied := false
## The join screen's answer (menu system spec, 2026-10-28), exactly as the screen
## emitted it, held for the life of the process. A static for `suppress_intro`'s
## reason: `GameOverScreen.restart` reloads the scene, so `_ready` runs again in
## the same process, and a restart is not a new launch: the answer stands and the
## screen is not asked again. `join_answered` is the flag, because `[]` ("Play
## here") is a real answer and an empty `join_answer` alone could not say so.
## Written only by `hold_join_answer`, from the screen's answer handler. Tests
## that need the unanswered state call `forget_join_answer` in `before_test` and
## `after_test`, as they reset `suppress_intro`.
static var join_answered := false
static var join_answer := PackedStringArray()

var arena: Arena = null
## The port `_start_server` actually bound: -1 before it has, and when it could
## not. Under `--port=0` this is the OS's pick, which is what a test needs to
## prove it is not on `DEFAULT_PORT`.
var listen_port := -1
## Why `_start_server` could not listen: `OK` until it fails, then the error
## `create_server` returned.
var listen_error: Error = OK
## Whether `_launch` warned that this `--server` host has a window (#917). Plain
## observable state: `push_warning` output is not assertable in a test.
var windowed_server_warned := false

var _launch_args := PackedStringArray()
var _launch_args_set := false
var _display_name := ""
var _mode := LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
var _debug_categories: Array = []
var _client_peer: ENetMultiplayerPeer = null
var _client_peer_id := 0
var _client_host := ""
var _client_port := 0
var _client_elapsed_s := 0.0
var _client_connected := false
var _client_timeout_shown := false
var _client_reconnect_remaining_s := -1.0
var _client_retry_delay_s := CLIENT_RECONNECT_INITIAL_DELAY_S
var _client_retry_count := 0
var _client_heartbeat_elapsed_s := 0.0
var _server_heartbeat_elapsed_s := 0.0
var _client_closing := false
var _client_status_layer: CanvasLayer = null
var _client_status: Label = null


## Pure so the three modes can be asserted without binding a socket.
## `--server` is the mode with no local body (HEADLESS_SERVER). It does not hide
## the window; pass Godot's `--headless` before `--path` for that.
## `--connect=<host>[:<port>]` joins an existing one;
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
## `--bot-meditate-floor=N` (full-run only, default -1 = off) sends it to that
## floor's checkpoint once the floor is clear, so a scripted run meditates and
## restores what the downed panel spent (D-MEDITATE).
## `--bot-ledger=<path>` (full-run only, default off) seeds the body's skill
## ledger from a recorded export for a fight-pace measurement (RFC 0016 T1). It
## is refused under `--oracle`, so a measurement fixture never reaches a live oracle.
## `--bot-defend` (full-run only, a bare switch, default off) has the bot dodge and block
## the tells it can answer and strike the openings that earns it (RFC 0021 T1).
##
## `--skip-intro` drops the opening cards and the First Loan, for a launch that
## wants the mechanics playground and not the run's first decision. A joining
## player gets a direct First Loan prompt once their body is spawned; the host
## alone also sees the two opening cards.
##
## The offline mirror remembers the last run that ended in death (RFC 0010
## D-MEMORY); `local_record_path`
## decides which launch does. `--local-record=<path>` is a developer's switch:
## it names the record file for an offline launch, any offline launch, and is
## ignored under `--oracle` or `--connect`. `--fresh-record` starts from rotation
## zero by deleting the armed record first, but only a file that reads as a
## record; anything else at that path is left alone with a warning. It applies
## once per process, so the in-game restart keeps what the last run wrote, and
## does nothing on a launch that remembers nothing.
##
## `--level-up-wait-s=<seconds>` (#664) is how long a level-up menu listens for
## the oracle before it shows the canned upgrades: whole seconds, default 60,
## applied on the host only (a joining client's flag is ignored, D-JOIN). The
## parser passes the number through; `RunLevelUp.configure_listening_wait` clamps
## it to 30..600 and derives the offer TTL. A malformed value keeps the default.
##
## `--spawn-attributes` (RFC 0012 B3) is the offline mirror's twin of the
## oracle's `ISEKAI_SPAWN_ATTRIBUTES`: a bare switch, default off, for the
## generated offline floors (3 to 10). On, the generator derives the block a
## hostile's points are bought onto, plus `resist`, `blow_type` and the boss's
## block. Off, the points are bought onto a neutral block, nothing carries
## `resist` or `blow_type`, and the boss has no block. Host only, like the wait
## above: a client never loads a floor, and under `--oracle` the oracle's own
## setting governs. Enabling both is the operator's decision after the baseline
## report.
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
		"bot_meditate_floor": -1,
		"bot_ledger": "",
		"bot_defend": false,
		"run_seed": DEFAULT_RUN_SEED,
		"max_categories": [],
		"floor": 0,
		"turn_based": true,
		"touch": false,
		"skip_intro": false,
		"fresh_record": false,
		RECORD_PATH_KEY: "",
		LEVEL_UP_WAIT_S_KEY: roundi(float(RunLevelUp.LISTENING_DEADLINE_MS) / 1000.0),
		SPAWN_ATTRIBUTES_KEY: false,
	}
	for arg in args:
		if arg == "--server":
			parsed["mode"] = LaunchMode.HEADLESS_SERVER
		elif arg.begins_with(CONNECT_ARGUMENT_PREFIX):
			parsed["mode"] = LaunchMode.REMOTE_CLIENT
			_parse_endpoint(arg.trim_prefix(CONNECT_ARGUMENT_PREFIX), parsed)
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
		elif arg.begins_with("--bot-meditate-floor="):
			parsed["bot_meditate_floor"] = maxi(-1, int(arg.trim_prefix("--bot-meditate-floor=")))
		elif arg.begins_with("--bot-ledger="):
			parsed["bot_ledger"] = arg.trim_prefix("--bot-ledger=")
		elif arg == "--bot-defend":
			parsed["bot_defend"] = true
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
		elif arg == "--touch":
			parsed["touch"] = true
		elif arg == "--skip-intro":
			parsed["skip_intro"] = true
		elif arg == "--spawn-attributes":
			parsed[SPAWN_ATTRIBUTES_KEY] = true
		elif arg == "--fresh-record":
			parsed["fresh_record"] = true
		elif arg.begins_with("--local-record="):
			parsed[RECORD_PATH_KEY] = arg.trim_prefix("--local-record=")
		elif arg.begins_with("--level-up-wait-s="):
			var wait_arg := arg.trim_prefix("--level-up-wait-s=")
			if wait_arg.is_valid_int():
				parsed[LEVEL_UP_WAIT_S_KEY] = int(wait_arg)
	return parsed


## Whether this launch asks for the First Loan. Pure, and separate from
## `parse_launch_mode`, because three of the four conditions are not arguments:
## a scripted body, a server with no body at all, and a tool main that needs the
## game to start moving have nobody to answer the question, and an unanswered
## modal would hang each of them rather than stopping at a decision.
##
## The mode test is for the listen server specifically rather than "not
## headless" because only it has a local body to show the opening cards. Remote
## bodies are armed by the authority after they spawn through the per-body run
## state, and get a direct prompt from that snapshot.
static func origin_armed(parsed: Dictionary, suppressed: bool) -> bool:
	var mode := int(parsed.get("mode", LaunchMode.HEADLESS_SERVER))
	return (
		not suppressed
		and not bool(parsed.get("skip_intro", false))
		and String(parsed.get("bot", "")).is_empty()
		and mode == LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
	)


## Unlike `origin_armed`, this includes a headless server: it has no local body
## to ask, but remote players still need a starting skill when they join.
static func origin_joiners_armed(parsed: Dictionary, suppressed: bool) -> bool:
	return (
		not suppressed
		and not bool(parsed.get("skip_intro", false))
		and int(parsed.get("mode", LaunchMode.HEADLESS_SERVER)) != LaunchMode.REMOTE_CLIENT
	)


## Whether this process keeps the taunt card (D-TAUNT, RFC 0008 B2) from its own
## bodies. The three launches `origin_armed` refuses for having nobody to answer a
## modal: a tool main's scripted capture (`suppressed`), `--skip-intro`, and a
## bot. Pure for the reason `origin_armed` is. No mode term, unlike that one: a
## taunt is presented on whichever process owns the body, so a remote client with
## `--skip-intro` suppresses its own card, and a suppressing server still sends a
## remote human's line on to that human's own unsuppressed process.
static func taunt_card_suppressed(parsed: Dictionary, suppressed: bool) -> bool:
	return (
		suppressed
		or bool(parsed.get("skip_intro", false))
		or not String(parsed.get("bot", "")).is_empty()
	)


## Whether this process answers the false bottom (D-BOTTOM, RFC 0008 B3) for its
## own bodies — the owner's answer for the body: go back offline, go on online —
## rather than showing them the screen. A tool main's scripted capture
## (`suppressed`) and `--skip-intro` have nobody at the keys. A bot does not
## count, unlike `taunt_card_suppressed`: `FullRunBot` reaches the real screen
## and answers it as a player would. Pure for `origin_armed`'s reason,
## and with no mode term for the taunt card's: the answer is the owner's own.
static func bottom_auto_answers(parsed: Dictionary, suppressed: bool) -> bool:
	return suppressed or bool(parsed.get("skip_intro", false))


## Whether this process marks the account from above (RFC 0010 B2) seen for its
## own bodies rather than showing them the screen: a tool main's scripted capture
## (`suppressed`), `--skip-intro`, and every bot except the two that answer the
## screen as a player would (`FullRunBot`, as `full-run` and `strongarm`). The
## default for a bot is inverted on purpose: a new bot is auto-dismissed, so it
## never stalls on the modal in the hub, and opts in by name to be shown it. Such
## a launch also holds nothing at boot (R5). Pure, and with no mode term, for
## `bottom_auto_answers`' reasons.
static func account_auto_dismissed(parsed: Dictionary, suppressed: bool) -> bool:
	var bot := String(parsed.get("bot", ""))
	return (
		suppressed
		or bool(parsed.get("skip_intro", false))
		or (not bot.is_empty() and bot not in [FULL_RUN_BOT, STRONGARM_BOT])
	)


## Where this launch keeps the offline record, or empty for a launch that
## remembers nothing (D-MEMORY). Never with an oracle, which keeps the
## record itself, and never on a remote client, whose floors are the host's. An
## explicit `--local-record=<path>` wins on any other launch. Otherwise only a
## real listen-server launch with a player at the keys remembers, in
## `LocalRecord.DEFAULT_PATH`: not a bot, not a tool main (`suppressed`), not a
## headless `--server`, and not a test that injected its own arguments
## (`args_injected`), so no scripted or tested run ever touches the player's
## file. Pure for `origin_armed`'s reason.
static func local_record_path(parsed: Dictionary, suppressed: bool, args_injected: bool) -> String:
	var mode := int(parsed.get("mode", LaunchMode.HEADLESS_SERVER))
	if not String(parsed.get("oracle", "")).is_empty() or mode == LaunchMode.REMOTE_CLIENT:
		return ""
	var explicit := String(parsed.get(RECORD_PATH_KEY, ""))
	if not explicit.is_empty():
		return explicit
	if (
		mode == LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT
		and String(parsed.get("bot", "")).is_empty()
		and not suppressed
		and not args_injected
	):
		return LocalRecord.DEFAULT_PATH
	return ""


## Whether this launch shows the join screen before building the arena (menu
## system spec, 2026-10-28; D-ASK). Only a launch with a player at the keys: no
## arguments, no default host, not a tool main's scripted capture (`suppressed`),
## not a test that injected its own arguments (`args_injected`), and a real
## display, so a headless server, CI and every test never see it. Pure for
## `origin_armed`'s reason. A held answer is a further reason not to arm; `_ready`
## checks it before calling this.
static func join_screen_armed(
	args: PackedStringArray,
	default_connect_host: String,
	suppressed: bool,
	args_injected: bool,
	display_name: String
) -> bool:
	return (
		args.is_empty()
		and default_connect_host.is_empty()
		and not suppressed
		and not args_injected
		and display_name != HEADLESS_DISPLAY_SERVER
	)


## Whether this launch is a `--server` host that still has a window (#917). Such a
## host stalls once the window is hidden: the main thread blocks presenting a frame
## and stops polling the network, so clients time out. Reads `parsed["mode"]`, so
## `--server --connect=h` (a client, the last flag wins) never counts, and a missing
## mode is not a server, unlike `origin_armed`: a malformed dictionary must not warn.
## Pure for `origin_armed`'s reason.
static func windowed_server_launch(parsed: Dictionary, display_name: String) -> bool:
	return (
		(
			int(parsed.get("mode", LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT))
			== LaunchMode.HEADLESS_SERVER
		)
		and display_name != HEADLESS_DISPLAY_SERVER
	)


## The one-line warning `_launch` logs for `windowed_server_launch`. Pure so the
## text can be asserted.
static func windowed_server_warning() -> String:
	return (
		"net: --server is running with a window and a renderer. When the window is "
		+ "hidden the main thread blocks presenting a frame and stops polling the network, "
		+ "so clients time out. "
		+ "Launch the host with `godot --headless --path game -- --server ...`."
	)


## The one write of the held answer: the join screen's answer handler calls it.
static func hold_join_answer(args: PackedStringArray) -> void:
	join_answered = true
	join_answer = args


## Back to "no answer held". Tests only.
static func forget_join_answer() -> void:
	join_answered = false
	join_answer = PackedStringArray()


static func _parse_endpoint(endpoint: String, into: Dictionary) -> void:
	var colon := endpoint.rfind(":")
	if colon == -1:
		into["host"] = endpoint
		return
	into["host"] = endpoint.substr(0, colon)
	into["port"] = int(endpoint.substr(colon + 1))


## Test seam: replaces `OS.get_cmdline_user_args()` for this node's `_ready()`. A
## node a test adds to the tree cannot be given command-line arguments, so without
## this it reads the runner's empty ones and takes `DEFAULT_PORT` (#244). Call it
## before the node enters the tree. Same idiom as `HitStop.headless_override`.
func use_launch_args(args: PackedStringArray) -> void:
	_launch_args = args
	_launch_args_set = true


## Test seam: replaces `DisplayServer.get_name()` for this node's `_ready()`, so a
## test can ask whether the join screen arms on a real display. Every suite runs
## `--headless`, where it never does. Same idiom as `use_launch_args`.
func use_display_name(display_name: String) -> void:
	_display_name = display_name


func _ready() -> void:
	# A restart (`GameOverScreen.restart` -> `reload_current_scene`) re-runs this in
	# the same process. The player's earlier answer stands: relaunch it, no screen.
	if join_answered:
		_launch(_parse_with_settings(join_answer))
		return
	var args := _launch_args if _launch_args_set else OS.get_cmdline_user_args()
	if join_screen_armed(
		args, _default_connect_host(), suppress_intro, _launch_args_set, _display_server_name()
	):
		_show_join_screen()
		return
	_launch(_parse_with_settings(args))


## The display server's name, or the one a test faked with `use_display_name`: the
## single engine read behind the join screen and the windowed-server warning.
func _display_server_name() -> String:
	return _display_name if not _display_name.is_empty() else DisplayServer.get_name()


static func _default_connect_host() -> String:
	return (
		String(ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_HOST_SETTING))
		. strip_edges()
	)


## The launch arguments, parsed with the project's connect defaults. Shared by
## `_ready` and the join screen's answer, so the two cannot disagree.
func _parse_with_settings(args: PackedStringArray) -> Dictionary:
	var default_connect_port := int(
		ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_PORT_SETTING)
	)
	return parse_launch_mode(
		args, OS.get_environment(ORACLE_TOKEN_ENV), _default_connect_host(), default_connect_port
	)


func _show_join_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "JoinLayer"
	var screen := JoinScreen.new()
	screen.name = "JoinScreen"
	layer.add_child(screen)
	add_child(layer)
	screen.chosen.connect(_on_join_chosen.bind(layer))
	screen.open()


## The only writer of the held answer. `_launch_args_set` is deliberately NOT set,
## so a launch the screen answered still counts as interactive for
## `local_record_path` and the offline record is kept.
func _on_join_chosen(args: PackedStringArray, layer: CanvasLayer) -> void:
	hold_join_answer(args)
	layer.queue_free()
	_launch(_parse_with_settings(args))


## The arena-building body `_ready` used to hold, taking the parsed launch.
func _launch(parsed: Dictionary) -> void:
	_mode = parsed["mode"]
	# Every launch path reaches here, the held answer and the join screen's included,
	# and a scene restart re-enters it: the warning repeats per launch, on purpose.
	if windowed_server_launch(parsed, _display_server_name()):
		windowed_server_warned = true
		push_warning(windowed_server_warning())
	_debug_categories = parsed["max_categories"]
	arena = load(ARENA_SCENE).instantiate()
	add_child(arena)
	arena.turn_controller.enabled = bool(parsed["turn_based"])
	arena.clash_enabled = true
	arena.run_state.start_run(
		int(parsed["run_seed"]),
		origin_armed(parsed, suppress_intro),
		origin_joiners_armed(parsed, suppress_intro)
	)
	# Before the remote client's early return: its own bodies' cards are its own.
	arena.run_taunt.card_suppressed = taunt_card_suppressed(parsed, suppress_intro)
	arena.run_bottom.auto_answer = bottom_auto_answers(parsed, suppress_intro)
	arena.run_account.auto_dismiss = account_auto_dismissed(parsed, suppress_intro)
	arena.floor_index = maxi(0, int(parsed["floor"]))
	arena.floor_loader.configure(
		parsed["oracle"],
		parsed["world"],
		parsed["oracle_token"],
		arena.run_state.run_seed,
		bool(parsed[SPAWN_ATTRIBUTES_KEY])
	)
	# Before the first floor loads, so floor zero already remembers. An empty path
	# leaves the loader's record null, and `--fresh-record` with it unread.
	var record_path := local_record_path(parsed, suppress_intro, _launch_args_set)
	if not record_path.is_empty():
		var fresh := bool(parsed["fresh_record"]) and not fresh_record_applied
		fresh_record_applied = fresh_record_applied or bool(parsed["fresh_record"])
		arena.floor_loader.local_record = LocalRecord.open(record_path, fresh)
	arena.conversation_client.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
	if _mode == LaunchMode.REMOTE_CLIENT:
		_start_client(parsed["host"], parsed["port"])
		return
	# A server with no body of its own outlives its run, so it starts the next one in
	# place; a listen server's own screen reloads the scene, and a bot's run is one run.
	if is_headless_server() and String(parsed["bot"]).is_empty():
		arena.run_restart.admit_peer.connect(_admit_peer)
		arena.run_restart.enable(int(parsed["run_seed"]))
	_start_server(parsed["port"])
	# The floor the server builds is the floor every peer receives by
	# replication, so only the authority asks for one.
	arena.floor_loader.load_floor(arena.floor_index)
	# After the server is committed to serving, and never on a remote client:
	# only the authority emits events (D-AUTH), and a joining peer receives
	# granted skills by replication rather than over a socket of its own.
	OracleLink.configure(parsed["oracle"], parsed["world"], parsed["oracle_token"])
	# The authority alone waits on the oracle (D-JOIN: a client's launch flags
	# decide nothing about what a body is owed), so this sits past the early return.
	arena.run_level_up.configure_listening_wait(int(parsed[LEVEL_UP_WAIT_S_KEY]))
	# `start_run` above ran before the link existed, so it named nothing: name the
	# run now that the link has an epoch. Reordering is not possible, since
	# `floor_loader.configure` reads the run's seed. Never on a remote client.
	arena.run_state.run_id = OracleLink.name_run(arena.run_state.run_seed)
	# Offline, the account from above is the shipped paragraph (RFC 0010 B2); a
	# connected launch holds whatever its hello brings. A launch that auto-dismisses
	# has nobody to show it to and holds nothing (R5), so a capture's own ask is the
	# first offer. Never on a remote client: the offer is the authority's.
	if not OracleLink.is_active() and not arena.run_account.auto_dismiss:
		arena.run_account.hold_shipped()
	# After the link, and never on a remote client (the early return above): the
	# bot's whole purpose is to make events the authority emits and sends up.
	if parsed["bot"] != "":
		_start_bot(parsed)


## The scripted player of the C6 first-loop demo. It drives a real body through
## the same turn requests the input surfaces make (D-INPUT), so
## `--server --bot=dodge` has to spawn one — a headless server otherwise has no
## local player at all, which is exactly the difference between it and the
## listen server.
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
	var body := arena.floor_spawner.spawn_player(multiplayer.get_unique_id())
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
		(bot as FullRunBot).meditate_on_floor = int(parsed["bot_meditate_floor"])
		(bot as FullRunBot).ledger_path = String(parsed["bot_ledger"])
		(bot as FullRunBot).defend = bool(parsed["bot_defend"])
	add_child(bot)


func is_headless_server() -> bool:
	return _mode == LaunchMode.HEADLESS_SERVER


func _process(delta: float) -> void:
	if _mode != LaunchMode.REMOTE_CLIENT:
		_service_server_heartbeat(delta)
		return
	_service_remote_client(delta)


## The remote client's own frame: the three states in which there is nothing to
## make progress on — a reconnect still counting down, no peer at all, and a
## transport that has dropped under a connection we still believed in — and
## otherwise the progress pass below.
func _service_remote_client(delta: float) -> void:
	if _client_reconnect_remaining_s >= 0.0:
		_client_reconnect_remaining_s -= maxf(0.0, delta)
		if _client_reconnect_remaining_s <= 0.0:
			_begin_client_connection()
		return
	if _client_peer == null:
		return
	if _client_connected and not _client_transport_is_connected():
		_on_client_server_disconnected()
		return
	_service_client_progress(delta)


## How far along a live client is: heartbeat, the spawned-actor check that
## retires the status overlay, the spawn-wait timeout, and the connection-status
## polling that either completes the handshake or schedules a retry. Only
## reached with a peer that has not been seen to drop, so every
## `get_connection_status()` here is still guarded by the null check above.
func _service_client_progress(delta: float) -> void:
	if _client_connected:
		_service_client_heartbeat(delta)
	if arena.run_restart.is_parked():
		return
	if _client_connected and arena.actor_for_peer(_client_peer_id) != null:
		_hide_client_status()
		return
	_client_elapsed_s += maxf(0.0, delta)
	if _client_connected:
		# wall-clock: round-trip (D-AUTH)
		if _client_elapsed_s >= CLIENT_SPAWN_GIVE_UP_S:
			_schedule_client_reconnect(
				"The host did not spawn your player.\nDropping the connection to try again."
			)
			return
		if _client_elapsed_s >= CLIENT_SPAWN_TIMEOUT_S and not _client_timeout_shown:
			_client_timeout_shown = true
			_show_client_status(
				(
					"Connected, but the server has not spawned your player.\n"
					+ "Make sure the host is running the same build."
				)
			)
		return
	if _client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
		_on_client_connected()
		return
	if _client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
		_schedule_client_reconnect("The connection did not complete.")
		return
	if _client_elapsed_s >= CLIENT_CONNECT_TIMEOUT_S and not _client_timeout_shown:
		_client_timeout_shown = true
		_schedule_client_reconnect(
			(
				"Still trying to reach %s:%d. Check that the host is running and UDP %d is allowed."
				% [_client_host, _client_port, _client_port]
			)
		)


func _start_server(port: int) -> void:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_server(port, MAX_CLIENTS)
	if error != OK:
		listen_error = error
		push_error("net: cannot listen on %d (%d)" % [port, error])
		# A player who launched the game by double-click has no log to read.
		_show_client_status(
			(
				(
					"Cannot host on port %d (%s).\n"
					+ "Another game may already be using it. Close it, or start with --port=<number>."
				)
				% [port, error_string(error)]
			)
		)
		return
	listen_port = peer.host.get_local_port()
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if _mode == LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT:
		var body := arena.floor_spawner.spawn_player(multiplayer.get_unique_id())
		if body != null:
			OracleLink.add_hosted_actor(body.actor_id)
		_apply_debug_loadout(body)


func _start_client(host: String, port: int) -> void:
	_client_host = host
	_client_port = port
	_client_reconnect_remaining_s = -1.0
	_client_retry_delay_s = CLIENT_RECONNECT_INITIAL_DELAY_S
	_client_retry_count = 0
	_begin_client_connection()


func _begin_client_connection() -> void:
	_client_elapsed_s = 0.0
	_client_timeout_shown = false
	_client_connected = false
	_client_heartbeat_elapsed_s = 0.0
	_client_reconnect_remaining_s = -1.0
	_show_client_status(
		(
			("%s to %s:%d…\n" + "The host must be running the game server on UDP %d.")
			% [
				"Reconnecting" if _client_retry_count > 0 else "Connecting",
				_client_host,
				_client_port,
				_client_port
			]
		)
	)
	_client_peer = ENetMultiplayerPeer.new()
	var error := _client_peer.create_client(_client_host, _client_port)
	if error != OK:
		push_error("net: cannot reach %s:%d (%d)" % [_client_host, _client_port, error])
		_schedule_client_reconnect("Could not start the connection.")
		return
	if not multiplayer.connected_to_server.is_connected(_on_client_connected):
		multiplayer.connected_to_server.connect(_on_client_connected)
	if not multiplayer.connection_failed.is_connected(_on_client_connection_failed):
		multiplayer.connection_failed.connect(_on_client_connection_failed)
	if not multiplayer.server_disconnected.is_connected(_on_client_server_disconnected):
		multiplayer.server_disconnected.connect(_on_client_server_disconnected)
	multiplayer.multiplayer_peer = _client_peer
	_resume_remote_arena()


func _on_client_connected() -> void:
	_client_connected = true
	_client_peer_id = multiplayer.get_unique_id()
	_client_elapsed_s = 0.0
	_client_timeout_shown = false
	_client_heartbeat_elapsed_s = 0.0
	_client_retry_count = 0
	_client_retry_delay_s = CLIENT_RECONNECT_INITIAL_DELAY_S
	_client_reconnect_remaining_s = -1.0
	_configure_enet_peer(_client_peer.get_peer(1))
	_show_client_status("Connected. Waiting for the host to spawn your player…")


func _on_client_connection_failed() -> void:
	_schedule_client_reconnect(
		(
			"Could not connect to %s:%d. Start the host and allow UDP %d through its firewall."
			% [_client_host, _client_port, _client_port]
		)
	)


func _on_client_server_disconnected() -> void:
	_schedule_client_reconnect("The host connection was interrupted.")


func _client_transport_is_connected() -> bool:
	return (
		_client_peer != null
		and multiplayer.multiplayer_peer == _client_peer
		and _client_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	)


func _schedule_client_reconnect(reason: String) -> void:
	if _client_closing or _client_reconnect_remaining_s >= 0.0:
		return
	_client_connected = false
	_client_timeout_shown = false
	# Before the close below, which frees the body the screen hangs from.
	var stays := arena.run_restart.park_on_drop(_client_peer_id)
	_close_client_peer()
	if stays:
		_hide_client_status()
		return
	var delay := minf(_client_retry_delay_s, CLIENT_RECONNECT_MAX_DELAY_S)
	_client_reconnect_remaining_s = delay
	_client_retry_count += 1
	_client_retry_delay_s = minf(delay * 2.0, CLIENT_RECONNECT_MAX_DELAY_S)
	_show_client_status("%s\nRetrying in %.0fs…" % [reason, ceilf(delay)])


func _service_client_heartbeat(delta: float) -> void:
	_client_heartbeat_elapsed_s += maxf(0.0, delta)
	if _client_heartbeat_elapsed_s < ENET_HEARTBEAT_INTERVAL_S:
		return
	_client_heartbeat_elapsed_s = 0.0
	if _client_peer == null or not _client_transport_is_connected():
		return
	_configure_enet_peer(_client_peer.get_peer(1))
	var remote := _client_peer.get_peer(1)
	if remote != null:
		remote.ping()


func _service_server_heartbeat(delta: float) -> void:
	_server_heartbeat_elapsed_s += maxf(0.0, delta)
	if _server_heartbeat_elapsed_s < ENET_HEARTBEAT_INTERVAL_S:
		return
	_server_heartbeat_elapsed_s = 0.0
	if not multiplayer.has_multiplayer_peer():
		return
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer == null:
		return
	for peer_id in multiplayer.get_peers():
		var remote := peer.get_peer(int(peer_id))
		if remote == null:
			continue
		_configure_enet_peer(remote)
		remote.ping()


static func _configure_enet_peer(peer: ENetPacketPeer) -> void:
	if peer == null:
		return
	peer.set_timeout(ENET_TIMEOUT_LIMIT_MS, ENET_TIMEOUT_MIN_MS, ENET_TIMEOUT_MAX_MS)


func _pause_remote_arena() -> void:
	if arena != null:
		# SceneMultiplayer can detach the peer before it emits
		# `server_disconnected`. Stop authority checks before the next physics
		# tick; otherwise every replicated child asks the now-empty API for its
		# unique ID while the status panel is explaining the disconnect.
		arena.process_mode = Node.PROCESS_MODE_DISABLED
		# Do not free the old replicated body while SceneMultiplayer is still
		# attached. That makes the client emit a local despawn for a net id the
		# replication table may already have dropped, which is the source of
		# `on_despawn_receive ... ERR_UNAUTHORIZED` during reconnects. The body is
		# removed in `_close_client_peer` immediately after the API is detached.


func _resume_remote_arena() -> void:
	if arena != null:
		arena.process_mode = Node.PROCESS_MODE_INHERIT


func _close_client_peer() -> void:
	if _client_closing:
		return
	_client_closing = true
	_pause_remote_arena()
	var peer := _client_peer
	var stale_player: PlayerActor = null
	if arena != null and _client_peer_id > 0:
		stale_player = arena.actor_for_peer(_client_peer_id)
		# A reconnect gets a new peer id, so a snapshot held for the old one can
		# never apply.
		arena.run_state._forget_pending_snapshot_for(_client_peer_id)
	# Detach SceneMultiplayer before freeing the old replicated body. Any late
	# despawn from the previous connection must not be matched against the new
	# connection's replication table, and freeing after detachment cannot produce
	# a second network despawn packet for the stale net id.
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer = null
	if stale_player != null and is_instance_valid(stale_player):
		stale_player.queue_free()
	if peer != null:
		peer.close()
	_client_peer = null
	_client_peer_id = 0
	_client_closing = false


func _show_client_status(message: String) -> void:
	if _client_status_layer == null:
		_client_status_layer = CanvasLayer.new()
		_client_status_layer.name = "ClientConnectionStatus"
		_client_status_layer.layer = 200
		var panel := ColorRect.new()
		panel.name = "Panel"
		panel.position = Vector2(24.0, 24.0)
		panel.size = Vector2(820.0, 104.0)
		panel.color = UITokens.GROUND_PANEL
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_client_status_layer.add_child(panel)
		_client_status = Label.new()
		_client_status.name = "Message"
		_client_status.position = Vector2(18.0, 12.0)
		_client_status.size = Vector2(784.0, 80.0)
		_client_status.add_theme_font_size_override("font_size", UITokens.FONT_LABEL)
		_client_status.add_theme_color_override("font_color", UITokens.INK)
		_client_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_client_status_layer.add_child(_client_status)
		add_child(_client_status_layer)
	_client_status.text = message
	_client_status_layer.visible = true


func _hide_client_status() -> void:
	if _client_status_layer != null:
		_client_status_layer.visible = false


func _on_peer_connected(peer_id: int) -> void:
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer != null:
		_configure_enet_peer(peer.get_peer(peer_id))
	if not arena.run_restart.hold(peer_id):
		_admit_peer(peer_id)


func _admit_peer(peer_id: int) -> void:
	# The playground loadout is a local host/bot convenience. Do not silently
	# grant it to a remote player whose client was not launched with the flag.
	var body := arena.floor_spawner.spawn_player(peer_id)
	if body != null:
		OracleLink.add_hosted_actor(body.actor_id)
	arena.sync_floor_to_peer(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	arena.run_restart.forget(peer_id)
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
