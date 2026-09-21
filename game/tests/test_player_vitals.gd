extends GdUnitTestSuite

# What the credit engine's grown vitals do to a body (D-VITALS, RFC 0004 B2).
#
# The rule under test is a delta, not a base-plus-bonus write: a vitals frame
# states an absolute bonus, and `apply_vitals` moves each maximum by the change
# since the last frame it applied. That is what lets it compose with every other
# writer of the same three fields — `RunState`'s survival upgrades and its scars
# decay, and `DebugLoadout`'s dev flag — rather than silently discarding
# whichever of them happened to run first. The RunState tests below are the ones
# that would have caught a base-plus-bonus implementation; the plain ones above
# them would not.

const HP_BONUS := 12.5
const WILL_BONUS := 4.0
const MANA_BONUS := 6.0
const CALM_BONUS := 7.5
const EPSILON := 0.001


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_apply_vitals_raises_all_three_maximums_by_the_bonus() -> void:
	var player := _player()
	var hp_max_before := player.hp_max
	var will_max_before := player.will_max
	var mana_max_before := player.mana_component.mana_params.max_mana

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))

	assert_float(player.hp_max).is_equal_approx(hp_max_before + HP_BONUS, EPSILON)
	assert_float(player.will_max).is_equal_approx(will_max_before + WILL_BONUS, EPSILON)
	(
		assert_float(player.mana_component.mana_params.max_mana)
		. override_failure_message("the third maximum lives on the component, not the body")
		. is_equal_approx(mana_max_before + MANA_BONUS, EPSILON)
	)


func test_apply_vitals_applied_twice_with_the_same_bonus_is_a_no_op() -> void:
	var player := _player()
	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))
	var hp_max_once := player.hp_max
	var will_max_once := player.will_max
	var mana_max_once := player.mana_component.mana_params.max_mana

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))

	(
		assert_float(player.hp_max)
		. override_failure_message("a repeated frame states the same growth; it does not stack")
		. is_equal_approx(hp_max_once, EPSILON)
	)
	assert_float(player.will_max).is_equal_approx(will_max_once, EPSILON)
	assert_float(player.mana_component.mana_params.max_mana).is_equal_approx(mana_max_once, EPSILON)


func test_two_vitals_frames_in_a_row_move_the_maximum_by_the_difference_only() -> void:
	var player := _player()
	player.apply_vitals(_vitals(10.0, 0.0, 0.0))
	var hp_max_after_first := player.hp_max

	player.apply_vitals(_vitals(25.0, 0.0, 0.0))

	(
		assert_float(player.hp_max)
		. override_failure_message("the second frame is worth its difference over the first")
		. is_equal_approx(hp_max_after_first + 15.0, EPSILON)
	)


func test_a_lower_refresh_after_decay_lowers_the_maximum_and_clamps_current() -> void:
	var player := _player()
	player.apply_vitals(_vitals(40.0, 40.0, 40.0))
	player.hp = player.hp_max
	player.will = player.will_max
	player.mana_component.current = player.mana_component.mana_params.max_mana
	var hp_max_grown := player.hp_max

	player.apply_vitals(_vitals(10.0, 10.0, 10.0))

	(
		assert_float(player.hp_max)
		. override_failure_message("decay lowers the bonus, so the ceiling comes back down")
		. is_equal_approx(hp_max_grown - 30.0, EPSILON)
	)
	(
		assert_float(player.hp)
		. override_failure_message("a current left above its own ceiling is clamped to it")
		. is_equal_approx(player.hp_max, EPSILON)
	)
	assert_float(player.will).is_equal_approx(player.will_max, EPSILON)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, EPSILON
	)


func test_apply_vitals_never_raises_current_on_its_own() -> void:
	var player := _player()
	player.hp = 10.0
	player.will = 12.0
	player.mana_component.current = 14.0

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))

	(
		assert_float(player.hp)
		. override_failure_message("growth moves the ceiling; it is not a heal")
		. is_equal_approx(10.0, EPSILON)
	)
	assert_float(player.will).is_equal_approx(12.0, EPSILON)
	assert_float(player.mana_component.current).is_equal_approx(14.0, EPSILON)


## The case a base-plus-bonus write gets wrong: a spent upgrade point vanishes
## the moment the next vitals frame lands.
func test_a_survival_upgrade_composes_with_a_later_vitals_frame() -> void:
	var player := _player()
	var run_state: RunState = auto_free(RunState.new())
	run_state.upgrade_levels["second_wind"] = 1
	run_state.apply_to_player(player)
	var hp_max_after_upgrade := player.hp_max
	var mana_max_after_upgrade := player.mana_component.mana_params.max_mana

	player.apply_vitals(_vitals(HP_BONUS, 0.0, 0.0))

	(
		assert_float(player.hp_max)
		. override_failure_message("the survival upgrade's +20 must survive the vitals frame")
		. is_equal_approx(hp_max_after_upgrade + HP_BONUS, EPSILON)
	)
	(
		assert_float(player.mana_component.mana_params.max_mana)
		. override_failure_message("a zero mana bonus must not undo the upgrade's own +15")
		. is_equal_approx(mana_max_after_upgrade, EPSILON)
	)


## The same failure in the other direction: a scar the run has already paid for
## would be refunded by a base-plus-bonus write.
func test_a_scar_survives_a_later_vitals_frame() -> void:
	var player := _player()
	var run_state: RunState = auto_free(RunState.new())
	run_state.scars = 1
	run_state.apply_to_player(player)
	var hp_max_after_scar := player.hp_max

	player.apply_vitals(_vitals(HP_BONUS, 0.0, 0.0))

	(
		assert_float(player.hp_max)
		. override_failure_message("the scar's -8 is still owed after the frame lands")
		. is_equal_approx(hp_max_after_scar + HP_BONUS, EPSILON)
	)


## The fourth vital, and the only optional one (D-CALM, RFC 0006 S1). It is a
## bonus over a base meditation depth this body does not hold yet — B4 (#260)
## brings the base and the clear — so the assertions below are about what
## `apply_vitals` stores, not about what meditation does with it.
func test_apply_vitals_stores_the_calm_bonus() -> void:
	var player := _player()

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS, CALM_BONUS))

	assert_float(player.calm_bonus).is_equal_approx(CALM_BONUS, EPSILON)


## The whole point of the field being optional: a frame with no calm says "the
## base depth", which is a zero bonus — not zero depth, and not a reason to
## reject the frame.
func test_a_vitals_frame_omitting_calm_leaves_the_bonus_at_the_base() -> void:
	var player := _player()
	var hp_max_before := player.hp_max

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))

	(
		assert_float(player.calm_bonus)
		. override_failure_message("an absent calm is a zero bonus over the base, not zero depth")
		. is_equal_approx(0.0, EPSILON)
	)
	assert_float(player.hp_max).is_equal_approx(hp_max_before + HP_BONUS, EPSILON)


## Vitals frames are absolute snapshots, not deltas about what moved, so a later
## frame that names no calm takes the body back to the base depth.
func test_a_later_frame_without_calm_resets_the_bonus_to_the_base() -> void:
	var player := _player()
	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS, CALM_BONUS))

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))

	(
		assert_float(player.calm_bonus)
		. override_failure_message(
			"a snapshot without calm states the base, it does not keep the old bonus"
		)
		. is_equal_approx(0.0, EPSILON)
	)


func test_calm_does_not_move_the_three_maximums() -> void:
	var player := _player()
	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS))
	var hp_max_before := player.hp_max
	var will_max_before := player.will_max
	var mana_max_before := player.mana_component.mana_params.max_mana

	player.apply_vitals(_vitals(HP_BONUS, WILL_BONUS, MANA_BONUS, CALM_BONUS))

	assert_float(player.hp_max).is_equal_approx(hp_max_before, EPSILON)
	assert_float(player.will_max).is_equal_approx(will_max_before, EPSILON)
	assert_float(player.mana_component.mana_params.max_mana).is_equal_approx(
		mana_max_before, EPSILON
	)


func _player() -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	return player


## `calm` trails the three pools and defaults to `null`, which means *omit the
## key* — never `0.0`. The two mean the same depth but are not the same frame,
## so a test about an omitted calm cannot silently become a test about a zero
## one; passing `0.0` is a real argument and yields a present key.
func _vitals(
	hp_bonus: float, will_bonus: float, mana_bonus: float, calm: Variant = null
) -> Dictionary:
	var vitals := {
		"hp_max_bonus": hp_bonus,
		"will_max_bonus": will_bonus,
		"mana_max_bonus": mana_bonus,
	}
	if calm != null:
		vitals["calm_bonus"] = calm
	return vitals
