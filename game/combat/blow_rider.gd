class_name BlowRider
extends RefCounted

## The rider a landed typed blow or hazard tick leaves on its target (RFC 0014
## B1, B2 and B3; the D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK and D-RIDERREPLAY
## proposals are not yet in ARCHITECTURE.md). Heat lowers the target's `con` and
## chill its `dex`, by `base_delta * strength`, for the target's next three own turns
## (D-TICKS). Shock is a delay: it pushes a hostile's `next_at` later by
## `DELAY_BASE_TICKS * strength` ticks, once per landed blow, and writes no
## modifier. The delayed body does not react to a strike until the clock reaches that
## `next_at` (`GuardedBody.is_shocked`, RFC 0020 B5). Which kind a type names is the contract's
## (`ContractLoader.rider_table`, common.json `$defs/rider`); how big it is and
## how long it lasts are tuning, held here as constants.
##
## Stateless and static, like `StrikeSwing`, which calls `attach` from `deal`;
## `HazardTick` reaches it the same way, through `deal`. `rider_for` is the pure
## half and the seam the golden vectors drive; `attach` writes through
## `StatModifiers.set_timed` (an attribute rider) or `next_at` (a delay), both
## the authority's alone (a replica is a no-op in each). Emits no Event and logs
## nothing. It reads no wall clock and no random stream; the delay reads the run
## clock tick through `Arena.now_tick_of` (D-WALL, D-TICKS, D-CLOCK). A replay of
## a floor with no typed cells and no typed landed strike is byte-identical. One with
## a landed shock differs in the delayed hostile's Event ticks and in the reactions
## it is not drawn for, and so in whatever those would have cost and changed.
##
## `ATTR_MAGNITUDES` and `DELAY_BASE_TICKS` mirror
## `contract/fixtures/rider_vectors/01_vectors.json`'s `magnitudes` header, and a
## retune edits both (D-SPLIT keeps the readers independent; `test_blow_rider.gd`
## pins the mirror).
##
## The vectors state the unclamped figure and each reader applies its own bound:
## this one clamps a delta at `StatModifiers.ATTR_ADD_MIN`, in `rider_for`, the
## single place, so the "keep the larger strength" compare in `set_timed` is on
## clamped values, and bounds a stack of delays at `SHOCK_MAX_PENDING_TICKS` past
## now.
##
## Player delay is not implemented here; it is a design, tracked in #959.
## `TurnBasedCombat._prepare_attacks` gives the hostiles a fixed-length window
## starting at the player's `next_at`, so a pushed player `next_at` shifts the
## window and gives the hostiles no extra actions. A shock on a player (or an
## NPC, whose `next_at` has no reader) attaches nothing.
##
## A shock cell therefore delays a standing hostile on each hazard beat, under the
## same cap (RFC 0014 B2 passes the tick's strength through `deal`).
##
## The cap bounds a body's recovery time and does not prevent a lock: a delay
## per turn at or above the hostile's window still starves it. A speed-1 player
## landing strength 2 or more does, and so does a speed-2 player at strength 1.
## E1 measures how often.
##
## Stale-hostile caveat: a hostile that never attacks is never committed, so its
## `next_at` goes stale below the beat floor. The floor then clamps it, and a
## push smaller than the gap can be absorbed. The exact fix would pass the floor
## in, and `TurnBasedCombat._beat_floor` is private; this is accepted.

const RIDER_SKILL_PREFIX := "rider:"
const RIDER_KIND_ATTR := "attr"
const RIDER_KIND_DELAY := "delay"
const SHOCK_DAMAGE_TYPE := "shock"
const ATTR_MAGNITUDES := {
	"heat": {"base_delta": 3.0, "turns": 3},
	"chill": {"base_delta": 3.0, "turns": 3},
}
## Ticks of delay at strength 1.0: half of `TimelineClock.BASE_INTERVAL_TICKS`.
const DELAY_BASE_TICKS := 350
## How far past now a stack of delays can push a hostile. A tuning proposal E1
## retunes; the vectors do not state it.
const SHOCK_MAX_PENDING_TICKS := 2 * TimelineClock.BASE_INTERVAL_TICKS


## The rider a blow of `type` and `strength` attaches, or `{}` for none. An
## `attr` rider is `{kind: "attr", attribute, delta, turns}`, `delta` negative
## and clamped at `StatModifiers.ATTR_ADD_MIN`; a `delay` rider is
## `{kind: "delay", ticks}`, `ticks` at least 1. Empty for a strength that is not
## above zero, a type with no row in the contract's table (`dark`, `light`, a
## future type, all silent), a delay that rounds to no ticks, and an `attr` row
## this class holds no magnitude for.
static func rider_for(type: String, strength: float) -> Dictionary:
	var row: Variant = ContractLoader.rider_table().get(type)
	if strength <= 0.0 or typeof(row) != TYPE_DICTIONARY:
		return {}
	var table_row: Dictionary = row
	match str(table_row.get("kind")):
		RIDER_KIND_ATTR:
			return _attr_rider(table_row, type, strength)
		RIDER_KIND_DELAY:
			return _delay_rider(strength)
	return {}


## Attaches `rider_for(damage_type, strength)` to `target`. An `attr` rider goes
## in as a `rider:<type>` entry at effect 0, one per type: a same-type rider
## refreshes (the larger strength kept, the deadline reset), a different type
## coexists. A `delay` rider pushes a hostile's `next_at` and attaches no entry.
## A no-op for a null target and for no rider.
static func attach(target: Actor, damage_type: String, strength: float) -> void:
	if target == null:
		return
	var rider := rider_for(damage_type, strength)
	if rider.is_empty():
		return
	match str(rider["kind"]):
		RIDER_KIND_ATTR:
			_attach_attr(target, damage_type, rider)
		RIDER_KIND_DELAY:
			_attach_delay(target, rider)


static func _attr_rider(row: Dictionary, type: String, strength: float) -> Dictionary:
	if not ATTR_MAGNITUDES.has(type):
		return {}
	var magnitude: Dictionary = ATTR_MAGNITUDES[type]
	return {
		"kind": RIDER_KIND_ATTR,
		"attribute": str(row["attribute"]),
		"delta": maxf(StatModifiers.ATTR_ADD_MIN, -(float(magnitude["base_delta"]) * strength)),
		"turns": int(magnitude["turns"]),
	}


## `roundi` rounds half away from zero, as the vectors say. A delay that rounds
## to no ticks is no rider.
static func _delay_rider(strength: float) -> Dictionary:
	var ticks := roundi(DELAY_BASE_TICKS * strength)
	if ticks <= 0:
		return {}
	return {"kind": RIDER_KIND_DELAY, "ticks": ticks}


static func _attach_attr(target: Actor, damage_type: String, rider: Dictionary) -> void:
	StatModifiers.set_timed(
		target,
		RIDER_SKILL_PREFIX + damage_type,
		0,
		StatModifiers.ATTR_PREFIX + str(rider["attribute"]),
		float(rider["delta"]),
		int(rider["turns"])
	)


## Pushes a hostile's `next_at` from the later of its schedule and now, by the
## delay, never past `now + SHOCK_MAX_PENDING_TICKS` and never earlier than it
## already was, and leaves it shocked until then, even where the cap makes the push a
## no-op. Only the authority's hostiles: a player takes no delay (#959), an
## NPC's `next_at` has no reader, and a replica's is the authority's to set.
static func _attach_delay(target: Actor, rider: Dictionary) -> void:
	if not (target is EnemySquare) or ActorAttributes.is_replica(target):
		return
	var now := Arena.now_tick_of(target)
	var pushed := maxi(target.next_at, now) + int(rider["ticks"])
	var hostile := target as EnemySquare
	hostile.next_at = maxi(hostile.next_at, mini(pushed, now + SHOCK_MAX_PENDING_TICKS))
	hostile.shocked_until_tick = hostile.next_at
