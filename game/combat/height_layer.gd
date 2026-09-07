class_name HeightLayer
extends RefCounted

## The top-down view's third axis (D-VERBS). Jump and crouch are defensive
## verbs only because an attack is authored for one layer and named the layer
## it cannot reach.
##
## Also the home of the three readings that turn a layer into pixels. They were
## `Actor` methods until they pushed that class past the twenty-public-method
## ceiling; they are pure functions of the layer id and never touched anything
## else on the body, so they belong beside the ids themselves rather than on
## every class that happens to own one.

const CROUCHED := -1
const GROUND := 0
const AIRBORNE := 1
## The top-down view has no perspective to spend on height, so the third axis
## reads as a small lift for airborne and a darker fill for crouched — enough
## to tell which layer an attack can reach (D-VERBS).
const AIRBORNE_OFFSET_PX := -4.0
const CROUCH_FILL_MULTIPLIER := 0.6
## A 4px lift and a dimmer fill were too quiet to read at speed, so height also
## changes the body's size: nearer reads bigger, lower reads smaller. Consts
## beside their two siblings above rather than `FeedbackParams` fields — height
## is a continuous reading of state, not one of the transient telegraphy
## visuals that resource owns.
const AIRBORNE_SCALE := 1.2
const CROUCH_SCALE := 0.8


## `misses_layer` is a layer id, or null for an attack that misses nothing.
static func attack_lands(
	attack_layer: int, all_layers: bool, misses_layer: Variant, target_layer: int
) -> bool:
	return all_layers or (attack_layer == target_layer and misses_layer != target_layer)


static func offset(layer: int) -> float:
	if layer == AIRBORNE:
		return AIRBORNE_OFFSET_PX
	return 0.0


static func fill_multiplier(layer: int) -> float:
	if layer == CROUCHED:
		return CROUCH_FILL_MULTIPLIER
	return 1.0


## The third reading of the same family as the two above, applied once per frame
## in `Actor._update_body_visual()`. Returned as a `Vector2` rather than a float
## so a subtype can compose it with a pose of its own component-wise (see
## `EnemySquare._update_body_visual`).
static func scale(layer: int) -> Vector2:
	match layer:
		AIRBORNE:
			return Vector2.ONE * AIRBORNE_SCALE
		CROUCHED:
			return Vector2.ONE * CROUCH_SCALE
		_:
			return Vector2.ONE
