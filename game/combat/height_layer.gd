class_name HeightLayer
extends RefCounted

## The top-down view's third axis (D-VERBS). Jump and crouch are defensive
## verbs only because an attack is authored for one layer and named the layer
## it cannot reach.

const CROUCHED := -1
const GROUND := 0
const AIRBORNE := 1


## `misses_layer` is a layer id, or null for an attack that misses nothing.
static func attack_lands(
	attack_layer: int, all_layers: bool, misses_layer: Variant, target_layer: int
) -> bool:
	return all_layers or (attack_layer == target_layer and misses_layer != target_layer)
