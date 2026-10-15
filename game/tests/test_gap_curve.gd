extends GdUnitTestSuite

## The game's twin of the gap curve (RFC 0012 D-GAP, B2), held to A1's golden
## vectors in `contract/fixtures/gap_curve/01_vectors.json`. The oracle asserts
## the same file in `test_gap.py` (`TestGoldenVectors`), so a retune on either
## side that forgets the other fails here or there rather than drifting
## (D-SPLIT). Read from the dev tree: `scripts/sync-game-contract.sh` does not
## bundle the directory, so the bundled `res://contract` has no such file.

const VECTORS_DIR := "%s/fixtures/gap_curve"
const VECTORS_FILE := "01_vectors.json"
const RETUNE := "retune: regenerate contract/fixtures/gap_curve/ with balance/gap.py"
const NEUTRAL_TWIN := "oracle/isekai_oracle/balance/stats.py:95 NEUTRAL_ATTRIBUTE_VALUE"


## A missing or stray file fails here rather than shrinking the suite, and a
## fallback to the bundled `res://contract`, which has no such directory, fails
## loudly.
func test_the_directory_holds_exactly_the_one_file() -> void:
	var dir_path := VECTORS_DIR % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	(
		assert_object(dir)
		. override_failure_message("no vectors directory at %s; %s" % [dir_path, RETUNE])
		. is_not_null()
	)
	if dir == null:
		return
	var names: Array = Array(dir.get_files())
	assert_array(names).is_equal([VECTORS_FILE])


## A retune of `GAP_SCALE` that left the vectors stale fails on the scale itself,
## before any value is compared.
func test_declared_scale_matches_the_twin() -> void:
	var vectors := _vectors()
	(
		assert_float(float(vectors.get("scale", -1.0)))
		. override_failure_message("GapCurve.GAP_SCALE drifted from the vectors; %s" % RETUNE)
		. is_equal(GapCurve.GAP_SCALE)
	)


func test_every_vector_within_the_declared_tolerance() -> void:
	var vectors := _vectors()
	var tolerance := float(vectors.get("tolerance", 0.0))
	assert_float(tolerance).is_greater(0.0)
	var rows: Array = vectors.get("vectors", [])
	assert_array(rows).is_not_empty()
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var actor := float(row["actor"])
		var opposition := float(row["opposition"])
		var expected := float(row["gap"])
		(
			assert_float(GapCurve.gap(actor, opposition))
			. override_failure_message(
				(
					"vector %d gap(%s, %s) is not %s within %s; %s"
					% [index, actor, opposition, expected, tolerance, RETUNE]
				)
			)
			. is_equal_approx(expected, tolerance)
		)


## R6: the vectors centre on the neutral attribute. An equal pair is 0.5 for any
## value, so presence alone is a weak pin; `gap(NEUTRAL, 0.0)` against the row
## `{50.0, 0.0}` (index 15 today) moves if `NEUTRAL` drifts.
func test_the_neutral_attribute_is_the_value_the_vectors_centre_on() -> void:
	var neutral := ActorAttributes.NEUTRAL
	var message := "ActorAttributes.NEUTRAL drifted; its twin is %s" % NEUTRAL_TWIN
	assert_int(_row_at(neutral, neutral)).override_failure_message(message).is_greater_equal(0)
	assert_float(GapCurve.gap(neutral, neutral)).is_equal(0.5)
	var index := _row_at(neutral, 0.0)
	assert_int(index).override_failure_message(message).is_greater_equal(0)
	if index < 0:
		return
	var vectors := _vectors()
	var row: Dictionary = (vectors["vectors"] as Array)[index]
	assert_float(GapCurve.gap(neutral, 0.0)).override_failure_message(message).is_equal_approx(
		float(row["gap"]), float(vectors["tolerance"])
	)


func test_equal_attributes_are_exactly_one_half() -> void:
	for value: float in [0.0, 37.5, 50.0, 100.0, 200.0]:
		(
			assert_float(GapCurve.gap(value, value))
			. override_failure_message("gap(%s, %s) is not exactly 0.5" % [value, value])
			. is_equal(0.5)
		)


func test_the_curve_rises_with_the_actor_and_falls_with_the_opposition() -> void:
	for fixed: float in [0.0, 50.0, 100.0]:
		var rising := GapCurve.gap(0.0, fixed)
		var falling := GapCurve.gap(fixed, 0.0)
		for step: int in range(1, 201):
			var value := float(step)
			var up := GapCurve.gap(value, fixed)
			var down := GapCurve.gap(fixed, value)
			(
				assert_bool(up > rising)
				. override_failure_message("gap(%s, %s) did not rise" % [value, fixed])
				. is_true()
			)
			(
				assert_bool(down < falling)
				. override_failure_message("gap(%s, %s) did not fall" % [fixed, value])
				. is_true()
			)
			rising = up
			falling = down


func test_a_pair_and_its_reverse_sum_to_exactly_one() -> void:
	var pairs: Array = [[30.5, 42.25], [0.1, 0.2], [12.375, 99.875], [1.0e-3, 7.0]]
	for actor: int in range(0, 101, 5):
		for opposition: int in range(0, 101, 5):
			pairs.append([float(actor), float(opposition)])
	for pair: Array in pairs:
		var a := float(pair[0])
		var b := float(pair[1])
		(
			assert_float(GapCurve.gap(a, b) + GapCurve.gap(b, a))
			. override_failure_message("gap(%s, %s) + gap(%s, %s) is not exactly 1" % [a, b, b, a])
			. is_equal(1.0)
		)


func test_the_result_is_inside_the_open_unit_interval() -> void:
	for actor: int in range(0, 101, 5):
		for opposition: int in range(0, 101, 5):
			var value := GapCurve.gap(float(actor), float(opposition))
			(
				assert_bool(value > 0.0 and value < 1.0)
				. override_failure_message("gap(%d, %d) = %s" % [actor, opposition, value])
				. is_true()
			)


## A twin may not clamp its inputs (`contract/README.md`): 200 is past the
## attribute span the vectors cover, and still further ahead than 100.
func test_the_curve_does_not_clamp_its_inputs() -> void:
	assert_bool(GapCurve.gap(200.0, 0.0) > GapCurve.gap(100.0, 0.0)).is_true()
	assert_bool(GapCurve.gap(0.0, 200.0) < GapCurve.gap(0.0, 100.0)).is_true()


## The oracle raises; the game cannot, so it says so and answers the one value
## that keeps the sum-to-one property.
func test_a_non_finite_input_answers_one_half_and_says_so() -> void:
	for pair: Array in [[NAN, 50.0], [50.0, INF], [-INF, 0.0]]:
		var answer := [-1.0]
		await (
			assert_error(func() -> void: answer[0] = GapCurve.gap(float(pair[0]), float(pair[1])))
			. is_push_error(
				"gap_curve: gap needs finite attributes, got actor=%s opposition=%s" % pair
			)
		)
		assert_float(float(answer[0])).is_equal(0.5)


## The file, read once per case and held to its shape.
func _vectors() -> Dictionary:
	var path := "%s/%s" % [VECTORS_DIR % ContractLoader.contract_dir(), VECTORS_FILE]
	var doc: Variant = ContractLoader.read_json(path)
	(
		assert_bool(doc is Dictionary)
		. override_failure_message("unreadable %s; %s" % [path, RETUNE])
		. is_true()
	)
	return doc if doc is Dictionary else {}


## The index of the vector with exactly these two values, or -1.
func _row_at(actor: float, opposition: float) -> int:
	var rows: Array = _vectors().get("vectors", [])
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		if float(row["actor"]) == actor and float(row["opposition"]) == opposition:
			return index
	return -1
