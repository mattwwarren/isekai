extends Node

## The pool of floating numbers a landed verb throws off.
##
## Pooled rather than allocated per hit because the numbers are the one piece of
## feedback whose rate is set by how fast the player swings: a busy exchange
## would otherwise churn a `Label` and a `Tween` per frame. The cap is a hard
## ceiling, not a hint — past it the oldest number is recycled, so a flurry
## reads as the most recent hits rather than as an unreadable stack.
##
## An autoload rather than something Arena owns: Arena is per-floor and gets
## rebuilt underneath these, and a number should outlive the floor change that
## happens to land mid-flight.

## Above everything the arena draws. An autoload enters the tree before the main
## scene does, and 2D siblings at an equal `z_index` resolve in tree order — so
## at the default zero these labels render *under* the floor they are supposed to
## float over. The labels stay in the default canvas rather than moving to a
## `CanvasLayer`, because a CanvasLayer ignores the camera transform and the
## local player carries a `Camera2D`: world coordinates are what `request()` is
## handed, so world coordinates are the space the label has to stay in.
const DRAW_LAYER := RenderingServer.CANVAS_ITEM_Z_MAX

## Carried explicitly rather than inherited from the project default, because P4
## zooms the camera out and a number that shrinks with it stops being readable.
const NUMBER_FONT_SIZE := 16

## How far above the actor's origin a number spawns. Enough to clear the 24px
## body underneath it, so the number never covers the flash it is reporting.
const NUMBER_CLEARANCE_PX := 30.0

@export
var feedback_params: FeedbackParams = preload("res://resources/defaults/feedback_params.tres")

## Live labels, oldest first — the order recycling reads.
var _live: Array[Label] = []
var _tweens: Dictionary = {}


func _ready() -> void:
	feedback_params = feedback_params.duplicate(true)


## Spawns (or recycles) one number over `actor`. `pool` names which bar the number came off
## ("hp" or "will"), and the number is drawn in that pool's hue (RFC 0018 H4): no caller picks a
## colour, so no other hue is possible. A debug build asserts on any other pool; a release build
## strips the assert and returns without drawing, so a bad pool string never shows a number in
## the wrong hue (`PoolReadout.hue` would answer the body hue for it).
func request(actor: Actor, amount: float, pool: String) -> void:
	assert(pool == "hp" or pool == "will", "DamageNumbers.request: unknown pool '%s'" % pool)
	if pool != "hp" and pool != "will":
		return
	_display(
		actor,
		"%d" % roundi(amount),
		pool,
		PoolReadout.hue(StringName(pool)),
		feedback_params.number_fade_ms
	)


## A line of text over `actor`. `row` lifts it `row` times
## `feedback_params.text_row_step_px` above the usual spot, so lines raised in
## the same moment (several skills on one verb, #782) stack instead of overlapping.
func request_text(actor: Actor, text: String, color: Color, duration_ms: int, row: int = 0) -> void:
	_display(actor, text, "death", color, duration_ms, row)


func _display(
	actor: Actor, text: String, pool: String, color: Color, duration_ms: int, row: int = 0
) -> void:
	if actor == null:
		return
	var label := _claim()
	label.text = text
	label.set_meta("pool", pool)
	label.add_theme_color_override("font_color", color)
	var lift := NUMBER_CLEARANCE_PX + row * feedback_params.text_row_step_px
	label.position = actor.global_position + Vector2(0.0, -lift)
	label.modulate.a = 1.0
	_animate(label, duration_ms)


func live_count() -> int:
	return _live.size()


func live_labels() -> Array[Label]:
	return _live


func clear() -> void:
	for label in _live:
		_kill_tween(label)
		label.queue_free()
	_live.clear()
	_tweens.clear()


## The oldest label once the pool is full, a fresh one until then. Either way the
## returned label is the newest live entry when this returns.
func _claim() -> Label:
	var label: Label
	if _live.size() >= feedback_params.pool_cap:
		label = _live.pop_front()
		_kill_tween(label)
	else:
		label = Label.new()
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.z_index = DRAW_LAYER
		label.add_theme_font_size_override("font_size", NUMBER_FONT_SIZE)
		add_child(label)
	_live.append(label)
	return label


## Drifts up and fades out, then retires the label back to the pool. The tween
## is kept so a recycle mid-flight can cancel it rather than let a dead tween
## keep writing to a label that has been handed to a newer hit.
func _animate(label: Label, duration_ms: int) -> void:
	var rise := Vector2(0.0, -feedback_params.number_drift_px)
	var seconds := duration_ms / 1000.0
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(label, "position", label.position + rise, seconds)
	tween.tween_property(label, "modulate:a", 0.0, seconds)
	tween.chain().tween_callback(_retire.bind(label))
	_tweens[label.get_instance_id()] = tween


func _retire(label: Label) -> void:
	_live.erase(label)
	_tweens.erase(label.get_instance_id())
	label.queue_free()


func _kill_tween(label: Label) -> void:
	var id := label.get_instance_id()
	var tween := _tweens.get(id) as Tween
	if tween != null and tween.is_valid():
		tween.kill()
	_tweens.erase(id)
