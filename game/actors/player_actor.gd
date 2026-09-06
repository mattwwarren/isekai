class_name PlayerActor
extends Actor

## D-AUTH draws the line here: movement and this player's own dodge start are
## predicted locally so the square answers the key immediately; everything a
## verb actually *decides* is the authority's, arriving back through the
## synchronizer.

## The radial's four quadrants while `social_menu` is held. They reuse the
## movement actions because the menu *is* the movement stick, redirected.
const SOCIAL_RADIAL := {
	"move_up": "persuade",
	"move_right": "intimidate",
	"move_down": "deceive",
	"move_left": "soothe",
}
const RECONCILE_EPSILON := 24.0
## Whose square this is has to be legible at a glance, so the player's fill is
## an identity rather than a disposition reading like every other body's.
const COLOR_PLAYER := Color(0.85, 0.87, 0.9, 1)
const CAMERA_SMOOTHING_SPEED := 8.0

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

var _predicted_position := Vector2.ZERO

@onready var _facing_tick: ColorRect = $VisualOffset/FacingTick


func _ready() -> void:
	super()
	_predicted_position = position
	if is_local_player():
		_attach_local_camera()
		_attach_attention_line()
		_attach_warp_menu()


func _physics_process(_delta: float) -> void:
	if not is_local_player():
		_reconcile()
		return
	social_menu_open = is_social_menu_held()
	var direction := Vector2.ZERO if social_menu_open else _movement_input()
	movement_component.input_direction = direction
	if not direction.is_zero_approx():
		facing_direction = direction.normalized()
	_poll_verbs()
	_predicted_position = position


func is_local_player() -> bool:
	return multiplayer.has_multiplayer_peer() and multiplayer.get_unique_id() == owner_peer_id


func body_color() -> Color:
	return COLOR_PLAYER


## Built here rather than baked into `player_actor.tscn`: the scene is
## replicated to every peer, so a camera in it would ride each remote copy too
## and which body the view followed would come down to spawn order.
func _attach_local_camera() -> void:
	var camera := Camera2D.new()
	camera.name = "Camera2D"
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = CAMERA_SMOOTHING_SPEED
	camera.zoom = Vector2.ONE
	add_child(camera)
	# Only ever after the camera is in the tree — a Camera2D cannot make itself
	# current before it has a viewport to be current in.
	camera.make_current()


## Same reasoning as the camera above, for the same reason: a reveal that rode
## every replicated copy would show every player what every *other* player has
## observed, which is exactly what observe is supposed to be spent on.
func _attach_attention_line() -> void:
	var line := AttentionLine.new()
	line.name = "AttentionLine"
	line.owner_actor = self
	line.ttl_ms = verb_controller.social_params.observed_by_ttl_ms
	add_child(line)


## Third of the same kind: where the local player has been is the local
## player's screen's business, so the menu is attached here rather than baked
## into the replicated scene every peer receives.
func _attach_warp_menu() -> void:
	var menu := WarpMenu.new()
	menu.name = "WarpMenu"
	menu.arena = Arena.containing(self)
	menu.player = self
	add_child(menu)


func _update_body_visual() -> void:
	super()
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


func _poll_verbs() -> void:
	if Input.is_action_just_pressed("dodge"):
		open_iframes(verb_controller.verb_params.dodge.window_ms)
		# The same predicted dual-write as the i-frames beside it, for the same
		# reason: waiting for the authority's stamp to replicate back would put
		# the trail a round trip behind the roll it is drawing. The authoritative
		# write lands moments later and may re-arm the trail once; that is the
		# existing D-AUTH prediction exception, not new state to suppress it.
		last_dodge_at_ms = Time.get_ticks_msec()
		verb_controller.request_verb.rpc_id(1, "dodge", {})
	if Input.is_action_just_pressed("jump"):
		verb_controller.request_verb.rpc_id(1, "jump", {})
	if Input.is_action_just_pressed("strike"):
		verb_controller.request_verb.rpc_id(1, "strike", {"target_path": _aimed_target_path()})
	if Input.is_action_just_pressed("block"):
		verb_controller.request_verb.rpc_id(1, "block", {})
	elif Input.is_action_just_released("block"):
		verb_controller.release_block.rpc_id(1)
	if Input.is_action_just_pressed("observe"):
		verb_controller.request_verb.rpc_id(1, "observe", {"target_path": _aimed_target_path()})
	_poll_stance()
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
	if not social_menu_open:
		return
	for action in SOCIAL_RADIAL:
		if Input.is_action_just_pressed(action):
			var aim := {"target_path": _aimed_target_path()}
			verb_controller.request_verb.rpc_id(1, SOCIAL_RADIAL[action], aim)


## The nearest body inside strike range, by path so the authority resolves the
## reference rather than trusting a client-supplied one.
func _aimed_target_path() -> NodePath:
	var reach: float = verb_controller.verb_params.strike.range
	var nearest := nearest_peer_in_range(reach)
	return NodePath() if nearest == null else nearest.get_path()


## The authority's position is the truth; prediction only survives while it
## stays close enough that correcting would read as a rubber band.
func _reconcile() -> void:
	if _predicted_position.distance_to(position) > RECONCILE_EPSILON:
		_predicted_position = position
