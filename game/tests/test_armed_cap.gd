extends GdUnitTestSuite

## The game's twin of the armed cap curve (RFC 0016 S1, proposal D-ARMCAP, not yet
## in ARCHITECTURE.md), held to the golden vectors in
## `contract/fixtures/armed_cap/01_vectors.json`. The oracle asserts the same file
## in `test_armed_cap.py`, so a retune on either side that forgets the other fails
## here or there (D-SPLIT). Read from the dev tree, as `test_gap_curve.gd` reads
## its vectors: `scripts/sync-game-contract.sh` does not bundle the directory.

const RETUNE := (
	"retune: update contract/fixtures/armed_cap/, game/run/armed_cap.gd "
	+ "and domain/armed_cap.py in the same change"
)


## A missing or stray file fails here rather than shrinking the suite.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.ARMED_CAP_VECTORS_DIR,
		ContractFixtures.ARMED_CAP_VECTORS_FILE,
		RETUNE
	)


## A retune of BASE or STEP that left the vectors stale fails on the constant
## itself, before any row is compared.
func test_declared_base_and_step_match_the_twin() -> void:
	var vectors := ContractFixtures.armed_cap_vectors(self)
	(
		assert_int(int(vectors.get("base", -1)))
		. override_failure_message("ArmedCap.BASE drifted from the vectors; %s" % RETUNE)
		. is_equal(ArmedCap.BASE)
	)
	(
		assert_int(int(vectors.get("step", -1)))
		. override_failure_message("ArmedCap.STEP drifted from the vectors; %s" % RETUNE)
		. is_equal(ArmedCap.STEP)
	)


## JSON numbers parse as float in Godot, so each level and cap is cast with int().
func test_every_vector_row_is_held_exactly() -> void:
	var rows: Array = ContractFixtures.armed_cap_vectors(self).get("vectors", [])
	assert_int(rows.size()).is_greater_equal(20)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var level := int(row["level"])
		var expected := int(row["cap"])
		(
			assert_int(ArmedCap.for_level(level))
			. override_failure_message(
				"vector %d for_level(%d) is not %d; %s" % [index, level, expected, RETUNE]
			)
			. is_equal(expected)
		)


func test_level_one_is_two_and_the_cap_rises_by_one_at_each_fifth_level() -> void:
	assert_int(ArmedCap.for_level(1)).is_equal(2)
	for level: int in range(1, 201):
		assert_int(ArmedCap.for_level(level)).override_failure_message("level %d" % level).is_equal(
			2 + floori((level - 1) / 5.0)
		)


## A level below one is a caller error: the game says so and answers the
## level-one cap, as `gap_curve.gd` answers its neutral value.
func test_a_level_below_one_says_so_and_answers_the_level_one_cap() -> void:
	var answer := [-1]
	await (
		assert_error(func() -> void: answer[0] = ArmedCap.for_level(0))
		. is_push_error("armed_cap: for_level needs a level of at least 1, got 0")
	)
	assert_int(answer[0]).is_equal(2)
	await (
		assert_error(func() -> void: answer[0] = ArmedCap.for_level(-5))
		. is_push_error("armed_cap: for_level needs a level of at least 1, got -5")
	)
	assert_int(answer[0]).is_equal(2)
