class_name RunRestart
extends Node

## What a dedicated host does after its run ends, and what its clients do about it
## (#1322). A dedicated host never reloads its scene, so the run that replaces an
## ended one has to start in place: the first player to restart starts one shared
## run on floor zero, and everyone else stays on Game Over until they choose to
## come back, which is an ordinary late join (D-JOIN).
##
## Host side, only after `enable`: `hold` keeps a joiner out while the run it would
## enter is over, about to be, or not built yet. The next run starts only once the
## old one's `run_ended` is acknowledged (D-RUN, D-WHEEL); no wait on this side
## ever starts one instead. The bound a held player sees is their own client's
## (`GameBootstrap.CLIENT_SPAWN_GIVE_UP_S`).
##
## Client side: the Game Over screen is a child of the body, and the next run takes
## the body away. The host says so first, and the client moves the screen out from
## under it. Both RPCs resolve by this node's path, the same on every peer.

## A held player may come in: spawn their body and sync the floor to them.
signal admit_peer(peer_id: int)

## IDLE: the current run takes joiners. AWAIT_CLOSE: it ended and someone wants the
## next one. LOADING: the next one has started and floor zero is on its way.
enum State { IDLE, AWAIT_CLOSE, LOADING }

const FIRST_FLOOR := 0
const LAYER_PATH := "GameOverLayer"
const SCREEN_PATH := "GameOverLayer/GameOverScreen"
const STREAM_PATH := "PredictedStateSynchronizer"
## How often a host that cannot start the next run says so. Tuning.
const WAIT_LOG_EVERY_MS := 20000
const HOLD_RUN_ENDED := "run_ended"
const HOLD_WIPE_PENDING := "wipe_pending"
const HOLD_LOADING := "loading"

var _launch_seed := 0
var _state := State.IDLE
var _load_failed := false
## Peers with no body who asked to play, `peer_id -> when it was held`, in the
## order they came.
var _waiting: Dictionary[int, int] = {}
## Peers still connected on an ended run's Game Over screen, as a set. Their bodies
## are gone and nothing about the current run is sent to them.
var _parked: Dictionary[int, bool] = {}
## When the wait for the old run's close began, and when it was last logged; -1
## between waits. Kept across a held player's reconnects, which are more frequent
## than the log.
var _wait_started_ms := -1
var _wait_logged_ms := -1

## Client only: this host leaves Game Over to the player, so a drop must too.
var _host_holds := false
## Client only: the screen has been moved out from under the body.
var _is_parked := false


func _ready() -> void:
	set_process(false)


func _arena() -> Arena:
	return get_parent() as Arena


# --- the host ----------------------------------------------------------------


## Turns the host side on. `launch_seed` is the launch's own `--seed`, so a fixed
## one stays fixed and 0 still draws a fresh seed for every run.
func enable(launch_seed: int) -> void:
	_launch_seed = launch_seed
	_arena().floor_loader.floor_load_failed.connect(_on_floor_load_failed)
	set_process(true)


## Keeps a peer that just connected out of a run it must not enter, and answers
## whether it did. A held peer comes back through `admit_peer`.
func hold(peer_id: int) -> bool:
	var reason := _hold_reason()
	if reason.is_empty():
		return false
	_waiting[peer_id] = _now_ms()
	print(hold_log_line(peer_id, reason, _arena().run_state.run_id))
	if _state == State.LOADING and _load_failed:
		_retry_load(peer_id)
	return true


## A peer went away: it is neither waiting nor on Game Over here any more.
func forget(peer_id: int) -> void:
	_parked.erase(peer_id)
	if not _waiting.has(peer_id):
		return
	print(left_log_line(peer_id, _now_ms() - _waiting[peer_id], _arena().run_state.run_id))
	_waiting.erase(peer_id)


## Whether `peer_id` is connected but not in the current run, so nothing about that
## run is its to receive.
func is_withheld(peer_id: int) -> bool:
	return _waiting.has(peer_id) or _parked.has(peer_id)


## `is_withheld` for a node somewhere under an arena, false for one outside any.
static func withholds(node: Node, peer_id: int) -> bool:
	var arena := Arena.containing(node)
	return arena != null and arena.run_restart.is_withheld(peer_id)


## The run just ended: tells every player in it that Game Over is theirs to leave.
func announce_end() -> void:
	if not is_processing():
		return
	for body: PlayerActor in _player_bodies():
		if _arena().run_state._peer_is_connected(body.owner_peer_id):
			_hold_game_over.rpc_id(body.owner_peer_id)


func _process(_delta: float) -> void:
	match _state:
		State.IDLE:
			_service_idle()
		State.AWAIT_CLOSE:
			_service_close()
		State.LOADING:
			if _arena().is_floor_loaded():
				_admit_waiting()


func _hold_reason() -> String:
	if not is_processing():
		return ""
	if _state == State.LOADING:
		return HOLD_LOADING
	if not _arena().run_state.is_active():
		return HOLD_RUN_ENDED
	return HOLD_WIPE_PENDING if _arena().game_over.is_wipe_pending() else ""


func _service_idle() -> void:
	if _waiting.is_empty():
		return
	if not _arena().run_state.is_active():
		_state = State.AWAIT_CLOSE
	elif not _arena().game_over.is_wipe_pending():
		_admit_waiting()


func _service_close() -> void:
	if _waiting.is_empty():
		_state = State.IDLE
	elif _is_close_acknowledged():
		_begin()
	else:
		_log_wait()


## The old run is closed at the oracle, or there is none to close it with. Read off
## the buffer rather than `OracleLink.terminal_frames_unacked`, which answers false
## for a dropped socket.
func _is_close_acknowledged() -> bool:
	if not OracleLink.is_active():
		return true
	return (
		_arena().game_over.close_enqueued
		and not OracleLink.buffer().has_pending_of_type([ContractLinkChecks.TYPE_RUN_ENDED])
	)


## A close that never reached the buffer cannot be acknowledged, so that is said at
## once: only restarting the host gets past it.
func _log_wait() -> void:
	var now := _now_ms()
	var arena := _arena()
	var entering := _wait_started_ms < 0
	if entering:
		_wait_started_ms = now
		_wait_logged_ms = now
	var due := now - _wait_logged_ms >= WAIT_LOG_EVERY_MS
	if due:
		_wait_logged_ms = now
	var elapsed := now - _wait_started_ms
	if not arena.game_over.close_enqueued:
		if entering or due:
			print(close_not_enqueued_log_line(arena.run_state.run_id, elapsed, _waiting.size()))
	elif due:
		print(waiting_log_line(arena.run_state.run_id, elapsed, _waiting.size()))


## The next run. Reached once per run: it leaves AWAIT_CLOSE.
func _begin() -> void:
	var arena := _arena()
	var old_run := arena.run_state.run_id
	_wait_started_ms = -1
	_wait_logged_ms = -1
	_retire_bodies()
	arena._reset_for_new_run()
	arena.run_state.replacement_ordinal += 1
	arena.run_state.start_run(_launch_seed, false, arena.run_state.origin_joiners_enabled)
	arena.floor_loader.reset_for_new_run(arena.run_state.run_seed)
	print(
		begin_log_line(
			old_run,
			arena.run_state.run_id,
			arena.run_state.run_seed,
			_waiting.size(),
			_parked.size()
		)
	)
	_load_failed = false
	_state = State.LOADING
	arena.floor_loader.load_floor(FIRST_FLOOR)


## Takes every body of the ended run out of the arena: one left in it would keep
## the floor uncleared and count as a player. Its owner is told first, on the same
## reliable channel the despawn follows. Out of the tree at once, not at the end of
## the frame, so nothing in the new run can find it.
func _retire_bodies() -> void:
	var arena := _arena()
	for body: PlayerActor in _player_bodies():
		var peer_id := body.owner_peer_id
		if arena.run_state._peer_is_connected(peer_id):
			_parked[peer_id] = true
			_park_game_over.rpc_id(peer_id, body.game_over_reason, arena.floor_index)
		arena.despawn_player(peer_id)
		arena.actors.remove_child(body)


func _player_bodies() -> Array[PlayerActor]:
	var bodies: Array[PlayerActor] = []
	for child: Node in _arena().actors.get_children():
		if child is PlayerActor:
			bodies.append(child as PlayerActor)
	return bodies


func _admit_waiting() -> void:
	_state = State.IDLE
	var admitted := _waiting.keys()
	_waiting.clear()
	for peer_id: int in admitted:
		print(admit_log_line(peer_id, _arena().run_state.run_id))
		admit_peer.emit(peer_id)


func _on_floor_load_failed(_reason: String) -> void:
	if _state != State.LOADING:
		return
	_load_failed = true
	print(load_failed_log_line(_arena().run_state.run_id, _arena().last_floor_error()))


func _retry_load(peer_id: int) -> void:
	var arena := _arena()
	_load_failed = false
	print(load_retry_log_line(arena.run_state.run_id, peer_id, arena.last_floor_error()))
	arena.floor_loader.load_floor(FIRST_FLOOR)


# --- the client --------------------------------------------------------------

## Also stops the body's own stream to the host. The run is over, so it has nothing
## left to say, and a packet still in flight when the host takes the body away would
## name a node the host no longer has.
@rpc("authority", "call_remote", "reliable")
func _hold_game_over() -> void:
	_host_holds = true
	var body := _arena().actor_for_peer(multiplayer.get_unique_id())
	if body != null:
		(body.get_node(STREAM_PATH) as MultiplayerSynchronizer).public_visibility = false


@rpc("authority", "call_remote", "reliable")
func _park_game_over(reason: String, floor: int) -> void:
	_park(multiplayer.get_unique_id(), reason, floor)


## Whether this client's Game Over screen now stands on its own.
func is_parked() -> bool:
	return _is_parked


## The connection dropped. True when the player stays on Game Over instead of
## reconnecting, which is so once the host has ended their run.
func park_on_drop(peer_id: int) -> bool:
	if _host_holds and not _is_parked:
		var body := _arena().actor_for_peer(peer_id)
		_park(peer_id, body.game_over_reason if body != null else "", _arena().floor_index)
	return _is_parked


## Moves the Game Over layer from the body to the node that owns the arena, opening
## the screen first when the terminal flag has not replicated yet.
func _park(peer_id: int, reason: String, floor: int) -> void:
	var arena := _arena()
	var body := arena.actor_for_peer(peer_id)
	if body == null or _is_parked:
		return
	var screen := body.get_node(SCREEN_PATH) as GameOverScreen
	if not screen.is_open():
		screen.open(body, reason, floor, arena.floor_state.floor_name())
	body.get_node(LAYER_PATH).reparent(arena.get_parent())
	_is_parked = true


# --- the log -----------------------------------------------------------------


static func hold_log_line(peer_id: int, reason: String, run_id: String) -> String:
	return "run-restart: hold peer=%d reason=%s run=%s" % [peer_id, reason, run_id]


static func waiting_log_line(run_id: String, elapsed_ms: int, waiting: int) -> String:
	return (
		"run-restart: waiting run=%s elapsed_ms=%d run_ended=unacked peers=%d"
		% [run_id, elapsed_ms, waiting]
	)


static func close_not_enqueued_log_line(run_id: String, elapsed_ms: int, waiting: int) -> String:
	return (
		(
			"run-restart: close_not_enqueued run=%s run_ended was never enqueued; "
			+ "link_active=%s close_enqueued=false elapsed_ms=%d peers=%d"
		)
		% [run_id, OracleLink.is_active(), elapsed_ms, waiting]
	)


static func left_log_line(peer_id: int, elapsed_ms: int, run_id: String) -> String:
	return "run-restart: left peer=%d elapsed_ms=%d run=%s" % [peer_id, elapsed_ms, run_id]


static func begin_log_line(
	old_run: String, new_run: String, seed: int, waiting: int, parked: int
) -> String:
	return (
		"run-restart: begin old_run=%s run=%s seed=%d waiting=%d parked=%d"
		% [old_run, new_run, seed, waiting, parked]
	)


static func load_failed_log_line(run_id: String, error: String) -> String:
	return "run-restart: load_failed run=%s error=%s" % [run_id, error]


static func load_retry_log_line(run_id: String, peer_id: int, error: String) -> String:
	return "run-restart: load_retry run=%s peer=%d after=%s" % [run_id, peer_id, error]


static func admit_log_line(peer_id: int, run_id: String) -> String:
	return "run-restart: admit peer=%d run=%s" % [peer_id, run_id]


func _now_ms() -> int:
	return Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
