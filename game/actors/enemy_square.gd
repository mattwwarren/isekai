class_name EnemySquare
extends Actor

## The scripted square that makes B1 playable. It attacks through the same
## `strike` verb and the same authoritative controller the player uses, so the
## verb set stays at thirteen (D-VERBS) rather than growing an "enemy attack".

enum State { IDLE, APPROACH, TELEGRAPH, RESOLVE, COOLDOWN }

const BigBlow := preload("res://combat/big_blow.gd")
const RankLook := preload("res://ui/rank_look.gd")
const IDLE_MS := 700
const COOLDOWN_MS := 900

@export
var telegraph_params: TelegraphParams = preload("res://resources/defaults/telegraph_params.tres")
@export var enemy_params: EnemyParams = preload("res://resources/defaults/enemy_params.tres")
@export var tier := 0

## The floor document's own spawn/boss kind (e.g. "husk", "the-choirmaster"),
## stamped at spawn time from `arena.gd`. This body's only display name when it
## carries no persona — most hostiles never do (`persona_id: null` is the norm,
## not the exception).
var archetype := ""

## The damage type this hostile's strike carries when no skill supplies one: a
## spawn's optional `blow_type` (RFC 0014 B5, D-BLOWTYPE). "" means untyped. Written
## only by `ActorAttributes.apply_spawn_block`, on the authority, and stored raw;
## `VerbController._resolve` reads it through `Attack.engine_type`, which
## neutralises `dark` and `light`. Not replicated: only the authority resolves a
## blow. Not gated on disposition, so a soothed body that still strikes keeps it.
var blow_type := ""

## What the floor's points made this body (RFC 0021 B1), each from the spawn payload,
## so every peer holds it from before the body enters the tree. "" is unranked, and the
## body presses, reacts and pays as before.
var rank := ""
## The encounter its spawn belongs to; no rule reads it.
var encounter := ""
## What its points bought. The spawn's numbers already hold it, so none of it is applied as
## a number; `big_blow` arms the body's big blow.
var spends: Array[String] = []
## A unique's own name. The spawner also makes it the `persona_name`, which is what the
## screens read.
var unique_name := ""
## What `rank` is worth, and 0 for an unranked body.
var points: int:
	get:
		return int(ContractFloorChecks.RANK_POINTS.get(rank, 0))

## This fight's big blow (RFC 0021 B2), on the authority.
var big_blow := BigBlow.new()
## The blow is among the strikes this body has prepared. Replicated, so every peer draws
## the tell (`WindupPreview.big_blow_points`).
var big_blow_tell := false

var state := State.IDLE
var current_tier := 0
var attack_target: Actor = null
var next_shape := Attack.SHAPE_SWEEP

var _elapsed_ms := 0.0
var _telegraph_target: Actor = null
var _telegraph_filled := false
var _has_intimidated := false
var _turn_attack_pending := false

@onready var _telegraph_bar: ProgressBar = $TelegraphBar
@onready var _windup_preview: WindupPreview = $WindupPreview
@onready var _rank_label: Label = $RankLabel


func _ready() -> void:
	super()
	telegraph_params = telegraph_params.duplicate(true)
	enemy_params = enemy_params.duplicate(true)
	_windup_preview.owner_enemy = self
	_rank_label.text = RankLook.word_for(rank)
	_rank_label.visible = not _rank_label.text.is_empty()
	_rank_label.position = RankLook.label_at(self)


## On every peer. The rank word is for before the fight, so it gives way while a blow's
## word or number crosses it, and comes back after.
func _process(delta: float) -> void:
	super(delta)
	if not _rank_label.text.is_empty():
		_rank_label.visible = not RankLook.is_crossed(_rank_label)


## One fixed physics step per frame, never the engine-reported `delta`: a count
## of physics frames is the same on every run and at every `--fixed-fps`, where
## a reported delta can stretch or shrink with load and time scale (#345).
func _physics_process(_delta: float) -> void:
	if not is_multiplayer_authority():
		return
	var arena := Arena.containing(self)
	if (
		arena != null
		and (
			LevelUpPickHolds.holds_world(arena.run_level_up)
			or arena.turn_controller.should_pause_enemy(self)
		)
	):
		_stop_moving()
		movement_component.hard_stop()
		return
	tick(1.0 / float(Engine.physics_ticks_per_second))


## Driven by delta rather than a Timer node so a suite can advance the state
## machine exactly, without waiting out a real 900ms tell. The blow lands on the
## tick *after* the bar fills, so a full bar is always observable.
func tick(delta: float) -> void:
	# A dead body is held here for its fade, where every caller of the state
	# machine passes: `should_pause_enemy()` stops holding a hostile once its hp
	# is gone, and `_maybe_intimidate_on_first_aggro()` has no hp guard of its own.
	if hp <= 0.0:
		_stop_moving()
		movement_component.hard_stop()
		return
	_elapsed_ms += delta * 1000.0
	if is_will_broken():
		_tick_break_state()
		return
	if not will_break_state.is_empty():
		_leave_break_state()
		return
	_maybe_intimidate_on_first_aggro()
	match state:
		State.IDLE:
			if _elapsed_ms >= IDLE_MS:
				_consider_attacking()
		State.APPROACH:
			_tick_approach()
		State.TELEGRAPH:
			_tick_telegraph()
		State.COOLDOWN:
			_tick_cooldown()


func _tick_cooldown() -> void:
	if _elapsed_ms >= COOLDOWN_MS:
		_enter(State.IDLE)


func _tick_telegraph() -> void:
	if _telegraph_filled:
		_resolve_attack()
		return
	if _elapsed_ms >= telegraph_params.ms_for_tier(current_tier):
		_telegraph_filled = true


func begin_telegraph(telegraph_tier: int, target: Actor) -> void:
	current_tier = telegraph_tier
	_telegraph_target = target
	aim_at(target)
	_enter(State.TELEGRAPH)


## A turn-based response is a visible intent rather than a wall-clock attack.
## The player gets one action to answer the tell; `resolve_turn_attack()` lands
## it after that action, preserving the existing strike/parry/dodge rules.
func prepare_turn_attack(target: Actor) -> bool:
	if (
		target == null
		or not is_targetable()
		or is_will_broken()
		or disposition_kind() != Actor.DISPOSITION_HOSTILE
		or not _in_strike_range(target)
	):
		return false
	aim_at(target)
	_turn_attack_pending = true
	begin_telegraph(tier, target)
	big_blow_tell = big_blow.due(spends, 1)
	return true


func has_pending_turn_attack() -> bool:
	return _turn_attack_pending


## A strike is the big blow only if it was told and is due as the very next one: in a
## double beat the tell is up for both strikes and the first may still be ordinary. The
## stumble lands here, before the controller commits this strike's turn, as
## `GuardedBody.stumble` counts on.
func resolve_turn_attack() -> Dictionary:
	if not _turn_attack_pending or not is_targetable():
		cancel_turn_attack()
		return {}
	_turn_attack_pending = false
	var target := _telegraph_target
	if target == null or not target.is_targetable():
		cancel_turn_attack()
		return {}
	var shape := next_shape
	big_blow.open(big_blow_tell and big_blow.due(spends, 1))
	var event := verb_controller.resolve("strike", {"target": target, "shape": shape})
	big_blow_tell = false
	if big_blow.close():
		Clash.stumble(self, Arena.containing(self).turn_controller)
		owed_blow_until_turn = stumbled_until_turn
	next_shape = Attack.SHAPE_SWING if shape == Attack.SHAPE_SWEEP else Attack.SHAPE_SWEEP
	current_tier = 0
	_enter(State.IDLE)
	_telegraph_target = null
	return event


func cancel_turn_attack() -> void:
	_turn_attack_pending = false
	big_blow_tell = false
	_telegraph_target = null
	if state == State.TELEGRAPH:
		_enter(State.IDLE)


## `attention_id` is what an observer's attention line reads, so it has to move
## with the target rather than being written at only some of the places a
## target gets assigned — delegated to the parent so the two definitions can
## never drift apart.
func aim_at(target: Actor) -> void:
	attack_target = target
	super.set_attention(target)


## An enemy square's attention is also what it swings at, so setting one has to
## keep both fields in sync rather than leaving `attack_target` stale — `aim_at`
## already does exactly that.
func set_attention(on: Actor) -> void:
	aim_at(on)


## What a broken square does with the seconds the break gave it. Only betray
## keeps fighting, and only against the target the deceiver handed it.
func _tick_break_state() -> void:
	match will_break_state:
		SocialParams.FLEE_STATE, SocialParams.EXTRACT_STATE:
			_flee_from(attack_target)
		SocialParams.BETRAY_STATE:
			_tick_betrayal()
		SocialParams.FOLLOW_STATE:
			_tick_following()
		_:
			_stop_moving()


## `Actor.enter_break_state()`'s hook. The combat FSM is written in exactly one
## place, `_enter()` — everywhere else, per that function's own comment, is
## meant to only ever have gotten there through it. A break bypasses `_enter()`
## entirely, so without this a stale `TELEGRAPH`/`COOLDOWN` would survive the
## whole break: `telegraph_progress()` would keep reporting a filled bar and
## `is_telegraphing_at()` would keep claiming an incoming attack that will
## never resolve. Resetting to `IDLE` here — not through `_enter()`, which also
## calls `_stop_moving()` — lets each break-state tick branch keep driving its
## own movement while still making a fresh in-range decision next tick.
func _on_break_entered() -> void:
	state = State.IDLE
	_elapsed_ms = 0.0
	_telegraph_filled = false


## The base clear already dropped `attention_id`; what is left is the half only
## a square has — the swing target that mirrors it, and the combat FSM.
func _leave_break_state() -> void:
	super()
	attack_target = null
	_enter(State.IDLE)


func _tick_following() -> void:
	var follow_distance := verb_controller.social_params.follow_distance_px
	if attack_target == null or edge_distance_to(attack_target) <= follow_distance:
		_stop_moving()
		return
	_approach(attack_target, enemy_params.approach_speed_factor)


## Betrayal runs the ordinary approach/telegraph/cooldown cycle against a target
## that was assigned rather than searched for — the whole point of a betrayal is
## that the square is aimed somewhere it would never have chosen.
func _tick_betrayal() -> void:
	if attack_target == null:
		_stop_moving()
		return
	match state:
		State.TELEGRAPH:
			_tick_telegraph()
		State.COOLDOWN:
			_tick_cooldown()
		_:
			if _in_strike_range(attack_target):
				begin_telegraph(tier, attack_target)
			else:
				_approach(attack_target, enemy_params.approach_speed_factor)


## Filled bar, 0 to 1. The bar is the whole point: an attack you cannot read is
## a reflex test, not a fight.
func telegraph_progress() -> float:
	if state != State.TELEGRAPH:
		return 0.0
	var span := float(telegraph_params.ms_for_tier(current_tier))
	if span <= 0.0:
		return 1.0
	return clampf(_elapsed_ms / span, 0.0, 1.0)


func is_telegraphing_at(observer: Actor) -> bool:
	return state == State.TELEGRAPH and _telegraph_target == observer


## The wind-up pose, and like `telegraph_progress()` a pure function of the
## state machine rather than an animation somebody has to remember to stop. That
## matters because there are two ways out of a tell — a resolved attack, and a
## will break, which bypasses `_enter()` entirely (see `_on_break_entered`) —
## and neither can strand the square mid-pose when the pose is derived.
func squash_scale() -> Vector2:
	if state != State.TELEGRAPH:
		return Vector2.ONE
	return feedback_params.windup_squash_scale


## Grows from nothing to `windup_outline_max_px` across the whole tell, off the
## same number the bar reads — which already reports 0 outside a telegraph.
func windup_outline_width_px() -> float:
	return telegraph_progress() * feedback_params.windup_outline_max_px


## The squashed silhouette, in world space, so the outline traces the pose
## rather than the body's resting bounds and the two read as one shape. Built
## from the drawn body's own rect, which carries the height offset with it.
func windup_outline_rect() -> Rect2:
	# The rank's size stands in for the body's own, in the size and in the pivot alike.
	var drawn := RankLook.scale_for(rank)
	var size := _body.size * drawn * squash_scale()
	# The body's own global position, not this square's plus the body's local
	# one: `Body` hangs off `VisualOffset`, which the knockback and shiver tweens
	# drive, and re-composing the transform by hand skips that displacement — so
	# the outline would lag the pose it traces by the whole lurch.
	var center := _body.global_position + _body.pivot_offset * drawn
	return Rect2(center - size * 0.5, size)


## The last moment a dodge still beats the swing.
func is_in_attack_flash() -> bool:
	if state != State.TELEGRAPH:
		return false
	return telegraph_remaining_ms() <= feedback_params.windup_flash_window_ms


## A boss has to read as a different kind of fight before it swings, and the
## only thing separating it from a hollow otherwise is a tier. Resizes the drawn
## body and its collision shape together — `half_extent()` reads the shape, so
## every range gate follows the new size rather than drifting behind the visual.
## The shape is duplicated first: sub-resources are shared across instances of
## one scene, so resizing in place would grow every square on the floor.
func resize_body(px: float) -> void:
	var half := px * 0.5
	_body.size = Vector2(px, px)
	_body.position = Vector2(-half, -half)
	_body.pivot_offset = Vector2(half, half)
	_body_rest_position = _body.position
	var shape_node := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node == null:
		return
	var box := shape_node.shape as RectangleShape2D
	if box == null:
		return
	var resized := box.duplicate() as RectangleShape2D
	resized.size = Vector2(px, px)
	shape_node.shape = resized


## Edge-to-edge strike range, off the verb table. A single owned query, like
## `squash_scale()`/`windup_outline_width_px()` above, so a caller outside this
## class never has to chain through `verb_controller` to read it.
func strike_reach_px() -> float:
	return verb_controller.verb_params.strike.range


func _resolve_attack() -> void:
	var shape := next_shape
	_enter(State.RESOLVE)
	if attack_target != null:
		verb_controller.resolve("strike", {"target": attack_target, "shape": shape})
		BacklashRemap.spend_off_clock_turn(self)
	next_shape = Attack.SHAPE_SWING if shape == Attack.SHAPE_SWEEP else Attack.SHAPE_SWEEP
	current_tier = 0
	_enter(State.COOLDOWN)


## Telegraphing at nobody would fill the record with strikes that could never
## have connected, which is exactly the kind of noise the oracle would mine as
## a motif. B1's enemy waits until something is actually in reach.
func _consider_attacking() -> void:
	if _try_begin_telegraph():
		return
	var distant := _nearest_opponent_in_aggro_range()
	if distant == null:
		_elapsed_ms = 0.0
		return
	if not _may_close_on_opponent():
		_elapsed_ms = 0.0
		return
	aim_at(distant)
	_enter(State.APPROACH)


## Closing the gap, at a fraction of a walk so the approach itself is readable.
## The stop condition is `_nearest_opponent()` — the same strike-range check
## that gates the telegraph — so movement can never stop somewhere the attack
## decision disagrees with and leave the square stalled just out of reach.
func _tick_approach() -> void:
	if _try_begin_telegraph():
		return
	if not _may_close_on_opponent():
		_enter(State.IDLE)
		return
	var opponent := _nearest_opponent_in_aggro_range()
	if opponent == null:
		_enter(State.IDLE)
		return
	aim_at(opponent)
	_approach(opponent, enemy_params.approach_speed_factor)


## #618, operator decision (option C): a soothed, persuaded or yielded body is no
## longer a standing hostile (D-SOCIAL), so turn mode no longer holds it (D-TURN)
## and it moves on the wall clock, but it does not close distance on the player.
## Gates the approach only: the telegraph, intimidate and the break states
## (follow included, which never goes through `_tick_approach()`) are unchanged.
func _may_close_on_opponent() -> bool:
	return disposition_kind() == Actor.DISPOSITION_HOSTILE


## Shared by `_consider_attacking()` and `_tick_approach()` — both need to
## fire a telegraph the instant an opponent is in strike range, and stop
## whatever they were doing when it does.
func _try_begin_telegraph() -> bool:
	var opponent := _nearest_opponent()
	if opponent == null:
		return false
	begin_telegraph(tier, opponent)
	return true


func _nearest_opponent() -> Actor:
	return _nearest_opponent_at(verb_controller.verb_params.strike.range)


## The same reach `_nearest_opponent()` searches with, asked about one specific
## body — a betrayal already knows who it is going for.
func _in_strike_range(target: Actor) -> bool:
	return edge_distance_to(target) <= verb_controller.verb_params.strike.range


## The wider radius the square notices you from, as opposed to the melee reach
## it can actually hit you from. The radius is scaled per candidate by that
## body's `perception_multiplier()`, which already folds sneak and crouch
## (D-VERBS: sneak scales the perception radius of enemies and NPCs), so a body
## that has gone quiet is noticed from a shorter way off and a chaser drops a
## target that starts sneaking. The scale is read off the candidate's own
## movement state and height layer, never an attribute, and this is a pure query
## that runs on the authority side only (D-AUTH). It searches with unbounded
## reach and lets `exclude` apply the per-candidate radius, so a multiplier
## above 1.0 widens the radius instead of being truncated at the base one; at
## 1.0 the radius and the nearest pick are identical to an unscaled search.
## Deliberately not scaled: the strike-range telegraph gate and the first-aggro
## intimidate gate, which use their own reaches.
func _nearest_opponent_in_aggro_range() -> Actor:
	return nearest_peer_in_range(
		INF,
		func(other: Actor) -> bool:
			return (
				other is EnemySquare
				or (
					edge_distance_to(other)
					> enemy_params.aggro_range * other.perception_multiplier()
				)
			)
	)


## B2's stub for NPC-initiated social verbs: the first opponent inside
## intimidate's own reach gets one intimidate, through the same
## `VerbController.resolve()` path every verb in this file already goes
## through — not a hand-rolled will-damage shortcut. Gating on intimidate's
## range rather than the wider aggro radius keeps this in step with
## `resolve()`'s own `_gate()` range check, which would otherwise fail silently
## while the shot was already spent. `_has_intimidated` only latches once
## `resolve()` actually landed (`success` or `partial`); a `fail` leaves the
## shot armed to retry once the opponent is truly in range. It never resets
## once set, so a landed shot is once per this instance's life — a fresh
## `EnemySquare` after death/respawn gets its own.
func _maybe_intimidate_on_first_aggro() -> void:
	if _has_intimidated:
		return
	var opponent := _nearest_opponent_at(verb_controller.verb_params.intimidate.range)
	if opponent == null:
		return
	var event := verb_controller.resolve("intimidate", {"target": opponent})
	var outcome := str(event.get("outcome", ""))
	if outcome == "success" or outcome == "partial":
		_has_intimidated = true
		BacklashRemap.spend_off_clock_turn(self)


func _nearest_opponent_at(reach: float) -> Actor:
	return nearest_peer_in_range(reach, func(other: Actor) -> bool: return other is EnemySquare)


## Remaining wind-up in milliseconds. The bot reads this instead of reaching
## through the enemy's telegraph resource and mutable tier state.
func telegraph_remaining_ms() -> float:
	return maxf(0.0, telegraph_params.ms_for_tier(current_tier) - _elapsed_ms)


## The pose replaced the bar as the read, so the flash overrides the disposition
## colour the body would otherwise be drawing.
func body_color() -> Color:
	if is_in_attack_flash():
		return feedback_params.windup_flash_color
	return super()


## The windup flash is the same kind of momentary alarm the player's identity
## colour is — a base reading, not something to tint on top of — so exhaustion
## must not blend into it.
func _tell_overridden_by_body_color() -> bool:
	return is_in_attack_flash()


## The squash is on the drawn body alone. `half_extent()` reads the collision
## shape, so no range gate and no hitbox moves with the pose — the tell is
## bigger to look at, not to be hit by (D-AUTH).
## Composed rather than assigned: `super()` has already written the height
## scale, and a square that is both crouched and mid-tell owes the viewer both
## readings. `Vector2 * Vector2` is component-wise in Godot, so one write
## carries the squash and the height together, and the rank's size with them
## (RFC 0021 B4), which is drawn only for the same reason the squash is.
func _update_body_visual() -> void:
	super()
	_body.scale = squash_scale() * HeightLayer.scale(height_layer) * RankLook.scale_for(rank)


## The tell has to be drawn from the same number `telegraph_progress()`
## reports, or the bar becomes a second, drifting account of the attack.
func _update_bars() -> void:
	super()
	_telegraph_bar.value = telegraph_progress()


## Every exit from APPROACH stops the body here rather than at each call site,
## so a state added later cannot forget to and leave the square drifting.
func _enter(next_state: State) -> void:
	state = next_state
	_elapsed_ms = 0.0
	_telegraph_filled = false
	if next_state != State.APPROACH:
		_stop_moving()
