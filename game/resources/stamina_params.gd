class_name StaminaParams
extends Resource

## `max_stamina` maps onto the contract's `resource.mana.max` target path, so an
## invented balance effect addresses the same number. The regen fields have no
## target path of their own: mana is restored by meditating, not by waiting
## (D-MANA), so no skill may move them. B4 renames this resource itself.

@export var max_stamina: float = 100.0
@export var regen_per_s: float = 18.0
## Regeneration only starts once nothing has been spent for this long, so
## chaining verbs is what actually costs you.
@export var regen_delay_s: float = 0.6
