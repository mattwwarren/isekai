extends GdUnitTestSuite

## The offline mirror of the oracle's point pool (RFC 0021 B3): `LocalEncounters`
## re-types `oracle/isekai_oracle/floors/encounters.py`, held to the shared parity
## file `contract/fixtures/point_pool/01_tables.json` (the oracle asserts the same
## file in `test_point_pool_parity.py`). The draws are not bit-portable between
## Python and Godot, so a floor is judged by its rules and never against the
## oracle's bodies. What the `--spawn-attributes` switch adds to a body is
## `test_local_floor_stat_block.gd`'s.
##
## A sweep collects every offence as one line and asserts the list empty once,
## because an assert a body over thousands of floors is most of the run time.

const TABLES_DIR := "%s/fixtures/point_pool"
const TABLES_FILE := "01_tables.json"
const RETUNE := (
	"RETUNE: edit contract/fixtures/point_pool/01_tables.json, "
	+ "oracle/isekai_oracle/floors/encounters.py and game/floors/local_encounters.gd "
	+ "in the same change"
)
const VERB_PARAMS := "res://resources/defaults/verb_params.tres"
const WORLD := "world-1"
const SWEEP_SEED_COUNT := 200
const DEEP_FLOOR := 101
const NEUTRAL := 50
const UNIQUE_FLOORS: Array[int] = [3, 5, 7]
## Floor to the points its bundled document places.
const BUNDLED_POINTS := {0: 4, 1: 10, 2: 5}
const PLACEMENT_SEEDS := [4242, 7, 991, 1, 2]
## Floor to the sha256 of its spawns less their `hp_max`, with its point total, over
## `PLACEMENT_SEEDS`, both switch states. Recorded before #1320 retuned the strikes.
const PLACEMENT_DIGESTS := {
	3: "320529639fa695c1fa89e39f3d00462a5ce57dc507d9090e759aced668a5b8b2",
	5: "82a6c78b0a5110833256927c860a605f982259c26c53e294ce66082f6e5aef77",
	9: "a4e78361cef458dd01c9644497b7da45fbc591da796740c83730a2ced468d3ad",
}

var _capture: TestSupport.LogCapture


func before_test() -> void:
	EventSink.clear()


func after_test() -> void:
	if _capture != null:
		TestSupport.stop_log_capture(_capture)
		_capture = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Parity with the shared file -------------------------------------------


func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(self, TABLES_DIR, TABLES_FILE, RETUNE)


## Every key of the file but its rows, so a key added there fails here until the
## game holds it.
func test_every_constant_equals_the_files() -> void:
	var tables := _tables()
	var caps: Array = LocalEncounters.ENCOUNTER_CAPS.map(
		func(band: Array) -> Dictionary: return {"last_floor": band[0], "cap": band[1]}
	)
	var mirror := {
		"pool_base": LocalEncounters.POOL_BASE,
		"pool_per_floor": LocalEncounters.POOL_PER_FLOOR,
		"encounter_caps": caps,
		"encounter_cap_deep": LocalEncounters.ENCOUNTER_CAP_DEEP,
		"chip_min_points": LocalEncounters.CHIP_MIN_POINTS,
		"chip_pressure": Clash.CHIP_PRESSURE,
		"chip_opposing_con": ActorAttributes.NEUTRAL,
		"rare_grunts_min": LocalEncounters.RARE_GRUNTS_MIN,
		"rare_grunts_max": LocalEncounters.RARE_GRUNTS_MAX,
		"bias_weight": LocalEncounters.BIAS_WEIGHT,
		"unique_chance": LocalEncounters.UNIQUE_CHANCE,
		"plain_strike":
		{
			"str": ActorAttributes.NEUTRAL,
			"power": LocalEncounters.PLAIN_STRIKE_POWER,
			"factor": Attack.OPPOSITION_FACTOR,
		},
		"rank_points": ContractFloorChecks.RANK_POINTS,
		"rank_strikes": LocalEncounters.RANK_STRIKES,
		"hp_margin": LocalEncounters.HP_MARGIN,
		"spend_order": ContractFloorChecks.SPENDS,
		"spend_caps": ContractFloorChecks.SPEND_CAPS,
		"might_str": LocalEncounters.MIGHT_STR,
		"might_strike_power": LocalEncounters.MIGHT_STRIKE_POWER,
		"speed_base": LocalEncounters.SPEED_BASE,
		"speed_step": LocalEncounters.SPEED_STEP,
		"guard_con": LocalEncounters.GUARD_CON,
		"grunt_con_margin": LocalEncounters.GRUNT_CON_MARGIN,
		"neutral_attribute": ActorAttributes.NEUTRAL,
	}
	tables.erase("_reason")
	tables.erase("by_floor")
	assert_array(_sorted_keys(mirror)).override_failure_message(RETUNE).is_equal(
		_sorted_keys(tables)
	)
	for key: String in tables:
		(
			assert_str(_canonical(mirror.get(key)))
			. override_failure_message("%s drifted from the file; %s" % [key, RETUNE])
			. is_equal(_canonical(tables[key]))
		)


func test_every_row_equals_the_files() -> void:
	var rows: Array = _tables()["by_floor"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var floor := int(row["floor"])
		var hp_max := {}
		for rank: String in ContractFloorChecks.RANK_POINTS:
			hp_max[rank] = LocalEncounters.hp_max(floor, rank)
		var mirror := {
			"floor": floor,
			"pool": LocalEncounters.pool(floor),
			"cap": LocalEncounters.cap(floor),
			"strike_power": LocalFloorGenerator.hostile_strike_power(floor),
			"con_base":
			mini(ContractFloorChecks.ATTRIBUTE_MAX, LocalFloorGenerator.attribute_base(floor)),
			"expected_strike": LocalEncounters.expected_strike(floor),
			"hp_max": hp_max,
		}
		(
			assert_str(_canonical(mirror))
			. override_failure_message("floor %d: %s; %s" % [floor, mirror, RETUNE])
			. is_equal(_canonical(row))
		)


func test_a_rare_or_unique_falls_to_the_third_clean_strike() -> void:
	var offences: Array[String] = []
	for floor: int in range(0, 101):
		var strike := LocalEncounters.expected_strike(floor)
		var hp := LocalEncounters.hp_max(floor, "rare")
		_offend(hp <= 2 * strike or hp > 3 * strike, "floor %d: %d" % [floor, hp], offences)
		_offend(LocalEncounters.hp_max(floor, "unique") != hp, "floor %d: unique" % floor, offences)
	assert_array(offences).is_empty()


## The constant stands apart from the resource so no launch modifier reaches floor
## generation, which makes this the only thing that ties the two.
func test_the_plain_strike_is_the_players_own() -> void:
	var params: VerbParams = load(VERB_PARAMS)
	assert_float(params.strike.power).is_equal(LocalEncounters.PLAIN_STRIKE_POWER)


# --- Every generated floor --------------------------------------------------


## The rules the oracle's floors hold, over 200 seeds a floor.
func test_every_rule_holds_on_a_generated_floor() -> void:
	_sweep(false)


func test_every_rule_holds_with_the_attribute_switch_on() -> void:
	_sweep(true)


func _sweep(stat_blocks: bool) -> void:
	for floor: int in range(3, 10):
		var offences: Array[String] = []
		var grunts := 0
		for seed_value: int in range(1, SWEEP_SEED_COUNT + 1):
			var doc := LocalFloorGenerator.build(WORLD, floor, seed_value, stat_blocks)
			var label := "floor %d seed %d" % [floor, seed_value]
			for error: String in ContractLoader.validate("floor", doc):
				offences.append("%s: %s" % [label, error])
			var spawns := FloorFixtures.hostile_spawns(doc)
			_judge_placement(doc, spawns, label, offences)
			_judge_chip(spawns, floor, label, offences)
			for spawn: Dictionary in spawns:
				_judge_body(spawn, floor, label, offences)
				grunts += int(spawn["rank"] == "grunt")
		assert_array(offences.slice(0, 10)).is_empty()
		assert_int(grunts).is_greater(SWEEP_SEED_COUNT)


## Placed points, the cap, a room to each encounter, and no hostile outside a
## chamber the bravest has not claimed.
func _judge_placement(
	doc: Dictionary, spawns: Array, label: String, offences: Array[String]
) -> void:
	var floor := int(doc["floor"])
	var eligible := _eligible_rooms(doc)
	var cap := LocalEncounters.cap(floor)
	var expected := mini(LocalEncounters.pool(floor), cap * eligible.size())
	var placed := 0
	var groups := _groups(spawns)
	var rooms := {}
	for encounter: String in groups:
		var points := _points(groups[encounter])
		placed += points
		_offend(points > cap, "%s: %s holds %d points" % [label, encounter, points], offences)
		var room := String(groups[encounter][0]["room"])
		_offend(rooms.has(room), "%s: %s holds two encounters" % [label, room], offences)
		rooms[room] = true
		for spawn: Dictionary in groups[encounter]:
			_offend(spawn["room"] != room, "%s: %s is split" % [label, encounter], offences)
	for index: int in groups.size():
		var id := "encounter:%d:%d" % [floor, index]
		_offend(not groups.has(id), "%s: no %s" % [label, id], offences)
	for room: String in rooms:
		_offend(not eligible.has(room), "%s: %s may hold no one" % [label, room], offences)
	var order := spawns.map(func(spawn: Dictionary) -> int: return eligible.find(spawn["room"]))
	var sorted_order := order.duplicate()
	sorted_order.sort()
	_offend(order != sorted_order, "%s: not in room order" % label, offences)
	_offend(
		placed != expected or int(doc[ContractFloorChecks.POINT_TOTAL_FIELD]) != expected,
		"%s: placed %d of %d" % [label, placed, expected],
		offences
	)


func _judge_chip(spawns: Array, floor: int, label: String, offences: Array[String]) -> void:
	var chip: Array = _groups(spawns).get("encounter:%d:0" % floor, [])
	_offend(_points(chip) < 4, "%s: a chip group of %d points" % [label, _points(chip)], offences)
	_offend(_mix(chip) == "grunts", "%s: a chip group of grunts" % label, offences)
	var pressure := _pressure(chip)
	_offend(pressure < Clash.CHIP_PRESSURE, "%s: presses %s" % [label, pressure], offences)


## What one body bought is on it once, and a grunt falls to one plain strike, from a
## player on the floor's own footing and from an untrained one.
func _judge_body(spawn: Dictionary, floor: int, label: String, offences: Array[String]) -> void:
	var rank := String(spawn["rank"])
	var spends: Array = spawn["spends"]
	var where := "%s %s %s" % [label, spawn["encounter"], rank]
	_offend(
		spends.size() != int(ContractFloorChecks.RANK_POINTS[rank]),
		"%s: spends %s" % [where, spends],
		offences
	)
	_offend(int(spawn["count"]) != 1, "%s: count %s" % [where, spawn["count"]], offences)
	_offend(
		float(spawn["speed"]) != 1.0 + 0.5 * spends.count("speed"),
		"%s: speed %s" % [where, spawn["speed"]],
		offences
	)
	_offend(
		(
			int(spawn["strike_power"])
			!= LocalFloorGenerator.hostile_strike_power(floor) + 3 * spends.count("might")
		),
		"%s: strike_power %s" % [where, spawn["strike_power"]],
		offences
	)
	_offend(
		int(spawn["hp_max"]) != LocalEncounters.hp_max(floor, rank),
		"%s: hp_max %s" % [where, spawn["hp_max"]],
		offences
	)
	_offend(
		int(spawn["telegraph_tier"]) != LocalFloorGenerator.hostile_telegraph_tier(floor),
		"%s: telegraph_tier %s" % [where, spawn["telegraph_tier"]],
		offences
	)
	if rank != "grunt":
		return
	var base := LocalFloorGenerator.attribute_base(floor)
	for strength: int in [base, NEUTRAL]:
		var dealt := _plain_strike(strength, int(spawn["attributes"]["con"]))
		_offend(
			dealt < int(spawn["hp_max"]), "%s: str %d deals %s" % [where, strength, dealt], offences
		)


# --- What the draws reach ---------------------------------------------------


func test_every_mix_and_bias_occurs_and_a_bias_leans() -> void:
	var drawn := {}
	for bias: String in LocalEncounters.MIXES:
		drawn[bias] = {"grunts": 0, "heavies": 0, "rare": 0}
	for floor: int in UNIQUE_FLOORS:
		for seed_value: int in range(1, SWEEP_SEED_COUNT + 1):
			var bias := LocalEncounters.floor_bias(seed_value, floor)
			var groups := _groups(LocalFloorGenerator.build(WORLD, floor, seed_value)["spawns"])
			# The chip group is never drawn from all three mixes.
			groups.erase("encounter:%d:0" % floor)
			for encounter: String in groups:
				drawn[bias][_mix(groups[encounter])] += 1
	for bias: String in drawn:
		var own := _share(drawn[bias], bias)
		for other: String in drawn:
			(
				assert_int(drawn[bias][other])
				. override_failure_message("%s under a %s bias: %s" % [other, bias, drawn])
				. is_greater(0)
			)
			if other != bias:
				(
					assert_float(own)
					. override_failure_message("%s leans no further: %s" % [bias, drawn])
					. is_greater(1.3 * _share(drawn[other], bias))
				)


func test_some_rares_are_unique_and_only_they_are_named() -> void:
	var ranks := {"grunt": 0, "heavy": 0, "rare": 0, "unique": 0}
	for floor: int in UNIQUE_FLOORS:
		for seed_value: int in range(1, SWEEP_SEED_COUNT + 1):
			var doc := LocalFloorGenerator.build(WORLD, floor, seed_value)
			var names := []
			for event: Dictionary in doc["events"]:
				names.append(event["name"])
			for spawn: Dictionary in doc["spawns"]:
				ranks[spawn["rank"]] += 1
				assert_bool(spawn.has("name")).is_equal(spawn["rank"] == "unique")
				if spawn.has("name"):
					names.append(spawn["name"])
			var distinct := {}
			for persona_name: String in names:
				distinct[persona_name] = true
			(
				assert_int(distinct.size())
				. override_failure_message("floor %d seed %d: %s" % [floor, seed_value, names])
				. is_equal(names.size())
			)
	var share: float = float(ranks["unique"]) / (ranks["unique"] + ranks["rare"])
	assert_float(share).override_failure_message(str(ranks)).is_between(0.05, 0.15)


## Enough miniboss floors that a unique drawn from the whole pool would take the
## bravest's name on some of them.
func test_no_unique_takes_the_bravests_name() -> void:
	var beside_a_bravest := 0
	for floor: int in [5, 15]:
		for seed_value: int in range(1, 601):
			var doc := LocalFloorGenerator.build(WORLD, floor, seed_value)
			var bravest: Array = doc["events"].map(
				func(event: Dictionary) -> String: return event["name"]
			)
			for spawn: Dictionary in doc["spawns"]:
				if spawn.has("name") and not bravest.is_empty():
					beside_a_bravest += 1
					(
						assert_array(bravest)
						. override_failure_message("floor %d seed %d" % [floor, seed_value])
						. not_contains([spawn["name"]])
					)
	assert_int(beside_a_bravest).is_greater(30)


## With one name left free every unique would take it, so the first does and the
## next repeats one, the oracle's own fallback.
func test_a_taken_name_is_avoided_until_none_is_free() -> void:
	var pool: Array = PersonaCatalog.names()
	var free: String = pool.pop_back()
	var rooms: Array[String] = ["room:1", "room:2", "room:3", "room:4"]
	var alone := 0
	var crowded := 0
	for seed_value: int in range(1, SWEEP_SEED_COUNT + 1):
		var names := []
		for spawn: Dictionary in LocalEncounters.generate(seed_value, 5, rooms, false, pool):
			if spawn["rank"] == "unique":
				names.append(spawn["name"])
		if names.size() == 1:
			alone += 1
			assert_str(names[0]).is_equal(free)
		elif names.size() > 1:
			crowded += 1
			assert_int(names.count(free)).is_greater_equal(1)
			for persona_name: String in names:
				assert_array(PersonaCatalog.names()).contains([persona_name])
	assert_int(alone).is_greater(0)
	assert_int(crowded).is_greater(0)


## The rooms fill in a keyed shuffle, so the chip encounter is not tied to one.
func test_the_chip_encounter_moves_between_rooms() -> void:
	var stood_in := {}
	for seed_value: int in range(1, 41):
		for spawn: Dictionary in LocalFloorGenerator.build(WORLD, 3, seed_value)["spawns"]:
			if spawn["encounter"] == "encounter:3:0":
				stood_in[spawn["room"]] = true
	assert_int(stood_in.size()).is_greater(3)


# --- The tables -------------------------------------------------------------


func test_a_build_buys_each_spend_onto_a_neutral_block() -> void:
	var plain := LocalEncounters.resolve_build(0, "heavy", {}, [])
	assert_dict(plain["attributes"]).is_equal(_block(NEUTRAL, NEUTRAL))
	assert_float(plain["speed"]).is_equal(1.0)
	assert_int(plain["strike_power"]).is_equal(9)

	var might := LocalEncounters.resolve_build(0, "heavy", {}, ["might", "might"])
	assert_dict(might["attributes"]).is_equal(_block(66, NEUTRAL))
	assert_int(might["strike_power"]).is_equal(15)

	var guard := LocalEncounters.resolve_build(0, "heavy", {}, ["guard", "guard"])
	assert_dict(guard["attributes"]).is_equal(_block(NEUTRAL, 66))

	var speed := LocalEncounters.resolve_build(0, "rare", {}, ["speed", "speed"])
	assert_float(speed["speed"]).is_equal(2.0)
	assert_dict(speed["attributes"]).is_equal(_block(NEUTRAL, NEUTRAL))

	# The game reads the big blow off `spends`, so it moves no number here.
	assert_dict(LocalEncounters.resolve_build(0, "heavy", {}, ["big_blow"])).is_equal(plain)


func test_a_build_stops_at_the_scale_and_leaves_the_block_it_was_given() -> void:
	var strong := _block(95, 95)
	var build := LocalEncounters.resolve_build(3, "heavy", strong, ["might", "guard"])
	assert_dict(build["attributes"]).is_equal(_block(100, 100))
	assert_dict(strong).is_equal(_block(95, 95))


func test_only_a_grunts_con_is_held_near_the_floors_base() -> void:
	var spends := ["guard", "guard"]
	for case: Array in [["heavy", 66], ["rare", 66], ["unique", 66], ["grunt", 58]]:
		var build := LocalEncounters.resolve_build(3, case[0], {}, spends)
		assert_int(build["attributes"]["con"]).override_failure_message(str(case)).is_equal(case[1])


func test_points_and_pressure_count_each_body() -> void:
	var body := {"rank": "heavy", "count": 3, "attributes": _block(NEUTRAL, NEUTRAL)}
	assert_int(LocalEncounters.point_total([body, body])).is_equal(12)
	assert_float(LocalEncounters.pressure([body, body])).is_equal(6.0)


## Today's deepest cap is a rare and four grunts exactly, so no generated floor shows
## the mix has a ceiling of its own.
func test_a_rare_has_one_to_four_grunts_whatever_the_cap() -> void:
	assert_array(LocalEncounters._sizes(LocalEncounters.RARE, 1, 12)).is_equal([4, 5, 6, 7])


func test_the_telegraph_tier_climbs_from_floor_five_and_stops_at_five() -> void:
	var tiers := [0, 4, 5, 6, 14, 15, 60].map(LocalFloorGenerator.hostile_telegraph_tier)
	assert_array(tiers).is_equal([0, 0, 1, 2, 4, 5, 5])


## No reserved encounter is this weak: a lone grunt shows the raise ends at the top
## of the scale rather than leaving it.
func test_a_chip_raise_stops_at_the_top_of_the_scale() -> void:
	var grunt := {"rank": "grunt", "count": 1, "attributes": _block(NEUTRAL, NEUTRAL)}
	LocalEncounters._reach_chip([grunt])
	assert_int(grunt["attributes"]["str"]).is_equal(ContractFloorChecks.ATTRIBUTE_MAX)


# --- Determinism, and the floors with no pool -------------------------------


## Every draw is keyed: the global stream neither moves a floor nor is moved by one.
func test_a_floor_is_a_function_of_its_seed_alone() -> void:
	for floor: int in [3, 5, 9]:
		seed(1)
		var first := JSON.stringify(LocalFloorGenerator.build(WORLD, floor, 4242, true))
		var after := randi()
		seed(2)
		var again := JSON.stringify(LocalFloorGenerator.build(WORLD, floor, 4242, true))
		assert_str(again).is_equal(first)
		seed(1)
		assert_int(randi()).is_equal(after)
		var other := JSON.stringify(LocalFloorGenerator.build(WORLD, floor, 4243, true))
		assert_str(other).is_not_equal(first)
	randomize()


## A strike retune moves `hp_max` and nothing else: the draws, ranks, spends and
## points of every body stay where they were.
func test_all_but_the_hp_of_every_body_is_as_recorded() -> void:
	for floor: int in PLACEMENT_DIGESTS:
		var placed := []
		for seed_value: int in PLACEMENT_SEEDS:
			for stat_blocks: bool in [false, true]:
				var doc := LocalFloorGenerator.build(WORLD, floor, seed_value, stat_blocks)
				for spawn: Dictionary in doc["spawns"]:
					spawn.erase("hp_max")
				placed.append([doc[ContractFloorChecks.POINT_TOTAL_FIELD], doc["spawns"]])
		var digest := _canonical(placed).sha256_text()
		(
			assert_str(digest)
			. override_failure_message("floor %d digested to %s" % [floor, digest])
			. is_equal(PLACEMENT_DIGESTS[floor])
		)


func test_a_boss_floor_has_no_hostile_and_states_no_points() -> void:
	for floor: int in [10, 20]:
		for stat_blocks: bool in [false, true]:
			var doc := LocalFloorGenerator.build(WORLD, floor, 4242, stat_blocks)
			assert_array(doc["spawns"]).is_empty()
			assert_bool(doc.has(ContractFloorChecks.POINT_TOTAL_FIELD)).is_false()


## A pool too big for its rooms fills each to the cap, and what is left is dropped
## and logged once, never squeezed in.
func test_a_pool_past_the_rooms_is_dropped_and_logged() -> void:
	_capture = TestSupport.start_log_capture()
	var doc := LocalFloorGenerator.build(WORLD, DEEP_FLOOR, 4242)
	LocalFloorGenerator.build(WORLD, 9, 4242)
	assert_array(Array(_capture.matching("floor_points_unplaced"))).is_equal(
		["floor_points_unplaced: floor=101 pool=222 placed=168 unplaced=54"]
	)
	assert_int(doc[ContractFloorChecks.POINT_TOTAL_FIELD]).is_equal(168)
	var groups := _groups(doc["spawns"])
	assert_int(groups.size()).is_equal(24)
	for encounter: String in groups:
		assert_int(_points(groups[encounter])).is_equal(7)


# --- The bundled floors -----------------------------------------------------


func test_each_bundled_floor_validates_and_states_its_points() -> void:
	for floor: int in BUNDLED_POINTS:
		var doc := _bundled(floor)
		var errors := ContractLoader.validate("floor", doc)
		assert_array(errors).override_failure_message("floor %d: %s" % [floor, errors]).is_empty()
		assert_int(int(doc[ContractFloorChecks.POINT_TOTAL_FIELD])).is_equal(BUNDLED_POINTS[floor])
		var offences: Array[String] = []
		for spawn: Dictionary in FloorFixtures.hostile_spawns(doc):
			_judge_body(spawn, floor, "bundled floor %d" % floor, offences)
		assert_array(offences).is_empty()


func test_each_bundled_floor_holds_an_encounter_that_can_chip() -> void:
	for floor: int in BUNDLED_POINTS:
		var chips := []
		var groups := _groups(FloorFixtures.hostile_spawns(_bundled(floor)))
		for encounter: String in groups:
			var group: Array = groups[encounter]
			assert_int(_points(group)).is_less_equal(maxi(LocalEncounters.cap(floor), 4))
			if _points(group) >= 4 and _mix(group) != "grunts":
				if _pressure(group) >= Clash.CHIP_PRESSURE:
					chips.append(encounter)
		assert_array(chips).override_failure_message("bundled floor %d" % floor).is_not_empty()


func test_floor_zeros_encounter_is_a_heavy_with_two_grunts() -> void:
	var ranks := FloorFixtures.hostile_spawns(_bundled(0)).map(
		func(spawn: Dictionary) -> String: return spawn["rank"]
	)
	assert_array(ranks).is_equal(["grunt", "grunt", "heavy"])


## The authored numbers are what the generator would have resolved.
func test_every_bundled_body_carries_what_its_spends_resolve_to() -> void:
	for floor: int in BUNDLED_POINTS:
		for spawn: Dictionary in FloorFixtures.hostile_spawns(_bundled(floor)):
			var build := LocalEncounters.resolve_build(floor, spawn["rank"], {}, spawn["spends"])
			var carried := {}
			for key: String in build:
				carried[key] = spawn[key]
			assert_str(_canonical(carried)).is_equal(_canonical(build))


# --- Real bodies ------------------------------------------------------------


func test_a_generated_floors_bodies_carry_their_builds() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var doc := LocalFloorGenerator.build(WORLD, 5, 4242)
	arena.build_floor(doc)

	var spawns: Array = doc["spawns"]
	assert_array(spawns).is_not_empty()
	for entry: int in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var id := arena.floor_spawner.spawn_actor_id(spawn, spawn["room"], entry, 0, true)
		var found := FloorFixtures.enemies_in_room(arena, spawn["room"]).filter(
			func(body: EnemySquare) -> bool: return body.actor_id == id
		)
		assert_int(found.size()).override_failure_message(id).is_equal(1)
		if found.is_empty():
			continue
		var enemy: EnemySquare = found[0]
		assert_str(enemy.rank).is_equal(spawn["rank"])
		assert_str(enemy.encounter).is_equal(spawn["encounter"])
		assert_array(Array(enemy.spends)).is_equal(spawn["spends"])
		assert_float(enemy.speed).is_equal(spawn["speed"])
		assert_float(enemy.hp_max).is_equal(float(spawn["hp_max"]))
		for key: String in ActorAttributes.ATTRIBUTE_KEYS:
			assert_float(ActorAttributes.value(enemy.attributes, key)).is_equal(
				float(spawn["attributes"][key])
			)


# --- Helpers ----------------------------------------------------------------


func _tables() -> Dictionary:
	return ContractFixtures.load_doc(
		self, "%s/%s" % [TABLES_DIR % ContractLoader.contract_dir(), TABLES_FILE]
	)


func _bundled(floor: int) -> Dictionary:
	return FloorFixtures.read_doc(FloorLoader.LOCAL_FLOOR_PATH % floor)


static func _offend(offends: bool, line: String, offences: Array[String]) -> void:
	if offends:
		offences.append(line)


## Chambers no miniboss event claimed, in layout order.
static func _eligible_rooms(doc: Dictionary) -> Array:
	var closed := {}
	for event: Dictionary in doc["events"]:
		if event["kind"] == ContractVocabulary.MINIBOSS_EVENT_KIND:
			closed[event["room"]] = true
	var rooms := []
	for room: Dictionary in doc["rooms"]:
		if room["kind"] == "chamber" and not closed.has(room["id"]):
			rooms.append(room["id"])
	return rooms


static func _groups(spawns: Array) -> Dictionary:
	var groups := {}
	for spawn: Dictionary in spawns:
		(groups.get_or_add(spawn["encounter"], []) as Array).append(spawn)
	return groups


static func _points(group: Array) -> int:
	var total := 0
	for spawn: Dictionary in group:
		total += int(ContractFloorChecks.RANK_POINTS[spawn["rank"]])
	return total


static func _mix(group: Array) -> String:
	var mix := "grunts"
	for spawn: Dictionary in group:
		if spawn["rank"] in ["rare", "unique"]:
			return "rare"
		if spawn["rank"] == "heavy":
			mix = "heavies"
	return mix


static func _share(counts: Dictionary, mix: String) -> float:
	return float(counts[mix]) / (counts["grunts"] + counts["heavies"] + counts["rare"])


## The pressure on a neutral `con`, off the points and the gap curve rather than
## the module's own sum.
static func _pressure(group: Array) -> float:
	var total := 0.0
	for spawn: Dictionary in group:
		var points: int = ContractFloorChecks.RANK_POINTS[spawn["rank"]]
		total += points * GapCurve.gap(spawn["attributes"]["str"], NEUTRAL)
	return total


## What a plain strike deals. Never `expected_strike`, which already holds the
## factor and a gap.
static func _plain_strike(strength: int, con: int) -> float:
	return LocalEncounters.PLAIN_STRIKE_POWER * Attack.gap_multiplier(strength, con)


static func _block(strength: int, con: int) -> Dictionary:
	return {
		"dex": NEUTRAL, "str": strength, "wis": NEUTRAL, "cha": NEUTRAL, "con": con, "lck": NEUTRAL
	}


static func _sorted_keys(dict: Dictionary) -> Array:
	var keys := dict.keys()
	keys.sort()
	return keys


## One spelling for a value from JSON, whose numbers are all floats, and the same
## value from a constant.
static func _canonical(value: Variant) -> String:
	return JSON.stringify(JSON.parse_string(JSON.stringify(value)), "", true)
