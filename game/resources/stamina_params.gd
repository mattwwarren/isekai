class_name StaminaParams
extends Resource

## Maps onto the contract's `resource.stamina.max` and `resource.stamina.regen`
## target paths, so an invented balance effect addresses the same two numbers.

@export var max_stamina: float = 100.0
@export var regen_per_s: float = 18.0
## Regeneration only starts once nothing has been spent for this long, so
## chaining verbs is what actually costs you.
@export var regen_delay_s: float = 0.6
