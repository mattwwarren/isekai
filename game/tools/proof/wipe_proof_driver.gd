extends Node

## Drives one process of `scripts/wipe-proof.sh` (#1322). The script owns the
## scenarios; this node only publishes what its process sees and does what it is
## told, through two small files in the directory `WIPE_PROOF_DIR` names:
## `<role>.state`, `key=value` lines rewritten every `POLL_S`, and `<role>.cmd`,
## one `<number> <verb> [argument]` line. A command runs once, when its number is
## higher than the last one run, and `last_cmd` in the state says it did.
##
## It uses only what the game had before #1322, so the same harness runs against
## the unfixed game. `RunRestart` is looked up by path and may be absent, and what
## #1319 added to `OriginScreen` is read through `get()` and `call()`.

const POLL_S := 0.05
## One walk is every direction in turn, so a wall on one side cannot pin it.
const WALK_ACTIONS: Array[String] = ["move_right", "move_down", "move_left", "move_up"]
const WALK_LEG_S := 0.4
const LETHAL := 100000.0
const KILLER := "enemy:wipe-proof"

var _dir := OS.get_environment("WIPE_PROOF_DIR")
var _role := OS.get_environment("WIPE_PROOF_ROLE")
var _elapsed := 0.0
var _last_cmd := 0
var _walk_left_s := 0.0
## Authority only: how far each peer's body has moved since the last `mark`.
var _travel: Dictionary[int, float] = {}
var _last_at: Dictionary[int, Vector2] = {}
var _arrivals_in_beat := 0
var _watched_api: MultiplayerAPI = null


func _ready() -> void:
	if _dir.is_empty() or _role.is_empty():
		push_error("wipe-proof: WIPE_PROOF_DIR and WIPE_PROOF_ROLE must be set")
		get_tree().quit(2)


func _process(delta: float) -> void:
	_service_walk(delta)
	var game := _game()
	if game != null and game.is_headless_server():
		_watch_host(game)
	_elapsed += delta
	if _elapsed < POLL_S:
		return
	_elapsed = 0.0
	_run_command(game)
	_publish(game)


## The running game, or null while a scene is loading or a client is restarting.
func _game() -> GameBootstrap:
	var game := get_tree().current_scene as GameBootstrap
	if game == null or game.arena == null or not game.arena.is_node_ready():
		return null
	return game


# --- commands ----------------------------------------------------------------


func _run_command(game: GameBootstrap) -> void:
	var text := FileAccess.get_file_as_string("%s/%s.cmd" % [_dir, _role]).strip_edges()
	var words := text.split(" ", false)
	if words.size() < 2 or int(words[0]) <= _last_cmd:
		return
	if not _perform(game, words[1], words[2] if words.size() > 2 else ""):
		return
	_last_cmd = int(words[0])
	print("wipe-proof: role=%s did=%s at_ms=%d" % [_role, text, _now_ms()])


## False when the process is not ready for the command yet; it is tried again on
## the next poll, so nothing acts before its body and floor exist.
func _perform(game: GameBootstrap, verb: String, argument: String) -> bool:
	if game == null:
		return false
	var done := true
	match verb:
		"down":
			done = _down(game.arena, int(argument))
		"clear":
			done = _clear_floor(game.arena)
		"mark":
			_travel.clear()
		"let_go":
			done = _let_go(game)
		"walk":
			done = _start_walk(game)
		"restart":
			done = _restart()
		"choose":
			done = _choose_loan(game, argument)
		"retry":
			done = _retry_loan_check(game)
		"drop":
			game.multiplayer.multiplayer_peer.close()
		_:
			push_error("wipe-proof: unknown command %s" % verb)
	return done


func _start_walk(game: GameBootstrap) -> bool:
	if not _is_playing(game):
		return false
	_walk_left_s = WALK_LEG_S * WALK_ACTIONS.size()
	return true


func _restart() -> bool:
	var screen := _open_game_over_screen()
	if screen == null:
		return false
	screen.restart()
	return true


## The authority lands a killing blow, which downs a player (D-DOWNED). The
## owner's own let go is what turns it into a death.
func _down(arena: Arena, peer_id: int) -> bool:
	var body := arena.actor_for_peer(peer_id)
	if body == null or not arena.is_floor_loaded():
		return false
	body.take_damage(LETHAL, KILLER)
	return true


## Every hostile talked round rather than killed (D-SOCIAL counts both): a
## client frees a corpse on its own fade clock, and the authority's later despawn
## of it logs an engine error that has nothing to do with a wipe.
func _clear_floor(arena: Arena) -> bool:
	if not arena.is_floor_loaded():
		return false
	for child in arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).disposition = 1.0
	return true


func _let_go(game: GameBootstrap) -> bool:
	var body := _own_body(game)
	if body == null or not body.is_downed:
		return false
	game.arena.turn_controller.request_downed_action.rpc_id(1, body.actor_id, DownedResolver.LET_GO)
	return true


## `<leaning>,<rite>`, both halves in one frame.
func _choose_loan(game: GameBootstrap, argument: String) -> bool:
	var screen := _origin_screen(game)
	if screen == null or not screen.is_open():
		return false
	var halves := argument.split(",")
	if halves.size() != 2 or not screen.choose(halves[0]) or not screen.choose(halves[1]):
		push_error("wipe-proof: the starting skill %s was not taken" % argument)
	return true


func _retry_loan_check(game: GameBootstrap) -> bool:
	var screen := _origin_screen(game)
	return screen != null and screen.has_method("retry_check") and screen.call("retry_check")


func _service_walk(delta: float) -> void:
	if _walk_left_s <= 0.0:
		return
	_walk_left_s -= delta
	var leg := clampi(int(_walk_left_s / WALK_LEG_S), 0, WALK_ACTIONS.size() - 1)
	for index: int in WALK_ACTIONS.size():
		if index == leg and _walk_left_s > 0.0:
			Input.action_press(WALK_ACTIONS[index])
		else:
			Input.action_release(WALK_ACTIONS[index])


# --- what the process sees ---------------------------------------------------


func _watch_host(game: GameBootstrap) -> void:
	if _watched_api != game.multiplayer:
		_watched_api = game.multiplayer
		_watched_api.peer_connected.connect(_on_host_peer_connected)
	for child in game.arena.actors.get_children():
		var body := child as PlayerActor
		if body == null:
			continue
		var peer_id := body.owner_peer_id
		if _last_at.has(peer_id):
			var moved := body.global_position.distance_to(_last_at[peer_id])
			_travel[peer_id] = _travel.get(peer_id, 0.0) + moved
		_last_at[peer_id] = body.global_position


func _on_host_peer_connected(_peer_id: int) -> void:
	var game := _game()
	if game != null and game.arena.game_over._death_armed:
		_arrivals_in_beat += 1


func _publish(game: GameBootstrap) -> void:
	var state := {"last_cmd": _last_cmd, "ready": int(game != null)}
	if game != null:
		if game.is_headless_server():
			_add_host_state(state, game)
		else:
			_add_client_state(state, game)
	var lines := PackedStringArray()
	for key: String in state:
		lines.append("%s=%s" % [key, state[key]])
	var path := "%s/%s.state" % [_dir, _role]
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return
	file.store_string("\n".join(lines) + "\n")
	file.close()
	DirAccess.rename_absolute(path + ".tmp", path)


func _add_host_state(state: Dictionary, game: GameBootstrap) -> void:
	var arena := game.arena
	state["port"] = game.listen_port
	state["run_id"] = arena.run_state.run_id
	state["active"] = int(arena.run_state.is_active())
	state["floor"] = arena.floor_index
	state["floor_loaded"] = int(arena.is_floor_loaded())
	state["floor_cleared"] = int(arena.is_floor_cleared())
	state["beat"] = int(arena.game_over._death_armed)
	state["arrivals_in_beat"] = _arrivals_in_beat
	state["link"] = int(OracleLink.is_active() and OracleLink._peer != null)
	state["restart_node"] = int(arena.get_node_or_null("RunRestart") != null)
	var bodies := 0
	for child in arena.actors.get_children():
		var body := child as PlayerActor
		if body == null or body.is_queued_for_deletion():
			continue
		bodies += 1
		state["body_%d" % body.owner_peer_id] = _condition(body)
		state["travel_%d" % body.owner_peer_id] = int(_travel.get(body.owner_peer_id, 0.0))
		state["skills_%d" % body.owner_peer_id] = SkillLedger.skills_for(body.actor_id).size()
		state["pending_%d" % body.owner_peer_id] = int(arena.run_state._origin_pending_for(body))
	state["bodies"] = bodies
	var upgrades := 0
	for upgrade_level: int in arena.run_state.upgrade_levels.values():
		upgrades += upgrade_level
	state["upgrades"] = upgrades


func _add_client_state(state: Dictionary, game: GameBootstrap) -> void:
	var connected := game._client_connected
	state["connected"] = int(connected)
	state["peer"] = game._client_peer_id if connected else 0
	var body := _own_body(game)
	state["body"] = _condition(body) if body != null else "none"
	state["playing"] = int(_is_playing(game))
	state["floor"] = game.arena.floor_index
	state["floor_loaded"] = int(game.arena.is_floor_loaded())
	state["game_over"] = int(_open_game_over_screen() != null)
	var screen := _origin_screen(game)
	if screen == null:
		state["prompt"] = "none"
	else:
		state["prompt"] = "open" if screen.is_open() else "closed"
	state["loan"] = _loan_phase(screen)


## Where an open starting-skill prompt stands, or `none`.
static func _loan_phase(screen: OriginScreen) -> String:
	if screen == null or not screen.is_open():
		return "none"
	if screen.get("_overdue") == true:
		return "overdue"
	if not screen._awaiting_result:
		return "choosing"
	return "checking" if screen.get("_check_sent") == true else "waiting"


static func _condition(body: PlayerActor) -> String:
	if body.is_game_over:
		return "game_over"
	if body.is_dead:
		return "dead"
	return "downed" if body.is_downed else "living"


func _own_body(game: GameBootstrap) -> PlayerActor:
	if not game._client_connected:
		return null
	return game.arena.actor_for_peer(game._client_peer_id)


func _origin_screen(game: GameBootstrap) -> OriginScreen:
	var body := _own_body(game)
	return body._origin_screen() if body != null else null


func _is_playing(game: GameBootstrap) -> bool:
	var body := _own_body(game)
	return (
		body != null
		and not body.is_downed
		and not body.is_dead
		and not body.is_game_over
		and game.arena.is_floor_loaded()
	)


## Searched for rather than read off the body, because the screen may have been
## moved out of a body that is gone.
func _open_game_over_screen() -> GameOverScreen:
	for node in get_tree().root.find_children("*", "Control", true, false):
		if node is GameOverScreen and (node as GameOverScreen).visible:
			return node as GameOverScreen
	return null


func _now_ms() -> int:
	return Time.get_ticks_msec()  # wall-clock: presentation, a proof log's stamp
