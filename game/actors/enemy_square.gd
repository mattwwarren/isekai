class_name EnemySquare
extends Actor

## The scripted square that makes B1 playable. It attacks through the same
## `strike` verb and the same authoritative controller the player uses, so the
## verb set stays at thirteen (D-VERBS) rather than growing an "enemy attack".

enum State { IDLE, APPROACH, TELEGRAPH, RESOLVE, COOLDOWN }

const IDLE_MS := 700
const COOLDOWN_MS := 900

@export
var telegraph_params: TelegraphParams = preload("res://resources/defaults/telegraph_params.tres")
@export var enemy_params: EnemyParams = preload("res://resources/defaults/enemy_params.tres")
@export var tier := 0

var state := State.IDLE
var current_tier := 0
var attack_target: Actor = null
var next_shape := Attack.SHAPE_SWEEP

var _elapsed_ms := 0.0
var _telegraph_target: Actor = null
var _telegraph_filled := false

@onready var _telegraph_bar: ProgressBar = $TelegraphBar


func _ready() -> void:
	super()
	telegraph_params = telegraph_params.duplicate(true)
	enemy_params = enemy_params.duplicate(true)


func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority():
		return
	tick(delta)


## Driven by delta rather than a Timer node so a suite can advance the state
## machine exactly, without waiting out a real 900ms tell. The blow lands on the
## tick *after* the bar fills, so a full bar is always observable.
func tick(delta: float) -> void:
	_elapsed_ms += delta * 1000.0
	match state:
		State.IDLE:
			if _elapsed_ms >= IDLE_MS:
				_consider_attacking()
		State.APPROACH:
			_tick_approach()
		State.TELEGRAPH:
			_tick_telegraph()
		State.COOLDOWN:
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
	attack_target = target
	_enter(State.TELEGRAPH)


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


func _resolve_attack() -> void:
	var shape := next_shape
	_enter(State.RESOLVE)
	if attack_target != null:
		verb_controller.resolve("strike", {"target": attack_target, "shape": shape})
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
	attack_target = distant
	_enter(State.APPROACH)


## Closing the gap, at a fraction of a walk so the approach itself is readable.
## The stop condition is `_nearest_opponent()` — the same strike-range check
## that gates the telegraph — so movement can never stop somewhere the attack
## decision disagrees with and leave the square stalled just out of reach.
func _tick_approach() -> void:
	if _try_begin_telegraph():
		return
	var opponent := _nearest_opponent_in_aggro_range()
	if opponent == null:
		_enter(State.IDLE)
		return
	attack_target = opponent
	var toward := opponent.global_position - global_position
	if toward.is_zero_approx():
		return
	movement_component.input_direction = toward.normalized()
	movement_component.speed_scale = enemy_params.approach_speed_factor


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


## The wider radius the square notices you from, as opposed to the melee reach
## it can actually hit you from.
func _nearest_opponent_in_aggro_range() -> Actor:
	return _nearest_opponent_at(enemy_params.aggro_range)


func _nearest_opponent_at(reach: float) -> Actor:
	return nearest_peer_in_range(reach, func(other: Actor) -> bool: return other is EnemySquare)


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


func _stop_moving() -> void:
	movement_component.input_direction = Vector2.ZERO
	movement_component.speed_scale = 1.0
