class_name Actor
extends CharacterBody2D

## Everything a verb can read or write about a body. Will and disposition are
## replicated from the first commit but inert in B1: social verbs validate and
## emit their Event, and B2 is where they start moving these numbers.

## Placeholder fills until the art pass. Disposition is already replicated and
## already drives `target_kind`, so the square's colour is a reading of state
## rather than decoration: a body that turns friendly under a social verb has
## to stop looking like a threat.
const COLOR_HOSTILE := Color(0.72, 0.24, 0.28, 1)
const COLOR_NEUTRAL := Color(0.55, 0.55, 0.58, 1)
const COLOR_FRIENDLY := Color(0.3, 0.65, 0.35, 1)
## The top-down view has no perspective to spend on height, so the third axis
## reads as a small lift for airborne and a darker fill for crouched — enough
## to tell which layer an attack can reach (D-VERBS).
const AIRBORNE_OFFSET_PX := -4.0
const CROUCH_FILL_MULTIPLIER := 0.6

@export var hp := 100.0
@export var hp_max := 100.0
@export var will := 100.0
@export var will_max := 100.0
## Below -0.3 reads as hostile, above 0.3 as friendly, between as neutral.
@export var disposition := 0.0

var actor_id := ""
var height_layer := HeightLayer.GROUND
var owner_peer_id := 1
var cooldowns: Dictionary = {}
## Wall-clock deadlines rather than counters, so a window is read at the moment
## an attack resolves instead of being decremented every frame.
var block_press_time_ms := -1
var iframe_until_ms := 0
var stagger_until_ms := 0
var blocking := false

@onready var movement_component: MovementComponent = $MovementComponent
@onready var stamina_component: StaminaComponent = $StaminaComponent
@onready var verb_controller: VerbController = $VerbController

@onready var _body: ColorRect = $Body
@onready var _stamina_bar: ProgressBar = $StaminaBar
@onready var _body_rest_position: Vector2 = _body.position


## An Event's `actor` must be a non-empty string, so a body that reached the
## tree without an id gets a stable one rather than emitting an invalid Event.
func _ready() -> void:
	if actor_id.is_empty():
		actor_id = "actor:%d" % get_instance_id()


## Deliberately `_process`, not `_physics_process`: what a square looks like is
## every peer's business, but only the authority is allowed to tick the
## gameplay state underneath it (D-AUTH). Splitting them means a remote body
## still draws its replicated disposition, height and stamina correctly.
func _process(_delta: float) -> void:
	_update_body_visual()
	_update_bars()


## The three disposition bands, as fills. Overridden by anything whose colour
## is an identity rather than a reading.
func body_color() -> Color:
	match disposition_kind():
		"hostile":
			return COLOR_HOSTILE
		"friendly":
			return COLOR_FRIENDLY
		_:
			return COLOR_NEUTRAL


func height_offset() -> float:
	if height_layer == HeightLayer.AIRBORNE:
		return AIRBORNE_OFFSET_PX
	return 0.0


func height_fill_multiplier() -> float:
	if height_layer == HeightLayer.CROUCHED:
		return CROUCH_FILL_MULTIPLIER
	return 1.0


## Alpha survives the height dimming — a crouched square is darker, not fading
## out.
func _update_body_visual() -> void:
	var tint := body_color()
	var fill := height_fill_multiplier()
	_body.color = Color(tint.r * fill, tint.g * fill, tint.b * fill, tint.a)
	_body.position = _body_rest_position + Vector2(0.0, height_offset())


func _update_bars() -> void:
	_stamina_bar.value = stamina_component.percent() / 100.0


func hp_percent() -> float:
	if hp_max <= 0.0:
		return 0.0
	return hp / hp_max * 100.0


func will_percent() -> float:
	if will_max <= 0.0:
		return 0.0
	return will / will_max * 100.0


## The contract's `target_kind`, read off disposition. "none" is the caller's
## answer for a verb with no target, not a disposition band.
func disposition_kind() -> String:
	if disposition < -0.3:
		return "hostile"
	if disposition > 0.3:
		return "friendly"
	return "neutral"


func open_iframes(window_ms: int) -> void:
	iframe_until_ms = Time.get_ticks_msec() + window_ms


func iframe_remaining_ms() -> int:
	return maxi(0, iframe_until_ms - Time.get_ticks_msec())


func is_iframe_active() -> bool:
	return iframe_remaining_ms() > 0


func stagger(duration_ms: int) -> void:
	stagger_until_ms = Time.get_ticks_msec() + duration_ms


func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_ms - Time.get_ticks_msec())


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0


func is_blocking() -> bool:
	return blocking


## How far another actor's perception reaches to spot this one — sneak and
## crouch each halve it, and the two stack.
func perception_multiplier() -> float:
	if movement_component == null:
		return 1.0
	var mult := movement_component.perception_multiplier()
	if height_layer == HeightLayer.CROUCHED:
		mult *= movement_component.movement_params.crouch_perception_multiplier
	return mult


func take_damage(amount: float) -> void:
	hp = maxf(0.0, hp - amount)


## Sibling bodies. B1's arena is one flat container, so an actor's neighbours
## are exactly the other Actors under the same parent.
func peers() -> Array:
	var found: Array = []
	var parent := get_parent()
	if parent == null:
		return found
	for sibling in parent.get_children():
		if sibling is Actor and sibling != self:
			found.append(sibling)
	return found


## The closest peer within `reach`, or null. `exclude` is called with a
## candidate peer and, if it returns true, that peer is skipped — the player's
## aim and the enemy's target search share this loop and differ only in who
## they refuse to target.
func nearest_peer_in_range(reach: float, exclude: Callable = Callable()) -> Actor:
	var nearest: Actor = null
	var best := reach
	for peer in peers():
		var other: Actor = peer
		if exclude.is_valid() and exclude.call(other):
			continue
		var distance := global_position.distance_to(other.global_position)
		if distance <= best:
			best = distance
			nearest = other
	return nearest
