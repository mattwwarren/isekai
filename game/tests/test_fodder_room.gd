extends GdUnitTestSuite

# The fodder band's bodies and pay (#1217, RFC 0020 A1, RFC 0021 B3): on floors zero
# to four a grunt is 10 HP and falls to one plain strike, guarded or not. The XP tests
# keep the path an unranked body still takes, on a floor stored before ranks, where a
# room's three bodies together pay what one did. Pinned as absolute numbers, not
# against the constants, so a retune fails here on purpose.

const WORLD := "world-1"
const SEEDS: Array[int] = [4242, 7, 991]
const FODDER_FLOORS := 5
const FODDER_HP := 10
const ROOM_HEADCOUNT := 3
const FIRST_DEEP_FLOOR := 5
const FIRST_DEEP_HP := {"grunt": 9, "heavy": 18, "rare": 45, "unique": 45}
const GUARDED_CON := 58.0
const ROOM_ID := "room:1"
const STRIKE_EDGE_GAP_PX := 8.0
## What one body pays, by floor, and what one body paid when a room held one.
const XP_PER_BODY: Array[int] = [17, 20, 23, 27, 30]
const XP_PER_ROOM_BEFORE: Array[int] = [50, 60, 70, 80, 90]

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


# --- What a grunt stands up to -----------------------------------------------


func test_a_generated_fodder_grunt_has_ten_hp() -> void:
	for seed_value: int in SEEDS:
		for floor: int in FODDER_FLOORS:
			_assert_fodder_grunts(
				LocalFloorGenerator.build(WORLD, floor, seed_value),
				"floor %d seed %d" % [floor, seed_value]
			)


func test_a_bundled_fodder_grunt_has_ten_hp() -> void:
	for floor: int in FloorFixtures.BUNDLED_FLOORS:
		_assert_fodder_grunts(
			FloorFixtures.read_doc(FloorLoader.LOCAL_FLOOR_PATH % floor), "bundled floor %d" % floor
		)


## The first floor past the band: the expected strike has fallen to 11.
func test_floor_fives_hostiles_stand_one_an_entry_at_their_ranks_hp() -> void:
	for seed_value: int in SEEDS:
		var doc := LocalFloorGenerator.build(WORLD, FIRST_DEEP_FLOOR, seed_value)
		var hostiles := FloorFixtures.hostile_spawns(doc)
		assert_array(hostiles).is_not_empty()
		for spawn: Dictionary in hostiles:
			assert_int(int(spawn["hp_max"])).is_equal(FIRST_DEEP_HP[spawn["rank"]])
			assert_int(int(spawn["count"])).is_equal(1)


# --- One strike each ---------------------------------------------------------


## RFC 0020 D-ONEHIT, through the real verb rather than `take_damage`: a neutral
## player's plain strike fells a generated grunt, one that bought `guard` included.
func test_one_plain_strike_fells_a_generated_grunt() -> void:
	var grunts := FloorFixtures.hostile_spawns(LocalFloorGenerator.build(WORLD, 0, SEEDS[0])).filter(
		func(spawn: Dictionary) -> bool: return spawn["rank"] == "grunt"
	)
	var entries := []
	for guarded: bool in [false, true]:
		var kind := grunts.filter(
			func(spawn: Dictionary) -> bool: return spawn["spends"].has("guard") == guarded
		)
		assert_array(kind).override_failure_message("guarded %s" % guarded).is_not_empty()
		var entry: Dictionary = kind[0].duplicate(true)
		entry["room"] = ROOM_ID
		entries.append(entry)
	var doc := FloorFixtures.make_two_room_floor_doc(0)
	doc["spawns"] = entries
	_arena.build_floor(doc)
	var pack := FloorFixtures.enemies_in_room(_arena, ROOM_ID)
	assert_int(pack.size()).is_equal(2)
	var player: PlayerActor = auto_free(TestSupport.make_player())
	_arena.actors.add_child(player, true)
	var strike_range: float = player.verb_controller.verb_params.strike.range
	assert_float(ActorAttributes.effective(player, ActorAttributes.STR)).is_equal(
		ActorAttributes.NEUTRAL
	)

	for enemy: EnemySquare in pack:
		TestSupport.place_at_edge_gap(player, enemy, STRIKE_EDGE_GAP_PX)
		assert_float(player.global_position.distance_to(enemy.global_position)).is_less_equal(
			strike_range
		)
		assert_float(ActorAttributes.effective(enemy, ActorAttributes.CON)).is_equal(
			GUARDED_CON if enemy.spends.has("guard") else ActorAttributes.NEUTRAL
		)
		assert_float(enemy.hp).is_equal(float(FODDER_HP))

		var event: Dictionary = player.verb_controller.resolve("strike", {"target": enemy})

		assert_str(String(event["outcome"])).is_equal("success")
		assert_float(enemy.hp).is_less_equal(0.0)


# --- What a room pays --------------------------------------------------------


func test_a_fodder_room_pays_within_one_xp_of_the_single_body_it_replaced() -> void:
	for floor: int in FODDER_FLOORS:
		var run: RunState = auto_free(RunState.new())
		for body: int in ROOM_HEADCOUNT:
			(
				assert_int(run.record_defeat("enemy:%d" % body, floor))
				. override_failure_message("floor %d body %d" % [floor, body])
				. is_equal(XP_PER_BODY[floor])
			)
		(
			assert_int(absi(run.total_experience - XP_PER_ROOM_BEFORE[floor]))
			. override_failure_message("floor %d paid %d" % [floor, run.total_experience])
			. is_less_equal(1)
		)


## Each body pays on its own and once: no completion bonus, nothing carried over.
func test_a_partly_cleared_room_pays_only_for_the_bodies_felled() -> void:
	var run: RunState = auto_free(RunState.new())
	run.record_defeat("enemy:a", 0)
	assert_int(run.record_defeat("enemy:a", 0)).is_equal(0)
	assert_int(run.total_experience).is_equal(17)
	run.record_defeat("enemy:b", 0)
	assert_int(run.total_experience).is_equal(34)


func test_a_floor_five_body_still_pays_the_whole_award() -> void:
	var run: RunState = auto_free(RunState.new())
	assert_int(run.record_defeat("enemy:a", FIRST_DEEP_FLOOR)).is_equal(100)


# --- Helpers -----------------------------------------------------------------


func _assert_fodder_grunts(doc: Dictionary, label: String) -> void:
	var grunts := 0
	for spawn: Dictionary in FloorFixtures.hostile_spawns(doc):
		if spawn["rank"] != "grunt":
			continue
		grunts += 1
		assert_int(int(spawn["hp_max"])).override_failure_message(label).is_equal(FODDER_HP)
	assert_int(grunts).override_failure_message(label).is_greater(0)
