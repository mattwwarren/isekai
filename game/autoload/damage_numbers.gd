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

@export
var feedback_params: FeedbackParams = preload("res://resources/defaults/feedback_params.tres")

## Live labels, oldest first — the order recycling reads.
var _live: Array[Label] = []
var _tweens: Dictionary = {}


func _ready() -> void:
	feedback_params = feedback_params.duplicate(true)


## Spawns (or recycles) one number over `actor`. `pool` names which bar the
## number came off, so a reader can tell an hp number from a will one without
## having to infer it back out of the colour.
func request(actor: Actor, amount: float, pool: String, color: Color) -> void:
	if actor == null:
		return
	var label := _claim()
	label.text = "%d" % roundi(amount)
	label.set_meta("pool", pool)
	label.add_theme_color_override("font_color", color)
	# Above the body rather than on it, so the number never covers the flash it
	# is reporting.
	label.position = actor.global_position + Vector2(0.0, -20.0)
	label.modulate.a = 1.0
	_animate(label)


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
		add_child(label)
	_live.append(label)
	return label


## Drifts up and fades out, then retires the label back to the pool. The tween
## is kept so a recycle mid-flight can cancel it rather than let a dead tween
## keep writing to a label that has been handed to a newer hit.
func _animate(label: Label) -> void:
	var rise := Vector2(0.0, -feedback_params.number_drift_px)
	var seconds := feedback_params.number_fade_ms / 1000.0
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
