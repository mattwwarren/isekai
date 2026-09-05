class_name Attack
extends RefCounted

## One resolved swing's worth of parameters. Built on the authority and thrown
## away there — an Attack is never replicated, only its consequences are.

## `shape` drives the height rule: a sweep is low and a swing is high, so jump
## and crouch each answer exactly one of them.
const SHAPE_SWEEP := "sweep"
const SHAPE_SWING := "swing"

var verb := "strike"
var layer := HeightLayer.GROUND
var all_layers := false
var misses_layer: Variant = null
var power := 0.0
var actor_id := ""
var target_id := ""
var resolve_at_ms := 0
var shape := ""


## An unnamed shape reaches every layer: a player's own strike is aimed, not
## telegraphed, so there is no tell for jump or crouch to read.
static func from_shape(attack_shape: String, power_value: float) -> Attack:
	var attack := Attack.new()
	attack.shape = attack_shape
	attack.power = power_value
	attack.layer = HeightLayer.GROUND
	match attack_shape:
		SHAPE_SWEEP:
			attack.misses_layer = HeightLayer.AIRBORNE
		SHAPE_SWING:
			attack.misses_layer = HeightLayer.CROUCHED
		_:
			attack.all_layers = true
	return attack


func lands_on(target_layer: int) -> bool:
	return HeightLayer.attack_lands(layer, all_layers, misses_layer, target_layer)
