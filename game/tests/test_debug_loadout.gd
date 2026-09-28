extends GdUnitTestSuite

## The playground is a mutation of duplicated per-player resources, not a
## second balance table. These checks make sure the launch cheat still reaches
## the mechanics the player is trying to exercise.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_max_stats_makes_every_verb_free_and_ready() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)

	DebugLoadout.apply(player, DebugLoadout.ALL_CATEGORIES)
	for verb in player.verb_controller.verb_params.verbs():
		var spec: VerbSpec = player.verb_controller.verb_params.get_spec(verb)
		assert_float(spec.cost).is_equal(0.0)
		assert_int(spec.cooldown_turns).is_equal(0)
	assert_float(player.verb_controller.verb_params.strike.power).is_equal(
		DebugLoadout.MAX_RESOURCE
	)
	assert_float(player.verb_controller.verb_params.block.power).is_equal(0.0)


func test_named_dimensions_do_not_require_the_whole_chaos_loadout() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)

	DebugLoadout.apply(player, ["dodge", "speed"])
	assert_float(player.verb_controller.verb_params.dodge.cost).is_equal(0.0)
	assert_int(player.verb_controller.verb_params.dodge.cooldown_turns).is_equal(0)
	assert_float(player.verb_controller.verb_params.dodge.range).is_equal(
		DebugLoadout.MAX_REACH_PX
	)
	assert_float(player.movement_component.movement_params.sprint_max_speed).is_equal(
		DebugLoadout.MAX_SPEED_PX_S
	)
	assert_float(player.verb_controller.verb_params.strike.cost).is_equal(15.0)
	assert_float(player.hp_max).is_equal(100.0)
