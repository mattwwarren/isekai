class_name StaminaComponent
extends Node

## Regeneration is delayed rather than continuous, so what costs a player is
## chaining verbs, not spending any single one.

@export var stamina_params: StaminaParams = preload("res://resources/defaults/stamina_params.tres")

var current := 0.0

var _idle_s := 0.0

@onready var _body := get_parent() as CharacterBody2D


func _ready() -> void:
	stamina_params = stamina_params.duplicate(true)
	reset()


func _physics_process(delta: float) -> void:
	if _body == null or not _body.is_multiplayer_authority():
		return
	tick(delta)


func reset() -> void:
	current = stamina_params.max_stamina
	_idle_s = stamina_params.regen_delay_s


func can_spend(amount: float) -> bool:
	return current >= amount


## Returns whether the full amount was available. An exempt verb still calls
## through here and simply ignores the answer, so the drain is recorded either
## way rather than silently skipped.
func spend(amount: float) -> bool:
	var affordable := can_spend(amount)
	current = maxf(0.0, current - amount)
	if amount > 0.0:
		_idle_s = 0.0
	return affordable


func refund(amount: float) -> void:
	current = minf(stamina_params.max_stamina, current + amount)


func percent() -> float:
	if stamina_params.max_stamina <= 0.0:
		return 0.0
	return current / stamina_params.max_stamina * 100.0


## A tick longer than the remaining delay regenerates for the leftover, so the
## result does not depend on how finely the caller slices time.
func tick(delta: float) -> void:
	var regen_delta := delta
	if _idle_s < stamina_params.regen_delay_s:
		var remaining_delay := stamina_params.regen_delay_s - _idle_s
		_idle_s += delta
		if delta <= remaining_delay:
			return
		regen_delta = delta - remaining_delay
	current = minf(stamina_params.max_stamina, current + stamina_params.regen_per_s * regen_delta)
