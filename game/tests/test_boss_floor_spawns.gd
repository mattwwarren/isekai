extends GdUnitTestSuite

## D-CADENCE as amended by #1043, on the offline mirror: a boss floor's spawns
## hold no hostile, so the boss is its only hostile body, and a miniboss event's
## room holds no hostile while every other chamber keeps its pack. Neutral
## bodies (the social event's firepit guide) are unaffected. Lives apart from
## `test_floor_spawns.gd` so that file stays under gdlint's `max-file-lines`.

const BOSS_FLOORS := [10, 20, 30]
const BOSS_FLOOR_SEEDS := [1, 2, 3, 4, 5, 6, 7, 4242, 991]
const MINIBOSS_FLOORS := [5, 15]

## `[room] -> archetype` of every chamber pack `LocalFloorGenerator.build`
## placed on the miniboss builds of floors 5 and 15 over
## `FloorFixtures.SWEEP_SEEDS`, keyed `"floor:seed"`. Captured from the
## generator before #1043 changed it, never hand-typed. The roster stream is
## private, so these literals are the proof that vacating a room shifted no
## other chamber's draw.
const PRE_1043_ARCHETYPES := {
	"5:5":
	{
		"room:1": "lamp-thief",
		"room:2": "kennel-hound",
		"room:3": "husk",
		"room:5": "stitched-choir",
		"room:6": "lamp-thief",
		"room:7": "pikeman",
		"room:8": "lamp-thief",
	},
	"5:6":
	{
		"room:1": "stitched-choir",
		"room:3": "stitched-choir",
		"room:4": "lamp-thief",
		"room:5": "lamp-thief",
		"room:6": "kennel-hound",
		"room:7": "kennel-hound",
		"room:8": "kennel-hound",
	},
	"5:11":
	{
		"room:1": "stitched-choir",
		"room:2": "stitched-choir",
		"room:3": "husk",
		"room:4": "stitched-choir",
		"room:5": "stitched-choir",
		"room:6": "kennel-hound",
		"room:8": "stitched-choir",
	},
	"5:991":
	{
		"room:1": "stitched-choir",
		"room:2": "pikeman",
		"room:3": "kennel-hound",
		"room:5": "stitched-choir",
		"room:6": "kennel-hound",
		"room:7": "stitched-choir",
		"room:8": "stitched-choir",
	},
	"15:1":
	{
		"room:1": "husk",
		"room:2": "stitched-choir",
		"room:3": "lamp-thief",
		"room:4": "pikeman",
		"room:5": "kennel-hound",
		"room:6": "lamp-thief",
		"room:7": "kennel-hound",
		"room:8": "pikeman",
		"room:10": "husk",
		"room:11": "stitched-choir",
		"room:12": "kennel-hound",
		"room:13": "husk",
	},
	"15:2":
	{
		"room:1": "pikeman",
		"room:3": "kennel-hound",
		"room:4": "stitched-choir",
		"room:5": "stitched-choir",
		"room:6": "lamp-thief",
		"room:7": "pikeman",
		"room:8": "lamp-thief",
		"room:9": "pikeman",
		"room:10": "censer-bearer",
		"room:11": "kennel-hound",
		"room:12": "stitched-choir",
		"room:13": "lamp-thief",
	},
	"15:3":
	{
		"room:1": "pikeman",
		"room:2": "lamp-thief",
		"room:3": "lamp-thief",
		"room:4": "censer-bearer",
		"room:5": "husk",
		"room:6": "stitched-choir",
		"room:8": "kennel-hound",
		"room:9": "kennel-hound",
		"room:10": "husk",
		"room:11": "lamp-thief",
		"room:12": "stitched-choir",
		"room:13": "censer-bearer",
	},
	"15:5":
	{
		"room:1": "husk",
		"room:2": "husk",
		"room:3": "lamp-thief",
		"room:4": "stitched-choir",
		"room:6": "husk",
		"room:7": "lamp-thief",
		"room:8": "kennel-hound",
		"room:9": "kennel-hound",
		"room:10": "husk",
		"room:11": "kennel-hound",
		"room:12": "husk",
		"room:13": "censer-bearer",
	},
	"15:10":
	{
		"room:1": "pikeman",
		"room:2": "husk",
		"room:3": "lamp-thief",
		"room:4": "pikeman",
		"room:6": "censer-bearer",
		"room:7": "lamp-thief",
		"room:8": "stitched-choir",
		"room:9": "husk",
		"room:10": "pikeman",
		"room:11": "kennel-hound",
		"room:12": "kennel-hound",
		"room:13": "husk",
	},
	"15:12":
	{
		"room:1": "husk",
		"room:2": "kennel-hound",
		"room:3": "stitched-choir",
		"room:5": "husk",
		"room:6": "stitched-choir",
		"room:7": "censer-bearer",
		"room:8": "censer-bearer",
		"room:9": "kennel-hound",
		"room:10": "husk",
		"room:11": "lamp-thief",
		"room:12": "kennel-hound",
		"room:13": "husk",
	},
	"15:12345":
	{
		"room:1": "kennel-hound",
		"room:2": "censer-bearer",
		"room:3": "stitched-choir",
		"room:4": "husk",
		"room:5": "lamp-thief",
		"room:6": "lamp-thief",
		"room:7": "kennel-hound",
		"room:8": "lamp-thief",
		"room:9": "pikeman",
		"room:11": "censer-bearer",
		"room:12": "censer-bearer",
		"room:13": "lamp-thief",
	},
}


func test_a_boss_floor_carries_no_hostile_spawn() -> void:
	var socials := 0
	for floor: int in BOSS_FLOORS:
		for seed: int in BOSS_FLOOR_SEEDS:
			var doc := LocalFloorGenerator.build("world-1", floor, seed)
			var label := "floor %d seed %d" % [floor, seed]
			assert_bool(doc.has("boss")).override_failure_message(label).is_true()
			assert_array(ContractLoader.validate("floor", doc)).is_empty()
			var guides: Array = []
			for spawn: Dictionary in doc["spawns"]:
				(
					assert_str(String(spawn["actor_kind"]))
					. override_failure_message(label)
					. is_not_equal(FloorSpawner.HOSTILE_ACTOR_KIND)
				)
				if String(spawn["archetype"]) == "firepit-guide":
					guides.append(String(spawn["room"]))
			for event: Dictionary in doc["events"]:
				if String(event["kind"]) == "social":
					socials += 1
					assert_array(guides).override_failure_message(label).contains(
						[String(event["room"])]
					)
	assert_int(socials).override_failure_message("no boss floor rolled a social event").is_greater(
		0
	)


func test_a_miniboss_rooms_pack_is_removed_and_every_other_chambers_pack_is_kept() -> void:
	for floor: int in MINIBOSS_FLOORS:
		var builds := FloorFixtures.find_miniboss_builds(floor)
		(
			assert_array(builds)
			. override_failure_message("floor %d: no miniboss" % floor)
			. is_not_empty()
		)
		for build: Dictionary in builds:
			var key := "%d:%d" % [floor, int(build["seed"])]
			var doc: Dictionary = build["doc"]
			var vacated: Array = build["rooms"]
			var placed := {}
			for spawn: Dictionary in doc["spawns"]:
				if String(spawn["actor_kind"]) == FloorSpawner.HOSTILE_ACTOR_KIND:
					placed[String(spawn["room"])] = String(spawn["archetype"])
			for room_id: String in vacated:
				assert_bool(placed.has(room_id)).override_failure_message(key).is_false()
			var expected := {}
			var before: Dictionary = PRE_1043_ARCHETYPES[key]
			for room_id: String in before:
				if not vacated.has(room_id):
					expected[room_id] = before[room_id]
			assert_dict(placed).override_failure_message(key).is_equal(expected)
			for room: Dictionary in doc["rooms"]:
				if String(room["kind"]) == "chamber" and not vacated.has(String(room["id"])):
					(
						assert_bool(placed.has(String(room["id"])))
						. override_failure_message("%s %s" % [key, room["id"]])
						. is_true()
					)
