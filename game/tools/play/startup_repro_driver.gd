extends Node

## Boots the real `main.tscn` and reports the player, input, collision, and
## camera state around startup. The default mode is a no-input observer: it
## supplies no movement input and fails if the player body moves anyway. That
## makes the user's "I did not input anything" report directly testable rather
## than turning it into a guessed input sequence.
##
## `--repro-drive` is an optional second mode. It intentionally presses left,
## then up, then both together, which reproduces the path that looked like the
## startup escape and checks floor containment while doing so.

enum Phase { WAITING, OBSERVE, LEFT, UP, DIAGONAL, DONE }

const ACTIONS := ["move_left", "move_right", "move_up", "move_down"]
const LEFT_FRAMES := 120
const UP_FRAMES := 120
const DIAGONAL_FRAMES := 120
const OBSERVE_FRAMES := 360
const MAX_WAIT_FRAMES := 600
const TRACE_EVERY_FRAMES := 10
const POSITION_EPSILON_PX := 0.5

var _phase := Phase.WAITING
var _phase_frame := 0
var _wait_frame := 0
var _drive_input := false
var _failed := false
var _failure_reason := ""
var _finished := false
var _player: PlayerActor = null
var _arena: Arena = null
var _position_baseline := Vector2.ZERO
var _position_baseline_set := false
var _floor_transition_checked := false


func _ready() -> void:
	_drive_input = OS.get_cmdline_user_args().has("--repro-drive")
	# Clear only synthetic input left by a caller. Do not do this every frame:
	# the observer must expose a real stuck key/action instead of masking it.
	_release_all()


func _process(_delta: float) -> void:
	if _phase == Phase.WAITING:
		_wait_for_floor()
		return
	if _phase == Phase.DONE:
		return

	_phase_frame += 1
	if _drive_input:
		_apply_phase_transition()
	else:
		_check_uncommanded_motion()
	_trace_if_due()
	_check_floor_containment()
	_check_camera_visibility()
	if _phase == Phase.DONE:
		_finish()


func _wait_for_floor() -> void:
	_wait_frame += 1
	_player = _find_local_player()
	_arena = Arena.containing(_player) if _player != null else null
	if _player == null:
		if _wait_frame >= MAX_WAIT_FRAMES:
			_fail("timed out waiting for a local player and a loaded floor")
			_finish()
		return
	if not _position_baseline_set:
		# Capture the body before the floor arrives as well. FloorState is allowed
		# one expected placement at entry, but a launch during that handoff must
		# remain visible instead of becoming the first "normal" position.
		_position_baseline = _player.global_position
		_position_baseline_set = true
	if _arena != null and _arena.is_floor_loaded():
		if not _floor_transition_checked:
			_floor_transition_checked = true
			var expected_entry := _arena.floor_state.entry_room_center()
			var load_displacement := _player.global_position - _position_baseline
			if (
				load_displacement.length() > POSITION_EPSILON_PX
				and _player.global_position.distance_to(expected_entry) > POSITION_EPSILON_PX
			):
				var load_failure := (
					"player moved during floor load: delta=%s pos=%s expected_entry=%s"
					% [load_displacement, _player.global_position, expected_entry]
				)
				load_failure += (
					" velocity=%s input=%s actions=%s"
					% [
						_player.velocity,
						_player.movement_component.input_direction,
						_movement_action_state(),
					]
				)
				_fail(load_failure)
				_finish()
				return
		# The entry placement is the only expected startup relocation. All later
		# checks compare against this fixed post-load position, not the previous
		# frame, so slow subpixel drift cannot hide behind a moving baseline.
		_position_baseline = _player.global_position
		_phase = Phase.LEFT if _drive_input else Phase.OBSERVE
		_phase_frame = 0
		if _drive_input:
			Input.action_press("move_left")
			_trace("drive-start")
		else:
			_trace("no-input-start")
		return
	if _wait_frame >= MAX_WAIT_FRAMES:
		_fail("timed out waiting for a local player and a loaded floor")
		_finish()


func _apply_phase_transition() -> void:
	match _phase:
		Phase.LEFT:
			if _phase_frame >= LEFT_FRAMES:
				Input.action_release("move_left")
				Input.action_press("move_up")
				_phase = Phase.UP
				_phase_frame = 0
				_trace("phase=up")
		Phase.UP:
			if _phase_frame >= UP_FRAMES:
				Input.action_press("move_left")
				_phase = Phase.DIAGONAL
				_phase_frame = 0
				_trace("phase=diagonal")
		Phase.DIAGONAL:
			if _phase_frame >= DIAGONAL_FRAMES:
				_release_all()
				_phase = Phase.DONE
				_trace("phase=done")


func _check_uncommanded_motion() -> void:
	if _player == null or not _position_baseline_set:
		return
	var current_position := _player.global_position
	var displacement := current_position - _position_baseline
	if displacement.length() > POSITION_EPSILON_PX:
		_fail(
			(
				"player moved without repro input: delta=%s pos=%s velocity=%s input=%s actions=%s"
				% [displacement, current_position, _player.velocity, _movement_action_state()]
			)
		)
	if _phase_frame >= OBSERVE_FRAMES:
		_phase = Phase.DONE
		_trace("observe-done")


func _trace_if_due() -> void:
	if _phase_frame == 1 or _phase_frame % TRACE_EVERY_FRAMES == 0:
		_trace("sample")


func _trace(label: String) -> void:
	if _player == null or _arena == null:
		print("PLAY_REPRO %s player=missing arena=missing" % label)
		return
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	var room := _player.camera_rig._room_rect_px()
	var floor_rect := _arena.floor_state.floor_rect
	var camera_center := camera.get_screen_center_position() if camera != null else Vector2.INF
	var camera_zoom := camera.zoom if camera != null else Vector2.ZERO
	print(
		(
			(
				"PLAY_REPRO %s phase=%s frame=%d pos=%s vel=%s input=%s "
				+ "on_wall=%s collisions=%d room=%s floor=%s camera=%s zoom=%s "
				+ "on_screen=%s actions=%s touch=%s touchscreen=%s"
			)
			% [
				label,
				Phase.keys()[_phase].to_lower(),
				_phase_frame,
				_player.global_position,
				_player.velocity,
				_player.movement_component.input_direction,
				_player.is_on_wall(),
				_player.get_slide_collision_count(),
				room,
				floor_rect,
				camera_center,
				camera_zoom,
				_camera_keeps_body_visible(),
				_movement_action_state(),
				_player.get_node_or_null("TouchControlsLayer/TouchControls") != null,
				DisplayServer.is_touchscreen_available(),
			]
		)
	)


func _movement_action_state() -> String:
	var states: Array[String] = []
	for action: String in ACTIONS:
		states.append("%s:%s" % [action.trim_prefix("move_"), Input.is_action_pressed(action)])
	return "(%s)" % ",".join(states)


func _check_floor_containment() -> void:
	if _player == null or _arena == null or not _arena.is_floor_loaded():
		return
	var floor_rect := _arena.floor_state.floor_rect
	if floor_rect == Rect2():
		return
	# Check both the outer bound and the actual room/corridor fills. The union
	# rectangle alone would accept a body that crossed an interior wall into an
	# empty area inside the floor's bounding box.
	var playable := floor_rect.grow(-_player.half_extent())
	if not playable.has_point(_player.global_position) or not _body_is_in_playable_geometry():
		_fail(
			(
				"player left playable floor geometry at %s (floor=%s)"
				% [_player.global_position, floor_rect]
			)
		)


func _check_camera_visibility() -> void:
	if not _camera_keeps_body_visible():
		var camera := _player.get_node_or_null("Camera2D") as Camera2D
		_fail(
			(
				"camera left player off-screen: pos=%s camera=%s zoom=%s"
				% [
					_player.global_position,
					camera.get_screen_center_position() if camera != null else Vector2.INF,
					camera.zoom if camera != null else Vector2.ZERO,
				]
			)
		)


func _camera_keeps_body_visible() -> bool:
	if _player == null:
		return false
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null or camera.zoom.x <= 0.0 or camera.zoom.y <= 0.0:
		return false
	var viewport_size := camera.get_viewport().get_visible_rect().size
	if viewport_size.x <= 0.0 or viewport_size.y <= 0.0:
		return false
	var half_view := viewport_size * 0.5 / camera.zoom
	var safe_half_view := half_view - Vector2.ONE * (_player.half_extent() + 4.0)
	var offset := _player.global_position - camera.get_screen_center_position()
	return absf(offset.x) <= safe_half_view.x and absf(offset.y) <= safe_half_view.y


func _body_is_in_playable_geometry() -> bool:
	if _player == null or _arena == null or _arena.floor_state.floor_root == null:
		return false
	var half_extent := _player.half_extent()
	for room_id: String in _arena.floor_state.room_rects:
		var room: Rect2 = _arena.floor_state.room_rects[room_id]
		if room.grow(-half_extent).has_point(_player.global_position):
			return true
	var corridors := _arena.floor_state.floor_root.get_node_or_null("Corridors") as Node2D
	if corridors == null:
		return false
	for group_node in corridors.get_children():
		var group := group_node as Node2D
		if group == null:
			continue
		for segment_node in group.get_children():
			if not segment_node is ColorRect:
				continue
			var segment := segment_node as ColorRect
			var rect := Rect2(group.position + segment.position, segment.size)
			if rect.grow(-half_extent).has_point(_player.global_position):
				return true
	return false


func _finish() -> void:
	if _finished:
		return
	_finished = true
	_release_all()
	var result := "FAIL" if _failed else "PASS"
	print(
		(
			"PLAY_REPRO result=%s final_position=%s reason=%s"
			% [result, _player.global_position if _player != null else Vector2.INF, _failure_reason]
		)
	)
	get_tree().quit(1 if _failed else 0)


func _fail(reason: String) -> void:
	if _failed:
		return
	_failed = true
	_failure_reason = reason
	print("PLAY_REPRO failure=%s" % reason)
	_phase = Phase.DONE


func _release_all() -> void:
	for action: String in ACTIONS:
		Input.action_release(action)


func _find_local_player() -> PlayerActor:
	var local_peer_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	var arenas := get_tree().root.find_children("*", "Arena", true, false)
	for arena_node in arenas:
		var arena := arena_node as Arena
		if arena == null:
			continue
		var player := arena.actor_for_peer(local_peer_id)
		if player != null:
			return player
	var found := get_tree().root.find_children("*", "PlayerActor", true, false)
	for player_node in found:
		var player := player_node as PlayerActor
		if player != null and player.owner_peer_id == local_peer_id:
			return player
	return null
