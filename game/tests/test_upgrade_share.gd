extends GdUnitTestSuite

## The game's twin of the upgrade share curve (RFC 0017 S2, proposal D-HELDCAP, not
## yet in ARCHITECTURE.md), held to the golden vectors in
## `contract/fixtures/upgrade_share/01_vectors.json`. The oracle asserts the same
## file in `test_upgrade_share.py`, so a retune on either side that forgets the
## other fails here or there (D-SPLIT). Read from the dev tree, as
## `test_gap_curve.gd` reads its vectors: `scripts/sync-game-contract.sh` does not
## bundle the directory. The share is a float, so rows are held to the declared
## tolerance; the rows at held == cap and held == 0 are held exactly.

const RETUNE := (
	"retune: update contract/fixtures/upgrade_share/, game/run/upgrade_share.gd "
	+ "and domain/upgrade_share.py in the same change"
)


## A missing or stray file fails here rather than shrinking the suite.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.UPGRADE_SHARE_VECTORS_DIR,
		ContractFixtures.UPGRADE_SHARE_VECTORS_FILE,
		RETUNE
	)


func test_every_vector_within_the_declared_tolerance() -> void:
	var vectors := ContractFixtures.upgrade_share_vectors(self)
	var tolerance := float(vectors.get("tolerance", 0.0))
	assert_float(tolerance).is_greater(0.0)
	var rows: Array = vectors.get("vectors", [])
	assert_int(rows.size()).is_greater_equal(20)
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		var held := int(row["held"])
		var cap := int(row["cap"])
		var expected := float(row["share"])
		(
			assert_float(UpgradeShare.for_held(held, cap))
			. override_failure_message(
				(
					"vector %d for_held(%d, %d) is not %s within %s; %s"
					% [index, held, cap, expected, tolerance, RETUNE]
				)
			)
			. is_equal_approx(expected, tolerance)
		)


## The two rows a consumer leans on are exact, not merely close.
func test_the_rows_at_the_cap_and_at_zero_are_exact() -> void:
	var rows: Array = ContractFixtures.upgrade_share_vectors(self).get("vectors", [])
	var checked := 0
	for row: Dictionary in rows:
		var held := int(row["held"])
		var cap := int(row["cap"])
		if held == cap:
			assert_float(UpgradeShare.for_held(held, cap)).is_equal(1.0)
			assert_float(float(row["share"])).is_equal(1.0)
			checked += 1
		elif held == 0:
			assert_float(UpgradeShare.for_held(held, cap)).is_equal(0.0)
			assert_float(float(row["share"])).is_equal(0.0)
			checked += 1
	assert_int(checked).is_greater_equal(8)


func test_a_full_body_is_exactly_one_for_every_cap() -> void:
	for cap: int in range(1, 51):
		(
			assert_float(UpgradeShare.for_held(cap, cap))
			. override_failure_message("cap %d" % cap)
			. is_equal(1.0)
		)
		assert_float(UpgradeShare.for_held(0, cap)).is_equal(0.0)


func test_the_share_never_falls_as_held_rises_and_stays_in_the_unit_interval() -> void:
	for cap: int in [1, 3, 4, 5, 10, 102]:
		var previous := 0.0
		for held: int in range(0, cap + 4):
			var share := UpgradeShare.for_held(held, cap)
			(
				assert_bool(share >= previous)
				. override_failure_message("cap %d held %d" % [cap, held])
				. is_true()
			)
			assert_bool(share >= 0.0 and share <= 1.0).is_true()
			previous = share


func test_a_body_over_its_cap_saturates_at_exactly_one() -> void:
	for cap: int in [1, 3, 4, 102]:
		(
			assert_float(UpgradeShare.for_held(cap + 1, cap))
			. override_failure_message("cap %d" % cap)
			. is_equal(1.0)
		)
		assert_float(UpgradeShare.for_held(cap * 3, cap)).is_equal(1.0)


## A negative held or a cap below one is a caller error: the game says so and
## answers 1.0, a body of unknown size treated as full, which leans the offer to
## upgrades only, the side that loses nothing.
func test_bad_input_says_so_and_answers_one() -> void:
	var answer := [-1.0]
	await (
		assert_error(func() -> void: answer[0] = UpgradeShare.for_held(-1, 3))
		. is_push_error("upgrade_share: for_held needs held >= 0 and cap >= 1, got held=-1 cap=3")
	)
	assert_float(answer[0]).is_equal(1.0)
	await (
		assert_error(func() -> void: answer[0] = UpgradeShare.for_held(0, 0))
		. is_push_error("upgrade_share: for_held needs held >= 0 and cap >= 1, got held=0 cap=0")
	)
	assert_float(answer[0]).is_equal(1.0)
