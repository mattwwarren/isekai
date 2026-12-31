class_name LocalEncounters
extends RefCounted

## How an offline floor spends its point pool on ranked encounters (RFC 0021 B3,
## proposals D-FLOORPOINTS, D-ENCOUNTER, D-RANK and D-SPEND, not yet in
## ARCHITECTURE.md): the re-typed twin of
## `oracle/isekai_oracle/floors/encounters.py`, both held to
## `contract/fixtures/point_pool/01_tables.json`, so a retune edits all three.
## `LocalFloorGenerator.build` hands it the rooms and writes what it returns.
##
## The rules and the constants port, never the draws: Python's random is not
## bit-portable here, so the same seed gives a different, equally legal floor. A
## rotation's moves have no twin either, because offline there is no world to move.
##
## Every draw comes from a stream of its own, keyed on the floor, the encounter or
## the body (`LocalFloorGenerator.keyed_rng`). Never `Array.shuffle()`,
## `pick_random()` or a bare `randi()`: they read the global stream, and a floor
## has to be a function of its seed.

const POOL_BASE := 20
const POOL_PER_FLOOR := 2
## `[last floor, cap]` bands in order; past the last, `ENCOUNTER_CAP_DEEP`.
const ENCOUNTER_CAPS := [[1, 4], [4, 6]]
const ENCOUNTER_CAP_DEEP := 7
const CHIP_MIN_POINTS := 4
const GRUNTS := "grunts"
const HEAVIES := "heavies"
const RARE := "rare"
const MIXES: Array[String] = [GRUNTS, HEAVIES, RARE]
const CHIP_MIXES: Array[String] = [HEAVIES, RARE]
const RARE_GRUNTS_MIN := 1
const RARE_GRUNTS_MAX := 4
## What the floor's biased mix weighs in the draw; each other mix weighs 1.
const BIAS_WEIGHT := 3
const UNIQUE_CHANCE := 0.1
## The player's own unmodified strike. A constant rather than a read of the resource,
## so no launch modifier (`--max=strength`) can reach floor generation.
const PLAIN_STRIKE_POWER := 12.0
## How many expected strikes a body of each rank stands up to.
const RANK_STRIKES := {"grunt": 1, "heavy": 2, "rare": 3, "unique": 3}
## The share of those strikes its hp is, as [numerator, denominator], so a slightly
## low hit still counts.
const HP_MARGIN := [5, 6]
const MIGHT_STR := 8
const MIGHT_STRIKE_POWER := 3
const SPEED_BASE := 1.0
const SPEED_STEP := 0.5
const GUARD_CON := 8
## How far past the floor's attribute base a grunt's `con` may stand and still fall
## to one equal-footing strike.
const GRUNT_CON_MARGIN := 8

const BIAS_KIND := "point-bias"
const PLACEMENT_KIND := "point-placement"
const MIX_KIND := "encounter-mix"
const ARCHETYPE_KIND := "encounter-archetype"
const SPEND_KIND := "encounter-spends"
const UNIQUE_KIND := "encounter-unique"
const NAME_KIND := "encounter-name"
## The key of the two streams that belong to the floor as a whole.
const FLOOR_KEY := "floor"


## The points `floor` has to spend on its encounters.
static func pool(floor: int) -> int:
	return POOL_BASE + POOL_PER_FLOOR * floor


## The most points one encounter on `floor` may hold.
static func cap(floor: int) -> int:
	for band: Array in ENCOUNTER_CAPS:
		if floor <= band[0]:
			return band[1]
	return ENCOUNTER_CAP_DEEP


## What one plain strike of an untrained player deals to a body at `floor`'s
## attribute base, rounded down. The base is held to the scale, so the figure stops
## falling at floor 54.
static func expected_strike(floor: int) -> int:
	var con := mini(ContractFloorChecks.ATTRIBUTE_MAX, LocalFloorGenerator.attribute_base(floor))
	return floori(PLAIN_STRIKE_POWER * Attack.gap_multiplier(ActorAttributes.NEUTRAL, con))


static func hp_max(floor: int, rank: String) -> int:
	return HP_MARGIN[0] * RANK_STRIKES[rank] * expected_strike(floor) / HP_MARGIN[1]


## `block` with `spends` bought onto it, as the three spawn keys they move; an empty
## block is a neutral one. Apply it once per body: `big_blow` moves no number here,
## because the game reads it off `spends`.
static func resolve_build(floor: int, rank: String, block: Dictionary, spends: Array) -> Dictionary:
	var attributes := block.duplicate()
	if block.is_empty():
		for key: String in ActorAttributes.ATTRIBUTE_KEYS:
			attributes[key] = int(ActorAttributes.NEUTRAL)
	var might := spends.count("might")
	attributes["str"] = mini(
		ContractFloorChecks.ATTRIBUTE_MAX, attributes["str"] + MIGHT_STR * might
	)
	attributes["con"] = mini(
		ContractFloorChecks.ATTRIBUTE_MAX, attributes["con"] + GUARD_CON * spends.count("guard")
	)
	if rank == "grunt":
		attributes["con"] = mini(
			attributes["con"], LocalFloorGenerator.attribute_base(floor) + GRUNT_CON_MARGIN
		)
	return {
		ActorAttributes.ATTRIBUTES_KEY: attributes,
		"speed": SPEED_BASE + SPEED_STEP * spends.count("speed"),
		"strike_power":
		LocalFloorGenerator.hostile_strike_power(floor) + MIGHT_STRIKE_POWER * might,
	}


## What ranked `spawns` press on a neutral `con`: each body's points times the gap
## its `str` opens (D-PRESSURE).
static func pressure(spawns: Array) -> float:
	var total := 0.0
	for spawn: Dictionary in spawns:
		var strength: int = spawn[ActorAttributes.ATTRIBUTES_KEY]["str"]
		total += (
			ContractFloorChecks.RANK_POINTS[spawn["rank"]]
			* spawn["count"]
			* GapCurve.gap(strength, ActorAttributes.NEUTRAL)
		)
	return total


## The points ranked `spawns` hold, as a floor's `point_total` counts them.
static func point_total(spawns: Array) -> int:
	var total := 0
	for spawn: Dictionary in spawns:
		total += ContractFloorChecks.RANK_POINTS[spawn["rank"]] * spawn["count"]
	return total


## The mix this floor leans toward.
static func floor_bias(seed: int, floor: int) -> String:
	var rng := LocalFloorGenerator.keyed_rng(seed, floor, BIAS_KIND, FLOOR_KEY)
	return MIXES[rng.randi_range(0, MIXES.size() - 1)]


## Spends `floor`'s pool on encounters in `rooms`, one a room, and returns their
## bodies in `rooms`' order. The caller leaves out every room a miniboss event
## claimed. `stat_blocks` buys onto each body's derived block, and types its blow,
## where off buys onto a neutral one. No unique takes a name in `taken_names`.
static func generate(
	seed: int, floor: int, rooms: Array[String], stat_blocks: bool, taken_names: Array
) -> Array:
	var groups := _tentative(seed, floor, rooms, stat_blocks)
	if not groups.is_empty():
		_reach_chip(groups[0])
	var placed := {}
	for group: Array in groups:
		if not group.is_empty():
			placed[group[0]["room"]] = group
	var spawns := []
	for room: String in rooms:
		spawns.append_array(placed.get(room, []))
	_name_uniques(spawns, seed, floor, taken_names)
	return spawns


## The drawn encounters in placement order, before the chip raise: `encounter:<floor>:<n>`
## is entry `n`, and the first is the reserved one.
##
## Each encounter's size has a lower bound that still lets the rooms after it hold
## the rest, so the whole pool is placed whenever it fits. Once it is spent, every
## room left draws the one mix that fits zero points: no grunts.
static func _tentative(seed: int, floor: int, rooms: Array[String], stat_blocks: bool) -> Array:
	var order := _shuffled(
		rooms, LocalFloorGenerator.keyed_rng(seed, floor, PLACEMENT_KIND, FLOOR_KEY)
	)
	var bias := floor_bias(seed, floor)
	var most := cap(floor)
	var remaining := pool(floor)
	var groups := []
	for index: int in order.size():
		var chip := index == 0
		var high := mini(most, remaining)
		var low := mini(high, maxi(1, remaining - most * (order.size() - index - 1)))
		if chip:
			low = maxi(low, CHIP_MIN_POINTS)
		var encounter := _encounter_id(floor, index)
		var ranks := _composition(
			LocalFloorGenerator.keyed_rng(seed, floor, MIX_KIND, encounter),
			bias,
			low,
			high,
			CHIP_MIXES if chip else MIXES
		)
		var entries := []
		for member: int in ranks.size():
			entries.append(
				_entry(seed, floor, order[index], encounter, member, ranks[member], stat_blocks)
			)
		groups.append(entries)
		remaining -= point_total(entries)
	return groups


static func _encounter_id(floor: int, index: int) -> String:
	return "encounter:%d:%d" % [floor, index]


## A Fisher-Yates copy of `rooms` off `rng`.
static func _shuffled(rooms: Array[String], rng: RandomNumberGenerator) -> Array[String]:
	var order: Array[String] = rooms.duplicate()
	for last: int in range(order.size() - 1, 0, -1):
		var other := rng.randi_range(0, last)
		var moved: String = order[last]
		order[last] = order[other]
		order[other] = moved
	return order


## Every size `mix` can take within `low..high` points; empty when it fits none.
static func _sizes(mix: String, low: int, high: int) -> Array:
	var points := ContractFloorChecks.RANK_POINTS
	match mix:
		HEAVIES:
			low = maxi(low, points["heavy"])
		RARE:
			low = maxi(low, points["rare"] + RARE_GRUNTS_MIN)
			high = mini(high, points["rare"] + RARE_GRUNTS_MAX)
	return range(low, high + 1)


## One encounter's ranks, the strongest first: a mix that fits, its size, then how
## many are heavy.
static func _composition(
	rng: RandomNumberGenerator, bias: String, low: int, high: int, allowed: Array[String]
) -> Array[String]:
	var feasible := allowed.filter(
		func(mix: String) -> bool: return not _sizes(mix, low, high).is_empty()
	)
	var weights := PackedFloat32Array()
	for mix: String in feasible:
		weights.append(BIAS_WEIGHT if mix == bias else 1)
	var drawn: String = feasible[rng.rand_weighted(weights)]
	var sizes := _sizes(drawn, low, high)
	var left: int = sizes[rng.randi_range(0, sizes.size() - 1)]
	var ranks: Array[String] = []
	match drawn:
		HEAVIES:
			var heavy_points: int = ContractFloorChecks.RANK_POINTS["heavy"]
			for _heavy: int in rng.randi_range(1, left / heavy_points):
				ranks.append("heavy")
				left -= heavy_points
		RARE:
			ranks.append("rare")
			left -= ContractFloorChecks.RANK_POINTS["rare"]
	for _grunt: int in left:
		ranks.append("grunt")
	return ranks


## Member `member` of `encounter`, standing in `room`: every roll of its body is keyed
## on the two.
static func _entry(
	seed: int,
	floor: int,
	room: String,
	encounter: String,
	member: int,
	rank: String,
	stat_blocks: bool
) -> Dictionary:
	var entry := {"room": room, "encounter": encounter}
	entry.merge(_body(seed, floor, "%s:%d" % [encounter, member], rank, stat_blocks))
	return entry


## One body's spawn entry but for where it stands: its archetype, whether a rare is a
## unique, its spends and its block, each off the body's own `key`.
static func _body(
	seed: int, floor: int, key: String, drawn_rank: String, stat_blocks: bool
) -> Dictionary:
	var archetypes := LocalFloorGenerator.HOSTILE_ARCHETYPES
	var archetype: String = archetypes[
		LocalFloorGenerator
		. keyed_rng(seed, floor, ARCHETYPE_KIND, key)
		. randi_range(0, archetypes.size() - 1)
	]
	var rank := drawn_rank
	var unique_rng := LocalFloorGenerator.keyed_rng(seed, floor, UNIQUE_KIND, key)
	if rank == "rare" and unique_rng.randf() < UNIQUE_CHANCE:
		rank = ContractFloorChecks.NAMED_RANK
	var spends := _spends(LocalFloorGenerator.keyed_rng(seed, floor, SPEND_KIND, key), rank)
	var body := {
		"actor_kind": ContractFloorChecks.HOSTILE_ACTOR_KIND,
		"archetype": archetype,
		"telegraph_tier": LocalFloorGenerator.hostile_telegraph_tier(floor),
		"count": 1,
		"persona_id": null,
		"hp_max": hp_max(floor, rank),
		"rank": rank,
		"spends": spends,
	}
	var block := {}
	if stat_blocks:
		body.merge(
			LocalFloorGenerator.spawn_stat_block(
				seed, floor, LocalFloorGenerator.HOSTILE_ATTRIBUTE_KIND, key, archetype
			)
		)
		block = body[ActorAttributes.ATTRIBUTES_KEY]
		# Not in `spawn_stat_block`: the boss shares it and must stay untyped.
		if LocalFloorGenerator.BLOW_TYPE_BY_ARCHETYPE.has(archetype):
			body[ContractFloorChecks.BLOW_TYPE_KEY] = (
				LocalFloorGenerator.BLOW_TYPE_BY_ARCHETYPE[archetype]
			)
	body.merge(resolve_build(floor, rank, block, spends), true)
	return body


## What `rank`'s points buy: one uniform draw a point, over the spends its body may
## still buy.
static func _spends(rng: RandomNumberGenerator, rank: String) -> Array:
	var spends := []
	for _point: int in ContractFloorChecks.RANK_POINTS[rank]:
		var legal := ContractFloorChecks.SPENDS.filter(
			func(spend: String) -> bool:
				return spends.count(spend) < ContractFloorChecks.SPEND_CAPS.get(spend, INF)
		)
		spends.append(legal[rng.randi_range(0, legal.size() - 1)])
	return spends


## Raises the first top-ranked body's `str`, in place, by the least that presses
## `Clash.CHIP_PRESSURE` on a neutral `con`. `_composition` lists the strongest first,
## so that body is the first entry. Draws nothing and moves nothing else. The raise
## always gets there for a reserved encounter: at the top of the scale a heavy alone
## presses 1.76, and the two or more points beside it at least 0.8.
static func _reach_chip(entries: Array) -> void:
	var attributes: Dictionary = entries[0][ActorAttributes.ATTRIBUTES_KEY]
	while (
		pressure(entries) < Clash.CHIP_PRESSURE
		and attributes["str"] < ContractFloorChecks.ATTRIBUTE_MAX
	):
		attributes["str"] += 1


## Names every unique from the shared pool, avoiding `taken` and each other. A step
## after the bodies, because a floor's other names are settled before them. With
## every name taken the draw repeats one, as the oracle's does.
static func _name_uniques(spawns: Array, seed: int, floor: int, taken: Array) -> void:
	var used := taken.duplicate()
	for spawn: Dictionary in spawns:
		if spawn["rank"] != ContractFloorChecks.NAMED_RANK:
			continue
		var names: Array = PersonaCatalog.names()
		var free := names.filter(
			func(persona_name: String) -> bool: return not used.has(persona_name)
		)
		if free.is_empty():
			free = names
		# An encounter holds at most one unique, so its id keys the draw.
		var rng := LocalFloorGenerator.keyed_rng(seed, floor, NAME_KIND, spawn["encounter"])
		spawn["name"] = free[rng.randi_range(0, free.size() - 1)]
		used.append(spawn["name"])
