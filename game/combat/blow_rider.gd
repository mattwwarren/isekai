class_name BlowRider
extends RefCounted

## The rider a landed typed blow or hazard tick leaves on its target (RFC 0014
## B1 and B2; the D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK and D-RIDERREPLAY
## proposals are not yet in ARCHITECTURE.md). Heat lowers the target's `con` and chill its `dex`,
## by `base_delta * strength`, for the target's next three own turns
## (D-TICKS). Which attribute a type names is the contract's
## (`ContractLoader.rider_table`, common.json `$defs/rider`); how big it is and
## how long it lasts are tuning, held here as constants.
##
## Stateless and static, like `StrikeSwing`, which calls `attach` from `deal`;
## `HazardTick` reaches it the same way, through `deal`. `rider_for` is the pure
## half and the seam the golden vectors drive; `attach` writes through
## `StatModifiers.set_timed`, which is the authority's alone (a replica is a
## no-op there). Emits no Event, logs nothing and reads no clock or random
## stream, so a replay of a floor with no typed cells and no typed landed strike
## is byte-identical.
##
## `ATTR_MAGNITUDES` mirrors `contract/fixtures/rider_vectors/01_vectors.json`'s
## `magnitudes` header, and a retune edits both (D-SPLIT keeps the readers
## independent; `test_blow_rider.gd` pins the mirror). `shock`'s `base_delay` is
## B3's (#948): its row is a `delay`, not an `attr`, and attaches nothing here.
##
## The vectors state the unclamped figure and each reader applies its own bound:
## this one clamps a delta at `StatModifiers.ATTR_ADD_MIN`, in `rider_for`, the
## single place, so the "keep the larger strength" compare in `set_timed` is on
## clamped values.

const RIDER_SKILL_PREFIX := "rider:"
const ATTR_MAGNITUDES := {
	"heat": {"base_delta": 3.0, "turns": 3},
	"chill": {"base_delta": 3.0, "turns": 3},
}


## The `attr` rider a blow of `type` and `strength` attaches, or `{}` for none:
## `{kind, attribute, delta, turns}`, `delta` negative and clamped at
## `StatModifiers.ATTR_ADD_MIN`. Empty for a strength that is not above zero, a
## type with no row in the contract's table (`dark`, `light`, a future type, all
## silent), a row that is not an `attr` (`shock`, B3's) and a type this class holds
## no magnitude for.
static func rider_for(type: String, strength: float) -> Dictionary:
	var row: Variant = ContractLoader.rider_table().get(type)
	if strength <= 0.0 or typeof(row) != TYPE_DICTIONARY:
		return {}
	var attr_row: Dictionary = row
	if str(attr_row.get("kind")) != "attr" or not ATTR_MAGNITUDES.has(type):
		return {}
	var magnitude: Dictionary = ATTR_MAGNITUDES[type]
	return {
		"kind": "attr",
		"attribute": str(attr_row["attribute"]),
		"delta": maxf(StatModifiers.ATTR_ADD_MIN, -(float(magnitude["base_delta"]) * strength)),
		"turns": int(magnitude["turns"]),
	}


## Attaches `rider_for(damage_type, strength)` to `target` as a `rider:<type>`
## entry at effect 0, one per type: a same-type rider refreshes (the larger
## strength kept, the deadline reset), a different type coexists. A no-op for a
## null target and for no rider.
static func attach(target: Actor, damage_type: String, strength: float) -> void:
	if target == null:
		return
	var rider := rider_for(damage_type, strength)
	if rider.is_empty():
		return
	StatModifiers.set_timed(
		target,
		RIDER_SKILL_PREFIX + damage_type,
		0,
		StatModifiers.ATTR_PREFIX + str(rider["attribute"]),
		float(rider["delta"]),
		int(rider["turns"])
	)
