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

var social_menu_open := false

var _predicted_position := Vector2.ZERO


func _ready() -> void:
	super()
	_predicted_position = position


func _physics_process(_delta: float) -> void:
	if not is_local_player():
		_reconcile()
		return
	social_menu_open = is_social_menu_held()
	movement_component.input_direction = (Vector2.ZERO if social_menu_open else _movement_input())
	_poll_verbs()
	_predicted_position = position


func is_local_player() -> bool:
	return multiplayer.has_multiplayer_peer() and multiplayer.get_unique_id() == owner_peer_id


## Held rather than tapped: the radial menu is open for as long as the key is
## down, and the social verb fires from the menu's selection.
func is_social_menu_held() -> bool:
	return Input.is_action_pressed("social_menu")


func _movement_input() -> Vector2:
	return Input.get_vector("move_left", "move_right", "move_up", "move_down")


func _poll_verbs() -> void:
	if Input.is_action_just_pressed("dodge"):
		open_iframes(verb_controller.verb_params.dodge.window_ms)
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
