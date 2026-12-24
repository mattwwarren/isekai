class_name LocalFloorGenerator
extends RefCounted

## Offline floor generation for the solo sandbox.
##
## The oracle remains the authority when `--oracle` is supplied. This small
## generator exists so a local run does not hit a hard wall at floor 2 while
## someone is tuning the verbs. It follows the oracle's important guarantees:
## one connected room graph, seeded geometry, a pool of points spent on ranked
## encounters, and the boss cadence of D-CADENCE -- a boss every tenth floor, a miniboss event
## halfway between, and nothing but the stairs on the floors in between. A boss
## floor has no pool, so the boss is its only hostile body, and a miniboss event's
## room holds no encounter either (D-CADENCE as amended by #1043). Any other chamber
## may stand empty once the pool is spent. What the pool buys is `LocalEncounters`'
## (RFC 0021 B3): every hostile it places is ranked, whatever the switch below says,
## so an offline host's peers all need a build that reads ranks (README.md). It is
## intentionally data-first: Arena still only builds a validated floor document
## and never makes layout decisions itself.
##
## The stat block (RFC 0012 B3) is the re-typed twin of
## `oracle/isekai_oracle/floors/stat_block.py`, with its parity fixture at
## `contract/fixtures/stat_block/`, and gated by `--spawn-attributes` (the
## `spawn_attributes` argument of `build`), default off: off, a hostile's spends are
## bought onto a neutral block, no body carries `resist` or `blow_type`, and the
## boss has no block. The rooms, ranks, spends, hp and counts are the same either
## way. Only the tables and constants port; Python's
## `randint` is not bit-portable here, so the draws never equal the oracle's.
## The same switch also types a tabled archetype's blow (RFC 0014 B5,
## `BLOW_TYPE_BY_ARCHETYPE`), drawing nothing, so no random stream shifts.

const TILE_PX := 32
const LAYOUT_SALT := 0x10F
const EVENT_SALT := 0x61B
const BRAVEST_SALT := 0x7A9
const ROOM_COUNT_BASE := 7
const ROOM_COUNT_MAX := 26
const EXTRA_EDGES_MAX := 4
const TELEGRAPH_TIER_MAX := 5

## The boss cadence (D-CADENCE): a boss lands on every tenth floor from ten on,
## a miniboss event on the fives between. Floor zero is never a boss floor.
const BOSS_FLOOR_INTERVAL := 10
const MINIBOSS_FLOOR_OFFSET := 5

## The fodder band and the strike curve (D-FODDER). The opening floors are
## deliberately soft -- flat, telegraph-free, and two rooms longer, so a new descent
## is a place to learn the verbs rather than a wall. From floor five a hostile's
## strike ramps to the first boss floor's 12 and keeps climbing at the same slope.
## What a hostile can take is its rank's (`LocalEncounters.hp_max`), not a curve here.
## `FODDER_HOSTILES_PER_ROOM` is no head-count of this generator's: it divides the XP
## of an unranked fodder body (`RunState.record_defeat`), which a floor stored before
## ranks still holds three to a room.
const FODDER_FLOOR_MAX := 4
const FODDER_STRIKE_POWER := 9
const FODDER_EXTRA_ROOMS := 2
const FODDER_HOSTILES_PER_ROOM := 3
const STRIKE_POWER_PER_FLOOR := 3.0 / 6.0

## The heal ramp (D-HEAL): a kill restores the whole bar while the floors are
## fodder, half of it once the curve bites, and a quarter on a boss floor.
const HEAL_ON_KILL_FODDER := 1.0
const HEAL_ON_KILL_DEEP := 0.5
const HEAL_ON_KILL_BOSS := 0.25

## The defeat shares (D-DEFEATPAY, proposal): a defeat refunds this share of
## each pool's max, as {body, mana}. Two tiers only: every non-boss floor,
## fodder included, takes the non-boss pair. The boss pair is an E1 (#989)
## placeholder, not a product ruling. Mirrors `oracle/isekai_oracle/floors/curves.py`
## and `contract/fixtures/pool_on_defeat/01_vectors.json`; a retune edits the
## constant, its oracle twin, and regenerates the vector file.
const POOL_ON_DEFEAT_NON_BOSS := {"body": 0.25, "mana": 0.15}
const POOL_ON_DEFEAT_BOSS := {"body": 0.125, "mana": 0.075}

## How long a cleared floor stays cleared, in clock ticks (D-ASCENT): the shipped
## 300 s at one tick per nominal millisecond. Flat for now; B5 brings the curve
## that shortens it with depth.
const RESPAWN_AFTER_TICKS := 300_000

## The attribute curve (RFC 0012 A2, B3): a body's six attributes centre on the
## base, flat through the fodder band, then one point a floor, a boss lifted
## above its floor. Each value is base plus the archetype's bias plus a jitter
## draw within `ATTRIBUTE_JITTER` either side, clamped to the contract's scale
## (`ContractFloorChecks.ATTRIBUTE_MIN`/`MAX`). Twins of `curves.py` and
## `stat_block.py`, held to `contract/fixtures/stat_block/01_tables.json`.
const ATTRIBUTE_BASE := 50
const ATTRIBUTE_PER_FLOOR := 1
const BOSS_ATTRIBUTE_LIFT := 15
const ATTRIBUTE_JITTER := 4
## Each entry sums to zero: an archetype leans without being stronger overall.
const ATTRIBUTE_BIAS_BY_ARCHETYPE := {
	"husk": {"str": 3, "dex": -3},
	"pikeman": {"con": 3, "dex": -3},
	"censer-bearer": {"wis": 3, "str": -3},
	"kennel-hound": {"dex": 3, "wis": -3},
	"stitched-choir": {"cha": 3, "con": -3},
	"lamp-thief": {"dex": 2, "lck": 1, "str": -3},
	"the-warden": {"con": 3, "dex": -3},
	"the-choirmaster": {"cha": 3, "str": -3},
	"the-kennel-master": {"dex": 3, "wis": -3},
}
## Heat, chill and shock only. An archetype left out resists nothing and its
## block carries no `resist` key, never `{}`.
const RESIST_BY_ARCHETYPE := {
	"censer-bearer": {"heat": 0.5, "chill": -0.25},
	"kennel-hound": {"shock": -0.25},
	"stitched-choir": {"shock": 0.25},
	"lamp-thief": {"heat": 0.25},
	"the-warden": {"heat": 0.75, "chill": -0.25},
	"the-choirmaster": {"shock": 0.5},
}
## The damage type a tabled archetype's blow carries (RFC 0014 B5), the twin of
## `stat_block.BLOW_TYPE_BY_ARCHETYPE` and `blow_type_by_archetype` in
## `contract/fixtures/stat_block/01_tables.json`. Heat, chill and shock only: `dark`
## and `light` are valid but never derived. An archetype left out carries no
## `blow_type` key, never `""`, and a boss never carries one. A retune edits the
## file, the oracle and this table in the same change.
const BLOW_TYPE_BY_ARCHETYPE := {"censer-bearer": "heat", "stitched-choir": "shock"}
## The oracle's `keyed_random` namespaces, here salting each body's own stream.
const HOSTILE_ATTRIBUTE_KIND := "spawn-attributes"
const BOSS_ATTRIBUTE_KIND := "boss-attributes"

const HOSTILE_ARCHETYPES := [
	"husk",
	"pikeman",
	"censer-bearer",
	"kennel-hound",
	"stitched-choir",
	"lamp-thief",
]
const BOSS_ARCHETYPES := [
	"the-warden",
	"the-choirmaster",
	"the-first-descender",
	"the-kennel-master",
]
# #1176: shop, firepit and social rooms are retired. Their slots still draw
# their room and kind, so the miniboss draws keep their stream, but nothing
# else is emitted. Sizes the kind draw only.
const RETIRED_EVENT_KINDS := ["shop", "firepit", "social"]
const EVENT_COPY := {
	ContractVocabulary.MINIBOSS_EVENT_KIND:
	{
		"title": "A Name in the Dark",
		"text":
		"A smaller tyrant has claimed this room. Defeat it and the descent will remember you.",
	},
}


static func seed_for_world(world: String) -> int:
	var value := 2166136261
	for byte in world.to_utf8_buffer():
		value = int((value ^ int(byte)) * 16777619) & 0x7FFFFFFF
	return value


## Whether `floor` ends in a boss (D-CADENCE). Floor numbering is literal, and
## floor zero is the first combat floor rather than a tenth one.
static func is_boss_floor(floor: int) -> bool:
	return floor > 0 and floor % BOSS_FLOOR_INTERVAL == 0


## Whether `floor` is the halfway mark that may carry a miniboss event.
static func is_miniboss_floor(floor: int) -> bool:
	return floor % BOSS_FLOOR_INTERVAL == MINIBOSS_FLOOR_OFFSET


## What one ordinary hostile's strike takes off the player on `floor` (D-FODDER),
## before any `might` its points buy.
static func hostile_strike_power(floor: int) -> int:
	return FODDER_STRIKE_POWER + roundi(STRIKE_POWER_PER_FLOOR * maxi(0, floor - FODDER_FLOOR_MAX))


## How far ahead an ordinary hostile on `floor` telegraphs. Fodder floors read
## untelegraphed: the tells arrive with the curve.
static func hostile_telegraph_tier(floor: int) -> int:
	return 0 if floor <= FODDER_FLOOR_MAX else mini(floor / 3, TELEGRAPH_TIER_MAX)


## The share of max HP a credited kill restores on `floor` (D-HEAL).
static func heal_on_kill(floor: int) -> float:
	if floor <= FODDER_FLOOR_MAX:
		return HEAL_ON_KILL_FODDER
	return HEAL_ON_KILL_BOSS if is_boss_floor(floor) else HEAL_ON_KILL_DEEP


## The defeat shares of `floor` (D-DEFEATPAY): a fresh copy, so no caller can
## mutate the constant.
static func pool_on_defeat(floor: int) -> Dictionary:
	return (POOL_ON_DEFEAT_BOSS if is_boss_floor(floor) else POOL_ON_DEFEAT_NON_BOSS).duplicate()


## The attribute value an ordinary body on `floor` centres on: neutral through
## the fodder band (RFC 0012 A2).
static func attribute_base(floor: int) -> int:
	return ATTRIBUTE_BASE + ATTRIBUTE_PER_FLOOR * maxi(0, floor - FODDER_FLOOR_MAX)


## The boss's attribute base: its floor's, lifted.
static func boss_attribute_base(floor: int) -> int:
	return attribute_base(floor) + BOSS_ATTRIBUTE_LIFT


## One body's stat block: `attributes` (six integers in
## `ActorAttributes.ATTRIBUTE_KEYS` order) and, for a tabled archetype, `resist`.
## `kind` is `HOSTILE_ATTRIBUTE_KIND` or `BOSS_ATTRIBUTE_KIND`, and `key` the
## body's `<encounter>:<member>`, or the boss's room. The draws come from the body's own
## stream, so a block shifts no draw the floor already makes (D-FLOOR).
static func spawn_stat_block(
	seed: int, floor: int, kind: String, key: String, archetype: String
) -> Dictionary:
	var rng := keyed_rng(seed, floor, kind, key)
	var base := boss_attribute_base(floor) if kind == BOSS_ATTRIBUTE_KIND else attribute_base(floor)
	var bias: Dictionary = ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {})
	var attributes := {}
	for attribute: String in ActorAttributes.ATTRIBUTE_KEYS:
		var drawn := base + int(bias.get(attribute, 0))
		drawn += rng.randi_range(-ATTRIBUTE_JITTER, ATTRIBUTE_JITTER)
		attributes[attribute] = clampi(
			drawn, ContractFloorChecks.ATTRIBUTE_MIN, ContractFloorChecks.ATTRIBUTE_MAX
		)
	var block := {ActorAttributes.ATTRIBUTES_KEY: attributes}
	if RESIST_BY_ARCHETYPE.has(archetype):
		block[ActorAttributes.RESIST_KEY] = (
			(RESIST_BY_ARCHETYPE[archetype] as Dictionary).duplicate()
		)
	return block


static func build(world: String, floor: int, seed: int, spawn_attributes := false) -> Dictionary:
	var boss_floor := is_boss_floor(floor)
	var fodder_floor := floor <= FODDER_FLOOR_MAX
	var layout_rng := _rng(seed, floor, LAYOUT_SALT)
	var wanted_rooms := ROOM_COUNT_BASE + floor / 2
	if fodder_floor:
		wanted_rooms += FODDER_EXTRA_ROOMS
	var room_count := mini(wanted_rooms, ROOM_COUNT_MAX)
	var room_ids: Array[String] = []
	for index in room_count:
		room_ids.append("room:%d" % index)

	var edges: Array = []
	for index in range(1, room_count):
		var parent := layout_rng.randi_range(0, index - 1)
		edges.append([room_ids[parent], room_ids[index]])

	var wanted_loops := mini(floor / 4, EXTRA_EDGES_MAX)
	var loop_attempts := 0
	while wanted_loops > 0 and loop_attempts < 128:
		loop_attempts += 1
		var left := layout_rng.randi_range(0, room_count - 1)
		var right := layout_rng.randi_range(0, room_count - 1)
		if left == right:
			continue
		var edge := [room_ids[min(left, right)], room_ids[max(left, right)]]
		if _has_edge(edges, edge):
			continue
		edges.append(edge)
		wanted_loops -= 1

	# The room farthest from the entry is where the descent ends, boss or not:
	# the boss room on a boss floor, an ordinary chamber with the stairs in it
	# everywhere else (D-CADENCE).
	var depths := _depths(room_ids, edges)
	var stairs_room := room_ids[1]
	for room_id in room_ids.slice(1):
		if int(depths[room_id]) >= int(depths[stairs_room]):
			stairs_room = room_id

	var checkpoint_candidates: Array[String] = []
	for room_id in room_ids.slice(1):
		if room_id != stairs_room:
			checkpoint_candidates.append(room_id)
	var checkpoint_index := layout_rng.randi_range(0, checkpoint_candidates.size() - 1)
	var checkpoint_room: String = checkpoint_candidates[checkpoint_index]

	var rooms: Array = []
	for room_id in room_ids:
		var kind := "chamber"
		if room_id == room_ids[0]:
			kind = "entry"
		elif room_id == stairs_room and boss_floor:
			kind = "boss"
		elif room_id == checkpoint_room:
			kind = "checkpoint"
		var size := _room_size(seed, floor, room_id, kind)
		(
			rooms
			. append(
				{
					"id": room_id,
					"kind": kind,
					"depth": int(depths[room_id]),
					"w": size.x,
					"h": size.y,
				}
			)
		)

	# The events draw from their own stream and need only the rooms and the stairs, so
	# they come first: a miniboss event's room is left out before any point is spent,
	# and its bravest's name before any unique is named.
	var event_result := _events(world, floor, seed, rooms, stairs_room)
	var vacant := {}
	var taken_names: Array = []
	for event in event_result:
		if event["kind"] == ContractVocabulary.MINIBOSS_EVENT_KIND:
			vacant[event["room"]] = true
			taken_names.append(event.get("name"))
	var open_rooms: Array[String] = []
	for room in rooms:
		if room["kind"] == "chamber" and not vacant.has(room["id"]):
			open_rooms.append(room["id"])
	# D-CADENCE as amended by #1043: a boss floor has no pool, so the boss is its only
	# hostile body.
	var spawns: Array = []
	if not boss_floor:
		spawns = LocalEncounters.generate(seed, floor, open_rooms, spawn_attributes, taken_names)

	var doc := {
		"id": "floor:%s:%d" % [world, floor],
		"world": world,
		"floor": floor,
		"seed": maxi(0, seed),
		"rooms": rooms,
		"edges": edges,
		"spawns": spawns,
		"personas": [],
		"rumors": [],
		"checkpoint": checkpoint_room,
		"heal_on_kill": heal_on_kill(floor),
		ContractFloorChecks.POOL_ON_DEFEAT_FIELD: pool_on_defeat(floor),
		"stairs_room": stairs_room,
		ContractLoader.FLOOR_RESPAWN_AFTER_TICKS: RESPAWN_AFTER_TICKS,
		"events": event_result,
	}
	# Off the cadence the key is absent rather than empty: a floor without a
	# boss has none, and the stairs are the whole of what waits at the bottom.
	if boss_floor:
		var boss_rng := _rng(seed, floor, 0x2C3 + 1)
		doc["boss"] = {
			"room": stairs_room,
			"archetype": BOSS_ARCHETYPES[boss_rng.randi_range(0, BOSS_ARCHETYPES.size() - 1)],
			"telegraph_tier": mini(floor / 3 + 1, TELEGRAPH_TIER_MAX + 1),
			"hp_max": 120 + floor * 40,
			"will_max": 100 + floor * 20,
		}
		if spawn_attributes:
			doc["boss"].merge(
				spawn_stat_block(
					seed, floor, BOSS_ATTRIBUTE_KIND, stairs_room, doc["boss"]["archetype"]
				)
			)
	else:
		_state_points(doc)
	return doc


## Writes the points `doc`'s spawns hold as its `point_total`. What the rooms had no
## space for is dropped, and said once.
static func _state_points(doc: Dictionary) -> void:
	var floor: int = doc["floor"]
	var pool := LocalEncounters.pool(floor)
	var placed := LocalEncounters.point_total(doc["spawns"])
	doc[ContractFloorChecks.POINT_TOTAL_FIELD] = placed
	if placed < pool:
		print(
			(
				"floor_points_unplaced: floor=%d pool=%d placed=%d unplaced=%d"
				% [floor, pool, placed, pool - placed]
			)
		)


static func _events(
	world: String, floor: int, seed: int, rooms: Array, stairs_room: String
) -> Array:
	# A miniboss is a cadence beat, not a die roll: only the halfway floors hold any event (#1176).
	if floor <= 0 or not is_miniboss_floor(floor):
		return []
	var rng := _rng(seed, floor, EVENT_SALT)
	var candidates: Array = []
	for room in rooms:
		if room["kind"] != "entry" and room["id"] != stairs_room:
			candidates.append(room["id"])
	# A miniboss is a cadence beat, not a die roll: it can only land on the
	# halfway floors D-CADENCE names.
	var kinds := RETIRED_EVENT_KINDS.duplicate()
	kinds.append(ContractVocabulary.MINIBOSS_EVENT_KIND)
	var wanted := mini(1 + floor / 8, 2)
	var generated: Array = []
	for index in wanted:
		if candidates.is_empty():
			break
		var room_index := rng.randi_range(0, candidates.size() - 1)
		var room_id: String = candidates[room_index]
		candidates.remove_at(room_index)
		var kind: String = kinds[rng.randi_range(0, kinds.size() - 1)]
		if kind != ContractVocabulary.MINIBOSS_EVENT_KIND:
			continue
		var copy: Dictionary = EVENT_COPY[kind]
		var generated_event := {
			"id": "event:%s:%d:%d" % [world, floor, index],
			"room": room_id,
			"kind": kind,
			"title": copy["title"],
			"text": copy["text"],
		}
		if kind == ContractVocabulary.MINIBOSS_EVENT_KIND:
			var bravest_rng := _rng(seed, floor, BRAVEST_SALT + index)
			var bravest_names: Array = PersonaCatalog.names()
			if not bravest_names.is_empty():
				generated_event["name"] = String(
					bravest_names[bravest_rng.randi_range(0, bravest_names.size() - 1)]
				)
			generated_event["will_max"] = 60 + floor * 10
			var motif_ids: Array = MotifCatalog.motif_ids()
			if not motif_ids.is_empty():
				generated_event["motif_id"] = (motif_ids[bravest_rng.randi_range(
					0, motif_ids.size() - 1
				)])
		generated.append(generated_event)
	return generated


static func _room_size(seed: int, floor: int, room_id: String, kind: String) -> Vector2i:
	match kind:
		"entry":
			return Vector2i(6, 6)
		"checkpoint":
			return Vector2i(5, 5)
		"boss":
			return Vector2i(12, 10)
	var rng := _rng(seed, floor, _stable_hash(room_id))
	return Vector2i(rng.randi_range(6, 12), rng.randi_range(5, 9))


static func _depths(room_ids: Array[String], edges: Array) -> Dictionary:
	var depths: Dictionary = {room_ids[0]: 0}
	var queue: Array[String] = [room_ids[0]]
	while not queue.is_empty():
		var current: String = queue.pop_front()
		for edge in edges:
			var next := ""
			if edge[0] == current:
				next = edge[1]
			elif edge[1] == current:
				next = edge[0]
			if not next.is_empty() and not depths.has(next):
				depths[next] = int(depths[current]) + 1
				queue.append(next)
	return depths


static func _has_edge(edges: Array, candidate: Array) -> bool:
	for edge in edges:
		if (
			(edge[0] == candidate[0] and edge[1] == candidate[1])
			or (edge[0] == candidate[1] and edge[1] == candidate[0])
		):
			return true
	return false


## The stream of one entity on a floor, `kind` naming what it draws: the oracle's
## `keyed_random`. Nothing else draws from it, so no draw shifts another (D-FLOOR).
static func keyed_rng(seed: int, floor: int, kind: String, key: String) -> RandomNumberGenerator:
	return _rng(seed, floor, _stable_hash("%s:%s" % [kind, key]))


static func _rng(seed: int, floor: int, salt: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = int((seed ^ (floor * 1000003) ^ salt) & 0x7FFFFFFFFFFFFFFF)
	return rng


static func _stable_hash(value: String) -> int:
	var result := 2166136261
	for byte in value.to_utf8_buffer():
		result = int((result ^ int(byte)) * 16777619) & 0x7FFFFFFF
	return result
