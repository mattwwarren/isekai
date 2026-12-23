extends GdUnitTestSuite

## The game's half of the clash table and its vectors (RFC 0020 S2; D-ODDS is that
## RFC's proposal, not yet in ARCHITECTURE.md). `common.json`'s `$defs/clash` is a
## `const` no document validates against, so it is pinned here and in the oracle's
## `test_clash_table.py`. `Clash` reads its pairs from the table (B5), which the
## vector rows prove by driving real bodies through it. Read from the dev tree:
## `scripts/sync-game-contract.sh` does not bundle the vectors directory.
## The seeded draws stay in `tests/fixtures/clash_vectors.json`, which the oracle
## cannot share: they are Godot's generator's.

const RETUNE := "retune: update contract/fixtures/clash_vectors/ and each reader's constant"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_table_is_the_schemas() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/common.json" % ContractLoader.contract_dir()
	)
	var table := ContractLoader.clash_table()
	assert_dict(table).is_equal(schema["$defs"]["clash"]["const"])
	assert_int(table.size()).is_equal(3)
	for reaction: String in table:
		assert_array(ContractFloorChecks.ATTRIBUTE_KEYS).contains([table[reaction]["target"]])
		assert_array(ContractFloorChecks.ATTRIBUTE_KEYS).contains([table[reaction]["striker"]])


## A loader that never entered the tree has not run `_ready`, so the accessor has
## to load the schema itself: another autoload may ask before this one is ready.
func test_a_loader_outside_the_tree_loads_the_table_on_first_read() -> void:
	var loader: Node = auto_free(ContractLoader.get_script().new())
	assert_dict(loader.clash_table()).is_equal(ContractLoader.clash_table())
	assert_dict(loader.clash_table()).is_not_empty()


## The bodies hold every attribute a row names, so `Clash` has to look up the right
## pair itself: `target_pairs` and `striker_pairs` miss on a swapped one.
func test_real_bodies_match_every_chance_row() -> void:
	var striker: PlayerActor = auto_free(TestSupport.make_player())
	add_child(striker)
	var target: EnemySquare = auto_free(TestSupport.make_enemy())
	add_child(target)
	var vectors := ContractFixtures.clash_vectors(self)
	var rows: Array = vectors["chance_cases"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var held: Dictionary = row["target"]
		ClashSupport.set_target(target, held["dex"], held["con"], held["str"])
		ClashSupport.set_striker(striker, row["striker"]["dex"], row["striker"]["str"])
		var odds := Clash.chances_with(row["base_rates"], target, striker)
		assert_array(odds.keys()).contains_exactly_in_any_order(row["expect"].keys())
		for outcome: String in row["expect"]:
			(
				assert_float(float(odds[outcome]))
				. override_failure_message("%s %s: %s; %s" % [row["id"], outcome, odds, RETUNE])
				. is_equal_approx(float(row["expect"][outcome]), float(vectors["tolerance"]))
			)


func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self, ContractFixtures.CLASH_VECTORS_DIR, ContractFixtures.CLASH_VECTORS_FILE, RETUNE
	)


func test_the_games_factor_ceiling_and_order_are_the_vectors() -> void:
	var vectors := ContractFixtures.clash_vectors(self)
	assert_float(Clash.GAP_FACTOR).override_failure_message(RETUNE).is_equal(
		float(vectors["factor"])
	)
	assert_float(Clash.CEILING).override_failure_message(RETUNE).is_equal(float(vectors["ceiling"]))
	assert_array(Array(Clash.REACTIONS)).override_failure_message(RETUNE).is_equal(vectors["order"])


func test_every_chance_row_within_the_declared_tolerance() -> void:
	var vectors := ContractFixtures.clash_vectors(self)
	var tolerance: float = vectors["tolerance"]
	var table := ContractLoader.clash_table()
	var rows: Array = vectors["chance_cases"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var remainder := 1.0
		for reaction: String in table:
			var chance := Clash.chance(
				float(row["base_rates"][reaction]),
				float(row["target"][table[reaction]["target"]]),
				float(row["striker"][table[reaction]["striker"]])
			)
			remainder -= chance
			(
				assert_float(chance)
				. override_failure_message(
					"%s %s is %s; %s" % [row["id"], reaction, chance, RETUNE]
				)
				. is_equal_approx(float(row["expect"][reaction]), tolerance)
			)
		(
			assert_float(remainder)
			. override_failure_message("%s none is %s; %s" % [row["id"], remainder, RETUNE])
			. is_equal_approx(float(row["expect"][Clash.NONE]), tolerance)
		)


func test_every_pick_row() -> void:
	var rows: Array = ContractFixtures.clash_vectors(self)["pick_cases"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		(
			assert_str(Clash.pick(row["odds"], float(row["sample"])))
			. override_failure_message(row["id"])
			. is_equal(row["expect"])
		)
