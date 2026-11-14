extends GdUnitTestSuite

## The game's twin of the held cap curve (RFC 0017 S2, proposal D-HELDCAP, not yet
## in ARCHITECTURE.md), held to the golden vectors in
## `contract/fixtures/held_cap/01_vectors.json`. The oracle asserts the same file
## in `test_held_cap.py`, so a retune on either side that forgets the other fails
## here or there (D-SPLIT). Read from the dev tree, as `test_armed_cap.gd` reads
## its vectors: `scripts/sync-game-contract.sh` does not bundle the directory.

const RETUNE := (
	"retune: update contract/fixtures/held_cap/, game/run/held_cap.gd "
	+ "and domain/held_cap.py in the same change"
)


## A missing or stray file fails here rather than shrinking the suite.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self, ContractFixtures.HELD_CAP_VECTORS_DIR, ContractFixtures.HELD_CAP_VECTORS_FILE, RETUNE
	)


func test_declared_constants_match_the_twin() -> void:
	var vectors := ContractFixtures.held_cap_vectors(self)
	var declared := {
		"base": HeldCap.HELD_CAP_BASE,
		"flat_floors": HeldCap.HELD_CAP_FLAT_FLOORS,
		"step_floors": HeldCap.HELD_CAP_STEP_FLOORS,
	}
	for key: String in declared:
		(
			assert_int(int(vectors.get(key, -1)))
			. override_failure_message("HeldCap %s drifted from the vectors; %s" % [key, RETUNE])
			. is_equal(declared[key])
		)


## JSON numbers parse as float in Godot, so each floor and cap is cast with int().
func test_every_vector_row_is_held_exactly() -> void:
	var rows: Array = ContractFixtures.held_cap_vectors(self).get("vectors", [])
	assert_int(rows.size()).is_greater_equal(20)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var floor_number := int(row["floor"])
		var expected := int(row["cap"])
		(
			assert_int(HeldCap.for_floor(floor_number))
			. override_failure_message(
				"vector %d for_floor(%d) is not %d; %s" % [index, floor_number, expected, RETUNE]
			)
			. is_equal(expected)
		)


func test_the_cap_is_three_through_floor_ten_and_four_at_floor_eleven() -> void:
	for floor_number: int in range(0, 11):
		(
			assert_int(HeldCap.for_floor(floor_number))
			. override_failure_message("floor %d" % floor_number)
			. is_equal(3)
		)
	assert_int(HeldCap.for_floor(11)).is_equal(4)


func test_the_cap_never_falls_and_rises_by_at_most_one_a_floor() -> void:
	var previous := HeldCap.for_floor(0)
	for floor_number: int in range(1, 401):
		var current := HeldCap.for_floor(floor_number)
		(
			assert_bool(current - previous == 0 or current - previous == 1)
			. override_failure_message("floor %d: %d -> %d" % [floor_number, previous, current])
			. is_true()
		)
		previous = current


## A floor below zero is a caller error: the game says so and answers the base
## cap, as `armed_cap.gd` answers its level-one cap.
func test_a_floor_below_zero_says_so_and_answers_the_base_cap() -> void:
	var answer := [-1]
	await (
		assert_error(func() -> void: answer[0] = HeldCap.for_floor(-1))
		. is_push_error("held_cap: for_floor needs a deepest floor of at least 0, got -1")
	)
	assert_int(answer[0]).is_equal(3)
