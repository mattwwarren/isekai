class_name PlayerCameraRig
extends Node

## Drives the local player's `Camera2D` — attaching it, framing it to the room,
## leading it in the direction of travel, and cutting it back when a correction
## would otherwise put the body off screen.
##
## The camera-math itself stays on `PlayerActor` as static functions and
## constants: it is pure, it is what `test_local_camera.gd` asserts against, and
## statics cost nothing against the method ceiling this split exists to clear.
## What lives here is the stateful half — the two framing-handoff fields and the
## instance methods that read the tree.
##
## Every tree operation is rooted at `_player`, never at this node. The
## `Camera2D` must stay a child of the *actor*: a plain `Node` is not a
## `CanvasItem`, so a camera parented here would fall out of the actor's
## transform chain and stop following the body. `test_local_camera.gd` pins that
## placement directly by reading `client_actor.get_node("Camera2D")`.

var _camera_room_rect := Rect2()
## Instance id of the floor whose camera framing has already been shown. The
## player is spawned before the first floor arrives, so the placeholder-to-live
## handoff needs one explicit smoothing reset; the same applies when a descent
## replaces the floor root with a new one.
var _camera_floor_root_id := 0
## The lead actually written to `Camera2D.position`, eased toward
## `PlayerActor.camera_lead_direction_for_velocity`'s target rather than
## snapped to it. Independent of `Camera2D.position_smoothing`, which eases the
## camera's screen position toward this value in turn — two layers so a facing
## flip mid-lead does not read as a snap even before smoothing gets to it.
var _lead_vector := Vector2.ZERO

@onready var _player := get_parent() as PlayerActor


## Built here rather than baked into `player_actor.tscn`: the scene is
## replicated to every peer, so a camera in it would ride each remote copy too
## and which body the view followed would come down to spawn order.
func _attach_local_camera() -> void:
	var camera := Camera2D.new()
	camera.name = "Camera2D"
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = PlayerActor.CAMERA_SMOOTHING_SPEED
	# Room limits may be released or widened by a doorway crossing in the same
	# physics tick as movement. Smooth the follow target, but apply the limit
	# change immediately so a stale room edge cannot strand the body off-screen.
	camera.limit_smoothed = false
	_player.add_child(camera)
	# Only ever after the camera is in the tree — a Camera2D cannot make itself
	# current before it has a viewport to be current in.
	camera.make_current()
	_apply_camera_room_framing(camera)
	# Seed the smoothed camera at its first target. Leaving this at the default
	# zero makes the first physics tick animate from the player to the look-ahead
	# position, which looks like the player launches toward a screen corner before
	# any input has been received.
	_update_camera_lead(true)
	camera.reset_smoothing()
	_camera_floor_root_id = _current_floor_root_id()
	_camera_room_rect = _room_rect_px()


## Re-reads the room geometry every physics tick. The initial camera is attached
## before the floor document is built, so its first framing uses the placeholder
## fallback; this is the live-floor handoff that closes #69.
func _update_camera_room_framing() -> void:
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	var floor_root_id := _current_floor_root_id()
	var floor_handoff := floor_root_id != 0 and floor_root_id != _camera_floor_root_id
	var room := _room_rect_px()
	var room_transition := room != _camera_room_rect
	_apply_camera_room_framing(camera)
	if floor_root_id == 0:
		_camera_floor_root_id = 0
	else:
		_camera_floor_root_id = floor_root_id
	_camera_room_rect = room
	if floor_handoff or room_transition:
		# `_attach_local_camera()` seeded the placeholder target. Once the actual
		# room changes zoom and limits — or a body crosses a room/corridor boundary
		# — seed that new target too or smoothing makes the player appear to launch
		# during the handoff.
		_update_camera_lead(true)
		camera.reset_smoothing()


func _keep_camera_body_visible() -> void:
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	# A camera can lose its current flag while a scene is being reloaded or
	# while a Windows viewport is being recreated for a DPI/size change. In that
	# state Godot renders from the default canvas origin, which is the apparent
	# bottom-right spawn reported by playtesters. Reclaim it before evaluating
	# the normal smoothing path.
	if not camera.is_current():
		camera.make_current()
		camera.align()
		camera.reset_smoothing()
		camera.force_update_scroll()
		return
	var half_view := _viewport_size(camera) * 0.5 / camera.zoom
	var offset := _player.global_position - camera.get_screen_center_position()
	var margin := _player.half_extent() + PlayerActor.CAMERA_BODY_SCREEN_MARGIN_PX
	var safe_half_view := half_view - Vector2.ONE * margin
	# A large movement step or a network correction can cross the safe edge in
	# one physics tick. Cut only in that emergency; ordinary movement keeps the
	# eased follow and the player never spends a rendered frame off-screen.
	if absf(offset.x) > safe_half_view.x or absf(offset.y) > safe_half_view.y:
		_update_camera_lead(true)
		camera.make_current()
		camera.align()
		camera.reset_smoothing()
		camera.force_update_scroll()


## A containing live room owns both zoom and limits. The placeholder and the
## corridor sentinel intentionally release limits, and the sentinel leaves
## zoom untouched so a doorway transition does not cause a visible zoom snap.
func _apply_camera_room_framing(camera: Camera2D) -> void:
	var room := _room_rect_px()
	if room == Rect2():
		_release_camera_limits(camera)
		return

	var viewport_size := _viewport_size(camera)
	var viewport_width := viewport_size.x
	if viewport_width > 0.0:
		var zoom := PlayerActor.bounded_zoom_for_room_width(room.size.x, viewport_width)
		camera.zoom = Vector2.ONE * zoom

	var arena := Arena.containing(_player)
	if arena != null and arena.has_floor():
		var limits := PlayerActor.camera_limit_rect(room, viewport_size, camera.zoom)
		camera.limit_left = int(limits.position.x)
		camera.limit_right = int(limits.end.x)
		camera.limit_top = int(limits.position.y)
		camera.limit_bottom = int(limits.end.y)
	else:
		_release_camera_limits(camera)


## Godot's Camera2D defaults are intentionally very far away rather than
## literally infinite. Restore those defaults whenever no live room owns the
## camera, so a placeholder or corridor cannot inherit an old room's walls.
func _release_camera_limits(camera: Camera2D) -> void:
	camera.limit_left = -10000000
	camera.limit_right = 10000000
	camera.limit_top = -10000000
	camera.limit_bottom = 10000000


## The room the camera is framing. Walks up for the `Arena` rather than taking a
## reference: a body is spawned under `Actors` by the spawner, which hands it no
## arena of its own. A player standing outside any arena — every bare unit-test
## fixture — falls back to B1's placeholder floor.
func _room_rect_px() -> Rect2:
	var node := _player.get_parent()
	while node != null:
		if node is Arena:
			return (node as Arena).current_room_rect_px(_player.global_position)
		node = node.get_parent()
	return Arena.placeholder_floor_rect()


func _current_floor_root_id() -> int:
	var arena := Arena.containing(_player)
	if arena == null or not arena.is_floor_loaded() or arena.floor_state.floor_root == null:
		return 0
	return arena.floor_state.floor_root.get_instance_id()


## Camera2D's limits and its canvas transform use the logical viewport size, not
## the desktop's physical display rectangle. Keep the fallback for the one
## frame before a viewport is ready.
func _viewport_size(camera: Camera2D) -> Vector2:
	var logical_size := _player.get_viewport_rect().size
	if logical_size.x > 0.0 and logical_size.y > 0.0:
		return logical_size
	var viewport := camera.get_viewport()
	return viewport.get_visible_rect().size if viewport != null else Vector2.ZERO


## `_lead_vector` is its own eased state, layered underneath the camera's
## `position_smoothing`: that smoothing eases the rendered screen position
## toward whatever `camera.position` says, but without this inner ease the
## *target* itself would still snap the instant `facing_direction` flips (a
## strike aim) or velocity changes direction. `instant` is for the existing
## hard-cut sites — floor/room handoff, the emergency recenter, and the initial
## seed — which must land on the target in the same frame rather than ease
## into it.
func _update_camera_lead(instant := false) -> void:
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	var target := PlayerActor.camera_lead_offset(
		PlayerActor.camera_lead_direction_for_velocity(_player.velocity),
		_viewport_size(camera),
		camera.zoom
	)
	if instant:
		_lead_vector = target
	else:
		var weight := (
			1.0 - exp(-get_physics_process_delta_time() / PlayerActor.CAMERA_LEAD_EASE_SECONDS)
		)
		_lead_vector = _lead_vector.lerp(target, weight)
	camera.position = _lead_vector
