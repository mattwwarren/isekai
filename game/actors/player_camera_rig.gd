class_name PlayerCameraRig
extends Node

## Drives the local player's `Camera2D` — attaching it, framing it to the room,
## leading it in the direction of travel, and cutting it back when a correction
## would otherwise put the body off screen.
##
## The camera-math lives here too, beside its only consumer, as static functions
## and constants: it is pure, it is what `test_local_camera.gd` asserts against,
## and statics cost nothing against the method ceiling this split exists to
## clear. The rest is the stateful half — the two framing-handoff fields and the
## instance methods that read the tree.
##
## Every tree operation is rooted at `_player`, never at this node. The
## `Camera2D` must stay a child of the *actor*: a plain `Node` is not a
## `CanvasItem`, so a camera parented here would fall out of the actor's
## transform chain and stop following the body. `test_local_camera.gd` pins that
## placement directly by reading `client_actor.get_node("Camera2D")`.

const CAMERA_SMOOTHING_SPEED := 60.0
## How much of the viewport's width the current room is framed to cover.
const ROOM_FILL_FRACTION := 0.8
## A room-sized camera is useful once rooms become larger than the viewport, but
## the opening rooms are intentionally small. Without these bounds a 6x6 entry
## room magnifies to nearly 5x and hides the adjacent approach that can carry a
## hostile. Keep at least a normal 1:1 view while exploring, and never zoom so
## far out that a large room becomes unreadable.
const CAMERA_MIN_ZOOM := 0.75
const CAMERA_MAX_ZOOM := 1.0
## Let the camera begin following a doorway before the body crosses the room's
## exact edge. The corridor is three tiles wide, so half its width gives the
## player room to step through without the room clamp pinning the view behind
## them for one frame.
const CAMERA_ROOM_LIMIT_MARGIN_PX := Arena.TILE_PX * 1.5
## Reset the eased target before the body reaches the literal screen edge. A
## few pixels of slack covers a physics/network correction between the physics
## and rendered frames without making ordinary movement look unsmoothed.
const CAMERA_BODY_SCREEN_MARGIN_PX := 4.0
## How far ahead of the body the view sits, as a share of the viewport — so what
## the player is walking into is on screen before they reach it.
const CAMERA_LEAD_FACTOR := 0.08
## The lead vector's own ease, independent of `CAMERA_SMOOTHING_SPEED`'s outer
## camera-position ease. A facing flip during a strike aim is instant, but the
## lead it could otherwise put on screen is not — this is what keeps that flip
## from reading as a jolt while the player is still moving.
const CAMERA_LEAD_EASE_SECONDS := 0.25

var _camera_room_rect := Rect2()
## Instance id of the floor whose camera framing has already been shown. The
## player is spawned before the first floor arrives, so the placeholder-to-live
## handoff needs one explicit smoothing reset; the same applies when a descent
## replaces the floor root with a new one.
var _camera_floor_root_id := 0
## The lead actually written to `Camera2D.position`, eased toward
## `camera_lead_direction_for_velocity`'s target rather than snapped to it.
## Independent of `Camera2D.position_smoothing`, which eases the camera's screen
## position toward this value in turn — two layers so a facing flip mid-lead
## does not read as a snap even before smoothing gets to it.
var _lead_vector := Vector2.ZERO

@onready var _player := get_parent() as PlayerActor


## Built here rather than baked into `player_actor.tscn`: the scene is
## replicated to every peer, so a camera in it would ride each remote copy too
## and which body the view followed would come down to spawn order.
func _attach_local_camera() -> void:
	var camera := Camera2D.new()
	camera.name = "Camera2D"
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = CAMERA_SMOOTHING_SPEED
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
	var margin := _player.half_extent() + CAMERA_BODY_SCREEN_MARGIN_PX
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
		var zoom := bounded_zoom_for_room_width(room.size.x, viewport_width)
		camera.zoom = Vector2.ONE * zoom

	var arena := Arena.containing(_player)
	if arena != null and arena.has_floor():
		var limits := camera_limit_rect(room, viewport_size, camera.zoom)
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
	var target := camera_lead_offset(
		camera_lead_direction_for_velocity(_player.velocity), _viewport_size(camera), camera.zoom
	)
	if instant:
		_lead_vector = target
	else:
		var weight := 1.0 - exp(-get_physics_process_delta_time() / CAMERA_LEAD_EASE_SECONDS)
		_lead_vector = _lead_vector.lerp(target, weight)
	camera.position = _lead_vector


## The zoom that frames a room `room_width_px` across so it covers
## `fill_fraction` of the viewport's width. Godot 4's `Camera2D.zoom` magnifies —
## a world span of W draws W * zoom pixels wide — so a larger room resolves to a
## *smaller* zoom, which is what makes "the current room fills the view" hold
## across floor sizes rather than only at B1's.
static func zoom_for_room_width(
	room_width_px: float, viewport_width_px: float, fill_fraction := ROOM_FILL_FRACTION
) -> float:
	return fill_fraction * viewport_width_px / room_width_px


## The raw room-fit rule is still useful as a design measurement, but it cannot
## be the live exploration rule: small entry rooms would make the player blind
## to the next approach. The bounded value is what the camera actually uses.
static func bounded_zoom_for_room_width(
	room_width_px: float, viewport_width_px: float, fill_fraction := ROOM_FILL_FRACTION
) -> float:
	return clampf(
		zoom_for_room_width(room_width_px, viewport_width_px, fill_fraction),
		CAMERA_MIN_ZOOM,
		CAMERA_MAX_ZOOM
	)


## How far off centre the view sits, in world units. The lead is stated as a
## share of the *viewport*, which is a screen measurement, so it divides by the
## zoom on the way into world space — otherwise the same constant would read as a
## different fraction of the screen on every floor size. Per-axis rather than one
## scalar, so a body moving south leads by a share of the viewport's height.
static func camera_lead_offset(
	direction: Vector2, viewport_size: Vector2, zoom: Vector2, lead_factor := CAMERA_LEAD_FACTOR
) -> Vector2:
	return direction * viewport_size * lead_factor / zoom


## The direction the camera should lead toward. Driven by movement rather than
## `facing_direction`: facing flips instantly (a strike aim flips it), which
## would jolt the camera on every aim if the lead followed it, while a
## stationary player gets no lead at all.
static func camera_lead_direction_for_velocity(velocity: Vector2) -> Vector2:
	return Vector2.ZERO if velocity.is_zero_approx() else velocity.normalized()


## Camera2D behaves undefinedly when a room's limits are smaller than the
## visible world. Small entry rooms still use the normal exploration zoom, so
## give their limits a viewport-sized envelope on each side of the room. This
## keeps the room visible while still letting the camera follow a player to a
## wall; an envelope centred on the room would pin the camera there and make a
## corner walk look like the player left the floor.
##
## The floor bounds are deliberately not used to clamp that envelope. A live
## floor can be wider than the viewport while its entry room still sits at the
## floor edge. Clamping the viewport to the floor in that case moves the camera
## away from the player before the player has moved, which looks exactly like a
## zero-input launch into the void. Showing a little edge void is preferable to
## losing the local body from the screen.
static func camera_limit_rect(room: Rect2, viewport_size: Vector2, zoom: Vector2) -> Rect2:
	var margin := Vector2.ONE * CAMERA_ROOM_LIMIT_MARGIN_PX
	var minimum_half_view := viewport_size * 0.5 / zoom
	var minimum_span := minimum_half_view * 2.0
	var min_corner := room.position - margin
	var max_corner := room.end + margin
	for axis in 2:
		var room_span := max_corner[axis] - min_corner[axis]
		if room_span < minimum_span[axis]:
			# Let the camera centre travel across the whole room envelope. This
			# deliberately permits edge void so a body at the entry room's edge is
			# still visible on a floor wider than the viewport.
			min_corner[axis] = room.position[axis] - margin[axis] - minimum_half_view[axis]
			max_corner[axis] = room.end[axis] + margin[axis] + minimum_half_view[axis]
	return Rect2(min_corner, max_corner - min_corner)
