extends GdUnitTestSuite

## `WandererStep.next_floor` on its own (RFC 0019 B2, D-WANDER): where a wanderer
## standing on `current` may stand after a floor transition. Pure: the caller
## brings the cleansed predicate and the seeded stream, so every case here is
## exhaustive rather than sampled through an arena.

const SEEDS := 300
const CURRENT_FLOORS := [0, 1, 2, 3, 4, 5, 6]
const CLEANSED_SETS := [[], [3], [4], [2, 4], [0, 1, 2, 3], [5], [0], [1, 3, 5]]


func test_stays_when_no_neighbour_is_cleansed() -> void:
	for seed_value in SEEDS:
		var next := WandererStep.next_floor(3, _cleansed([3, 9]), _rng(seed_value))
		assert_int(next).is_equal(3)


## The property: whatever the seed, the answer is the floor it stood on or an
## adjacent floor that is cleansed. Never any other floor, in particular never an
## uncleansed one.
func test_never_returns_an_uncleansed_floor() -> void:
	for cleansed: Array in CLEANSED_SETS:
		for current: int in CURRENT_FLOORS:
			for seed_value in SEEDS:
				var next := WandererStep.next_floor(current, _cleansed(cleansed), _rng(seed_value))
				if next != current:
					(
						assert_bool(cleansed.has(next))
						. override_failure_message(
							(
								"stepped from %d into uncleansed floor %d (cleansed %s, seed %d)"
								% [current, next, str(cleansed), seed_value]
							)
						)
						. is_true()
					)


func test_never_steps_below_floor_zero() -> void:
	# Floor -1 is "cleansed" here on purpose: only the zero bound can keep it out.
	var everything := func(_floor: int) -> bool: return true
	for seed_value in SEEDS:
		assert_int(WandererStep.next_floor(0, everything, _rng(seed_value))).is_greater_equal(0)


func test_only_steps_to_an_adjacent_floor() -> void:
	var everything := func(_floor: int) -> bool: return true
	for current: int in CURRENT_FLOORS:
		for seed_value in SEEDS:
			var next := WandererStep.next_floor(current, everything, _rng(seed_value))
			assert_int(absi(next - current)).is_less_equal(1)


func test_same_seed_same_floor_and_seeds_reach_both_options() -> void:
	var cleansed := _cleansed([4])
	var seen: Dictionary = {}
	for seed_value in SEEDS:
		var first := WandererStep.next_floor(3, cleansed, _rng(seed_value))
		var again := WandererStep.next_floor(3, cleansed, _rng(seed_value))
		assert_int(again).is_equal(first)
		seen[first] = true

	assert_bool(seen.has(3)).is_true()
	assert_bool(seen.has(4)).is_true()
	assert_int(seen.size()).is_equal(2)


## R1: the destination is all that is filtered. A wanderer whose own floor is not
## cleansed (its body does not exist there, so only the roster's integer moves)
## may step out to a cleansed neighbour.
func test_a_wanderer_on_an_uncleansed_floor_may_step_out_to_a_cleansed_neighbour() -> void:
	var cleansed := _cleansed([2])
	var stepped := false
	for seed_value in SEEDS:
		if WandererStep.next_floor(3, cleansed, _rng(seed_value)) == 2:
			stepped = true
			break

	assert_bool(stepped).override_failure_message("never stepped out of floor 3 to 2").is_true()


func _cleansed(floors: Array) -> Callable:
	return func(floor: int) -> bool: return floors.has(floor)


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng
