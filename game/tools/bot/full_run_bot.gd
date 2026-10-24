class_name FullRunBot
extends Node

## A deterministic, bounded player for the game's integration path.
##
## This is intentionally a policy bot rather than a test-only shortcut. It
## walks the room graph using the geometry `FloorBuilder` produced, attacks
## through `PlayerActor.request_battle_action()`, accepts the real event and
## level-up screens, and lets stairs perform the floor transition. The current
## policy is deliberately blunt: visit every room, spend every legal fight on
## strike, and prefer the strength upgrade. That is the useful assertion for
## this slice of the game — the run can be completed by a reproducible path
## even while conversation remains a separate, model-backed test surface.

signal finished(success: bool, reason: String)

const DEFAULT_FRAMES := 18000
const DEFAULT_SEED := 1
const DEFAULT_FLOORS := 3
const ROOM_EPSILON_PX := 64.0
## Close enough that the body's 24px box overlaps a trigger's one-tile box
## (they overlap under 28px apart on each axis). It has to be under a board step
## (`PlayerActor.TURN_MOVE_STEP_PX`): nothing but the next step carries the body
## on, so a radius a step wide can park it a whole step short of the trigger.
const TRIGGER_EPSILON_PX := 24.0
const AXIS_TIE_PX := 8.0
## How far off an axis the body may be and still count as lined up with it, for a
## drive whose destination is not on the room-centre grid. A step moves the body
## `PlayerActor.TURN_MOVE_STEP_PX`, so an offset between `AXIS_TIE_PX` and half a
## step is overshot to the other side by the step that tries to close it, and the
## body oscillates across the destination for ever. Half a step always converges.
## Used for the stairs up, which stand in the entry room's corner (#772).
const STEP_ALIGN_PX := PlayerActor.TURN_MOVE_STEP_PX * 0.5
const DODGE_LEAD_MS := 180.0
const MOVE_LEFT_ACTION := "move_left"
const MOVE_RIGHT_ACTION := "move_right"
const MOVE_UP_ACTION := "move_up"
const MOVE_DOWN_ACTION := "move_down"

## Arena.evaluate_floor_clear() (arena.gd:139) only runs on the fixed physics
## tick; this bot ticks on the variable _process tick (#201). A frame can
## legitimately see "nothing left standing, arena not yet flagged clear" —
## this is how many of the bot's own frames the arena gets to catch up before
## the run is declared genuinely stuck.
##
## The count is of _process ticks, not physics ticks, so it is a margin rather
## than a guarantee: under load the fixed-step accumulator can run no physics
## step across several process frames. Counting real physics ticks would stop
## the grace test from driving _play_current_floor() directly without a tree
## tick, so the margin is sized generously instead (a few physics ticks even at
## a badly degraded process:physics ratio) and stays far inside every run's
## frame budget.
const FLOOR_CLEAR_GRACE_FRAMES := 20

## Sibling to FLOOR_CLEAR_GRACE_FRAMES, for a different failure shape (#370):
## _walk_route()'s "arrived" check is a one-shot latch (full_run_bot.gd:414-416)
## with no re-verification once cached, and _play_past_the_room_list()'s
## hostile-relocation branch has the same shape (append and retarget, never
## re-verify or bound). Combat between the last drive-to and the post-combat
## check (an intermediate doorway blocker, or a stale movement key held from
## _fight()) can leave the actor short of the target room center in either
## place. Bounded so a genuine navigation dead end fails loud instead of
## silently spending the test's full frame budget, shared by both call sites
## and by _walk_route()'s per-waypoint check (#345) via
## _advance_to_room_or_stall() below.
const ROOM_ARRIVAL_STALL_FRAMES := 180
const STUCK_NAVIGATING := "stuck-navigating"
const STUCK_RELOCATING := "stuck-relocating"
const STUCK_MEDITATING := "meditation-not-fired"
const STUCK_NO_CHECKPOINT := "no-checkpoint"

## How many of the bot's own frames the arena gets to answer once the body stands
## on the checkpoint's centre before the walk is declared a failure (#337).
## `Checkpoint.touch` is a deferred call off a physics `body_entered` edge and the
## refusal is silent, so "nothing happened" is only knowable after a margin. Sized
## like `FLOOR_CLEAR_GRACE_FRAMES`, for the same process-vs-physics-tick reason.
const MEDITATION_GRACE_FRAMES := 20

const MOVE_ACTIONS: Array[String] = [
	MOVE_LEFT_ACTION,
	MOVE_RIGHT_ACTION,
	MOVE_UP_ACTION,
	MOVE_DOWN_ACTION,
]

var actor: PlayerActor = null
var frame_count := DEFAULT_FRAMES
var seed_value := DEFAULT_SEED
var floors_to_clear := DEFAULT_FLOORS
## Guards `_finish()`'s get_tree().quit() — callers that drive this bot inside
## a shared SceneTree (gdUnit4 suites) set this false and observe `finished`
## instead. Defaults true so play_main/scripts/gameplay-test.sh are unchanged.
var quit_on_finish := true
## Opt-in D-ASCENT detour: once this floor is clear, walk to its entry room's
## stairs up and ride them instead of the stairs down. The floor above is one
## the bot has already cleared, so its own ordinary policy walks straight back
## to the stairs down and the run continues where it left off. -1 leaves the
## one-way descent policy alone, which is what every existing caller wants.
var ascend_on_floor := -1
## Opt-in D-MEDITATE detour (#337): once this floor is clear, walk to its
## checkpoint and let the real overlap meditate, so a scripted run reaches the
## restore half of what the downed panel spends. It runs before the stairs, and
## before `ascend_on_floor` on the same floor. -1 leaves the descent policy alone,
## which is what every existing caller wants.
var meditate_on_floor := -1
## The last report `_finish()` built. The JSON line is `scripts/gameplay-test.sh`'s
## seam; this is the one a suite inside the same process can read.
var last_result: Dictionary = {}

var _rng := RandomNumberGenerator.new()
var _frame := 0
var _arena: Arena = null
var _start_floor := -1
var _last_floor := -1
var _target_rooms: Array[String] = []
var _target_index := 0
var _route: Array[String] = []
var _route_index := 0
var _bot_room_id := ""
var _stairs_room_id := ""
var _cleared_floors: Dictionary = {}
var _floors_cleared := 0
var _final_clear_floor := -1
var _events_completed := 0
var _level_ups := 0
var _deaths := 0
var _ascents := 0
var _path: Array[String] = []
var _upgrades: Array[String] = []
var _event_choices: Array[String] = []
var _was_dead := false
## The authority's recorded answer at the false bottom: "" until it leaves ASKED.
var _bottom_answer := ""
var _finished := false
var _floor_clear_grace := 0
var _room_arrival_stall := 0
## Which room the stall counter above is currently counting against. Reset
## the counter whenever the target changes so a stall accrued waiting on one
## room (in either call site) never silently counts toward a different
## room's bound after a retarget (#370 shared-helper reset semantics).
var _room_arrival_target := ""
## Latched by `EventSink.meditate_submitted` for this body on `meditate_on_floor`,
## not by the wall-clock `last_rest_at_ms` (D-WALL).
var _meditated := false
var _meditate_arrival_frames := 0
## Whether the body has stood clear of the checkpoint since the floor cleared.
## `Checkpoint` records a touch only on a `body_entered` edge (unlike `Stairs`, it
## does not re-poll the overlap), so a body already on it has to leave and re-enter.
var _meditate_stepped_off := false


func _ready() -> void:
	_rng.seed = seed_value
	floors_to_clear = maxi(1, floors_to_clear)
	if not EventSink.meditate_submitted.is_connected(_on_meditate_submitted):
		EventSink.meditate_submitted.connect(_on_meditate_submitted)


## `EventSink` is an autoload and outlives this node.
func _exit_tree() -> void:
	if EventSink.meditate_submitted.is_connected(_on_meditate_submitted):
		EventSink.meditate_submitted.disconnect(_on_meditate_submitted)


func _process(_delta: float) -> void:
	if _finished:
		return
	_frame += 1
	if _frame > frame_count:
		_finish(false, "timeout")
		return
	if not _prepare_frame():
		return
	_observe_floor_clears()
	_print_progress()
	if actor.is_game_over:
		_finish(false, "game-over:%s" % actor.game_over_reason)
		return
	_play_frame()


func _prepare_frame() -> bool:
	if actor == null:
		_finish(false, "no-player")
		return false
	_arena = Arena.containing(actor)
	if _arena == null:
		_finish(false, "no-arena")
		return false
	if _start_floor < 0:
		_start_floor = _arena.floor_index
	if not _arena.is_floor_loaded():
		_release_movement()
		return false
	if _arena.floor_index != _last_floor:
		_begin_floor()
	return true


func _print_progress() -> void:
	if _frame % 120 != 0:
		return
	print(
		(
			"FULL_RUN_PROGRESS frame=%d floor=%d pos=%s hp=%.1f pending=%d target=%s waypoint=%s"
			% [
				_frame,
				_arena.floor_index,
				str(actor.global_position),
				actor.hp,
				_arena.run_level_up.pending_for(actor.actor_id),
				_target_rooms[_target_index] if _target_index < _target_rooms.size() else "done",
				_route[_route_index] if _route_index < _route.size() else "done",
			]
		)
	)


func _play_frame() -> void:
	# A downed player answers from the panel (D-DOWNED). The bot always tries to
	# stand back up, through the same request a key or a touch button sends.
	if actor.is_downed:
		_release_movement()
		actor.request_downed_action(DownedResolver.STRUGGLE)
		return
	# A death is reborn by the authority once its beat ends (D-DEATH); there is
	# nothing to choose, so the bot counts it and waits.
	if actor.is_dead:
		if not _was_dead:
			_deaths += 1
		_was_dead = true
		_release_movement()
		return
	if _was_dead:
		_was_dead = false
		_replan_from_current_position()
	if _handle_level_up() or _handle_event_screen() or _handle_bottom() or _handle_account():
		_release_movement()
		return
	# Ahead of the `floors_to_clear` block, not inside the clear one below it: a
	# meditate floor that is also the last floor to clear bumps `_floors_cleared`
	# on its clear frame, so the block under this one would win and the checkpoint
	# would never be visited.
	if (
		meditate_on_floor >= 0
		and not _meditated
		and _arena.is_floor_cleared()
		and _arena.floor_index == meditate_on_floor
	):
		_walk_to_checkpoint()
		return
	if _floors_cleared >= floors_to_clear:
		# A clear is not the end of the playable path: make the bot actually
		# reach the stairs room so the integration run covers stairs and floor
		# loading too. If the trigger already loaded the next floor, the clear has
		# necessarily completed its descent and the bounded run can finish.
		if _arena.floor_index != _final_clear_floor:
			_finish(true, "floors-cleared")
		else:
			_walk_to_stairs()
		return
	if _arena.is_floor_cleared():
		if _ascents == 0 and ascend_on_floor >= 0 and _arena.floor_index == ascend_on_floor:
			_walk_to_stairs_up()
		else:
			_walk_to_stairs()
		return
	_play_current_floor()


## The room path is a pure graph walk. It first uses the tree edges whose
## centers the builder placed in a straight line; loop edges are kept as a
## fallback for hand-authored documents whose embedding does not expose that
## invariant. This means generated floors provide enough information to play
## without hard-coding their room count or layout.
static func room_route(
	floor_doc: Dictionary, room_centers: Dictionary, start_id: String, goal_id: String
) -> Array[String]:
	if start_id.is_empty() or goal_id.is_empty() or not room_centers.has(start_id):
		return []
	if not room_centers.has(goal_id):
		return []
	if start_id == goal_id:
		return [start_id]
	var aligned := _room_adjacency(floor_doc, room_centers, true)
	var route := _bfs(aligned, start_id, goal_id)
	if not route.is_empty():
		return route
	return _bfs(_room_adjacency(floor_doc, room_centers, false), start_id, goal_id)


## The policy visits the entry, every other room in document order, then the
## stairs room last. Walking every room is intentionally a little wasteful: it
## verifies that a generated floor's graph, corridors, spawns, events and ending
## are all reachable without embedding a second list of expected rooms in CI.
##
## Keyed on `stairs_room` rather than the boss, which only a boss floor has
## (D-CADENCE) — the stairs are on every floor, and they are the ending the walk
## is actually checking is reachable.
static func run_room_ids(floor_doc: Dictionary) -> Array[String]:
	var entry_id := ""
	var stairs_id := String(floor_doc.get("stairs_room", ""))
	var ordinary: Array[String] = []
	for room: Dictionary in floor_doc.get("rooms", []):
		var room_id := String(room.get("id", ""))
		if room_id.is_empty():
			continue
		if String(room.get("kind", "")) == FloorState.ENTRY_ROOM_KIND:
			entry_id = room_id
		elif room_id != stairs_id:
			ordinary.append(room_id)
	var result: Array[String] = []
	if not entry_id.is_empty():
		result.append(entry_id)
	result.append_array(ordinary)
	if not stairs_id.is_empty() and not result.has(stairs_id):
		result.append(stairs_id)
	return result


## Select the strength branch when it is actually legal, otherwise take the
## first affordable option. Shop choices arrive before the first floor reward,
## so a strong-arm bot must be able to leave a shop rather than deadlock on a
## choice it cannot pay for.
static func preferred_choice(choices: Array, points: int, embers: int) -> String:
	var fallback := ""
	for choice: Dictionary in choices:
		var id := String(choice.get("id", ""))
		if fallback.is_empty():
			fallback = id
		var affordable := (
			points >= int(choice.get("cost_points", 0))
			and embers >= int(choice.get("cost_embers", 0))
		)
		if affordable and String(choice.get("category", "")) == "strength":
			return id
	for choice: Dictionary in choices:
		var affordable := (
			points >= int(choice.get("cost_points", 0))
			and embers >= int(choice.get("cost_embers", 0))
		)
		if affordable:
			return String(choice.get("id", ""))
	return fallback


func _begin_floor() -> void:
	# A floor index that went down is the ascent having landed. Counted here
	# rather than in `ascend`'s caller because the trigger's return is
	# optimistic — true means the load was set in motion, not that it arrived.
	if _last_floor >= 0 and _arena.floor_index < _last_floor:
		_ascents += 1
	_last_floor = _arena.floor_index
	_stairs_room_id = String(_arena.floor_state.floor_doc.get("stairs_room", ""))
	_target_rooms = run_room_ids(_arena.floor_state.floor_doc)
	_target_index = 0
	_route.clear()
	_route_index = 0
	_bot_room_id = _entry_room_id()
	_floor_clear_grace = 0
	_meditate_arrival_frames = 0
	_meditate_stepped_off = false
	_path.append("floor:%d" % _arena.floor_index)
	print(
		(
			"FULL_RUN_FLOOR floor=%d rooms=%d stairs=%s"
			% [_arena.floor_index, _target_rooms.size(), _stairs_room_id]
		)
	)
	_replan_from_current_position()


func _replan_from_current_position() -> void:
	if _arena == null or _target_rooms.is_empty():
		return
	var nearest := _nearest_room_id(actor.global_position)
	if not nearest.is_empty():
		_bot_room_id = nearest
	_route.clear()
	_route_index = 0


func _play_current_floor() -> void:
	if _target_index >= _target_rooms.size():
		_play_past_the_room_list()
		return
	_floor_clear_grace = 0
	var target_room := _target_rooms[_target_index]
	if _route.is_empty() or String(_route.back()) != target_room:
		_set_route_to(target_room)
		if _route.is_empty():
			_finish(false, "no-route:%s:%s" % [_bot_room_id, target_room])
			return
	if not _walk_route():
		# A hostile can stand at an intermediate doorway, not only in the room
		# being targeted. Clear a reachable blocker while the route is incomplete;
		# this does not turn the bot into a room-wide sweep because the target must
		# already be inside the real strike range.
		var nearby_enemy := _nearest_hostile_in_range()
		if nearby_enemy != null:
			_fight(nearby_enemy)
		return

	var enemy := _hostile_in_room(target_room)
	if enemy != null:
		_fight(enemy)
		return
	var event := _unclaimed_event_in_room(target_room)
	if not event.is_empty():
		if not _at_trigger(target_room):
			_drive_to(_arena.floor_state.room_centers[target_room])
		else:
			# RunEventTrigger polls the real Area2D. Hold still for it to open the
			# real screen on the next physics pass.
			_release_movement()
		return
	if (
		_target_index < _target_rooms.size()
		and _advance_to_room_or_stall(target_room, STUCK_NAVIGATING)
	):
		_record_room(target_room)
		_target_index += 1
		_route.clear()
		_route_index = 0


## The room list is exhaustive. If something is still standing, route to its
## room rather than silently declaring a generated floor unplayable.
func _play_past_the_room_list() -> void:
	var remaining := _nearest_hostile()
	if remaining != null:
		var room_id := _room_for_position(remaining.global_position)
		if room_id.is_empty():
			# A standing hostile the arena will never clear on its own: no grace.
			_finish(false, "floor-not-clear")
			return
		if _target_index < _target_rooms.size() and String(_target_rooms[_target_index]) == room_id:
			# Already retargeted this same room on a prior call -- re-verify
			# arrival instead of re-appending and growing the target list
			# forever (#370). This uses the pending target/index, not `_route`,
			# because the append path clears the route.
			_advance_to_room_or_stall(room_id, STUCK_RELOCATING)
			return
		if _target_index < _target_rooms.size():
			# The nearest hostile moved to a different room: update the pending
			# target in place instead of growing the room list on every call.
			_target_rooms[_target_index] = room_id
		else:
			_target_rooms.append(room_id)
		_room_arrival_target = room_id
		_room_arrival_stall = 0
		_route.clear()
		_route_index = 0
		return
	# Nothing is left standing, but the arena has not (yet) flagged the floor
	# clear. That is the authority's call to make on its own tick (D-AUTH), not
	# this bot's to force — wait out the grace window and observe.
	_release_movement()
	_floor_clear_grace += 1
	if _floor_clear_grace > FLOOR_CLEAR_GRACE_FRAMES:
		_finish(false, "floor-not-clear")


func _walk_to_stairs() -> void:
	if _stairs_room_id.is_empty():
		_finish(false, "floor-clear-without-stairs-room")
		return
	if not _walk_to_room(_stairs_room_id, "no-stairs-route"):
		return
	var stairs_center: Vector2 = _arena.floor_state.room_centers.get(_stairs_room_id, Vector2.ZERO)
	if actor.global_position.distance_to(stairs_center) > TRIGGER_EPSILON_PX:
		_drive_to(stairs_center)
	else:
		_release_movement()


## The mirror of `_walk_to_stairs`, aimed at the entry room's stairs up. Driven
## to the trigger node's own position rather than the room centre, because the
## stairs up deliberately stand off it, in the room's north-west corner
## (`FloorTransitions.STAIRS_UP_OFFSET_PX`), so an arriving player does not land
## on them and a player leaving by a door does not walk into them.
func _walk_to_stairs_up() -> void:
	var stairs_up := _stairs_up()
	if stairs_up == null:
		_finish(false, "no-stairs-up:%d" % _arena.floor_index)
		return
	var entry_room := _entry_room_id()
	if entry_room.is_empty():
		_finish(false, "no-entry-room:%d" % _arena.floor_index)
		return
	if _route.is_empty() or String(_route.back()) != entry_room:
		_set_route_to(entry_room)
		if _route.is_empty():
			_finish(false, "no-stairs-up-route:%s" % entry_room)
			return
	if not _walk_route():
		return
	_drive_to(stairs_up.global_position, STEP_ALIGN_PX)


func _stairs_up() -> StairsUp:
	if _arena.floor_state.floor_root == null:
		return null
	return _arena.floor_state.floor_root.get_node_or_null("StairsUp") as StairsUp


## The D-MEDITATE walk (#337), shaped like `_walk_to_stairs`: route to the
## checkpoint's room and drive to its centre, where the real `body_entered` edge
## makes the authority attempt the meditation. The bot only issues the inputs a
## player would (D-INPUT); it never touches the checkpoint or the body's vitals
## (D-AUTH). Bounded both ways: a floor without a checkpoint fails as
## `no-checkpoint:<floor>`, and a body that stands on the centre while nothing
## happens fails as `meditation-not-fired:<room>`, because a refused touch is
## silent and a capture that skipped its meditation must not look successful.
func _walk_to_checkpoint() -> void:
	var trigger := _checkpoint_trigger()
	var room := String(_arena.floor_state.floor_doc.get("checkpoint", ""))
	if trigger == null or room.is_empty() or not _arena.floor_state.room_centers.has(room):
		_finish(false, "%s:%d" % [STUCK_NO_CHECKPOINT, _arena.floor_index])
		return
	if not _meditate_stepped_off:
		if trigger.overlaps_body(actor):
			_step_off_checkpoint(room)
			return
		_meditate_stepped_off = true
		_replan_from_current_position()
	if not _walk_to_room(room, "no-checkpoint-route"):
		return
	var center: Vector2 = _arena.floor_state.room_centers.get(room, Vector2.ZERO)
	if actor.global_position.distance_to(center) > TRIGGER_EPSILON_PX:
		_meditate_arrival_frames = 0
		_drive_to(center)
		return
	_release_movement()
	_meditate_arrival_frames += 1
	if _meditate_arrival_frames > MEDITATION_GRACE_FRAMES:
		_finish(false, "%s:%s" % [STUCK_MEDITATING, room])


## Route to a room and advance along its waypoints. Callers own the trigger-
## specific arrival behavior and failure prefix; this keeps the shared stairs
## and checkpoint walk from drifting apart.
func _walk_to_room(target_room: String, no_route_reason: String) -> bool:
	if _route.is_empty() or String(_route.back()) != target_room:
		_set_route_to(target_room)
		if _route.is_empty():
			_finish(false, "%s:%s" % [no_route_reason, target_room])
			return false
	return _walk_route()


## A body already on the checkpoint when the floor clears gets no touch from it
## (`Checkpoint` has no overlap poll), so walk to a room beside it and come back.
func _step_off_checkpoint(checkpoint_room: String) -> void:
	var neighbour := _checkpoint_neighbour(checkpoint_room)
	if neighbour.is_empty():
		_finish(false, "%s:%d" % [STUCK_NO_CHECKPOINT, _arena.floor_index])
		return
	_advance_to_room_or_stall(neighbour, STUCK_NAVIGATING)


## The room one hop from the checkpoint toward the entry, else any room that
## shares an edge with it.
func _checkpoint_neighbour(checkpoint_room: String) -> String:
	var floor_doc := _arena.floor_state.floor_doc
	var route := room_route(
		floor_doc, _arena.floor_state.room_centers, checkpoint_room, _entry_room_id()
	)
	if route.size() >= 2:
		return route[1]
	for edge: Array in floor_doc.get("edges", []):
		if edge.size() < 2:
			continue
		if String(edge[0]) == checkpoint_room:
			return String(edge[1])
		if String(edge[1]) == checkpoint_room:
			return String(edge[0])
	return ""


func _checkpoint_trigger() -> Checkpoint:
	if _arena.floor_state.floor_root == null:
		return null
	return _arena.floor_state.floor_root.get_node_or_null("Checkpoint") as Checkpoint


func _on_meditate_submitted(payload: Dictionary) -> void:
	if actor == null or String(payload.get("actor", "")) != actor.actor_id:
		return
	if int(payload.get("floor", -1)) == meditate_on_floor:
		_meditated = true


## Each waypoint is bounded like a target room (#345): a waypoint the body
## never reaches fails loud as `stuck-navigating:<waypoint>` instead of
## spending the run's whole frame budget in place.
func _walk_route() -> bool:
	if _route_index >= _route.size():
		return true
	var waypoint := String(_route[_route_index])
	if not _advance_to_room_or_stall(waypoint, STUCK_NAVIGATING):
		return false
	_bot_room_id = waypoint
	if not _path.has("%d:%s" % [_arena.floor_index, waypoint]):
		_path.append("%d:%s" % [_arena.floor_index, waypoint])
	_route_index += 1
	return _route_index >= _route.size()


## Shared by _play_current_floor()'s room-advance branch and
## _play_past_the_room_list()'s hostile-relocation branch (#370): both had a
## one-shot check with no re-verification and no bound, so a body left short
## of the target after combat spun in place for the rest of the run's frame
## budget instead of re-driving or failing loud. Re-verifies distance to
## target_room's center every call; while short, re-drives and counts a
## bounded stall against that specific room; past the bound, finishes loud
## with a diagnosable reason instead of the run silently exhausting its
## budget. Returns true once _at_room(target_room) is satisfied.
func _advance_to_room_or_stall(target_room: String, stall_reason: String) -> bool:
	if _room_arrival_target != target_room:
		_room_arrival_target = target_room
		_room_arrival_stall = 0
	if _at_room(target_room):
		_room_arrival_stall = 0
		return true
	_room_arrival_stall += 1
	if _room_arrival_stall > ROOM_ARRIVAL_STALL_FRAMES:
		_finish(false, "%s:%s" % [stall_reason, target_room])
		return false
	_drive_to(_arena.floor_state.room_centers.get(target_room, Vector2.ZERO))
	return false


func _set_route_to(target_room: String) -> void:
	var start_room := _bot_room_id
	if start_room.is_empty():
		start_room = _nearest_room_id(actor.global_position)
	_route = room_route(
		_arena.floor_state.floor_doc, _arena.floor_state.room_centers, start_room, target_room
	)
	_route_index = 0


func _fight(enemy: EnemySquare) -> void:
	var incoming := _imminent_enemy()
	if incoming != null:
		_release_movement()
		actor.request_battle_action("dodge")
		return
	var reach := actor.verb_controller.verb_params.strike.range
	if actor.edge_distance_to(enemy) <= reach:
		_release_movement()
		actor.request_battle_action("strike", enemy)
		return
	_drive_to(enemy.global_position)


func _handle_level_up() -> bool:
	if not _arena.run_level_up.has_pending(actor):
		return false
	var screen := actor._level_up_screen()
	if screen != null and screen.is_open():
		var choices := screen.selectable_choices()
		if choices.is_empty():
			# LISTENING has nothing to click yet; RunLevelUp's own deadlines
			# (LISTENING_DEADLINE_MS, GRANT_TIMEOUT_MS) own re-rendering this
			# screen (D-AUTH bounded waits) -- the bot just waits its turn.
			return true
		var choice_id := preferred_choice(
			choices, _arena.run_state.upgrade_points, _arena.run_state.embers
		)
		if choice_id.is_empty():
			return true
		var accepted := screen.choose(choice_id)
		if accepted:
			_level_ups += 1
			if choice_id != "rest":
				_upgrades.append(choice_id)
		return true
	# The fallback keeps the headless server usable if a custom player scene
	# omits the visual layer; the ordinary scene always exercises the screen.
	var choices := RunUpgrades.level_up_choices(_arena.run_state)
	var choice_id := preferred_choice(
		choices, _arena.run_state.upgrade_points, _arena.run_state.embers
	)
	if choice_id.is_empty():
		return true
	var accepted := _arena.run_level_up.choose_level_up(choice_id, actor)
	if accepted:
		_level_ups += 1
		if choice_id != "rest":
			_upgrades.append(choice_id)
	return true


func _handle_event_screen() -> bool:
	var screen := actor.screens.run_event_screen()
	if screen == null or not screen.is_open():
		return false
	var event := screen.current_event()
	if event.is_empty():
		event = _active_event()
	if event.is_empty():
		return true
	var choices := RunUpgrades.event_choices(_arena.run_state, event)
	var choice_id := preferred_choice(
		choices, _arena.run_state.upgrade_points, _arena.run_state.embers
	)
	if choice_id.is_empty():
		return true
	if screen.choose(choice_id):
		_events_completed += 1
		_event_choices.append(choice_id)
		return true
	return true


## The false bottom (D-BOTTOM, RFC 0008 B3) asks this body once, on floor ten.
## The bot goes on online — it is a descent policy — and back offline, where that
## is the only answer, then stops (RFC 0010 B4). It answers through the real
## screen, or the authority directly with no screen. True while asked.
func _handle_bottom() -> bool:
	var state := _arena.run_bottom.state_for(actor)
	if state == RunBottom.BACK:
		_bottom_answer = RunBottom.GO_BACK
		_finish(true, "bottom-go-back")
		return true
	if state == RunBottom.ON:
		_bottom_answer = RunBottom.GO_ON
	if state != RunBottom.ASKED:
		return false
	var offline := _arena.run_bottom.is_offline_for(actor)
	var choice := RunBottom.GO_BACK if offline else RunBottom.GO_ON
	var screen := actor.screens.bottom_screen()
	if screen == null:
		_arena.run_bottom.answer(actor, choice)
	elif screen.is_open():
		screen.choose(choice)
	return true


## The account from above (RFC 0010 B2), offered in the hub: dismissed as a player
## would, last in the chain (`AccountScreen.bot_dismiss`). True while handled.
func _handle_account() -> bool:
	return AccountScreen.bot_dismiss(_arena, actor)


func _observe_floor_clears() -> void:
	if _arena == null:
		return
	for floor_variant: Variant in _arena.run_state.rewarded_floors.keys():
		var floor := int(floor_variant)
		if _cleared_floors.has(floor):
			continue
		_cleared_floors[floor] = true
		_floors_cleared += 1
		if _floors_cleared >= floors_to_clear:
			_final_clear_floor = floor
		print("FULL_RUN_CLEAR floor=%d count=%d" % [floor, _floors_cleared])


func _at_room(room_id: String) -> bool:
	var center: Vector2 = _arena.floor_state.room_centers.get(room_id, Vector2.ZERO)
	return actor.global_position.distance_to(center) <= ROOM_EPSILON_PX


func _at_trigger(room_id: String) -> bool:
	var center: Vector2 = _arena.floor_state.room_centers.get(room_id, Vector2.ZERO)
	return actor.global_position.distance_to(center) <= TRIGGER_EPSILON_PX


func _drive_to(destination: Vector2, align_px: float = AXIS_TIE_PX) -> void:
	var delta := destination - actor.global_position
	if delta.length() <= TRIGGER_EPSILON_PX:
		_release_movement()
		return
	if _arena != null:
		_arena.turn_controller.request_player_move_step(actor, _step_direction(delta, align_px))


func _step_direction(delta: Vector2, align_px: float = AXIS_TIE_PX) -> Vector2:
	var direction := Vector2.ZERO
	if absf(delta.x) > align_px and absf(delta.y) > align_px:
		# Align the smaller offset first. A body that was stopped at a doorway
		# can be slightly off the corridor's centerline; taking the long axis
		# first would drive into the wall and wait forever.
		if absf(delta.x) < absf(delta.y):
			direction.x = signf(delta.x)
		else:
			direction.y = signf(delta.y)
	elif absf(delta.x) > absf(delta.y) + AXIS_TIE_PX:
		direction.x = signf(delta.x)
	elif absf(delta.y) > absf(delta.x) + AXIS_TIE_PX:
		direction.y = signf(delta.y)
	else:
		# A diagonal is only used for a genuine tie. The graph's tree edges are
		# axis-aligned, so this is mostly a deterministic fallback for a custom
		# document or a body that was pushed off a corridor by combat.
		direction = delta.normalized()
	return direction


func _release_movement() -> void:
	for action in MOVE_ACTIONS:
		Input.action_release(action)


func _hostile_in_room(room_id: String) -> EnemySquare:
	var rect: Rect2 = _arena.floor_state.room_rects.get(room_id, Rect2())
	for child in _arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if enemy.is_targetable() and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE:
			if rect.has_point(enemy.global_position):
				return enemy
	return null


func _nearest_hostile_in_range() -> EnemySquare:
	var nearest: EnemySquare = null
	var best := actor.verb_controller.verb_params.strike.range
	for child in _arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if not enemy.is_targetable() or enemy.disposition_kind() != Actor.DISPOSITION_HOSTILE:
			continue
		var distance := actor.edge_distance_to(enemy)
		if distance <= best:
			best = distance
			nearest = enemy
	return nearest


func _nearest_hostile() -> EnemySquare:
	var nearest: EnemySquare = null
	var best := INF
	for child in _arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if not enemy.is_targetable() or enemy.disposition_kind() != Actor.DISPOSITION_HOSTILE:
			continue
		var distance := actor.global_position.distance_to(enemy.global_position)
		if distance < best:
			best = distance
			nearest = enemy
	return nearest


func _imminent_enemy() -> EnemySquare:
	for child in _arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if (
			enemy.is_targetable()
			and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE
			and enemy.is_telegraphing_at(actor)
			and enemy.telegraph_remaining_ms() <= DODGE_LEAD_MS
		):
			return enemy
	return null


func _unclaimed_event_in_room(room_id: String) -> Dictionary:
	for event: Dictionary in _arena.floor_state.floor_doc.get("events", []):
		if String(event.get("room", "")) != room_id:
			continue
		if not _arena.run_state.is_event_claimed(String(event.get("id", ""))):
			return event
	return {}


func _active_event() -> Dictionary:
	for event: Dictionary in _arena.floor_state.floor_doc.get("events", []):
		if _arena.run_state.is_event_claimed(String(event.get("id", ""))):
			continue
		if RunUpgrades.event_choices(_arena.run_state, event).size() > 0:
			return event
	return {}


func _entry_room_id() -> String:
	for room: Dictionary in _arena.floor_state.floor_doc.get("rooms", []):
		if String(room.get("kind", "")) == FloorState.ENTRY_ROOM_KIND:
			return String(room.get("id", ""))
	return ""


func _nearest_room_id(position: Vector2) -> String:
	var nearest := ""
	var best := INF
	for room_id: String in _arena.floor_state.room_centers:
		var distance: float = position.distance_to(_arena.floor_state.room_centers[room_id])
		if distance < best:
			best = distance
			nearest = room_id
	return nearest


func _room_for_position(position: Vector2) -> String:
	for room_id: String in _arena.floor_state.room_rects:
		if (_arena.floor_state.room_rects[room_id] as Rect2).has_point(position):
			return room_id
	return _nearest_room_id(position)


func _record_room(room_id: String) -> void:
	var marker := "%d:%s" % [_arena.floor_index, room_id]
	if not _path.has(marker):
		_path.append(marker)


static func _room_adjacency(
	floor_doc: Dictionary, centers: Dictionary, aligned_only: bool
) -> Dictionary:
	var adjacency: Dictionary = {}
	for room: Dictionary in floor_doc.get("rooms", []):
		adjacency[String(room.get("id", ""))] = []
	for edge: Array in floor_doc.get("edges", []):
		if edge.size() < 2:
			continue
		var left := String(edge[0])
		var right := String(edge[1])
		if not centers.has(left) or not centers.has(right):
			continue
		if aligned_only:
			var left_center: Vector2 = centers[left]
			var right_center: Vector2 = centers[right]
			if not (
				is_equal_approx(left_center.x, right_center.x)
				or is_equal_approx(left_center.y, right_center.y)
			):
				continue
		(adjacency[left] as Array).append(right)
		(adjacency[right] as Array).append(left)
	return adjacency


static func _bfs(adjacency: Dictionary, start_id: String, goal_id: String) -> Array[String]:
	if not adjacency.has(start_id) or not adjacency.has(goal_id):
		return []
	var queue: Array[String] = [start_id]
	var previous: Dictionary = {start_id: ""}
	var head := 0
	while head < queue.size():
		var current := queue[head]
		head += 1
		if current == goal_id:
			break
		for next: String in adjacency.get(current, []):
			if previous.has(next):
				continue
			previous[next] = current
			queue.append(next)
	if not previous.has(goal_id):
		return []
	var result: Array[String] = []
	var cursor := goal_id
	while not cursor.is_empty():
		result.push_front(cursor)
		cursor = String(previous[cursor])
	return result


func _finish(success: bool, reason: String) -> void:
	if _finished:
		return
	_finished = true
	_release_movement()
	var status := "passed" if success else "failed"
	var result := {
		"status": status,
		"reason": reason,
		"seed": _arena.run_state.run_seed if _arena != null else 0,
		"start_floor": _start_floor,
		"floors": _floors_cleared,
		"target_floors": floors_to_clear,
		"deaths": _deaths,
		"ascents": _ascents,
		"events": _events_completed,
		"event_choices": _event_choices,
		"level_ups": _level_ups,
		"upgrades": _upgrades,
		"path": _path,
		"hp_max": actor.hp_max if actor != null else 0.0,
		"will_max": actor.will_max if actor != null else 0.0,
		"mana_max": actor.mana_component.mana_params.max_mana if actor != null else 0.0,
		"frames": _frame,
		"bottom_answer": _bottom_answer,
	}
	last_result = result
	print("FULL_RUN_RESULT %s" % JSON.stringify(result))
	finished.emit(success, reason)
	if quit_on_finish:
		get_tree().quit(0 if success else 1)
