class_name VerbParams
extends Resource

## The thirteen fixed verbs and their costs (D-VERBS). A column a verb does not
## use is zero rather than absent, so `get_spec` never returns a partial shape.

## Dodge's `window_ms` is its i-frame window, block's `power` is its damage
## multiplier, and parry's `window_ms` is how close to an incoming attack the
## block press must land.
@export var dodge: VerbSpec = VerbSpec.make(22.0, 260, 140.0, 350, 0.0)
@export var strike: VerbSpec = VerbSpec.make(15.0, 120, 64.0, 420, 12.0)
@export var block: VerbSpec = VerbSpec.make(6.0, 0, 0.0, 0, 0.7)
@export var parry: VerbSpec = VerbSpec.make(10.0, 140, 0.0, 600, 0.0)
@export var sprint: VerbSpec = VerbSpec.make(4.0, 0, 0.0, 0, 0.0)
@export var jump: VerbSpec = VerbSpec.make(12.0, 380, 90.0, 150, 0.0)
@export var crouch: VerbSpec = VerbSpec.make(0.0, 0, 0.0, 0, 0.0)
@export var sneak: VerbSpec = VerbSpec.make(0.0, 0, 0.0, 0, 0.0)
@export var observe: VerbSpec = VerbSpec.make(3.0, 300, 260.0, 800, 0.0)
@export var persuade: VerbSpec = VerbSpec.make(18.0, 500, 200.0, 1400, 10.0)
@export var intimidate: VerbSpec = VerbSpec.make(20.0, 400, 220.0, 1400, 14.0)
@export var deceive: VerbSpec = VerbSpec.make(16.0, 600, 200.0, 1800, 12.0)
@export var soothe: VerbSpec = VerbSpec.make(14.0, 700, 180.0, 1600, 8.0)

## How long a parried attacker cannot act. Not a per-verb column: it is the
## consequence of a parry, not a cost of one.
@export var parry_stagger_ms: int = 700


## Null for anything outside the fixed thirteen — an unknown verb is a
## validation failure, never a default-shaped spec.
func get_spec(verb: String) -> VerbSpec:
	if not verb in verbs():
		return null
	return get(verb) as VerbSpec


func verbs() -> Array:
	return [
		"dodge",
		"strike",
		"block",
		"parry",
		"sprint",
		"jump",
		"crouch",
		"sneak",
		"observe",
		"persuade",
		"intimidate",
		"deceive",
		"soothe",
	]
