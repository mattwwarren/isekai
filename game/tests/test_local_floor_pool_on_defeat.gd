extends GdUnitTestSuite

## The game half of the defeat-share parity (RFC 0015 A3). `LocalFloorGenerator`
## re-types the oracle's two starting pairs, held to the shared vector file
## `contract/fixtures/pool_on_defeat/01_vectors.json`; the oracle asserts the same
## file in `test_pool_on_defeat_parity.py`. A retune that forgets either side, or
## the file, fails on one of the three.

const RETUNE := (
	"RETUNE: edit contract/fixtures/pool_on_defeat/01_vectors.json, "
	+ "oracle/isekai_oracle/floors/curves.py and "
	+ "game/floors/local_floor_generator.gd in the same change"
)
const PARITY_TOLERANCE := 0.0001


func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.POOL_ON_DEFEAT_VECTORS_DIR,
		ContractFixtures.POOL_ON_DEFEAT_VECTORS_FILE,
		RETUNE
	)


func test_the_generator_matches_each_vector_row() -> void:
	var vectors: Dictionary = ContractFixtures.pool_on_defeat_vectors(self)
	assert_array(vectors["vectors"]).is_not_empty()
	for row: Dictionary in vectors["vectors"]:
		var floor := int(row["floor"])
		var pair: Dictionary = LocalFloorGenerator.pool_on_defeat(floor)
		(
			assert_float(float(pair["body"]))
			. override_failure_message("floor %d body; %s" % [floor, RETUNE])
			. is_equal_approx(float(row["body"]), PARITY_TOLERANCE)
		)
		(
			assert_float(float(pair["mana"]))
			. override_failure_message("floor %d mana; %s" % [floor, RETUNE])
			. is_equal_approx(float(row["mana"]), PARITY_TOLERANCE)
		)


func test_a_built_floor_carries_its_row() -> void:
	var vectors: Dictionary = ContractFixtures.pool_on_defeat_vectors(self)
	var doc := LocalFloorGenerator.build("world-1", 10, 4242)
	var built: Dictionary = doc[ContractFloorChecks.POOL_ON_DEFEAT_FIELD]
	var row := _row_for(vectors, 10)
	assert_float(float(built["body"])).is_equal_approx(float(row["body"]), PARITY_TOLERANCE)
	assert_float(float(built["mana"])).is_equal_approx(float(row["mana"]), PARITY_TOLERANCE)
	assert_float(float(built["body"])).is_less(float(_row_for(vectors, 9)["body"]))


func test_the_generator_pairs_equal_the_file_per_key() -> void:
	var vectors: Dictionary = ContractFixtures.pool_on_defeat_vectors(self)
	_assert_pair_equals(
		LocalFloorGenerator.POOL_ON_DEFEAT_NON_BOSS, vectors["non_boss"], "non_boss"
	)
	_assert_pair_equals(LocalFloorGenerator.POOL_ON_DEFEAT_BOSS, vectors["boss"], "boss")
	assert_int(int(vectors["boss_floor_interval"])).is_equal(
		LocalFloorGenerator.BOSS_FLOOR_INTERVAL
	)


func test_the_returned_dictionary_is_a_copy_not_the_constant() -> void:
	var first: Dictionary = LocalFloorGenerator.pool_on_defeat(10)
	first["body"] = 99.0
	assert_float(float(LocalFloorGenerator.POOL_ON_DEFEAT_BOSS["body"])).is_not_equal(99.0)


func _row_for(vectors: Dictionary, floor: int) -> Dictionary:
	for row: Dictionary in vectors["vectors"]:
		if int(row["floor"]) == floor:
			return row
	assert_bool(false).override_failure_message("no vector row for floor %d" % floor).is_true()
	return {}


func _assert_pair_equals(pair: Dictionary, expected: Dictionary, name: String) -> void:
	for key: String in ContractFloorChecks.POOL_ON_DEFEAT_KEYS:
		(
			assert_float(float(pair[key]))
			. override_failure_message("%s.%s; %s" % [name, key, RETUNE])
			. is_equal_approx(float(expected[key]), PARITY_TOLERANCE)
		)
