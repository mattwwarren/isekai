extends GdUnitTestSuite

## The game's twin of the skill XP curve (RFC 0017 S2, proposal D-SKILLXP, not yet
## in ARCHITECTURE.md), held to the golden vectors in
## `contract/fixtures/skill_xp/01_vectors.json`. The oracle asserts the same file
## in `test_skill_xp.py`, so a retune on either side that forgets the other fails
## here or there (D-SPLIT). Read from the dev tree, as `test_armed_cap.gd` reads
## its vectors: `scripts/sync-game-contract.sh` does not bundle the directory.
## Every number is a starting value, tuning.

const RETUNE := (
	"retune: update contract/fixtures/skill_xp/, game/run/skill_xp.gd "
	+ "and domain/skill_xp.py in the same change"
)
const MAX_INPUT := 0x7FFFFFFF
const SEED_ONE := 1
const SEED_2025 := 2025


## A missing or stray file fails here rather than shrinking the suite.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self, ContractFixtures.SKILL_XP_VECTORS_DIR, ContractFixtures.SKILL_XP_VECTORS_FILE, RETUNE
	)


## A retune of a constant that left the vectors stale fails on the constant
## itself, before any row is compared.
func test_declared_constants_match_the_twin() -> void:
	var vectors := ContractFixtures.skill_xp_vectors(self)
	var declared := {
		"flat_floors": SkillXp.FLAT_FLOORS,
		"base_required": SkillXp.BASE_REQUIRED,
		"inflate_percent": SkillXp.INFLATE_PERCENT,
		"jitter_floors_per_step": SkillXp.JITTER_FLOORS_PER_STEP,
		"max_input": SkillXp.MAX_INPUT,
	}
	for key: String in declared:
		(
			assert_int(int(vectors.get(key, -1)))
			. override_failure_message("SkillXp %s drifted from the vectors; %s" % [key, RETUNE])
			. is_equal(declared[key])
		)


## JSON numbers parse as float in Godot, so each field is cast with int().
func test_every_hash_row_is_held_exactly() -> void:
	var rows: Array = ContractFixtures.skill_xp_vectors(self).get("hash_vectors", [])
	assert_int(rows.size()).is_greater_equal(14)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var hash_seed := int(row["seed"])
		var ordinal := int(row["ordinal"])
		var expected := int(row["hash"])
		(
			assert_int(SkillXp.jitter_hash(hash_seed, ordinal))
			. override_failure_message(
				(
					"hash %d jitter_hash(%d, %d) is not %d; %s"
					% [index, hash_seed, ordinal, expected, RETUNE]
				)
			)
			. is_equal(expected)
		)


## Each stage of a row is pinned on its own, so a drift names the stage.
func test_every_vector_row_is_held_exactly() -> void:
	var rows: Array = ContractFixtures.skill_xp_vectors(self).get("vectors", [])
	assert_int(rows.size()).is_greater_equal(40)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var row_seed := int(row["seed"])
		var ordinal := int(row["ordinal"])
		var floor_number := int(row["deepest_floor"])
		var where := (
			"vector %d (seed %d, ordinal %d, floor %d)" % [index, row_seed, ordinal, floor_number]
		)
		(
			assert_int(SkillXp.base(floor_number))
			. override_failure_message("%s base is not %d; %s" % [where, int(row["base"]), RETUNE])
			. is_equal(int(row["base"]))
		)
		(
			assert_int(SkillXp.jitter(row_seed, ordinal, floor_number))
			. override_failure_message(
				"%s jitter is not %d; %s" % [where, int(row["jitter"]), RETUNE]
			)
			. is_equal(int(row["jitter"]))
		)
		(
			assert_int(SkillXp.required(ordinal, floor_number, row_seed))
			. override_failure_message(
				"%s required is not %d; %s" % [where, int(row["required"]), RETUNE]
			)
			. is_equal(int(row["required"]))
		)


func test_two_seeds_disagree_on_the_jitter_of_the_same_floor_and_ordinal() -> void:
	var rows: Array = ContractFixtures.skill_xp_vectors(self).get("vectors", [])
	var by_key := {}
	var differing := 0
	for row: Dictionary in rows:
		var key := "%d/%d" % [int(row["ordinal"]), int(row["deepest_floor"])]
		if by_key.has(key) and by_key[key] != int(row["jitter"]):
			differing += 1
		by_key[key] = int(row["jitter"])
	(
		assert_int(differing)
		. override_failure_message("two seeds never differ; %s" % RETUNE)
		. is_greater(0)
	)


func test_the_curve_is_flat_with_no_jitter_through_floor_ten() -> void:
	for floor_number: int in range(0, 11):
		(
			assert_int(SkillXp.base(floor_number))
			. override_failure_message("floor %d" % floor_number)
			. is_equal(5)
		)
		assert_int(SkillXp.jitter_width(floor_number)).is_equal(0)
		for ordinal: int in range(1, 6):
			assert_int(SkillXp.jitter(SEED_2025, ordinal, floor_number)).is_equal(0)
			assert_int(SkillXp.required(ordinal, floor_number, SEED_2025)).is_equal(5)


func test_base_never_falls_with_depth() -> void:
	var previous := SkillXp.base(0)
	for floor_number: int in range(1, 401):
		var current := SkillXp.base(floor_number)
		(
			assert_bool(current >= previous)
			. override_failure_message("floor %d" % floor_number)
			. is_true()
		)
		previous = current


func test_the_jitter_stays_inside_its_band_and_the_threshold_stays_positive() -> void:
	for floor_number: int in [0, 5, 10, 11, 12, 20, 21, 50, 100, 1000]:
		var width := SkillXp.jitter_width(floor_number)
		for row_seed: int in [0, SEED_ONE, SEED_2025, MAX_INPUT]:
			for ordinal: int in range(1, 41):
				var jitter := SkillXp.jitter(row_seed, ordinal, floor_number)
				var where := "seed %d ordinal %d floor %d" % [row_seed, ordinal, floor_number]
				assert_bool(absi(jitter) <= width).override_failure_message(where).is_true()
				(
					assert_bool(SkillXp.required(ordinal, floor_number, row_seed) >= 1)
					. override_failure_message(where)
					. is_true()
				)


func test_the_jitter_is_pure_and_two_seeds_hash_differently() -> void:
	for ordinal: int in range(1, 7):
		assert_int(SkillXp.jitter_hash(SEED_ONE, ordinal)).is_equal(
			SkillXp.jitter_hash(SEED_ONE, ordinal)
		)
		assert_int(SkillXp.jitter(SEED_ONE, ordinal, 100)).is_equal(
			SkillXp.jitter(SEED_ONE, ordinal, 100)
		)
	var differing := 0
	for ordinal: int in range(1, 7):
		if SkillXp.jitter_hash(SEED_ONE, ordinal) != SkillXp.jitter_hash(SEED_2025, ordinal):
			differing += 1
	assert_int(differing).is_greater_equal(5)


func test_at_floor_one_hundred_the_jitter_reaches_both_signs_and_many_values() -> void:
	var seen := {}
	var negative := false
	var positive := false
	for ordinal: int in range(1, 201):
		var jitter := SkillXp.jitter(SEED_ONE, ordinal, 100)
		seen[jitter] = true
		negative = negative or jitter < 0
		positive = positive or jitter > 0
	assert_bool(negative and positive).is_true()
	assert_int(seen.size()).is_greater_equal(20)


func test_the_hash_stays_in_31_bits_at_the_extremes() -> void:
	for hash_seed: int in [0, MAX_INPUT]:
		for ordinal: int in [1, MAX_INPUT]:
			var hashed := SkillXp.jitter_hash(hash_seed, ordinal)
			(
				assert_bool(hashed >= 0 and hashed <= MAX_INPUT)
				. override_failure_message(
					"seed %d ordinal %d -> %d" % [hash_seed, ordinal, hashed]
				)
				. is_true()
			)


## A placeholder tied to the unit assumption: one newly banked pattern is one
## skill XP and a typical run banks about one per floor, so a five XP offer opens
## near floor 5 (after the miniboss) and again near floor 10 (after the boss).
## It moves when A2 or the E1 report retunes `BASE_REQUIRED` or the banking rate,
## and is the first test to revisit then.
func test_a_typical_run_opens_an_offer_near_floor_five_and_near_floor_ten() -> void:
	var banked := 0
	for floor_number: int in range(0, 6):
		banked += 0 if floor_number == 0 else 1
	assert_int(banked).is_equal(SkillXp.required(1, 5, SEED_2025))
	assert_int(banked).is_equal(5)
	banked = 0
	for floor_number: int in range(6, 11):
		banked += 1
	assert_int(banked).is_equal(SkillXp.required(2, 10, SEED_2025))
	assert_int(banked).is_equal(5)


## An ordinal, floor or seed outside the curve's domain is a caller error: the
## game says so and answers the flat threshold, as `armed_cap.gd` answers its
## level-one cap.
func test_bad_input_says_so_and_answers_the_flat_threshold() -> void:
	var answer := [-1]
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(0, 5, SEED_ONE))
		. is_push_error(
			"skill_xp: required needs an ordinal of at least 1 and at most %d, got 0" % MAX_INPUT
		)
	)
	assert_int(answer[0]).is_equal(5)
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(1, -1, SEED_ONE))
		. is_push_error(
			(
				"skill_xp: required needs a deepest floor of at least 0 and at most %d, got -1"
				% MAX_INPUT
			)
		)
	)
	assert_int(answer[0]).is_equal(5)
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(1, 5, -1))
		. is_push_error("skill_xp: required needs a seed in 0..%d, got -1" % MAX_INPUT)
	)
	assert_int(answer[0]).is_equal(5)
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(1, 5, MAX_INPUT + 1))
		. is_push_error(
			"skill_xp: required needs a seed in 0..%d, got %d" % [MAX_INPUT, MAX_INPUT + 1]
		)
	)
	assert_int(answer[0]).is_equal(5)
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(MAX_INPUT + 1, 5, SEED_ONE))
		. is_push_error(
			(
				"skill_xp: required needs an ordinal of at least 1 and at most %d, got %d"
				% [MAX_INPUT, MAX_INPUT + 1]
			)
		)
	)
	assert_int(answer[0]).is_equal(5)
	await (
		assert_error(func() -> void: answer[0] = SkillXp.required(1, MAX_INPUT + 1, SEED_ONE))
		. is_push_error(
			(
				"skill_xp: required needs a deepest floor of at least 0 and at most %d, got %d"
				% [MAX_INPUT, MAX_INPUT + 1]
			)
		)
	)
	assert_int(answer[0]).is_equal(5)
