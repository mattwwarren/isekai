class_name PlayerActor
extends Actor

## D-AUTH draws the line here: movement and this player's own dodge start are
## predicted locally so the square answers the key immediately; everything a
## verb actually *decides* is the authority's, arriving back through the
## synchronizer.

## The radial's four wedges while `social_menu` is held, as the angle each one
## is drawn at — the menu *is* the movement stick, redirected, so up is
## persuade, right intimidate, and so round. Godot's +y runs down the screen, so
## up is the negative quarter-turn. Keyed off `SocialVerbs` rather than spelled
## out here — see that file for why.
const WEDGE_ANGLES := {
	SocialVerbs.PERSUADE: -PI * 0.5,
	SocialVerbs.INTIMIDATE: 0.0,
	SocialVerbs.DECEIVE: PI * 0.5,
	SocialVerbs.SOOTHE: PI,
}
## How far the stick has to leave centre before it counts as an aim. Below it
## the menu is open with nothing selected, which is what makes releasing on
## nothing a cancel rather than a coin flip between two wedges.
const SOCIAL_AIM_DEAD_ZONE := 0.2
const RECONCILE_EPSILON := 24.0
## One board-sized step makes WASD a legible movement decision while a hostile
## is engaged. Outside battle, the existing acceleration/friction movement stays
## untouched.
const TURN_MOVE_STEP_PX := 32.0
## Whose square this is has to be legible at a glance, so the player's fill is
## an identity rather than a disposition reading like every other body's.
const COLOR_PLAYER := Color(0.85, 0.87, 0.9, 1)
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
const CAMERA_LEAD_FACTOR := 0.2
## How far the body has to have moved from where it fell before the respawn
## counts as having happened. Keyed off position drift rather than off `is_dead`
## directly: a cross-floor respawn clears `is_dead` while the new floor is still
## building, and cutting the camera then would show the dim lifting over a floor
## that is not there yet. Two pixels clears the physics solver's own noise floor
## without waiting long enough to read as a late cut.
const RESPAWN_CUT_EPSILON_PX := 2.0

## A1's wisdom attribute, and the player's only defence against a social verb —
## a flat (1 - WIS/divisor) reduction on incoming will damage. A placeholder
## until the attribute system lands; no acceptance criterion turns on the exact
## number, only on the formula reading it.
@export var wis := 50.0

var social_menu_open := false
## Movement input zeroes the instant a key is released, but a standing player
## still faces somewhere — so the tick tracks the last direction actually
## travelled rather than the current input.
var facing_direction := Vector2.DOWN

## What this player is carrying and would lose (D-DEATH). Dropped whole onto a
## `Body` at the moment of death, and only recovered by walking back to it.
var carried_currency := 0
## True between the killing blow and the warp home. Server-owned like every other
## reading of what a verb decided.
var is_dead := false
## A terminal run state, also server-owned. Unlike `is_dead`, this is not cleared
## by the next death beat: it is the replicated latch that opens the local game
## over screen and keeps every gameplay action disabled until a restart.
var is_game_over := false
var game_over_reason := ""

## The last `decay_debt` the oracle stated, flattened onto the body so it reaches
## the owning peer through the same synchronizer everything else does.
var decay_pending := 0.0
var decay_floor := 0
var decay_skills: Array = []
## Bumped once per debt. The screen watches this rather than the fields above,
## which can legitimately repeat — two deaths on the same floor owing the same
## amount is an ordinary run, not a duplicate — the same "notice the value moved"
## convention `Actor._track_hp_change` uses.
var decay_seq := 0

var _predicted_position := Vector2.ZERO
var _camera_room_rect := Rect2()
## Instance id of the floor whose camera framing has already been shown. The
## player is spawned before the first floor arrives, so the placeholder-to-live
## handoff needs one explicit smoothing reset; the same applies when a descent
## replaces the floor root with a new one.
var _camera_floor_root_id := 0
var _social_wedge := ""
var _turn_move_held := false
var _decay_seq_seen := 0
## Open from the frame the death is noticed until the frame the respawn has
## actually moved the body. Local to the owning peer: the beat is a screen, and
## `is_dead` is the replicated state it watches.
var _death_beat_holding := false
var _death_spot := Vector2.ZERO
var _game_over_seen := false

@onready var _facing_tick: ColorRect = $VisualOffset/FacingTick


func _ready() -> void:
	super()
	_predicted_position = position
	if is_local_player():
		_attach_local_camera()
		_attach_attention_line()
		_attach_social_radial()
		_attach_warp_menu()
		_attach_decay_screen()
		_attach_death_overlay()
		_attach_run_event_screen()
		_attach_rebirth_screen()
		_attach_build_screen()
		_attach_level_up_screen()
		_attach_battle_action_menu()
		_attach_conversation_screen()
		_attach_touch_controls()
		_attach_game_over_screen()
		_attach_origin_flow()


func _process(delta: float) -> void:
	super(delta)
	if is_local_player():
		_keep_camera_body_visible()


func _physics_process(_delta: float) -> void:
	if not is_local_player():
		_reconcile()
		return
	var arena := Arena.containing(self)
	_watch_game_over()
	_watch_origin_abandoned()
	_watch_decay_debt()
	_watch_death_beat()
	_update_camera_room_framing()
	# A player choosing what to lose is not also dodging, and neither is one who
	# is dead. The gate is here rather than inside each poll so movement stops
	# too: the body standing still is what makes either read as a pause rather
	# than an overlay. `_death_beat_holding` outlives `is_dead` by the frames a
	# cross-floor respawn spends loading, which is exactly the window where a
	# still-frozen screen must not accept a movement key.
	if (
		is_game_over
		or is_dead
		or _death_beat_holding
		or is_decay_screen_open()
		or is_run_event_screen_open()
		or is_rebirth_screen_open()
		or is_conversation_screen_open()
		or _is_level_up_screen_open()
		or _is_origin_open()
		or (arena != null and not arena.is_floor_loaded())
	):
		movement_component.input_direction = Vector2.ZERO
		movement_component.hard_stop()
		# A listen server creates the player before FloorLoader finishes. The
		# placeholder is drawn ground only, with no collision bodies underneath it,
		# so accepting input in this window sends the body into the void. Keep the
		# body and its predicted copy still until a real floor owns the position.
		_update_camera_lead()
		_predicted_position = position
		return
	var turn_based_combat := arena != null and arena.turn_controller.is_combat_for(self)
	var touch_controls := _touch_controls()
	var touch_enabled := touch_controls != null
	if turn_based_combat:
		if not arena.turn_controller.is_player_turn(self):
			movement_component.input_direction = Vector2.ZERO
			movement_component.hard_stop()
			return
		# The action panel is the readable turn-based control for keyboard/mouse.
		# Touch opts into the same action poll as real-time input, including the
		# radial, because its CanvasLayer replaces that panel on a small screen.
		social_menu_open = touch_enabled and is_social_menu_held()
		movement_component.input_direction = Vector2.ZERO
		if not social_menu_open and _poll_turn_move():
			_predicted_position = position
			return
		var battle_menu := battle_action_menu()
		# The visible buttons own their mouse/key actions. Skipping the low-level
		# polling while the panel is present prevents a left click on Strike from
		# resolving once through the button and once through InputMap. Touch mode
		# hides that panel and deliberately uses this same poll instead.
		if not touch_enabled and battle_menu != null and battle_menu.is_open():
			_predicted_position = position
			return
		_update_touch_facing()
		_poll_verbs(not touch_enabled)
		_predicted_position = position
		return
	_turn_move_held = false
	social_menu_open = is_social_menu_held()
	var direction := Vector2.ZERO if social_menu_open else _movement_input()
	movement_component.input_direction = direction
	if not direction.is_zero_approx():
		facing_direction = direction.normalized()
	_update_touch_facing()
	_update_camera_lead()
	_poll_verbs()
	_predicted_position = position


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
## scalar, so a body facing south leads by a share of the viewport's height.
static func camera_lead_offset(
	facing: Vector2, viewport_size: Vector2, zoom: Vector2, lead_factor := CAMERA_LEAD_FACTOR
) -> Vector2:
	return facing * viewport_size * lead_factor / zoom


## Which wedge an aim vector selects, or "" for none. Dominant axis wins, and a
## dead heat between them resolves vertical — so a perfect diagonal still lands
## on exactly one wedge rather than on whichever comparison happened to run
## first.
static func wedge_for_input(vector: Vector2) -> String:
	if vector.length() < SOCIAL_AIM_DEAD_ZONE:
		return ""
	if absf(vector.x) > absf(vector.y):
		return SocialVerbs.INTIMIDATE if vector.x > 0.0 else SocialVerbs.SOOTHE
	return SocialVerbs.DECEIVE if vector.y > 0.0 else SocialVerbs.PERSUADE


func is_local_player() -> bool:
	# A headless offline run has no ENet peer, but it still has one authoritative
	# player. Treat that body as local so the same movement, overlays and camera
	# path are exercised by the sandbox and by the networked listen server.
	if not multiplayer.has_multiplayer_peer():
		return is_multiplayer_authority()
	return multiplayer.get_unique_id() == owner_peer_id


func body_color() -> Color:
	return COLOR_PLAYER


## A corpse is not a body a verb can reach (#83). The whole inert rule reduces
## to this one override: `Actor.peers()` filters on it, so every target search,
## attention line and observer roll drops the dead player without knowing what a
## death is, and `VerbController._target_for()` refuses the two aim shapes that
## name a target without searching.
## A body whose run has not begun is not in the fight yet. Read off the
## authority-owned `RunState.origin_pending` rather than off the local screens,
## so every peer answers this the same way -- `EnemySquare.prepare_turn_attack`,
## `TurnBasedCombat.is_combat_for` and `VerbController`'s aim filter all ask it,
## and a frozen body inside an aggro radius would otherwise be hit by an enemy
## it is not allowed to answer.
func is_targetable() -> bool:
	return not is_dead and not is_game_over and not _run_not_begun()


func _run_not_begun() -> bool:
	var arena := Arena.containing(self)
	return arena != null and arena.run_state.origin_pending


## A player's corpse remains for the death beat and stands back up, so it does
## not use the short non-player fade.
func death_fade_ms() -> float:
	return 0.0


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
	add_child(camera)
	# Only ever after the camera is in the tree — a Camera2D cannot make itself
	# current before it has a viewport to be current in.
	camera.make_current()
	_apply_camera_room_framing(camera)
	# Seed the smoothed camera at its first target. Leaving this at the default
	# zero makes the first physics tick animate from the player to the look-ahead
	# position, which looks like the player launches toward a screen corner before
	# any input has been received.
	camera.position = camera_lead_offset(facing_direction, get_viewport_rect().size, camera.zoom)
	camera.reset_smoothing()
	_camera_floor_root_id = _current_floor_root_id()
	_camera_room_rect = _room_rect_px()


## Re-reads the room geometry every physics tick. The initial camera is attached
## before the floor document is built, so its first framing uses the placeholder
## fallback; this is the live-floor handoff that closes #69.
func _update_camera_room_framing() -> void:
	var camera := get_node_or_null("Camera2D") as Camera2D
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
		_update_camera_lead()
		camera.reset_smoothing()


## Movement runs in a child physics callback, after PlayerActor's own callback.
## Re-read the room after the body has actually crossed a doorway so the camera
## releases/restores its limits in the same frame as the movement, rather than
## spending one rendered frame clamped to the room the body just left.
func post_move_step() -> void:
	if not is_local_player():
		return
	_update_camera_room_framing()
	_update_camera_lead()
	_keep_camera_body_visible()


func _keep_camera_body_visible() -> void:
	var camera := get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	var half_view := get_viewport_rect().size * 0.5 / camera.zoom
	var offset := global_position - camera.get_screen_center_position()
	var safe_half_view := half_view - Vector2.ONE * (half_extent() + CAMERA_BODY_SCREEN_MARGIN_PX)
	# A large movement step or a network correction can cross the safe edge in
	# one physics tick. Cut only in that emergency; ordinary movement keeps the
	# eased follow and the player never spends a rendered frame off-screen.
	if absf(offset.x) > safe_half_view.x or absf(offset.y) > safe_half_view.y:
		_update_camera_lead()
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

	var viewport_width := get_viewport_rect().size.x
	if viewport_width > 0.0:
		var zoom := bounded_zoom_for_room_width(room.size.x, viewport_width)
		camera.zoom = Vector2.ONE * zoom

	var arena := Arena.containing(self)
	if arena != null and arena.has_floor():
		var limits := camera_limit_rect(room, get_viewport_rect().size, camera.zoom)
		camera.limit_left = int(limits.position.x)
		camera.limit_right = int(limits.end.x)
		camera.limit_top = int(limits.position.y)
		camera.limit_bottom = int(limits.end.y)
	else:
		_release_camera_limits(camera)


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


## Godot's Camera2D defaults are intentionally very far away rather than
## literally infinite. Restore those defaults whenever no live room owns the
## camera, so a placeholder or corridor cannot inherit an old room's walls.
func _release_camera_limits(camera: Camera2D) -> void:
	camera.limit_left = -10000000
	camera.limit_right = 10000000
	camera.limit_top = -10000000
	camera.limit_bottom = 10000000


## Same reasoning as the camera above, for the same reason: a reveal that rode
## every replicated copy would show every player what every *other* player has
## observed, which is exactly what observe is supposed to be spent on.
func _attach_attention_line() -> void:
	var line := AttentionLine.new()
	line.name = "AttentionLine"
	line.owner_actor = self
	line.ttl_ms = verb_controller.social_params.observed_by_ttl_ms
	add_child(line)


## And again for the radial: the menu is this player's own selection, so drawing
## it on every replicated copy would show the whole table what one player is
## about to say.
func _attach_social_radial() -> void:
	var menu := SocialRadialMenu.new()
	menu.name = "SocialRadialMenu"
	menu.owner_player = self
	add_child(menu)


## The room the camera is framing. Walks up for the `Arena` rather than taking a
## reference: a body is spawned under `Actors` by the spawner, which hands it no
## arena of its own. A player standing outside any arena — every bare unit-test
## fixture — falls back to B1's placeholder floor.
func _room_rect_px() -> Rect2:
	var node := get_parent()
	while node != null:
		if node is Arena:
			return (node as Arena).current_room_rect_px(global_position)
		node = node.get_parent()
	return Arena.placeholder_floor_rect()


func _current_floor_root_id() -> int:
	var arena := Arena.containing(self)
	if arena == null or not arena.is_floor_loaded() or arena.floor_state.floor_root == null:
		return 0
	return arena.floor_state.floor_root.get_instance_id()


## Written into the camera's own `position` rather than eased by hand: the camera
## already runs `position_smoothing`, which interpolates exactly that property,
## so the lead arrives as a drift rather than a snap for free.
func _update_camera_lead() -> void:
	var camera := get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	camera.position = camera_lead_offset(facing_direction, get_viewport_rect().size, camera.zoom)


## Third of the same kind: where the local player has been is the local
## player's screen's business, so the menu is attached here rather than baked
## into the replicated scene every peer receives.
func _attach_warp_menu() -> void:
	var menu := WarpMenu.new()
	menu.name = "WarpMenu"
	menu.arena = Arena.containing(self)
	menu.player = self
	add_child(menu)


## Fourth of the same kind, and the only one opened by the authority rather than
## by a key: which skills fade is this player's choice about this player's tree.
func _attach_decay_screen() -> void:
	# Under a CanvasLayer rather than straight onto the body: a Control parented
	# to a Node2D inherits the camera's transform, so the panel would slide and
	# rescale with the square it belongs to.
	var layer := CanvasLayer.new()
	layer.name = "DecayLayer"
	var screen := DecayScreen.new()
	screen.name = "DecayScreen"
	screen.distribution_ready.connect(_on_distribution_ready)
	layer.add_child(screen)
	add_child(layer)


## Fifth of the same kind, and under its own `CanvasLayer` for the reason
## `_attach_decay_screen` states: a Control parented to a Node2D rides the
## camera's transform, and a full-screen dim that scaled with the square would
## not cover the screen at all.
func _attach_death_overlay() -> void:
	var layer := CanvasLayer.new()
	layer.name = "DeathLayer"
	var overlay := DeathOverlay.new()
	overlay.name = "DeathOverlay"
	layer.add_child(overlay)
	add_child(layer)


## Last in the local UI stack and on an explicit high CanvasLayer: game over is
## terminal, so a lower build, combat, decay, or conversation surface cannot
## remain interactive underneath it.
func _attach_game_over_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "GameOverLayer"
	layer.layer = 100
	var screen := GameOverScreen.new()
	screen.name = "GameOverScreen"
	screen.arena = Arena.containing(self)
	layer.add_child(screen)
	add_child(layer)


## The opening cards and the First Loan, in that order and only once per run.
## `RunState.origin_pending` is the only thing that says the loan is still owed,
## so a body that joins a run already under way gets neither surface — and
## neither does a launch that never armed one (a bot, a capture driver, a
## headless server, or `--skip-intro`).
##
## Authority-only: the loan is a durable run decision (D-AUTH), and a client
## that cannot commit the answer must not be shown the question.
##
## On its own high `CanvasLayer` for the reason the game-over screen is on one:
## the run has not started yet, so nothing underneath may be reachable. The
## intro is added after the screen so the cards draw over it while they play.
func _attach_origin_flow() -> void:
	var arena := Arena.containing(self)
	if arena == null or not arena.is_multiplayer_authority() or not arena.run_state.origin_pending:
		return
	var layer := CanvasLayer.new()
	layer.name = "OriginLayer"
	layer.layer = 90
	var screen := OriginScreen.new()
	screen.name = "OriginScreen"
	screen.arena = arena
	screen.player = self
	layer.add_child(screen)
	var intro := IntroSequence.new()
	intro.name = "IntroSequence"
	intro.finished.connect(_on_intro_finished)
	layer.add_child(intro)
	add_child(layer)
	intro.play()


func _on_intro_finished() -> void:
	var screen := _origin_screen()
	if screen != null:
		screen.open(self)


## A body that goes down before it answered gives the loan up. `is_targetable`
## should make this unreachable -- nothing may attack a run that has not begun --
## so this is the second line rather than the first: a question nobody can answer
## must still stop being asked, or every screen behind it stays unreachable.
func _watch_origin_abandoned() -> void:
	if not is_dead and not is_game_over:
		return
	var layer := get_node_or_null("OriginLayer")
	if layer == null:
		return
	var intro := _intro_sequence()
	if intro != null and intro.is_playing():
		intro.skip()
	var screen := _origin_screen()
	if screen != null and screen.is_open():
		screen.close()
	var arena := Arena.containing(self)
	if arena != null and arena.is_multiplayer_authority():
		arena.run_state.forgo_origin()


func _attach_run_event_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "RunEventLayer"
	var screen := RunEventScreen.new()
	screen.name = "RunEventScreen"
	screen.arena = Arena.containing(self)
	layer.add_child(screen)
	add_child(layer)


func _attach_rebirth_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "RebirthLayer"
	var screen := RebirthScreen.new()
	screen.name = "RebirthScreen"
	screen.arena = Arena.containing(self)
	layer.add_child(screen)
	add_child(layer)


func _attach_build_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "BuildLayer"
	var screen := BuildScreen.new()
	screen.name = "BuildScreen"
	screen.arena = Arena.containing(self)
	screen.player = self
	layer.add_child(screen)
	add_child(layer)


func _attach_level_up_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "LevelUpLayer"
	var screen := LevelUpScreen.new()
	screen.name = "LevelUpScreen"
	screen.arena = Arena.containing(self)
	screen.player = self
	layer.add_child(screen)
	add_child(layer)


## The readable battle controls live on a CanvasLayer for the same reason as
## BuildScreen: a panel parented directly to this square would move with the
## camera. It is attached only to the local player, never to replicated copies.
func _attach_battle_action_menu() -> void:
	var layer := CanvasLayer.new()
	layer.name = "BattleActionLayer"
	var menu := BattleActionMenu.new()
	menu.name = "BattleActionMenu"
	menu.arena = Arena.containing(self)
	menu.player = self
	layer.add_child(menu)
	add_child(layer)


func _attach_conversation_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "ConversationLayer"
	var screen := ConversationScreen.new()
	screen.name = "ConversationScreen"
	screen.arena = Arena.containing(self)
	layer.add_child(screen)
	add_child(layer)


## Touch is an opt-in local surface: a desktop needs `--touch`, while a phone
## advertises itself through the display server. Like the camera and every
## other local UI, this is attached after the replicated player exists and
## never appears on a remote mirror.
func _attach_touch_controls() -> void:
	if not TouchControls.should_show(
		DisplayServer.is_touchscreen_available(), OS.get_cmdline_user_args()
	):
		return
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	var controls := TouchControls.new()
	controls.name = "TouchControls"
	controls.player = self
	layer.add_child(controls)
	add_child(layer)
	var battle_menu := battle_action_menu()
	if battle_menu != null:
		battle_menu.touch_controls_active = true


func decay_screen() -> DecayScreen:
	return get_node_or_null("DecayLayer/DecayScreen") as DecayScreen


func death_overlay() -> DeathOverlay:
	return get_node_or_null("DeathLayer/DeathOverlay") as DeathOverlay


func run_event_screen() -> RunEventScreen:
	return get_node_or_null("RunEventLayer/RunEventScreen") as RunEventScreen


func rebirth_screen() -> RebirthScreen:
	return get_node_or_null("RebirthLayer/RebirthScreen") as RebirthScreen


func build_screen() -> BuildScreen:
	return get_node_or_null("BuildLayer/BuildScreen") as BuildScreen


func _level_up_screen() -> LevelUpScreen:
	return get_node_or_null("LevelUpLayer/LevelUpScreen") as LevelUpScreen


func _intro_sequence() -> IntroSequence:
	return get_node_or_null("OriginLayer/IntroSequence") as IntroSequence


func _origin_screen() -> OriginScreen:
	return get_node_or_null("OriginLayer/OriginScreen") as OriginScreen


func battle_action_menu() -> BattleActionMenu:
	return get_node_or_null("BattleActionLayer/BattleActionMenu") as BattleActionMenu


func conversation_screen() -> ConversationScreen:
	return get_node_or_null("ConversationLayer/ConversationScreen") as ConversationScreen


func game_over_screen() -> GameOverScreen:
	return get_node_or_null("GameOverLayer/GameOverScreen") as GameOverScreen


func _touch_controls() -> TouchControls:
	return get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls


## The touch layer never mutates the replicated actor. It only keeps the latest
## aim reading; the owning player copies that reading into the same facing field
## keyboard movement already updates, so strike input still travels through the
## existing poll and authority request path.
func _update_touch_facing() -> void:
	var controls := _touch_controls()
	if controls == null:
		return
	var direction := controls.strike_aim_direction()
	if not direction.is_zero_approx():
		facing_direction = direction


func is_run_event_screen_open() -> bool:
	var screen := run_event_screen()
	return screen != null and screen.is_open()


func is_rebirth_screen_open() -> bool:
	var screen := rebirth_screen()
	return screen != null and screen.is_open()


func is_conversation_screen_open() -> bool:
	var screen := conversation_screen()
	return screen != null and screen.is_open()


func is_game_over_screen_open() -> bool:
	var screen := game_over_screen()
	return screen != null and screen.is_open()


## True from the first opening card until the loan is taken. One predicate for
## both surfaces because the body is frozen for the same reason throughout: the
## run has not begun.
func _is_origin_open() -> bool:
	var intro := _intro_sequence()
	if intro != null and intro.is_playing():
		return true
	var screen := _origin_screen()
	return screen != null and screen.is_open()


func _is_level_up_screen_open() -> bool:
	var screen := _level_up_screen()
	return screen != null and screen.is_open()


## The beat, as two edges rather than as a duration: the frame the death is
## first seen, and the frame the respawn has actually moved the body. Nothing
## announces either — `is_dead` and `global_position` both arrive replicated —
## so both are noticed by watching a value move, the same convention
## `_watch_decay_debt` and `Actor._track_hp_change` already follow.
##
## The camera cut is deliberately not smoothed: `Camera2D.position_smoothing` is
## what makes ordinary movement read as a follow, and letting it interpolate
## across a respawn would fly the view over the whole floor instead of cutting.
func _watch_death_beat() -> void:
	if is_game_over:
		return
	var overlay := death_overlay()
	if overlay == null:
		return
	if is_dead and not _death_beat_holding:
		_death_beat_holding = true
		_death_spot = global_position
		# Freezing the input alone leaves friction to carry whatever the body had
		# when it fell, which is a corpse coasting for the length of the beat.
		movement_component.hard_stop()
		overlay.show_death(_floor_index())
		return
	if _death_beat_holding and global_position.distance_to(_death_spot) > RESPAWN_CUT_EPSILON_PX:
		_death_beat_holding = false
		var camera := get_node_or_null("Camera2D") as Camera2D
		if camera != null:
			camera.reset_smoothing()
		overlay.lift()


## The authority flips the replicated latch; this peer owns the screen that
## explains it. Closing the lower decision surfaces here also handles a run
## ending because another player exhausted the shared run's last resource.
func _watch_game_over() -> void:
	var screen := game_over_screen()
	if not is_game_over:
		if _game_over_seen:
			_game_over_seen = false
			if screen != null:
				screen.close()
		return
	if _game_over_seen:
		return
	_game_over_seen = true
	_death_beat_holding = false
	var overlay := death_overlay()
	if overlay != null:
		overlay.lift()
	var decay := decay_screen()
	if decay != null:
		decay.visible = false
	var rebirth := rebirth_screen()
	if rebirth != null:
		rebirth.close()
	var level_up := _level_up_screen()
	if level_up != null:
		level_up.close()
	if screen != null:
		screen.open(self, game_over_reason, _floor_index())


## The floor the death happened on. `Arena.floor_index_of` is the one place
## the arena-fallback rule lives; `VerbController._floor_index` shares it too.
func _floor_index() -> int:
	return Arena.floor_index_of(self)


func is_decay_screen_open() -> bool:
	var screen := decay_screen()
	return screen != null and screen.visible


## The debt is replicated, not signalled: `Arena` writes the fields and bumps the
## counter on the authority, and the owning peer notices the counter moved.
func _watch_decay_debt() -> void:
	if decay_seq == _decay_seq_seen:
		return
	_decay_seq_seen = decay_seq
	var screen := decay_screen()
	if screen == null:
		return
	(
		screen
		. open_with_debt(
			{
				"actor": actor_id,
				"floor": decay_floor,
				"pending_decay": decay_pending,
				"skills": decay_skills,
			}
		)
	)


func _on_distribution_ready(distribution: Dictionary) -> void:
	submit_decay.rpc_id(1, distribution)


## The answer travels to the authority the same way a verb request does, and
## reaches the oracle through the arena's own client — the same shape
## `Stairs.touch` uses for `floor_loader`. Only ever `rpc_id(1, ...)`, so this
## body runs on the server: a client posting its own distribution would be
## spending proficiency nobody watched it agree to (D-AUTH, D-SPLIT).
##
## `any_peer` accepts the call from anyone, so this node -- one `PlayerActor`
## among possibly several, all visible to every client -- has to check for
## itself that the call actually came from the peer it belongs to, and that the
## distribution names that same player, before ever forwarding it. Skipping
## either check would let one client zero or reassign a different player's
## skill decay by calling this RPC against that player's node with a forged
## `distribution["actor"]` (#17 cycle 3 MUST_FIX).
@rpc("any_peer", "call_local", "reliable")
func submit_decay(distribution: Dictionary) -> void:
	var arena := Arena.containing(self)
	if is_game_over or arena == null or not arena.is_multiplayer_authority():
		return
	# `call_local` also runs this on the caller's own machine, where no RPC is
	# actually in flight and `get_remote_sender_id()` reads 0 -- treat that as
	# "sent by the local peer" (matters when the server is itself the owning
	# player, i.e. a listen-server host playing).
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	if sender_id != owner_peer_id or String(distribution.get("actor", "")) != actor_id:
		return
	arena.decay_client.send_distribution(distribution)


func _update_body_visual() -> void:
	super()
	# The corpse look is the `Body` node the death already drops at this spot —
	# a flattened, muted rect — so the swap is this square getting out of its
	# way rather than a second corpse colour to keep in step with it (#83).
	_body.visible = not is_dead and not is_game_over
	_facing_tick.visible = not is_dead and not is_game_over
	# Half the body's own size, so the tick sits on the edge it points at even
	# if the body's dimensions ever change — no separate constant to drift.
	var facing_tick_radius_px := _body.size.x * 0.5
	_facing_tick.position = _body_rest_position_center() + facing_direction * facing_tick_radius_px


## `_body_rest_position` is the ColorRect's top-left corner; the tick orbits
## the body's middle.
func _body_rest_position_center() -> Vector2:
	return _body_rest_position + _body.size * 0.5


## Held rather than tapped: the radial menu is open for as long as the key is
## down, and the social verb fires from the menu's selection.
func is_social_menu_held() -> bool:
	return Input.is_action_pressed("social_menu")


func _movement_input() -> Vector2:
	return Input.get_vector("move_left", "move_right", "move_up", "move_down")


## One discrete move during turn-based combat. The held-direction latch makes a
## key press one action even if the player keeps it down while the enemy response
## and its next telegraph are being shown.
func _poll_turn_move() -> bool:
	var direction := _movement_input()
	if direction.is_zero_approx():
		_turn_move_held = false
		return false
	if _turn_move_held:
		return false
	_turn_move_held = true
	facing_direction = direction.normalized()
	movement_component.turn_step(direction, TURN_MOVE_STEP_PX)
	var arena := Arena.containing(self)
	if arena != null:
		arena.turn_controller.player_move_resolved(self)
	return true


func request_battle_action(verb: String, target: Actor = null) -> void:
	var arena := Arena.containing(self)
	if is_dead or is_game_over or (arena != null and arena.run_state.pending_level_ups > 0):
		return
	if not VerbController.TARGETED_VERBS.has(verb):
		if verb not in ["dodge", "block", "jump"]:
			return
	var aim := {}
	if VerbController.TARGETED_VERBS.has(verb):
		if multiplayer.has_multiplayer_peer():
			if target != null:
				aim["target_path"] = target.get_path()
			else:
				aim["target_path"] = _aimed_target_path(verb)
		else:
			# Unit fixtures have no SceneMultiplayer path resolver. Keep the same
			# target query, but pass its object directly to the local authority.
			aim["target"] = target if target != null else aimed_target_for_verb(verb)
	if multiplayer.has_multiplayer_peer():
		verb_controller.request_verb.rpc_id(1, verb, aim)
	else:
		verb_controller.resolve(verb, aim)


func _poll_verbs(skip_social := false) -> void:
	if Input.is_action_just_pressed("talk") and open_conversation():
		return
	if Input.is_action_just_pressed("dodge"):
		open_iframes(verb_controller.verb_params.dodge.window_ms)
		# The same predicted dual-write as the i-frames beside it, for the same
		# reason: waiting for the authority's stamp to replicate back would put
		# the trail a round trip behind the roll it is drawing. The authoritative
		# write lands moments later and may re-arm the trail once; that is the
		# existing D-AUTH prediction exception, not new state to suppress it.
		last_dodge_at_ms = Time.get_ticks_msec()
		request_battle_action("dodge")
	if Input.is_action_just_pressed("jump"):
		request_battle_action("jump")
	if Input.is_action_just_pressed("strike"):
		request_battle_action("strike")
	if Input.is_action_just_pressed("block"):
		request_battle_action("block")
	elif Input.is_action_just_released("block"):
		verb_controller.release_block.rpc_id(1)
	if Input.is_action_just_pressed("observe"):
		request_battle_action("observe")
	_poll_stance()
	if not skip_social:
		_poll_social()


func _poll_stance() -> void:
	_poll_stance_verb("sprint")
	_poll_stance_verb("crouch")
	_poll_stance_verb("sneak")


## Sprint, crouch and sneak are held stances: press starts the verb, release
## reverts it, mirroring block's own hold/release handling above.
func _poll_stance_verb(verb: String) -> void:
	if Input.is_action_just_pressed(verb):
		verb_controller.request_verb.rpc_id(1, verb, {})
	elif Input.is_action_just_released(verb):
		verb_controller.release_stance.rpc_id(1, verb)


func _poll_social() -> void:
	var fired := update_social_aim(_movement_input())
	if fired.is_empty():
		return
	request_battle_action(fired)


## The radial as one step: while the menu is held the aim only moves the
## selection, and the verb fires on release — so a mis-tap can be aimed off
## before letting go, and releasing on nothing cancels. Returns the verb to
## fire, or "".
##
## Kept apart from `Input` and from the RPC that carries the verb, the same split
## `EnemySquare.tick()` uses, so a headless suite can drive the mechanic without
## a multiplayer peer to make `_physics_process` run.
func update_social_aim(aim: Vector2) -> String:
	if social_menu_open:
		_social_wedge = wedge_for_input(aim)
		return ""
	var fired := _social_wedge
	_social_wedge = ""
	return fired


## What the drawn menu reads, and the only two things about it a headless run can
## see.
func aimed_wedge() -> String:
	return _social_wedge


func is_social_menu_visible() -> bool:
	return social_menu_open


## The nearest body inside the chosen verb's own range, by path so the
## authority resolves the reference rather than trusting a client-supplied one.
## The old helper always used strike.range, which made the social verbs appear
## unusable anywhere beyond melee even though their table ranges are larger.
func _aimed_target_path(verb := "strike") -> NodePath:
	var spec := verb_controller.verb_params.get_spec(verb)
	var reach := verb_controller.verb_params.strike.range if spec == null else spec.range
	var nearest := nearest_peer_in_range(reach)
	return NodePath() if nearest == null else nearest.get_path()


func aimed_target_for_verb(verb: String) -> Actor:
	var spec := verb_controller.verb_params.get_spec(verb)
	if spec == null:
		return null
	return nearest_peer_in_range(spec.range)


func nearest_conversation_target() -> NPCSquare:
	var nearest: NPCSquare = null
	var best := Arena.CONVERSATION_RANGE_PX
	for peer in peers():
		if not peer is NPCSquare:
			continue
		var candidate := peer as NPCSquare
		if candidate.persona_id.is_empty():
			continue
		var distance := edge_distance_to(candidate)
		if distance <= best:
			best = distance
			nearest = candidate
	return nearest


func open_conversation(target: NPCSquare = null) -> bool:
	var arena := Arena.containing(self)
	if arena == null or is_dead or is_game_over or arena.turn_controller.is_combat_for(self):
		return false
	var npc := target if target != null else nearest_conversation_target()
	if npc == null:
		return false
	if (
		npc.get_parent() != arena.actors
		or not npc.is_targetable()
		or npc.persona_id.is_empty()
		or edge_distance_to(npc) > Arena.CONVERSATION_RANGE_PX
	):
		return false
	var screen := conversation_screen()
	return screen != null and screen.open(npc, self)


## The authority's position is the truth; prediction only survives while it
## stays close enough that correcting would read as a rubber band.
func _reconcile() -> void:
	if _predicted_position.distance_to(position) > RECONCILE_EPSILON:
		_predicted_position = position
