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

const ClashWords = preload("res://ui/clash_words.gd")
const RankLook := preload("res://ui/rank_look.gd")

## How many legs the shake is cut into before it settles. Enough that the jitter
## reads as a rattle rather than as one shove, few enough that a 120ms shake
## does not spend its whole budget on tween bookkeeping.
const CAMERA_SHAKE_STEPS := 5

## Read off the actor rather than exported again here. `Actor` already owns a
## per-instance copy (it duplicates the default resource in its own `_ready`),
## and a second export meant two independently-duplicated copies of the same
## numbers on one body — so an operator retuning one of them changed half the
## feedback.
var feedback_params: FeedbackParams:
	get:
		return _actor.feedback_params

## The peak displacement the current offset tween is aiming for. Kept because a
## tween's intermediate values are not a stable thing to assert on, but the
## shape it was asked for is.
var last_offset_target := Vector2.ZERO
var offset_tween: Tween = null
## Its own tween instance rather than a leg on `offset_tween`: the shake drives
## the camera and the lurch drives the body, and one hit plays both at once.
var camera_shake_tween: Tween = null
## The last clash word this body showed, "" before the first (RFC 0020 B4).
var last_clash_word := ""

var _prev_hp := 0.0
var _prev_will := 0.0
var _prev_parry_at_ms := 0
var _prev_mana_gate_fail_at_ms := 0
var _prev_death_words_stamp_at_ms := 0
var _prev_rest_at_ms := 0
## `Actor.skill_fire_seq` as last seen (#782). Seeded in `_ready` like the rest,
## so a late joiner handed a body that already fired does not replay its fires.
var _prev_skill_fire_seq := 0
## `Actor.clash_mark` as last seen (RFC 0020 B4). Seeded in `_ready` like the rest,
## so a late joiner handed a marked body replays nothing.
var _prev_clash_mark := Vector2i.ZERO
## The authority's mist verdict as last seen (RFC 0013 B3). Seeded in `_ready`
## like the rest, so a late joiner handed a body already dissolving does not
## replay a dissolve it missed.
var _prev_dissolves_to_mist := false
var _mist: MistDissolve = null

## Wall-clock deadlines, the same convention the guard windows use. Kept as two
## independent pairs because R4 keeps the two channels apart: a strike whitens
## the body and never touches the will bar, a social verb flashes the will bar
## and never touches the body. Owned here rather than on `Actor` — this
## component is the sole writer, `Actor` only ever needs the read.
var _flash_until_ms := 0
var _flash_color := Color.WHITE
var _will_flash_until_ms := 0
var _will_flash_color := Actor.WILL_BAR_FILL_COLOR
## The third deadline. Unlike hp and will, the mana pool has no drop to diff
## against on a failed red roll — nothing was spent, which is the entire reason
## the verb went nowhere — so `VerbController` leaves a breadcrumb on the actor
## and this component diffs that instead, exactly as it does for a parry.
var _mana_flash_until_ms := 0
var _mana_flash_pool := ""
var _camera_shake_until_ms := 0
var _camera_shake_px := 0.0

@onready var _actor := get_parent() as Actor
@onready var _visual_offset := _actor.get_node_or_null("VisualOffset") as Node2D


func _ready() -> void:
	_prev_hp = _actor.hp
	_prev_will = _actor.will
	_prev_parry_at_ms = _actor.last_parry_at_ms
	_prev_mana_gate_fail_at_ms = _actor.last_mana_gate_fail_at_ms
	_prev_death_words_stamp_at_ms = _actor.death_words_stamp_at_ms
	_prev_rest_at_ms = _actor.last_rest_at_ms
	_prev_skill_fire_seq = _actor.skill_fire_seq
	_prev_clash_mark = _actor.clash_mark
	_prev_dissolves_to_mist = _actor.dissolves_to_mist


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
	if _actor.last_mana_gate_fail_at_ms != _prev_mana_gate_fail_at_ms:
		_prev_mana_gate_fail_at_ms = _actor.last_mana_gate_fail_at_ms
		flash_mana_bar(_actor.last_mana_gate_fail_pool)
	if _actor.death_words_stamp_at_ms != _prev_death_words_stamp_at_ms:
		_prev_death_words_stamp_at_ms = _actor.death_words_stamp_at_ms
		_say_last_words()
	if _actor.last_rest_at_ms != _prev_rest_at_ms:
		_prev_rest_at_ms = _actor.last_rest_at_ms
		_say_rested()
	var skill_lines := 0
	if _actor.skill_fire_seq != _prev_skill_fire_seq:
		var fresh := _actor.skill_fire_seq - _prev_skill_fire_seq
		_prev_skill_fire_seq = _actor.skill_fire_seq
		skill_lines = _say_skills_fired(fresh)
	if _actor.clash_mark != _prev_clash_mark:
		_prev_clash_mark = _actor.clash_mark
		# Row 0 is the damage number's, and the skill lines stack up from it.
		_say_clash(maxi(1, skill_lines))
	if _actor.dissolves_to_mist != _prev_dissolves_to_mist:
		_prev_dissolves_to_mist = _actor.dissolves_to_mist
		if _actor.dissolves_to_mist:
			_spawn_mist()
	if hp_drop > 0.0:
		_on_struck(hp_drop)
	elif will_drop > 0.0:
		_on_will_hit(will_drop)


func is_offset_tween_running() -> bool:
	return offset_tween != null and offset_tween.is_valid() and offset_tween.is_running()


func is_body_flashing() -> bool:
	return Time.get_ticks_msec() < _flash_until_ms  # wall-clock: presentation


func body_flash_color() -> Color:
	return _flash_color


func is_will_bar_flashing() -> bool:
	return Time.get_ticks_msec() < _will_flash_until_ms  # wall-clock: presentation


func will_bar_flash_color() -> Color:
	return _will_flash_color


## Armed off `Actor.last_mana_gate_fail_at_ms` above when a social verb's red roll fails, with
## the name of the pool that was short ("body" or "mana", RFC 0018 H4). The bar that could not
## pay for the press answers for it, in that pool's hue. Public because the plumbing case drives
## it directly rather than through a failed roll. This component is the one flash clock: the
## other bodies' bars, the body bar and the local pool panel's rows all read it.
func flash_mana_bar(pool: String) -> void:
	_mana_flash_pool = pool
	# wall-clock: presentation
	_mana_flash_until_ms = Time.get_ticks_msec() + feedback_params.mana_gate_flash_ms


## Whether any refusal flash is running, whichever pool was short.
func is_mana_bar_flashing() -> bool:
	return Time.get_ticks_msec() < _mana_flash_until_ms  # wall-clock: presentation


## The pool that was short in the flash now running or last run, "" before the first.
func mana_bar_flash_pool() -> String:
	return _mana_flash_pool


## Whether the flash is running and `pool` is the one that was short.
func is_pool_flashing(pool: String) -> bool:
	return is_mana_bar_flashing() and pool == _mana_flash_pool


func mana_bar_flash_color() -> Color:
	return PoolReadout.hue(StringName(_mana_flash_pool))


func is_camera_shaking() -> bool:
	return Time.get_ticks_msec() < _camera_shake_until_ms  # wall-clock: presentation


func camera_shake_magnitude_px() -> float:
	return _camera_shake_px


## The dissolve this body is playing, or null: none spawned, already freed, or
## on its way out. Liveness inline, the shape `VerbTelegraphComponent._is_live`
## reads, since that helper is private to its own class.
func active_mist() -> MistDissolve:
	if _mist == null or not is_instance_valid(_mist) or _mist.is_queued_for_deletion():
		return null
	return _mist


## The authority's verdict reached this peer (RFC 0013 B3): the body breaks into
## mist on top of its own fade. A headless server draws nothing.
func _spawn_mist() -> void:
	if HitStop.is_headless_server() or active_mist() != null:
		return
	var mist := MistDissolve.new()
	mist.owner_actor = _actor
	mist.half_extent_px = RankLook.half_extent_of(_actor)
	mist.color = MistDissolve.color_for(_actor)
	_actor.add_child(mist)
	_mist = mist


func _say_last_words() -> void:
	if HitStop.is_headless_server() or _actor.persona_text.is_empty():
		return
	DamageNumbers.request_text(
		_actor,
		_actor.persona_text,
		feedback_params.strike.number_color,
		feedback_params.last_words_fade_ms
	)


## The whole of what a rest looks like (#143). A floating line rather than a
## screen: the checkpoint is a beat in the descent, and stopping the game to
## announce it would make the cheapest moment in the run the loudest one.
func _say_rested() -> void:
	if HitStop.is_headless_server():
		return
	DamageNumbers.request_text(
		_actor, "Rested.", feedback_params.rested_text_color, feedback_params.rested_text_fade_ms
	)


## One line per skill whose effects applied since the last frame (#782): the
## last `fresh` ids of the replicated ring, each looked up in the replicated
## ledger and floated as `SkillReadout.fire_line`, one row above the last. An id
## this peer's ledger does not hold is skipped. Drawn over any body whose skills
## apply: players and the boss (#922, #859). A non-player body never fires one.
## Returns how many lines it floated.
func _say_skills_fired(fresh: int) -> int:
	if HitStop.is_headless_server() or fresh <= 0:
		return 0
	var ring := _actor.recent_skill_fires
	var held := SkillLedger.skills_for(_actor.actor_id)
	var row := 0
	for index: int in range(ring.size() - mini(fresh, ring.size()), ring.size()):
		var skill := SkillReadout.find_skill(held, ring[index])
		if skill.is_empty():
			continue
		DamageNumbers.request_text(
			_actor,
			SkillReadout.fire_line(skill),
			feedback_params.skill_fire_text_color,
			feedback_params.skill_fire_text_fade_ms,
			row
		)
		row += 1
	return row


## What the clash just did to this body, as one word `row` text rows up: the reaction
## it drew, or the rung a counter cost it. A counter says both at once over two bodies
## closer together than the words are wide, so the rung goes one row higher.
func _say_clash(row: int) -> void:
	last_clash_word = ClashWords.word_for(_actor.clash_mark.y)
	if HitStop.is_headless_server():
		return
	if _actor.clash_mark.y >= Clash.REACTIONS.size():
		row += 1
	DamageNumbers.request_text(
		_actor,
		last_clash_word,
		feedback_params.clash_word_color,
		feedback_params.clash_word_fade_ms,
		row
	)


func _on_struck(amount: float) -> void:
	var profile := feedback_params.strike
	HitStop.trigger(profile.hit_stop_ms)
	_flash_color = profile.flash_color
	_flash_until_ms = Time.get_ticks_msec() + profile.flash_ms  # wall-clock: presentation
	if HitStop.is_headless_server():
		return
	# Motion before the number: the lurch is the channel with a timing contract
	# against the freeze, so it is the one that must not sit downstream of the
	# pool. The two are independent readings of one hit and neither reads the
	# other's state.
	_play_knockback(profile)
	_shake_camera(feedback_params.camera_shake_hp_px, profile.hit_stop_ms)
	DamageNumbers.request(_actor, amount, "hp")


func _on_will_hit(amount: float) -> void:
	var profile := feedback_params.will
	HitStop.trigger(profile.hit_stop_ms)
	_will_flash_color = profile.flash_color
	_will_flash_until_ms = Time.get_ticks_msec() + profile.flash_ms  # wall-clock: presentation
	if HitStop.is_headless_server():
		return
	_play_shiver(profile)
	_shake_camera(feedback_params.camera_shake_will_px, profile.hit_stop_ms)
	DamageNumbers.request(_actor, amount, "will")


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


## The view itself flinching. Only the body this peer actually controls carries a
## `Camera2D` (see `PlayerActor._attach_local_camera`), so that lookup is both
## "is this the local player" and "here's the camera to shake" — and every other
## body this component runs on, remote mirrors and enemies alike, falls straight
## back out.
##
## Looked up fresh rather than cached `@onready`: a node's children run `_ready`
## before it does, so at the moment this component was readied `PlayerActor`
## had not reached its own `_ready` yet and the camera did not exist.
##
## Drives `offset` rather than `position`, which is the camera's body-follow
## transform — the two readings of one frame never write the same property.
##
## Waits the freeze out first, for the reason `_restart_tween` spells out below:
## `HitStop` holds the same hit by disabling viewport updates, and a shake played
## behind a viewport that is not drawing is a shake nobody sees. At a 60ms freeze
## against a 120ms shake that would be half of it spent invisible.
func _shake_camera(magnitude_px: float, freeze_ms: int) -> void:
	var camera := _actor.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		return
	_camera_shake_px = magnitude_px
	# wall-clock: presentation
	_camera_shake_until_ms = (Time.get_ticks_msec() + freeze_ms + feedback_params.camera_shake_ms)
	camera_shake_tween = _restart_or_create(
		camera_shake_tween, func() -> void: camera.offset = Vector2.ZERO, freeze_ms
	)
	var leg_seconds := _ms(feedback_params.camera_shake_ms) / float(CAMERA_SHAKE_STEPS)
	for step in CAMERA_SHAKE_STEPS:
		# The last leg lands on zero, so the shake always hands the camera back
		# where it found it rather than leaving the view nudged off the body.
		var to := Vector2.ZERO
		if step < CAMERA_SHAKE_STEPS - 1:
			to = Vector2(
				randf_range(-magnitude_px, magnitude_px), randf_range(-magnitude_px, magnitude_px)
			)
		camera_shake_tween.tween_property(camera, "offset", to, leg_seconds)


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
	offset_tween = _restart_or_create(
		offset_tween, func() -> void: _visual_offset.position = Vector2.ZERO, freeze_ms
	)


## Kills whichever tween is still mid-flight from the previous hit, resets the
## property it was driving, and lays the freeze-interval leg the caller builds
## its own legs on top of. GDScript has no by-reference locals, so the two call
## sites above reassign their own tween var to what this returns rather than
## this mutating one in place.
func _restart_or_create(tween: Tween, reset_to_zero: Callable, freeze_ms: int) -> Tween:
	if tween != null and tween.is_valid():
		tween.kill()
	reset_to_zero.call()
	var fresh := create_tween()
	fresh.tween_interval(_ms(freeze_ms))
	return fresh


func _ms(milliseconds: int) -> float:
	return milliseconds / 1000.0
