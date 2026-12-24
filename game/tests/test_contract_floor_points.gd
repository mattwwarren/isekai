extends GdUnitTestSuite

# A hostile spawn's rank, encounter, spends, speed and name, and a floor's
# point_total, on the game side (RFC 0021 S1). The fixture sweep in
# `test_contract_floor.gd` picks the fixtures up by glob; this suite pins why
# each invalid one is refused, the sum and the finiteness no schema can state,
# and that the game's points and caps are the schema's. What a body does with the
# fields is `test_rank_spawns.gd`'s. The oracle's twin is `test_floor_point_pool.py`.

const FULL := "20_point_pool_full.json"
const VALID_FIXTURES := [
	"20_point_pool_full.json",
	"21_point_pool_partial.json",
	"22_point_total_zero.json",
]
## The indexes of the full floor's two heavies, its unique and its unranked husk.
const HEAVIES := 0
const UNIQUE := 1
const UNRANKED := 2
const SPAWN := "floor.spawns[0]"
const PAIRED := "floor.spawns[0]: rank and encounter appear together or not at all"
const UNIQUE_NAME := "floor.spawns[0]: name rides only a unique spawn"
const SPEED := "floor.spawns[0].speed: expected a finite number above 0"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_valid_fixture_is_accepted_survives_json_and_is_not_modified() -> void:
	for file_name: String in VALID_FIXTURES:
		var doc := _valid(file_name)
		var before := doc.duplicate(true)
		_assert_errors(doc, [], file_name)
		assert_dict(doc).is_equal(before)
		var again: Variant = JSON.parse_string(JSON.stringify(doc))
		assert_bool(again == doc).override_failure_message(file_name).is_true()
		_assert_errors(again, [], "%s again" % file_name)


func test_a_null_field_is_refused() -> void:
	_assert_refusals(
		{
			"56_spawn_encounter_null.json": ["%s.encounter: expected a non-empty string" % SPAWN],
			"57_spawn_rank_null.json": ["%s.rank: <null> is not a legal value" % SPAWN],
			"58_spawn_spends_null.json": ["%s.spends: expected an array" % SPAWN],
			"59_spawn_speed_null.json": [SPEED],
			"60_spawn_name_null.json":
			["%s.name: expected a non-empty string" % SPAWN, "%s.name: expected a string" % SPAWN],
			"61_floor_point_total_null.json": ["floor.point_total: expected an integer"],
		}
	)


func test_a_value_outside_its_set_or_range_is_refused() -> void:
	_assert_refusals(
		{
			"62_spawn_rank_unknown.json": ["%s.rank: elite is not a legal value" % SPAWN],
			"63_spawn_spend_unknown.json": ["%s.spends[1]: luck is not a legal value" % SPAWN],
			"64_spawn_speed_zero.json": [SPEED],
			"65_spawn_speed_negative.json": [SPEED],
			"73_spawn_name_empty.json": ["%s.name: expected a non-empty string" % SPAWN],
			"74_spawn_name_too_long.json": ["%s.name: longer than 40 characters" % SPAWN],
			"78_spawn_encounter_empty.json": ["%s.encounter: expected a non-empty string" % SPAWN],
			"83_floor_point_total_negative.json":
			[
				"floor.point_total: below 0.0",
				"floor.point_total: point_total_mismatch (states -1, spawns sum to 0)",
			],
			"84_floor_point_total_fractional.json": ["floor.point_total: expected an integer"],
		}
	)


func test_spends_past_the_rank_or_a_cap_are_refused() -> void:
	_assert_refusals(
		{
			"66_grunt_spends_over_budget.json": ["%s.spends: 2 on a grunt, worth 1" % SPAWN],
			"67_heavy_spends_over_budget.json": ["%s.spends: 3 on a heavy, worth 2" % SPAWN],
			"68_rare_spends_over_budget.json": ["%s.spends: 4 on a rare, worth 3" % SPAWN],
			"85_unique_spends_over_budget.json": ["%s.spends: 4 on a unique, worth 3" % SPAWN],
			"69_spends_three_speed.json": ["%s.spends: speed bought 3 times, at most 2" % SPAWN],
			"70_spends_two_big_blow.json":
			["%s.spends: big_blow bought 2 times, at most 1" % SPAWN],
		}
	)


func test_a_field_without_the_one_it_needs_is_refused() -> void:
	_assert_refusals(
		{
			"71_spawn_name_on_rare.json": [UNIQUE_NAME],
			"72_spawn_name_without_rank.json": [UNIQUE_NAME],
			"75_spawn_rank_without_encounter.json": [PAIRED],
			"76_spawn_encounter_without_rank.json": [PAIRED],
			"77_spawn_spends_without_rank.json": ["%s: spends needs a rank" % SPAWN],
		}
	)


func test_a_spawn_that_is_not_hostile_is_refused_every_field() -> void:
	_assert_refusals(
		{
			"79_neutral_spawn_rank_and_encounter.json": _hostile_only(["encounter", "rank"]),
			"80_neutral_spawn_spends.json": _hostile_only(["encounter", "rank", "spends"]),
			"81_neutral_spawn_speed.json": _hostile_only(["speed"]),
			"82_neutral_spawn_name.json": _hostile_only(["encounter", "rank", "name"]),
		}
	)


func test_a_total_that_is_not_the_sum_is_refused() -> void:
	for total: int in [0, 6, 8]:
		_assert_errors(
			_floor_with_total(total),
			["floor.point_total: point_total_mismatch (states %d, spawns sum to 7)" % total],
			"total %d" % total
		)
	_assert_errors(
		_with_spawn_key(HEAVIES, "count", 3),
		["floor.point_total: point_total_mismatch (states 7, spawns sum to 9)"],
		"a stale total"
	)


func test_an_unranked_spawn_adds_nothing_to_the_total() -> void:
	_assert_errors(_with_spawn_key(UNRANKED, "count", 5), [], "five unranked")


func test_ranked_spawns_need_no_total() -> void:
	var doc := _with_spawn_key(HEAVIES, "count", 3)
	doc.erase("point_total")
	_assert_errors(doc, [], "no total")


## An unreadable rank is reported once, by the spawn's own check; the total is
## not also called wrong for a sum that could not be taken.
func test_a_malformed_spawn_value_is_refused_without_a_second_error() -> void:
	for case: Array in [
		["rank", ["heavy"], ['%s.rank: ["heavy"] is not a legal value' % SPAWN]],
		["rank", 2.0, ["%s.rank: 2.0 is not a legal value" % SPAWN]],
		["spends", "might", ["%s.spends: expected an array" % SPAWN]],
		["spends", [1.0], ["%s.spends[0]: 1.0 is not a legal value" % SPAWN]],
		["spends", [null, "might"], ["%s.spends[0]: <null> is not a legal value" % SPAWN]],
		["speed", "1.0", [SPEED]],
		["speed", true, [SPEED]],
		["speed", INF, [SPEED]],
		["speed", NAN, [SPEED]],
		["count", 1.5, ["%s.count: expected an integer" % SPAWN]],
		["count", null, ["%s.count: expected an integer" % SPAWN]],
	]:
		_assert_errors(_with_spawn_key(HEAVIES, case[0], case[1]), case[2], str(case))


func test_an_actor_kind_that_is_not_a_string_is_refused_without_a_script_error() -> void:
	var expected := ["%s.actor_kind: 3.0 is not a legal value" % SPAWN]
	expected.append_array(_hostile_only(["encounter", "rank", "spends", "speed"]))
	_assert_errors(_with_spawn_key(HEAVIES, "actor_kind", 3.0), expected, "actor_kind 3.0")


func test_a_name_beside_a_rank_that_is_not_a_string_raises_no_script_error() -> void:
	_assert_errors(
		_with_spawn_key(UNIQUE, "rank", ["unique"]),
		[
			'floor.spawns[1].rank: ["unique"] is not a legal value',
			"floor.spawns[1]: name rides only a unique spawn",
		],
		"rank as a list"
	)


func test_a_malformed_total_is_refused() -> void:
	for total: Variant in ["7", true]:
		_assert_errors(
			_floor_with_total(total), ["floor.point_total: expected an integer"], str(total)
		)


func test_a_total_beside_spawns_that_are_not_readable_raises_no_script_error() -> void:
	var stray := _valid(FULL)
	stray["spawns"].append("not a spawn")
	_assert_errors(stray, ["floor.spawns[4]: expected an object"], "a stray entry")
	_assert_errors(
		ContractFixtures.floor_with(self, "spawns", 3.0, FULL),
		["floor.spawns: expected an array"],
		"spawns as a number"
	)
	var missing := _valid(FULL)
	missing.erase("spawns")
	_assert_errors(missing, ["floor: missing required key spawns"], "no spawns")


## The points and caps live in three places; this ties the game's copy to the
## schema's.
func test_the_game_constants_are_the_schema_rules() -> void:
	var schema: Dictionary = ContractLoader.read_json(
		"%s/schema/floor.json" % ContractLoader.contract_dir()
	)
	var spawn: Dictionary = schema["$defs"]["spawn"]
	var points := ContractFloorChecks.RANK_POINTS
	var spends: Dictionary = spawn["properties"]["spends"]
	var budgets := {}
	var caps := {}
	for rule: Dictionary in spawn["allOf"]:
		if rule.has("properties"):
			var capped: Dictionary = rule["properties"]["spends"]
			caps[capped["contains"]["const"]] = int(capped["maxContains"])
		elif rule["if"].get("properties", {}).has("rank"):
			budgets[rule["if"]["properties"]["rank"]["const"]] = int(
				rule["then"]["properties"]["spends"]["maxItems"]
			)
	assert_array(spawn["properties"]["rank"]["enum"]).is_equal(points.keys())
	assert_array(spends["items"]["enum"]).is_equal(ContractFloorChecks.SPENDS)
	assert_dict(budgets).is_equal({"grunt": points["grunt"], "heavy": points["heavy"]})
	assert_int(int(spends["maxItems"])).is_equal(points["rare"])
	assert_int(int(spends["maxItems"])).is_equal(points["unique"])
	assert_dict(caps).is_equal(ContractFloorChecks.SPEND_CAPS)


func _valid(file_name: String) -> Dictionary:
	return ContractFixtures.load_doc(
		self, ContractFixtures.fixture_path("floor", "valid", file_name)
	)


func _floor_with_total(total: Variant) -> Dictionary:
	return ContractFixtures.floor_with(self, "point_total", total, FULL)


func _with_spawn_key(index: int, key: String, value: Variant) -> Dictionary:
	var doc := _valid(FULL)
	doc["spawns"][index][key] = value
	return doc


func _hostile_only(keys: Array) -> Array:
	return keys.map(
		func(key: String) -> String: return "%s: %s rides only a hostile spawn" % [SPAWN, key]
	)


func _assert_refusals(cases: Dictionary) -> void:
	for file_name: String in cases:
		ContractFixtures.assert_refused(self, "floor", file_name, cases[file_name])


## `expected` is every error the floor draws, in order, so a second one for the
## same fault fails here.
func _assert_errors(doc: Dictionary, expected: Array, label: String) -> void:
	var errors := ContractLoader.validate("floor", doc)
	assert_array(errors).override_failure_message("%s: got %s" % [label, errors]).is_equal(expected)
