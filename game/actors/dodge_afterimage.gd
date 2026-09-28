class_name DodgeAfterimage
extends Node2D

## One frozen frame of a body mid-roll, left behind where the body was and
## fading out on its own clock. Three of them across a dodge is what turns a
## roll from a teleport into a path — the i-frame window is a duration, and a
## duration needs more than one position on screen to read as one.
##
## Spawn-animate-free, the same idiom `DamageNumbers` uses, without its pool: a
## dodge produces exactly three of these on a 350ms cooldown, so there is no
## cross-actor churn for a cap to solve.

## Above the bodies, well below `DamageNumbers.DRAW_LAYER`: the trail is a
## reading of the fight, the numbers are a reading of its outcome, and the
## outcome wins when they overlap.
const DRAW_LAYER := 1
## Half-transparent at its brightest. An opaque copy of the body would read as a
## second square rather than as somewhere the square has been.
const START_ALPHA := 0.5

## Every field below is set by `VerbTelegraphComponent` before `add_child()`,
## because `_ready()` is where the fade is armed and it needs the span.
var at := Vector2.ZERO
var body_size := Vector2.ZERO
var tint := Color.WHITE
var fade_ms := 0
var spawned_at_ms := 0

var fade_tween: Tween = null


func _ready() -> void:
	# World space, so the image stays where the body was rather than riding the
	# body away from it. Its parent is a plain `Node`, which carries no transform
	# of its own, but the actor above that one does.
	top_level = true
	z_index = DRAW_LAYER
	spawned_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	modulate.a = START_ALPHA
	fade_tween = create_tween()
	fade_tween.tween_property(self, "modulate:a", 0.0, fade_ms / 1000.0)
	fade_tween.finished.connect(queue_free)


func _draw() -> void:
	draw_rect(Rect2(at - body_size * 0.5, body_size), tint)
