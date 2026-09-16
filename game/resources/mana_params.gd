class_name ManaParams
extends Resource

## `max_mana` maps onto the contract's `resource.mana.max` target path, so an
## invented balance effect addresses the same number. There are no regen fields:
## mana is restored by meditating, not by waiting (D-MANA), so there is nothing
## for a skill — or a clock — to move.

@export var max_mana: float = 100.0
