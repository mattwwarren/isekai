class_name ManaParams
extends Resource

## `max_mana` maps onto the contract's `resource.mana.max` target path, so an
## invented balance effect addresses the same number. Out-of-combat recovery is
## local clock behaviour; the contract only reads mana when an event is emitted.

@export var max_mana: float = 100.0
@export_range(0.0, 1000.0, 0.5, "or_greater") var out_of_combat_regen_per_second := 18.0
