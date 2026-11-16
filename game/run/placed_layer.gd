class_name PlacedLayer
extends RefCounted

## The attribute points a player has placed, as the oracle last reported them
## (RFC 0017 B2, #1067): one entry per body on `RunState.placed_layers`,
## `actor_id -> {dex, str, wis, cha, con, lck}` in whole points. The oracle owns
## the layer; the authority stores what a refresh's `placed` says and the run
## snapshot replicates it, so a joining peer reads it from the same sync as every
## other per-body run dictionary (D-JOIN). Static, like `RunSlots`: every entry
## point takes the dictionary it reads or writes.
##
## Absent means not reported yet, which is not the same as a layer of zeros:
## `RunPlacement` refuses to place until a body has reported, because treating
## "unknown" as zero could overspend after a carried-over layer.


## Stores a typed copy of `layer` for `actor_id`, holding all six keys. JSON hands
## every number over as a float, so the entry is normalised before it is compared.
## Returns true when the stored entry changed, and an absent entry becoming a zero
## layer counts as one.
static func store(by_actor: Dictionary, actor_id: String, layer: Dictionary) -> bool:
	var entry := {}
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		entry[key] = maxi(0, int(layer.get(key, 0)))
	if is_reported(by_actor, actor_id) and by_actor[actor_id] == entry:
		return false
	by_actor[actor_id] = entry
	return true


## A body that ends or leaves ends its layer: back to not reported.
static func clear(by_actor: Dictionary, actor_id: String) -> void:
	by_actor.erase(actor_id)


static func is_reported(by_actor: Dictionary, actor_id: String) -> bool:
	return by_actor.get(actor_id) is Dictionary


## `actor_id`'s entry for a surface to read: empty when absent, else a copy, so a
## surface can never write the stored entry.
static func entry_for(by_actor: Dictionary, actor_id: String) -> Dictionary:
	return _entry(by_actor, actor_id).duplicate()


static func value_for(by_actor: Dictionary, actor_id: String, attribute: String) -> int:
	return int(_entry(by_actor, actor_id).get(attribute, 0))


## Every placed point the body holds, across the six.
static func total_for(by_actor: Dictionary, actor_id: String) -> int:
	var total := 0
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		total += value_for(by_actor, actor_id, key)
	return total


## Whether `attribute` already holds the most points the contract allows.
static func at_limit(by_actor: Dictionary, actor_id: String, attribute: String) -> bool:
	return value_for(by_actor, actor_id, attribute) >= ContractAttributeChecks.PLACED_CEILING


static func _entry(by_actor: Dictionary, actor_id: String) -> Dictionary:
	var entry: Variant = by_actor.get(actor_id)
	return entry as Dictionary if entry is Dictionary else {}
