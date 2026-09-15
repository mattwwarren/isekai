class_name LocalFloorGenerator
extends RefCounted

## Offline floor generation for the solo sandbox.
##
## The oracle remains the authority when `--oracle` is supplied. This small
## generator exists so a local run does not hit a hard wall at floor 2 while
## someone is tuning the verbs. It follows the oracle's important guarantees:
## one connected room graph, seeded geometry, increasing roster pressure and a
## boss every floor. It is intentionally data-first: Arena still only builds a
## validated floor document and never makes layout decisions itself.

const TILE_PX := 32
const LAYOUT_SALT := 0x10F
const EVENT_SALT := 0x61B
const ROOM_COUNT_BASE := 7
const ROOM_COUNT_MAX := 26
const EXTRA_EDGES_MAX := 4
const HOSTILES_PER_ROOM_MAX := 8
const TELEGRAPH_TIER_MAX := 5

## Flat stand-ins matching the oracle's own S1 defaults, not curves: the fields
## exist so nothing downstream has to guess, and every floor gets today's
## behaviour until A1 brings the per-floor curves and B1 the heal ramp.
const SPAWN_HP_MAX := 100
const SPAWN_STRIKE_POWER := 12
const HEAL_ON_KILL := 1.0
## How long a cleared floor stays cleared (D-ASCENT). Flat for the same reason as
## the three above; B5 brings the curve that shortens it with depth.
const RESPAWN_AFTER_S := 300.0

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
const EVENT_KINDS := ["shop", "firepit", "social", "miniboss"]
const EVENT_COPY := {
	"shop":
	{
		"title": "The Quiet Counter",
		"text":
		"A shuttered counter opens when you arrive. It accepts a little of what you have become.",
	},
	"firepit":
	{
		"title": "The Blue Fire",
		"text":
		"A fire burns without fuel. Rest here, and decide which part of you should grow next.",
	},
	"social":
	{
		"title": "The Listening Room",
		"text":
		(
			"Someone has made a room for conversation. The way through may be a question "
			+ "rather than a blow."
		),
	},
	"miniboss":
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


static func build(world: String, floor: int, seed: int) -> Dictionary:
	var layout_rng := _rng(seed, floor, LAYOUT_SALT)
	var room_count := mini(ROOM_COUNT_BASE + floor / 2, ROOM_COUNT_MAX)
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

	var depths := _depths(room_ids, edges)
	var boss_room := room_ids[1]
	for room_id in room_ids.slice(1):
		if int(depths[room_id]) >= int(depths[boss_room]):
			boss_room = room_id

	var checkpoint_candidates: Array[String] = []
	for room_id in room_ids.slice(1):
		if room_id != boss_room:
			checkpoint_candidates.append(room_id)
	var checkpoint_index := layout_rng.randi_range(0, checkpoint_candidates.size() - 1)
	var checkpoint_room: String = checkpoint_candidates[checkpoint_index]

	var rooms: Array = []
	for room_id in room_ids:
		var kind := "chamber"
		if room_id == room_ids[0]:
			kind = "entry"
		elif room_id == boss_room:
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

	var tier := mini(floor / 3, TELEGRAPH_TIER_MAX)
	var count := mini(1 + floor / 5, HOSTILES_PER_ROOM_MAX)
	var roster_rng := _rng(seed, floor, 0x2C3)
	var spawns: Array = []
	for room in rooms:
		if room["kind"] != "chamber":
			continue
		(
			spawns
			. append(
				{
					"room": room["id"],
					"actor_kind": "hostile",
					"archetype":
					HOSTILE_ARCHETYPES[roster_rng.randi_range(0, HOSTILE_ARCHETYPES.size() - 1)],
					"telegraph_tier": tier,
					"count": count,
					"persona_id": null,
					"hp_max": SPAWN_HP_MAX,
					"strike_power": SPAWN_STRIKE_POWER,
				}
			)
		)

	var event_result := _events(world, floor, seed, rooms, boss_room)
	for event in event_result:
		if event["kind"] == "social":
			(
				spawns
				. append(
					{
						"room": event["room"],
						"actor_kind": "neutral",
						"archetype": "firepit-guide",
						"telegraph_tier": 0,
						"count": 1,
						"persona_id": null,
						"hp_max": SPAWN_HP_MAX,
						"strike_power": SPAWN_STRIKE_POWER,
					}
				)
			)

	var boss_rng := _rng(seed, floor, 0x2C3 + 1)
	return {
		"id": "floor:%s:%d" % [world, floor],
		"world": world,
		"floor": floor,
		"seed": maxi(0, seed),
		"rooms": rooms,
		"edges": edges,
		"spawns": spawns,
		"personas": [],
		"rumors": [],
		"boss":
		{
			"room": boss_room,
			"archetype": BOSS_ARCHETYPES[boss_rng.randi_range(0, BOSS_ARCHETYPES.size() - 1)],
			"telegraph_tier": mini(floor / 3 + 1, TELEGRAPH_TIER_MAX + 1),
			"hp_max": 120 + floor * 40,
			"will_max": 100 + floor * 20,
		},
		"checkpoint": checkpoint_room,
		"heal_on_kill": HEAL_ON_KILL,
		"stairs_room": boss_room,
		"respawn_after_s": RESPAWN_AFTER_S,
		"events": event_result,
	}


static func _events(world: String, floor: int, seed: int, rooms: Array, boss_room: String) -> Array:
	if floor <= 0:
		return []
	var rng := _rng(seed, floor, EVENT_SALT)
	var candidates: Array = []
	for room in rooms:
		if room["kind"] != "entry" and room["id"] != boss_room:
			candidates.append(room["id"])
	var wanted := mini(1 + floor / 8, 2)
	var generated: Array = []
	for index in wanted:
		if candidates.is_empty():
			break
		var room_index := rng.randi_range(0, candidates.size() - 1)
		var room_id: String = candidates[room_index]
		candidates.remove_at(room_index)
		var kind: String = EVENT_KINDS[rng.randi_range(0, EVENT_KINDS.size() - 1)]
		var copy: Dictionary = EVENT_COPY[kind]
		(
			generated
			. append(
				{
					"id": "event:%s:%d:%d" % [world, floor, index],
					"room": room_id,
					"kind": kind,
					"title": copy["title"],
					"text": copy["text"],
				}
			)
		)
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


static func _rng(seed: int, floor: int, salt: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = int((seed ^ (floor * 1000003) ^ salt) & 0x7FFFFFFFFFFFFFFF)
	return rng


static func _stable_hash(value: String) -> int:
	var result := 2166136261
	for byte in value.to_utf8_buffer():
		result = int((result ^ int(byte)) * 16777619) & 0x7FFFFFFF
	return result
