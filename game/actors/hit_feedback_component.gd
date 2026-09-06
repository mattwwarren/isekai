class_name HitFeedbackComponent
extends Node

## What a landed verb looks like from the receiving end.
##
## Reads its trigger by diffing the actor's own replicated `hp`/`will` in
## `_process`, the same way `AttentionLine` diffs a cached "last seen" value —
## and for the same reason. Damage is written on the authority inside
## `VerbController`, which a remote client never runs; the fields are what
## actually reach every peer, so the fields are what the feedback watches. A
## signal at the damage call site would fire on exactly one process.
##
## R4 draws the channels apart and this file is where that separation lives: an
## hp drop is a strike (white body flash, lurch away from the attacker, red
## number), a will drop is a social hit (blue bar flash, shiver in place, blue
## number). One tick produces at most one of them.

@export
var feedback_params: FeedbackParams = preload("res://resources/defaults/feedback_params.tres")

## The peak displacement the current offset tween is aiming for. Kept because a
## tween's intermediate values are not a stable thing to assert on, but the
## shape it was asked for is.
var last_offset_target := Vector2.ZERO
var offset_tween: Tween = null

var _prev_hp := 0.0
var _prev_will := 0.0
var _prev_parry_at_ms := 0

## Wall-clock deadlines, the same convention the guard windows use. Kept as two
## independent pairs because R4 keeps the two channels apart: a strike whitens
## the body and never touches the will bar, a social verb flashes the will bar
## and never touches the body. Owned here rather than on `Actor` — this
## component is the sole writer, `Actor` only ever needs the read.
var _flash_until_ms := 0
var _flash_color := Color.WHITE
var _will_flash_until_ms := 0
var _will_flash_color := Actor.WILL_BAR_FILL_COLOR
## The third deadline, and the only one armed from outside this component.
## Unlike hp and will, the stamina pool has no drop to diff against on a refused
## verb — nothing was spent, which is the entire reason it was refused — so the
## one call site that knows a stamina gate just failed arms it directly.
var _stamina_flash_until_ms := 0
var _stamina_flash_color := Color.WHITE

@onready var _actor := get_parent() as Actor
@onready var _visual_offset := _actor.get_node_or_null("VisualOffset") as Node2D


func _ready() -> void:
	feedback_params = feedback_params.duplicate(true)
	_prev_hp = _actor.hp
	_prev_will = _actor.will
	_prev_parry_at_ms = _actor.last_parry_at_ms


func _process(_delta: float) -> void:
	var hp_drop := _prev_hp - _actor.hp
	var will_drop := _prev_will - _actor.will
	_prev_hp = _actor.hp
	_prev_will = _actor.will
	if _actor.last_parry_at_ms != _prev_parry_at_ms:
		_prev_parry_at_ms = _actor.last_parry_at_ms
		# A parry takes no damage, so it reaches none of the struck-body
		# channels — it buys the hold and nothing else.
		HitStop.trigger(feedback_params.parry_hit_stop_ms)
	if hp_drop > 0.0:
		_on_struck(hp_drop)
	elif will_drop > 0.0:
		_on_will_hit(will_drop)


func is_offset_tween_running() -> bool:
	return offset_tween != null and offset_tween.is_valid() and offset_tween.is_running()


func is_body_flashing() -> bool:
	return Time.get_ticks_msec() < _flash_until_ms


func body_flash_color() -> Color:
	return _flash_color


func is_will_bar_flashing() -> bool:
	return Time.get_ticks_msec() < _will_flash_until_ms


func will_bar_flash_color() -> Color:
	return _will_flash_color


## Armed by `VerbController.resolve()` when a social verb is refused for want of
## stamina, in that verb's own ring colour — so the bar that refused the press
## is the thing that answers for it.
func flash_stamina_bar(color: Color) -> void:
	_stamina_flash_color = color
	_stamina_flash_until_ms = Time.get_ticks_msec() + feedback_params.stamina_gate_flash_ms


func is_stamina_bar_flashing() -> bool:
	return Time.get_ticks_msec() < _stamina_flash_until_ms


func stamina_bar_flash_color() -> Color:
	return _stamina_flash_color


func _on_struck(amount: float) -> void:
	var profile := feedback_params.strike
	HitStop.trigger(profile.hit_stop_ms)
	_flash_color = profile.flash_color
	_flash_until_ms = Time.get_ticks_msec() + profile.flash_ms
	if HitStop.is_headless_server():
		return
	# Motion before the number: the lurch is the channel with a timing contract
	# against the freeze, so it is the one that must not sit downstream of the
	# pool. The two are independent readings of one hit and neither reads the
	# other's state.
	_play_knockback(profile)
	DamageNumbers.request(_actor, amount, "hp", profile.number_color)


func _on_will_hit(amount: float) -> void:
	var profile := feedback_params.will
	HitStop.trigger(profile.hit_stop_ms)
	_will_flash_color = profile.flash_color
	_will_flash_until_ms = Time.get_ticks_msec() + profile.flash_ms
	if HitStop.is_headless_server():
		return
	_play_shiver(profile)
	DamageNumbers.request(_actor, amount, "will", profile.number_color)


## Out fast and back slow, along the line the blow came down: the lurch is the
## body losing the argument with the hit, and the return is it recovering.
## Falls back to facing-agnostic east only if the breadcrumb is missing, which
## means the hp drop came from something that is not a strike.
func _play_knockback(profile: FeedbackParams.StrikeProfile) -> void:
	if _visual_offset == null:
		return
	var away := _actor.global_position - _actor.last_hit_from_position
	var direction := Vector2.RIGHT if away.is_zero_approx() else away.normalized()
	last_offset_target = direction * profile.knockback_px
	_restart_tween(profile.hit_stop_ms)
	(
		offset_tween
		. tween_property(
			_visual_offset, "position", last_offset_target, _ms(profile.knockback_out_ms)
		)
		. set_trans(Tween.TRANS_QUAD)
		. set_ease(Tween.EASE_OUT)
	)
	(
		offset_tween
		. tween_property(_visual_offset, "position", Vector2.ZERO, _ms(profile.knockback_back_ms))
		. set_trans(Tween.TRANS_QUAD)
		. set_ease(Tween.EASE_IN)
	)


## Zero net displacement, by construction: four equal legs out-back-out-home, so
## a square that gets talked at rattles where it stands instead of being walked
## across the floor by a verb that never touched it. Direction-agnostic — a will
## hit has no incoming line to be pushed along.
func _play_shiver(profile: FeedbackParams.WillProfile) -> void:
	if _visual_offset == null:
		return
	last_offset_target = Vector2(profile.shiver_px, 0.0)
	var legs := profile.shiver_oscillations * 2
	var leg_seconds := _ms(profile.shiver_duration_ms) / float(legs)
	var stops: Array[Vector2] = [last_offset_target, -last_offset_target]
	_restart_tween(profile.hit_stop_ms)
	for leg in legs:
		# The last leg lands on zero; the rest alternate either side of it.
		var to := Vector2.ZERO if leg == legs - 1 else stops[leg % stops.size()]
		(
			offset_tween
			. tween_property(_visual_offset, "position", to, leg_seconds)
			. set_trans(Tween.TRANS_SINE)
			. set_ease(Tween.EASE_IN_OUT)
		)


## One offset tween per actor at a time: a strike landing mid-shiver takes the
## node over rather than fighting the shiver for it.
##
## The leading interval is what makes the motion visible at all. `HitStop` holds
## the same hit's freeze by disabling viewport updates, and a displacement
## animated behind a viewport that is not drawing is a displacement nobody sees —
## the 80ms out-leg carries the entire 6px, so starting it under the freeze spent
## the whole lurch and left only the tail of the return leg on screen. Waiting
## the freeze out puts the lurch back where a player is looking, which is also
## the order a soulslike reads in: the picture stops, *then* the body moves.
##
## The profile's own `hit_stop_ms` rather than `HitStop.until_ms`: that deadline
## is wall-clock state shared with whatever else landed this frame, and pinning
## the delay to the profile keeps one hit's motion a function of that hit alone.
func _restart_tween(freeze_ms: int) -> void:
	if offset_tween != null and offset_tween.is_valid():
		offset_tween.kill()
	_visual_offset.position = Vector2.ZERO
	offset_tween = create_tween()
	offset_tween.tween_interval(_ms(freeze_ms))


func _ms(milliseconds: int) -> float:
	return milliseconds / 1000.0
