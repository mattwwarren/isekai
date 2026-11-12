class_name BodyParams
extends Resource

## `max_body` maps onto the contract's `resource.body.max` target path, so an
## invented balance effect addresses the same number (RFC 0015 B1, proposal
## D-POOLS). Out-of-combat recovery is local clock behaviour; the contract only
## reads body when an event is emitted.

@export var max_body: float = 150.0
@export_range(0.0, 1000.0, 0.5, "or_greater") var out_of_combat_regen_per_second := 18.0
