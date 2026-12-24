extends GdUnitTestSuite

## D-CADENCE as amended by #1043, on the offline mirror: a boss floor's spawns
## hold no hostile, so the boss is its only hostile body, and a miniboss event's
## room holds no hostile and costs the floor none of its points (RFC 0021 B3). A boss
## floor holds no spawn at all, and the retired firepit guide is gone (#1176). Lives apart from
## `test_floor_spawns.gd` so that file stays under gdlint's `max-file-lines`.

const BOSS_FLOORS := [10, 20, 30]
const BOSS_FLOOR_SEEDS := [1, 2, 3, 4, 5, 6, 7, 4242, 991]
const MINIBOSS_FLOORS := [5, 15]


func test_a_boss_floor_carries_no_hostile_spawn() -> void:
	# #1176: a boss floor places no pack, and the firepit guide is gone, so its
	# spawns are empty and every event is a miniboss (none is a retired kind).
	for floor: int in BOSS_FLOORS:
		for seed: int in BOSS_FLOOR_SEEDS:
			var doc := LocalFloorGenerator.build("world-1", floor, seed)
			var label := "floor %d seed %d" % [floor, seed]
			assert_bool(doc.has("boss")).override_failure_message(label).is_true()
			assert_array(ContractLoader.validate("floor", doc)).is_empty()
			assert_array(doc["spawns"]).override_failure_message(label).is_empty()
			for event: Dictionary in doc["events"]:
				assert_str(String(event["kind"])).override_failure_message(label).is_equal(
					ContractVocabulary.MINIBOSS_EVENT_KIND
				)


## The room is left out before a point is spent, so its share stands elsewhere.
func test_a_miniboss_room_holds_no_hostile_and_the_floor_loses_no_points() -> void:
	for floor: int in MINIBOSS_FLOORS:
		var builds := FloorFixtures.find_miniboss_builds(floor)
		(
			assert_array(builds)
			. override_failure_message("floor %d: no miniboss" % floor)
			. is_not_empty()
		)
		for build: Dictionary in builds:
			var label := "%d:%d" % [floor, int(build["seed"])]
			var doc: Dictionary = build["doc"]
			var vacated: Array = build["rooms"]
			for spawn: Dictionary in FloorFixtures.hostile_spawns(doc):
				assert_bool(vacated.has(spawn["room"])).override_failure_message(label).is_false()
			assert_int(doc["point_total"]).override_failure_message(label).is_equal(
				LocalEncounters.pool(floor)
			)
