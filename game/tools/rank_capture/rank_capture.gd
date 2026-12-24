extends Node

## RFC 0021 B4 capture harness (#1290): one encounter of a ranked floor document, in the
## real arena, for a movie of how its ranks look. The document is checked against the
## contract and built as the loader builds one; nothing in it is changed. A bundled floor
## carries no ranks and no launch switch takes a document, so the game itself cannot show
## this without a live oracle. No shipped scene may reference this script or its scene.
##
## Arguments after `--`:
##   --doc=<absolute path>   the floor document
##   --encounter=<id>        the encounter to stand in front of
##   --shot=<shot>           stand     below the first body, outside its strike reach
##                                     (default)
##                           target    close above it, so the strike aims at it and the
##                                     battle bar names it
##                           observe   above it, outside its reach, then the real
##                                     observe verb on it
##                           big-blow  close below it, so it prepares its own big blow
##                           clash     close below it, then a real strike it counters:
##                                     the run seed is moved to one that draws a counter
##   --angle=<degrees>       where the player stands around the first body, clockwise from
##                           its right, in place of the clearest spot on the shot's side
##   --gap=<px>              edge to edge from the first body, in place of the shot's own
##   --touch                 the phone surfaces, as anywhere else

const SHOTS: Array[String] = ["stand", "target", "observe", "big-blow", "clash"]
## Edge to edge: just past the strike's reach, and inside it.
const OUTSIDE_PX := 12.0
const CLOSE_GAP_PX := 40.0
const SPOT_ANGLES := 25
## Late enough that the camera has settled on the player.
const ACT_FRAME := 30
const SEED_LIMIT := 5000

var _arena: Arena
var _player: PlayerActor
var _focus: EnemySquare
var _shot := SHOTS[0]
var _angle := INF
var _gap := INF
var _frame := 0


func _ready() -> void:
	var path := ""
	var encounter := ""
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--doc="):
			path = argument.trim_prefix("--doc=")
		elif argument.begins_with("--encounter="):
			encounter = argument.trim_prefix("--encounter=")
		elif argument.begins_with("--shot="):
			_shot = argument.trim_prefix("--shot=")
		elif argument.begins_with("--angle="):
			_angle = deg_to_rad(argument.trim_prefix("--angle=").to_float())
		elif argument.begins_with("--gap="):
			_gap = argument.trim_prefix("--gap=").to_float()
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary or not SHOTS.has(_shot):
		_fail("needs a readable --doc and a --shot out of %s" % [SHOTS])
		return
	var errors := ContractLoader.validate("floor", parsed)
	if not errors.is_empty():
		_fail("%s breaks the floor contract: %s" % [path, errors[0]])
		return
	_stage(parsed, encounter)


func _physics_process(_delta: float) -> void:
	if _focus == null:
		return
	_frame += 1
	if _frame != ACT_FRAME:
		return
	print("rank_capture: big_blow_tell=%s" % _focus.big_blow_tell)
	if _shot == "observe":
		_player.request_battle_action("observe", _focus)
		print("rank_capture: observed=%s" % _focus.is_observed_by(_player.actor_id))
	elif _shot == "clash":
		_seed_a_counter()
		_player.request_battle_action("strike", _focus)


## The odds and the draw stay the game's own; only the seed of the stream is chosen.
func _seed_a_counter() -> void:
	var odds := Clash.chances(_focus.archetype, _focus, _player)
	for candidate: int in range(1, SEED_LIMIT):
		_arena.run_state.run_seed = candidate
		var stream := _player.verb_controller.resolution_rng("clash", _focus.actor_id)
		if Clash.draw(odds, stream) == Clash.COUNTER:
			print("rank_capture: run_seed=%d" % candidate)
			return
	_fail("no seed draws a counter from %s" % _focus.actor_id)


func _stage(doc: Dictionary, encounter: String) -> void:
	GameBootstrap.suppress_intro = true
	_arena = load("res://scenes/arena.tscn").instantiate()
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_arena.clash_enabled = true
	_arena.run_state.start_run(int(doc["seed"]), false, false)
	_arena.build_floor(doc)
	var bodies: Array[EnemySquare] = []
	for child: Node in _arena.actors.get_children():
		if child is EnemySquare and (child as EnemySquare).encounter == encounter:
			bodies.append(child as EnemySquare)
	if bodies.is_empty():
		_fail("no body of encounter '%s'" % encounter)
		return
	_player = _arena.floor_spawner.spawn_player(multiplayer.get_unique_id()) as PlayerActor
	_focus = bodies[0]
	_player.global_position = _spot(bodies)
	for body: EnemySquare in bodies:
		print("rank_capture: %s rank=%s spends=%s" % [body.actor_id, body.rank, body.spends])


## Where the player stands: at the shot's distance from the first body and on the shot's
## side of it, inside its room and as far from every other body as that arc allows.
func _spot(bodies: Array[EnemySquare]) -> Vector2:
	var close := _shot in ["target", "big-blow", "clash"]
	var side := -1.0 if _shot in ["target", "observe"] else 1.0
	var gap := CLOSE_GAP_PX if close else _focus.strike_reach_px() + OUTSIDE_PX
	if is_finite(_gap):
		gap = _gap
	var radius := gap + _focus.half_extent() + _player.half_extent()
	var room := _arena.current_room_rect_px(_focus.global_position).grow(-_player.half_extent())
	var best := Vector2.INF
	var best_clear := 0.0
	var angles: Array[float] = []
	if is_finite(_angle):
		angles.append(_angle)
	else:
		for index: int in SPOT_ANGLES:
			angles.append(side * PI * index / (SPOT_ANGLES - 1))
	for angle: float in angles:
		var at := _focus.global_position + Vector2.from_angle(angle) * radius
		var clear := INF
		for body: EnemySquare in bodies:
			if body != _focus:
				clear = minf(clear, body.global_position.distance_to(at))
		if room.has_point(at) and clear > best_clear:
			best_clear = clear
			best = at
	if not best.is_finite():
		_fail("no room to stand by %s" % _focus.actor_id)
		return _focus.global_position
	return best


func _fail(reason: String) -> void:
	push_error("rank_capture: %s" % reason)
	get_tree().quit(1)
