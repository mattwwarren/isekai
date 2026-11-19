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
##
## It also prints one `FULL_RUN_VERB` line per verb event the player is in, with
## the mana and exhaustion bars after it (#865), so a playtest can read what a
## fight cost, and the count of skills that fired on it (`skills_fired=`, RFC
## 0016 T1). It is a read-only stdout line, not part of `FULL_RUN_RESULT`.
##
## `FULL_RUN_RESULT` ends with a `pace` object (`FullRunPace`): per floor, the
## fights, turns, presses and skills fired, with the two ratios and the pools at
## each fight's end. It is measured, never gated. `ledger_path` (`--bot-ledger=`)
## seeds the body's ledger from a recorded export first (`FullRunLedger`), and is
## refused with `ledger:oracle-active` while the oracle link is live.

signal finished(success: bool, reason: String)

## Physics ticks, not rendered frames: the bot ticks on `_physics_process` (#829).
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
## Used for the stairs up, which stand in the entry room's corner (#772), and by
## default for every drive: a room of odd tile height has its centre on a half
## tile, 16px off the grid the body stands on (#459).
const STEP_ALIGN_PX := PlayerActor.TURN_MOVE_STEP_PX * 0.5
## A step that covers less than this was blocked. Measured rather than read off
## `request_player_move_step`'s return, which is true for any displacement over
## 0.001px: a body sliding into another, or drifting on depenetration, reports
## "moved" for ever while going nowhere (#459).
const BLOCKED_STEP_PX := PlayerActor.TURN_MOVE_STEP_PX * 0.5
## How many steps on the blocked heading a detour takes, once it has sidestepped,
## before it hands back to the route. Enough to clear a body's width and more.
const DETOUR_CLEAR_STEPS := 3
## Sidesteps a detour may spend, both sides counted. Past it the detour gives up
## and the room-arrival stall guard fails the run loud, so a body boxed in never
## turns into an endless dance.
const DETOUR_SIDESTEPS_MAX := 4
const DODGE_LEAD_MS := 180.0
## Later than the default priority (0) the Arena runs at, so on every physics
## tick the arena flags a floor clear before the bot looks for one (D-AUTH: the
## authority decides, the bot observes). Tree order already puts the arena first
## in `GameBootstrap`; the priority keeps that true whatever the add order.
const BOT_PHYSICS_PRIORITY := 1
const MOVE_LEFT_ACTION := "move_left"
const MOVE_RIGHT_ACTION := "move_right"
const MOVE_UP_ACTION := "move_up"
const MOVE_DOWN_ACTION := "move_down"

## `Arena.evaluate_floor_clear()` flags a clear on `Arena._physics_process`, and
## this bot ticks on `_physics_process` after the arena (`BOT_PHYSICS_PRIORITY`),
## so a kill the bot lands on tick N is flagged on tick N+1, before the bot looks
## again (#201, #829). The bot can therefore see "nothing left standing, arena not
## yet flagged clear" for at most one tick; this is how many of its own ticks the
## arena gets to catch up before the run is declared genuinely stuck.
##
## The count is of physics ticks, one per call of `_play_current_floor()`, and the
## arena evaluates before the bot on every one of them, so the margin is a
## guarantee: 20 ticks is 20 arena evaluations against a need of at most one.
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

## How many of the bot's own physics ticks the arena gets to answer once the body
## stands on the checkpoint's centre before the walk is declared a failure (#337).
## `Checkpoint.touch` is a deferred call off a physics `body_entered` edge and the
## refusal is silent, so "nothing happened" is only knowable after a margin. Sized
## like `FLOOR_CLEAR_GRACE_FRAMES`.
const MEDITATION_GRACE_FRAMES := 20

const MOVE_ACTIONS: Array[String] = [
	MOVE_LEFT_ACTION,
	MOVE_RIGHT_ACTION,
	MOVE_UP_ACTION,
	MOVE_DOWN_ACTION,
]

var actor: PlayerActor = null
## The tick budget (`--bot-frames`): physics ticks, despite the name.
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
## `--bot-ledger=<path>` (#1025): a recorded oracle export to seed the body's
## skill ledger from before the run. Empty, the default, is off.
var ledger_path := ""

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
## The seeding refusal or failure `_ready` found, or "" (#1025). Set, the bot
## finishes failed on its first tick, before it acts.
var _ledger_error := ""
var _pace := FullRunPace.new()
var _pace_turns: TurnBasedCombat = null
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
## The detour round a body in the way (#459): a persona that never moves, or any
## other body a step runs into out of combat. Latched on the blocked step, it
## sidesteps along `_detour_side` (flipping once when that is blocked too), then
## keeps `_detour_heading` for `DETOUR_CLEAR_STEPS` landed steps.
var _detour_active := false
var _detour_heading := Vector2.ZERO
var _detour_side := Vector2.ZERO
var _detour_sidesteps := 0
var _detour_progress := 0


func _ready() -> void:
	process_physics_priority = BOT_PHYSICS_PRIORITY
	_rng.seed = seed_value
	floors_to_clear = maxi(1, floors_to_clear)
	if not EventSink.meditate_submitted.is_connected(_on_meditate_submitted):
		EventSink.meditate_submitted.connect(_on_meditate_submitted)
	if not EventSink.event_submitted.is_connected(_on_event_submitted):
		EventSink.event_submitted.connect(_on_event_submitted)
	if not ledger_path.is_empty() and actor != null:
		# Read here, not on the first tick: `_launch` configures the oracle link
		# before it starts the bot, so `is_active()` is final by `_ready`.
		if OracleLink.is_active():
			_ledger_error = "oracle-active"
		else:
			_ledger_error = FullRunLedger.seed_from_file(actor.actor_id, ledger_path)
	# Attach the pace tracker now, not on the first tick: the arena's own physics
	# tick runs before the bot's, and a battle that opens on that tick (a hostile
	# already in reach at spawn) would otherwise be missed, with its first turn and
	# every press in it dropped.
	if actor != null:
		_attach_pace(Arena.containing(actor))


## `EventSink` is an autoload and outlives this node.
func _exit_tree() -> void:
	if EventSink.meditate_submitted.is_connected(_on_meditate_submitted):
		EventSink.meditate_submitted.disconnect(_on_meditate_submitted)
	if EventSink.event_submitted.is_connected(_on_event_submitted):
		EventSink.event_submitted.disconnect(_on_event_submitted)
	_pace.detach()
	_pace_turns = null


func _physics_process(_delta: float) -> void:
	if _finished:
		return
	if not _ledger_error.is_empty():
		_finish(false, "ledger:%s" % _ledger_error)
		return
	_frame += 1
	if _frame > frame_count:
		_finish(false, "timeout")
		return
	if not _prepare_frame():
		return
	_observe_floor_clears()
	# After the arena has settled the battle this tick, and before the game-over
	# check, so a fight ended by `end_game` is recorded before `_finish` reports.
	_pace.poll(
		_arena.turn_controller.turn_index,
		actor.mana_component.current,
		actor.body_component.current
	)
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
	if _arena.turn_controller != _pace_turns:
		_attach_pace(_arena)
	return true


func _attach_pace(arena: Arena) -> void:
	if arena == null or arena.turn_controller == _pace_turns:
		return
	_arena = arena
	_pace.attach(arena.turn_controller, Callable(self, "_floor_now"), actor)
	_pace_turns = arena.turn_controller


func _floor_now() -> int:
	return _arena.floor_index if _arena != null else 0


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


func _begin_floor() -> void:
	# A floor index that went down is the ascent having landed. Counted here
	# rather than in `ascend`'s caller because the trigger's return is
	# optimistic — true means the load was set in motion, not that it arrived.
	if _last_floor >= 0 and _arena.floor_index < _last_floor:
		_ascents += 1
	_last_floor = _arena.floor_index
	_stairs_room_id = String(_arena.floor_state.floor_doc.get("stairs_room", ""))
	_target_rooms = FullRunPolicy.run_room_ids(_arena.floor_state.floor_doc)
	_target_index = 0
	_route.clear()
	_route_index = 0
	_bot_room_id = _entry_room_id()
	_floor_clear_grace = 0
	_meditate_arrival_frames = 0
	_meditate_stepped_off = false
	_end_detour()
	_path.append("floor:%d" % _arena.floor_index)
	print(
		(
			"FULL_RUN_FLOOR floor=%d rooms=%d stairs=%s"
			% [_arena.floor_index, _target_rooms.size(), _stairs_room_id]
		)
	)
	_replan_from_current_position()


func _replan_from_current_position() -> void:
	_end_detour()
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
		var nearby_enemy := FullRunTargets.nearest_hostile_in_range(_arena, actor)
		if nearby_enemy != null:
			_fight(nearby_enemy)
		return

	var enemy := FullRunTargets.hostile_in_room(_arena, target_room)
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
	var remaining := FullRunTargets.nearest_hostile(_arena, actor)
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
## (`FloorState.STAIRS_UP_OFFSET_PX`), so an arriving player does not land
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
## shares a drawn corridor with it.
func _checkpoint_neighbour(checkpoint_room: String) -> String:
	var floor_doc := _arena.floor_state.floor_doc
	var corridor_paths := _arena.floor_state.corridor_paths
	var route := FullRunPolicy.room_route(
		floor_doc,
		_arena.floor_state.room_centers,
		checkpoint_room,
		_entry_room_id(),
		corridor_paths
	)
	if route.size() >= 2:
		return route[1]
	for edge: Array in FullRunPolicy.routed_edges(floor_doc, corridor_paths):
		if String(edge[0]) == checkpoint_room:
			return String(edge[1])
		if String(edge[1]) == checkpoint_room:
			return String(edge[0])
	return ""


func _checkpoint_trigger() -> Checkpoint:
	if _arena.floor_state.floor_root == null:
		return null
	return _arena.floor_state.floor_root.get_node_or_null("Checkpoint") as Checkpoint


## Prints a `FULL_RUN_VERB` line (`FullRunPolicy.verb_log_line`) for every verb
## event the player acts in or is the target of. Reads the live bars and changes
## nothing: no game state, no `FULL_RUN_RESULT` key (#865).
func _on_event_submitted(event: Dictionary) -> void:
	if actor == null:
		return
	var me := actor.actor_id
	if String(event.get("actor", "")) != me and String(event.get("target", "")) != me:
		return
	var vitals := {
		"hp_pct": actor.hp_percent(),
		"mana": actor.mana_component.current,
		"mana_pct": actor.mana_component.percent(),
		"body": actor.body_component.current,
		"body_pct": actor.body_component.percent(),
		"exhaustion": actor.exhaustion_component.percent(),
	}
	print(FullRunPolicy.verb_log_line(_frame, event, vitals))
	if (
		String(event.get("actor", "")) == me
		and TurnBasedCombat.TURN_ACTIONS.has(String(event.get("verb", "")))
	):
		var fired: Array = event.get(ContractVocabulary.EVENT_SKILLS_FIRED_FIELD, [])
		_pace.note_press(fired.size(), fired)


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
	_route = FullRunPolicy.room_route(
		_arena.floor_state.floor_doc,
		_arena.floor_state.room_centers,
		start_room,
		target_room,
		_arena.floor_state.corridor_paths
	)
	_route_index = 0


func _fight(enemy: EnemySquare) -> void:
	var incoming := FullRunTargets.imminent_enemy(_arena, actor)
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


## RFC 0015 B6: an entry-only menu has no candidate to take, and the bot never
## opens an entry, so it takes the canned fallback for its body instead.
func _escaped_entries_only(choices: Array) -> bool:
	if not LevelUpEntries.only_entries(choices):
		return false
	_arena.run_level_up._fallback_to_canned(actor.actor_id, RunLevelUp.REASON_ENTRIES_ONLY)
	return true


func _handle_level_up() -> bool:
	if not _arena.run_level_up.has_pending(actor):
		return false
	var screen := actor._level_up_screen()
	if screen != null and screen.is_open():
		var choices := screen.selectable_choices()
		# LISTENING has nothing to click yet; RunLevelUp's own deadlines
		# (LISTENING_DEADLINE_MS, GRANT_TIMEOUT_MS) own re-rendering this
		# screen (D-AUTH bounded waits) -- the bot just waits its turn.
		if choices.is_empty() or _escaped_entries_only(choices):
			return true
		var choice_id := FullRunPolicy.preferred_choice(
			choices, _arena.run_state.upgrade_points, _arena.run_state.embers
		)
		if choice_id.is_empty():
			return true
		var accepted := screen.choose(choice_id)
		if accepted:
			_level_ups += 1
			if choice_id != RunUpgrades.REST_CHOICE_ID:
				_upgrades.append(choice_id)
		return true
	# The fallback keeps the headless server usable if a custom player scene
	# omits the visual layer; the ordinary scene always exercises the screen.
	var choices := RunUpgrades.level_up_choices(_arena.run_state)
	var choice_id := FullRunPolicy.preferred_choice(
		choices, _arena.run_state.upgrade_points, _arena.run_state.embers
	)
	if choice_id.is_empty():
		return true
	var accepted := _arena.run_level_up.choose_level_up(choice_id, actor)
	if accepted:
		_level_ups += 1
		if choice_id != RunUpgrades.REST_CHOICE_ID:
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
	var choice_id := FullRunPolicy.preferred_choice(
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


## One step toward `destination`, or on round a body in the way. A step that
## lands counts, and so does any step in combat, where a blocked move is still a
## decision the turn clock spends. A blocked step out of combat starts a detour.
func _drive_to(destination: Vector2, align_px: float = STEP_ALIGN_PX) -> void:
	var delta := destination - actor.global_position
	if delta.length() <= TRIGGER_EPSILON_PX:
		_end_detour()
		_release_movement()
		return
	if _arena == null:
		return
	var in_combat := _arena.turn_controller.is_combat_for(actor)
	var direction := _detour_heading if _detour_active else _step_direction(delta, align_px)
	var landed := _step(direction)
	if landed:
		if _detour_active:
			_detour_progress += 1
			if _detour_progress >= DETOUR_CLEAR_STEPS:
				_end_detour()
		return
	if in_combat:
		return
	_sidestep(direction)


## A sidestep off a blocked `heading`, latching the detour on its first block.
## The side is the heading's perpendicular, flipped once when that is blocked
## too. Past `DETOUR_SIDESTEPS_MAX` it stops trying: the detour stays latched on
## its heading, and `_advance_to_room_or_stall`'s guard fails the run loud.
func _sidestep(heading: Vector2) -> void:
	if not _detour_active:
		_detour_active = true
		_detour_heading = heading
		_detour_side = Vector2(-heading.y, heading.x)
	_detour_progress = 0
	for _attempt in 2:
		if _detour_sidesteps >= DETOUR_SIDESTEPS_MAX:
			return
		_detour_sidesteps += 1
		if _step(_detour_side):
			return
		_detour_side = -_detour_side


## One turn-gated step, true when the body covered at least `BLOCKED_STEP_PX`.
## `request_player_move_step`'s own return is deliberately ignored: see
## `BLOCKED_STEP_PX`.
func _step(direction: Vector2) -> bool:
	var before := actor.global_position
	_arena.turn_controller.request_player_move_step(actor, direction)
	return actor.global_position.distance_to(before) >= BLOCKED_STEP_PX


func _end_detour() -> void:
	_detour_active = false
	_detour_heading = Vector2.ZERO
	_detour_side = Vector2.ZERO
	_detour_sidesteps = 0
	_detour_progress = 0


func _step_direction(delta: Vector2, align_px: float = STEP_ALIGN_PX) -> Vector2:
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


func _unclaimed_event_in_room(room_id: String) -> Dictionary:
	for event: Dictionary in FullRunPolicy.presented_events(_arena.floor_state.floor_doc):
		if String(event.get("room", "")) != room_id:
			continue
		if not _arena.run_state.is_event_claimed(String(event.get("id", ""))):
			return event
	return {}


func _active_event() -> Dictionary:
	for event: Dictionary in FullRunPolicy.presented_events(_arena.floor_state.floor_doc):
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
		"body_max": actor.body_component.body_params.max_body if actor != null else 0.0,
		"frames": _frame,
		"bottom_answer": _bottom_answer,
		"pace": _pace.report(),
	}
	last_result = result
	print("FULL_RUN_RESULT %s" % JSON.stringify(result))
	finished.emit(success, reason)
	if quit_on_finish:
		get_tree().quit(0 if success else 1)
