extends GdUnitTestSuite

# RFC 0015 B2 (proposal D-LEVELPACE): the XP step goes from 50 to 100, so a level
# costs 100 more than the one before it. These pin the curve with absolute
# numbers, not against the constant, so a retune of `XP_LEVEL_STEP` fails here
# on purpose.


func test_the_curve_is_one_hundred_more_per_level() -> void:
	assert_int(RunLevelUp.xp_required_for_level(1)).is_equal(100)
	assert_int(RunLevelUp.xp_required_for_level(2)).is_equal(200)
	assert_int(RunLevelUp.xp_required_for_level(3)).is_equal(300)
	assert_int(RunLevelUp.xp_required_for_level(5)).is_equal(500)


func test_the_step_is_one_hundred() -> void:
	assert_int(RunLevelUp.XP_LEVEL_STEP).is_equal(100)


func test_the_run_levels_on_the_curve() -> void:
	var run: RunState = auto_free(RunState.new())
	run.add_experience(100)
	assert_int(run.level).is_equal(2)
	assert_int(run.experience).is_equal(0)

	var second: RunState = auto_free(RunState.new())
	second.add_experience(250)
	assert_int(second.level).is_equal(2)
	assert_int(second.experience).is_equal(150)

	var third: RunState = auto_free(RunState.new())
	third.add_experience(300)
	assert_int(third.level).is_equal(3)
	assert_int(third.experience).is_equal(0)


## The kill payout is unchanged by the pacing change: past the fodder floors a
## body pays the base plus its floor's steps. `test_fodder_room.gd` holds the
## fodder split.
func test_the_kill_payout_is_unchanged() -> void:
	var run: RunState = auto_free(RunState.new())
	assert_int(run.record_defeat("enemy:x", 5)).is_equal(
		RunState.DEFEAT_XP_BASE + 5 * RunState.DEFEAT_XP_FLOOR_STEP
	)
