class_name ContractFloorChecks
extends RefCounted

## The floor grammar: a floor's rooms, edges, spawns, personas, rumors, events
## and boss, and the rumor that is also a document of its own. Split out of
## `ContractLoader` the way `ContractBacklashChecks` was — the loader owns what a
## document type is and dispatches to here; this owns what a floor looks like.
## Stateless: the room, actor, rumor-about, floor-event and damage-type
## vocabularies are loader state, so they arrive as arguments, and the bounds
## are read as `ContractLoader` constants, the way `ContractRotationChecks`
## reads them. The stat block's own bounds (RFC 0012 S2) are constants here.

const MINIBOSS_KEYS := ["name", "will_max", "motif_id"]
## The two optional keys a spawn, a persona and a boss may carry (RFC 0012 S2).
const STAT_BLOCK_KEYS := ["attributes", "resist"]
## The one optional key only a spawn may carry (RFC 0014 S2, D-BLOWTYPE
## proposal); apart from STAT_BLOCK_KEYS, which a persona and a boss share and
## ActorAttributes indexes by position.
const BLOW_TYPE_KEY := "blow_type"
## All six travel together, the way the refresh frame's attributes do.
const ATTRIBUTE_KEYS := ["dex", "str", "wis", "cha", "con", "lck"]
## The attribute scale and the resist range, inclusive at both ends. Also written
## in `floor.json` and the oracle's `contract/floor.py`; the drift matrix holds
## this copy to the schema through fixtures at and one past each bound.
const ATTRIBUTE_MIN := 0
const ATTRIBUTE_MAX := 100
const RESIST_MIN := -1.0
const RESIST_MAX := 1.0
## The game's half of the distinct signal; the oracle raises error types of the
## same names.
const ATTRIBUTE_OUTSIDE_SCALE := "attribute_outside_scale (0..100)"
const RESIST_OUTSIDE_RANGE := "resist_outside_range (-1..1)"
## A floor's two optional world blocks (RFC 0012 proposal): a standing type and
## intensity, and one resilience. Each optional and never null.
const AMBIENT_FIELD := "ambient"
const RESILIENCE_FIELD := "resilience"
const AMBIENT_KEYS := ["damage_type", "intensity"]
## The world scale, inclusive at both ends, and the floor of a present intensity:
## 0 would be a second way to say absent. Also written in `common.json`'s
## `world_scale` and `world_intensity` and the oracle's `contract/common.py`; a
## shape's intensity reads the same two bounds.
const WORLD_SCALE_MIN := 0
const WORLD_SCALE_MAX := 100
const WORLD_INTENSITY_MIN := 1
## The oracle raises error types of the same names.
const AMBIENT_INTENSITY_OUTSIDE_SCALE := "ambient_intensity_outside_scale (1..100)"
const RESILIENCE_OUTSIDE_SCALE := "resilience_outside_scale (0..100)"
## A floor's defeat shares (RFC 0015 S2, proposal D-DEFEATPAY): one optional
## object of two keys, each a number on the closed 0..1 range.
const POOL_ON_DEFEAT_FIELD := "pool_on_defeat"
const POOL_ON_DEFEAT_KEYS := ["body", "mana"]
const DEFEAT_SHARE_MIN := 0.0
const DEFEAT_SHARE_MAX := 1.0
## The oracle raises an error type of the same name.
const DEFEAT_SHARE_OUTSIDE_RANGE := "defeat_share_outside_range (0..1)"
## What only a hostile spawn may carry (RFC 0021 S1), each optional and never
## null: `rank` and `encounter` together, `spends` and `name` only with a rank.
## Read and checked here; `FloorSpawner` puts them on the body (B1).
const POINT_KEYS := ["encounter", "rank", "spends", "speed", "name"]
const HOSTILE_ACTOR_KIND := "hostile"
const NAMED_RANK := "unique"
## Each rank's points, which are also how many spends it may list, and how often
## one body may buy a spend; a spend with no cap is bounded by the points alone.
## Also written in `floor.json` and the oracle's `contract/floor.py`.
const RANK_POINTS := {"grunt": 1, "heavy": 2, "rare": 3, "unique": 3}
const SPENDS := ["might", "speed", "guard", "big_blow"]
const SPEND_CAPS := {"speed": 2, "big_blow": 1}
## A floor's stated points: the ranked spawns' points times their `count`. The
## oracle raises an error type of the same name.
const POINT_TOTAL_FIELD := "point_total"
const POINT_TOTAL_MISMATCH := "point_total_mismatch"


static func _validate_floor(
	doc: Variant,
	where: String,
	errors: Array,
	room_kinds: Array,
	actor_kinds: Array,
	rumor_abouts: Array,
	floor_event_kinds: Array,
	damage_types: Array
) -> void:
	var required := [
		"id",
		"world",
		"floor",
		"seed",
		"rooms",
		"edges",
		"spawns",
		"personas",
		"rumors",
		"checkpoint",
		"heal_on_kill",
		"stairs_room",
	]
	# `boss` is optional: only a boss floor carries one (D-CADENCE). `rotation`
	# and `name` are optional and never null (RFC 0010), and so are `ambient`,
	# `resilience` (RFC 0012 proposal), `pool_on_defeat` (RFC 0015 S2) and
	# `point_total` (RFC 0021 S1).
	# `respawn_after_ticks` is optional and never null (RFC 0019 S1). A present value
	# is read, validated and ignored: B1 (#1097) removed the refill (RFC 0019 D-CLEANSE).
	var optional := [
		"boss",
		"events",
		"rotation",
		"name",
		AMBIENT_FIELD,
		RESILIENCE_FIELD,
		POOL_ON_DEFEAT_FIELD,
		ContractLoader.FLOOR_RESPAWN_AFTER_TICKS,
		POINT_TOTAL_FIELD,
	]
	if not ContractChecks.shape(doc, required, optional, where, errors):
		return
	ContractChecks.integer(doc, "rotation", 0.0, where, errors)
	ContractChecks.non_empty_string(doc, "name", where, errors)
	ContractChecks.bounded_string(doc, "name", ContractLoader.PERSONA_NAME_MAX_LEN, where, errors)
	ContractChecks.non_empty_string(doc, "id", where, errors)
	ContractChecks.non_empty_string(doc, "world", where, errors)
	ContractChecks.integer(doc, "floor", 0.0, where, errors)
	ContractChecks.integer(doc, "seed", 0.0, where, errors)
	ContractChecks.non_empty_string(doc, "checkpoint", where, errors)
	ContractChecks.number(doc, "heal_on_kill", 0.0, 1.0, where, errors)
	# Checked as a bare room id, exactly like `checkpoint`: neither is verified
	# against `rooms`, here or in the oracle's own model.
	ContractChecks.non_empty_string(doc, "stairs_room", where, errors)
	# Optional and never null (RFC 0019 S1): integer() returns early when absent.
	ContractChecks.integer(doc, ContractLoader.FLOOR_RESPAWN_AFTER_TICKS, 0.0, where, errors)
	ContractChecks.integer(doc, POINT_TOTAL_FIELD, 0.0, where, errors)
	_validate_rooms(doc, where, errors, room_kinds)
	_validate_edges(doc, where, errors)
	_validate_spawns(doc, where, errors, actor_kinds, damage_types)
	_validate_point_total(doc, where, errors)
	_validate_personas(doc, where, errors, damage_types)
	_validate_rumors(doc, where, errors, rumor_abouts)
	_validate_floor_events(doc, where, errors, floor_event_kinds)
	if doc.has("boss"):
		_validate_boss(doc["boss"], "%s.boss" % where, errors, damage_types)
	if doc.has(AMBIENT_FIELD):
		_validate_ambient(
			doc[AMBIENT_FIELD], "%s.%s" % [where, AMBIENT_FIELD], errors, damage_types
		)
	if doc.has(RESILIENCE_FIELD):
		_validate_resilience(doc, where, errors)
	if doc.has(POOL_ON_DEFEAT_FIELD):
		_validate_pool_on_defeat(
			doc[POOL_ON_DEFEAT_FIELD], "%s.%s" % [where, POOL_ON_DEFEAT_FIELD], errors
		)


static func _validate_rooms(
	doc: Dictionary, where: String, errors: Array, room_kinds: Array
) -> void:
	if not doc.has("rooms"):
		return
	var rooms: Variant = doc["rooms"]
	if typeof(rooms) != TYPE_ARRAY or rooms.is_empty():
		errors.append("%s.rooms: expected a non-empty array" % where)
		return
	for index in rooms.size():
		var room_where := "%s.rooms[%d]" % [where, index]
		if not ContractChecks.shape(
			rooms[index], ["id", "kind", "depth", "w", "h"], [], room_where, errors
		):
			continue
		ContractChecks.non_empty_string(rooms[index], "id", room_where, errors)
		ContractChecks.enum_value(rooms[index], "kind", room_kinds, room_where, errors)
		ContractChecks.integer(rooms[index], "depth", 0.0, room_where, errors)
		ContractChecks.integer(rooms[index], "w", 1.0, room_where, errors)
		ContractChecks.integer(rooms[index], "h", 1.0, room_where, errors)


static func _validate_edges(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("edges"):
		return
	var edges: Variant = doc["edges"]
	if typeof(edges) != TYPE_ARRAY:
		errors.append("%s.edges: expected an array" % where)
		return
	for index in edges.size():
		var edge_where := "%s.edges[%d]" % [where, index]
		var edge: Variant = edges[index]
		if typeof(edge) != TYPE_ARRAY or edge.size() != ContractLoader.EDGE_LEN:
			errors.append(
				"%s: expected exactly %d room ids" % [edge_where, ContractLoader.EDGE_LEN]
			)
			continue
		for room_id in edge:
			if typeof(room_id) != TYPE_STRING or room_id.is_empty():
				errors.append("%s: expected non-empty room ids" % edge_where)
				break


static func _validate_spawns(
	doc: Dictionary, where: String, errors: Array, actor_kinds: Array, damage_types: Array
) -> void:
	if not doc.has("spawns"):
		return
	var spawns: Variant = doc["spawns"]
	if typeof(spawns) != TYPE_ARRAY:
		errors.append("%s.spawns: expected an array" % where)
		return
	var required := [
		"room",
		"actor_kind",
		"archetype",
		"telegraph_tier",
		"count",
		"persona_id",
		"hp_max",
		"strike_power",
	]
	var optional := STAT_BLOCK_KEYS + [BLOW_TYPE_KEY] + POINT_KEYS
	for index in spawns.size():
		var spawn_where := "%s.spawns[%d]" % [where, index]
		var spawn: Variant = spawns[index]
		if not ContractChecks.shape(spawn, required, optional, spawn_where, errors):
			continue
		ContractChecks.non_empty_string(spawn, "room", spawn_where, errors)
		ContractChecks.enum_value(spawn, "actor_kind", actor_kinds, spawn_where, errors)
		ContractChecks.non_empty_string(spawn, "archetype", spawn_where, errors)
		ContractChecks.integer(spawn, "telegraph_tier", 0.0, spawn_where, errors)
		ContractChecks.integer(spawn, "count", 1.0, spawn_where, errors)
		ContractChecks.integer(spawn, "hp_max", 0.0, spawn_where, errors)
		ContractChecks.integer(spawn, "strike_power", 0.0, spawn_where, errors)
		# Null is the ordinary case: only a persona's own spawn names one.
		if spawn.has("persona_id") and spawn["persona_id"] != null:
			ContractChecks.non_empty_string(spawn, "persona_id", spawn_where, errors)
		_validate_stat_block(spawn, spawn_where, errors, damage_types)
		ContractChecks.enum_value(spawn, BLOW_TYPE_KEY, damage_types, spawn_where, errors)
		_validate_point_fields(spawn, spawn_where, errors)


## The five keys of RFC 0021 S1 on one spawn: each value on its own, then the
## rules between them, written out by hand as `_validate_floor_events`' are.
## `str()` first where a value is compared to a string: a malformed one may be of
## any type, and GDScript's `==` between unlike types is a script error.
static func _validate_point_fields(spawn: Dictionary, where: String, errors: Array) -> void:
	ContractChecks.non_empty_string(spawn, "encounter", where, errors)
	ContractChecks.enum_value(spawn, "rank", RANK_POINTS.keys(), where, errors)
	ContractChecks.non_empty_string(spawn, "name", where, errors)
	ContractChecks.bounded_string(spawn, "name", ContractLoader.PERSONA_NAME_MAX_LEN, where, errors)
	_validate_speed(spawn, where, errors)
	_validate_spends(spawn, where, errors)
	if str(spawn.get("actor_kind")) != HOSTILE_ACTOR_KIND:
		for key: String in POINT_KEYS:
			if spawn.has(key):
				errors.append("%s: %s rides only a hostile spawn" % [where, key])
	if spawn.has("rank") != spawn.has("encounter"):
		errors.append("%s: rank and encounter appear together or not at all" % where)
	if spawn.has("spends") and not spawn.has("rank"):
		errors.append("%s: spends needs a rank" % where)
	if spawn.has("name") and str(spawn.get("rank")) != NAMED_RANK:
		errors.append("%s: name rides only a unique spawn" % where)


## Finite is checked here because the schema cannot say it; NaN and infinity are
## numbers to `is_number`.
static func _validate_speed(spawn: Dictionary, where: String, errors: Array) -> void:
	if not spawn.has("speed"):
		return
	var speed: Variant = spawn["speed"]
	if not ContractChecks.is_number(speed) or not is_finite(speed) or speed <= 0.0:
		errors.append("%s.speed: expected a finite number above 0" % where)


## Each entry from `SPENDS`, no more of one than its cap, and no more in all than
## the rank's points. An unreadable rank is `enum_value`'s to report, so the
## budget is judged only against a known one.
static func _validate_spends(spawn: Dictionary, where: String, errors: Array) -> void:
	if not spawn.has("spends"):
		return
	var spends: Variant = spawn["spends"]
	if typeof(spends) != TYPE_ARRAY:
		errors.append("%s.spends: expected an array" % where)
		return
	for index: int in spends.size():
		if not spends[index] in SPENDS:
			errors.append(
				"%s.spends[%d]: %s is not a legal value" % [where, index, str(spends[index])]
			)
	for spend: String in SPEND_CAPS:
		var bought: int = spends.count(spend)
		if bought > SPEND_CAPS[spend]:
			errors.append(
				(
					"%s.spends: %s bought %d times, at most %d"
					% [where, spend, bought, SPEND_CAPS[spend]]
				)
			)
	var rank: Variant = spawn.get("rank")
	if RANK_POINTS.has(rank) and spends.size() > RANK_POINTS[rank]:
		errors.append(
			"%s.spends: %d on a %s, worth %d" % [where, spends.size(), rank, RANK_POINTS[rank]]
		)


## `point_total` against the ranked spawns, which no schema can compute. An
## unranked spawn counts nothing. A total, a rank or a count that cannot be read
## is already reported by its own check, so no sum is judged against it.
static func _validate_point_total(doc: Dictionary, where: String, errors: Array) -> void:
	var stated: Variant = doc.get(POINT_TOTAL_FIELD)
	var spawns: Variant = doc.get("spawns")
	if not ContractChecks.is_integer(stated) or typeof(spawns) != TYPE_ARRAY:
		return
	var placed := 0.0
	for spawn: Variant in spawns:
		if typeof(spawn) != TYPE_DICTIONARY or not spawn.has("rank"):
			continue
		if not RANK_POINTS.has(spawn["rank"]) or not ContractChecks.is_integer(spawn.get("count")):
			return
		placed += RANK_POINTS[spawn["rank"]] * spawn["count"]
	if placed != stated:
		errors.append(
			(
				"%s.%s: %s (states %d, spawns sum to %d)"
				% [where, POINT_TOTAL_FIELD, POINT_TOTAL_MISMATCH, stated, placed]
			)
		)


static func _validate_personas(
	doc: Dictionary, where: String, errors: Array, damage_types: Array
) -> void:
	if not doc.has("personas"):
		return
	var personas: Variant = doc["personas"]
	if typeof(personas) != TYPE_ARRAY:
		errors.append("%s.personas: expected an array" % where)
		return
	var required := [
		"id",
		"name",
		"room",
		"archetype",
		"text",
		"rumors",
		"disposition",
		"will_max",
		"hp_max",
	]
	for index in personas.size():
		var persona_where := "%s.personas[%d]" % [where, index]
		var persona: Variant = personas[index]
		# `retired` is optional and nullable: a persona still standing carries
		# either no key at all or an explicit null (C4). `lineage` and `source`
		# are optional and never null (RFC 0010), as is the stat block (RFC 0012),
		# and so is `kind` (RFC 0019 S1).
		var optional := ["retired", "lineage", "source", "kind"] + STAT_BLOCK_KEYS
		if not ContractChecks.shape(persona, required, optional, persona_where, errors):
			continue
		ContractChecks.non_empty_string(persona, "lineage", persona_where, errors)
		ContractChecks.bounded_string(
			persona, "lineage", ContractLoader.PERSONA_NAME_MAX_LEN, persona_where, errors
		)
		ContractChecks.enum_value(
			persona, "source", ContractLoader.PERSONA_SOURCES, persona_where, errors
		)
		ContractChecks.enum_value(
			persona, "kind", ContractLoader.PERSONA_KINDS, persona_where, errors
		)
		if persona.has("retired") and persona["retired"] != null:
			ContractChecks.bool_value(persona, "retired", persona_where, errors)
		ContractChecks.non_empty_string(persona, "id", persona_where, errors)
		ContractChecks.non_empty_string(persona, "name", persona_where, errors)
		ContractChecks.bounded_string(
			persona, "name", ContractLoader.PERSONA_NAME_MAX_LEN, persona_where, errors
		)
		ContractChecks.non_empty_string(persona, "room", persona_where, errors)
		ContractChecks.non_empty_string(persona, "archetype", persona_where, errors)
		ContractChecks.non_empty_string(persona, "text", persona_where, errors)
		ContractChecks.bounded_string(
			persona, "text", ContractLoader.PERSONA_TEXT_MAX_LEN, persona_where, errors
		)
		ContractChecks.string_array(persona, "rumors", persona_where, errors)
		ContractChecks.number(persona, "disposition", -1.0, 1.0, persona_where, errors)
		ContractChecks.integer(persona, "will_max", 0.0, persona_where, errors)
		ContractChecks.integer(persona, "hp_max", 0.0, persona_where, errors)
		_validate_stat_block(persona, persona_where, errors, damage_types)


static func _validate_rumors(
	doc: Dictionary, where: String, errors: Array, rumor_abouts: Array
) -> void:
	if not doc.has("rumors"):
		return
	var rumors: Variant = doc["rumors"]
	if typeof(rumors) != TYPE_ARRAY:
		errors.append("%s.rumors: expected an array" % where)
		return
	for index in rumors.size():
		_validate_rumor_doc(rumors[index], "%s.rumors[%d]" % [where, index], errors, rumor_abouts)


## One rumor, wherever it turns up. Reached both as a floor's own pool entry and
## as a public doc type, the same dual registration `_validate_event` has — a
## body carries one around after extracting it (R4), so it is a document in its
## own right.
static func _validate_rumor_doc(
	rumor: Variant, where: String, errors: Array, rumor_abouts: Array
) -> void:
	if not ContractChecks.shape(rumor, ["id", "about", "subject", "text"], [], where, errors):
		return
	ContractChecks.non_empty_string(rumor, "id", where, errors)
	ContractChecks.enum_value(rumor, "about", rumor_abouts, where, errors)
	ContractChecks.non_empty_string(rumor, "subject", where, errors)
	ContractChecks.non_empty_string(rumor, "text", where, errors)
	ContractChecks.bounded_string(rumor, "text", ContractLoader.RUMOR_TEXT_MAX_LEN, where, errors)


## `name` is the boss's own name, a pure function of `(seed, floor)` (D-TAUNT,
## RFC 0008): optional, never null, and bounded the way a persona's name is.
## The stat block rides a boss the way it rides a spawn (RFC 0012 S2).
static func _validate_boss(
	boss: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	var required := ["room", "archetype", "telegraph_tier", "hp_max", "will_max"]
	if not ContractChecks.shape(boss, required, ["name"] + STAT_BLOCK_KEYS, where, errors):
		return
	ContractChecks.non_empty_string(boss, "name", where, errors)
	ContractChecks.bounded_string(boss, "name", ContractLoader.PERSONA_NAME_MAX_LEN, where, errors)
	ContractChecks.non_empty_string(boss, "room", where, errors)
	ContractChecks.non_empty_string(boss, "archetype", where, errors)
	ContractChecks.integer(boss, "telegraph_tier", 0.0, where, errors)
	ContractChecks.integer(boss, "hp_max", 0.0, where, errors)
	ContractChecks.integer(boss, "will_max", 0.0, where, errors)
	_validate_stat_block(boss, where, errors, damage_types)


## The stat block a spawn, a persona or a boss may carry (RFC 0012 S2): both
## keys optional and never null, so a key that is present is checked whatever
## it holds and a null draws `expected an object`.
static func _validate_stat_block(
	owner: Dictionary, where: String, errors: Array, damage_types: Array
) -> void:
	if owner.has("attributes"):
		_validate_attributes(owner["attributes"], "%s.attributes" % where, errors)
	if owner.has("resist"):
		_validate_resist(owner["resist"], "%s.resist" % where, errors, damage_types)


## All six, each a whole number on the scale. `ContractChecks.integer` has no
## maximum and says `below`, so the range is written here to name its own code.
static func _validate_attributes(value: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(value, ATTRIBUTE_KEYS, [], where, errors):
		return
	for key: String in ATTRIBUTE_KEYS:
		if not value.has(key):
			continue
		var score: Variant = value[key]
		if not ContractChecks.is_integer(score):
			errors.append("%s.%s: expected an integer" % [where, key])
		elif score < ATTRIBUTE_MIN or score > ATTRIBUTE_MAX:
			errors.append("%s.%s: %s" % [where, key, ATTRIBUTE_OUTSIDE_SCALE])


## A floor's standing type and intensity (RFC 0012 proposal): both keys together,
## a type from the damage-type vocabulary, reserved ones included, and a whole
## number on the 1..100 world scale. A null is not an object.
static func _validate_ambient(
	value: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	if not ContractChecks.shape(value, AMBIENT_KEYS, [], where, errors):
		return
	ContractChecks.enum_value(value, "damage_type", damage_types, where, errors)
	bounded_integer(
		value,
		"intensity",
		[WORLD_INTENSITY_MIN, WORLD_SCALE_MAX],
		AMBIENT_INTENSITY_OUTSIDE_SCALE,
		where,
		errors
	)


## One whole number on the 0..100 world scale (RFC 0012 proposal), not a
## per-type map; 0 is legal, and a null is not an integer.
static func _validate_resilience(doc: Dictionary, where: String, errors: Array) -> void:
	bounded_integer(
		doc,
		RESILIENCE_FIELD,
		[WORLD_SCALE_MIN, WORLD_SCALE_MAX],
		RESILIENCE_OUTSIDE_SCALE,
		where,
		errors
	)


## A whole number inside `bounds` (`[minimum, maximum]`, inclusive), naming
## `code` when it is not. `ContractChecks.integer` has no maximum and says
## `below`, so a scale that names its own code is checked here; the shape
## effect's three bounds read it too. Absent is not checked.
static func bounded_integer(
	doc: Dictionary, key: String, bounds: Array, code: String, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if not ContractChecks.is_integer(value):
		errors.append("%s.%s: expected an integer" % [where, key])
	elif value < bounds[0] or value > bounds[1]:
		errors.append("%s.%s: %s" % [where, key, code])


## A number inside `bounds` (`[minimum, maximum]`, inclusive), naming `code`
## when it is not: the float twin of `bounded_integer`. Absent is not checked.
static func bounded_number(
	doc: Dictionary, key: String, bounds: Array, code: String, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if not ContractChecks.is_number(value):
		errors.append("%s.%s: expected a number" % [where, key])
	elif value < bounds[0] or value > bounds[1]:
		errors.append("%s.%s: %s" % [where, key, code])


## Keys from the damage-type vocabulary, reserved ones included; each value a
## number in the closed range. An empty map is legal.
static func _validate_resist(
	value: Variant, where: String, errors: Array, damage_types: Array
) -> void:
	if typeof(value) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return
	for key: Variant in value.keys():
		if not key in damage_types:
			errors.append("%s: %s is not a legal damage type" % [where, str(key)])
			continue
		var amount: Variant = value[key]
		if not ContractChecks.is_number(amount):
			errors.append("%s.%s: expected a number" % [where, key])
		elif amount < RESIST_MIN or amount > RESIST_MAX:
			errors.append("%s.%s: %s" % [where, key, RESIST_OUTSIDE_RANGE])


## Both keys required and no others; each share a number on the closed 0..1
## range. A null object fails the shape check, as it does for every object here.
static func _validate_pool_on_defeat(value: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(value, POOL_ON_DEFEAT_KEYS, [], where, errors):
		return
	var shares: Dictionary = value
	bounded_number(
		shares,
		"body",
		[DEFEAT_SHARE_MIN, DEFEAT_SHARE_MAX],
		DEFEAT_SHARE_OUTSIDE_RANGE,
		where,
		errors
	)
	bounded_number(
		shares,
		"mana",
		[DEFEAT_SHARE_MIN, DEFEAT_SHARE_MAX],
		DEFEAT_SHARE_OUTSIDE_RANGE,
		where,
		errors
	)


## `name`, `will_max` and `motif_id` describe floor five's bravest (D-BRAVEST,
## RFC 0008): optional and never null, and carried only by a miniboss event —
## written out by hand, as `_validate_link_panel_resolved`'s pairing is, since
## GDScript has no `if`/`then`.
static func _validate_floor_events(
	doc: Dictionary, where: String, errors: Array, floor_event_kinds: Array
) -> void:
	if not doc.has("events"):
		return
	var events: Variant = doc["events"]
	if typeof(events) != TYPE_ARRAY:
		errors.append("%s.events: expected an array" % where)
		return
	var required := ["id", "room", "kind", "title", "text"]
	for index in events.size():
		var event_where := "%s.events[%d]" % [where, index]
		var event: Variant = events[index]
		if not ContractChecks.shape(event, required, MINIBOSS_KEYS, event_where, errors):
			continue
		ContractChecks.non_empty_string(event, "id", event_where, errors)
		ContractChecks.non_empty_string(event, "room", event_where, errors)
		ContractChecks.enum_value(event, "kind", floor_event_kinds, event_where, errors)
		ContractChecks.non_empty_string(event, "title", event_where, errors)
		ContractChecks.bounded_string(event, "title", 60, event_where, errors)
		ContractChecks.non_empty_string(event, "text", event_where, errors)
		ContractChecks.bounded_string(event, "text", 280, event_where, errors)
		ContractChecks.non_empty_string(event, "name", event_where, errors)
		ContractChecks.bounded_string(
			event, "name", ContractLoader.PERSONA_NAME_MAX_LEN, event_where, errors
		)
		ContractChecks.integer(event, "will_max", 0.0, event_where, errors)
		ContractChecks.non_empty_string(event, "motif_id", event_where, errors)
		if event.get("kind") == ContractVocabulary.MINIBOSS_EVENT_KIND:
			continue
		for key in MINIBOSS_KEYS:
			if event.has(key):
				errors.append("%s: %s rides only a miniboss event" % [event_where, key])
