extends GdUnitTestSuite

# The height layer is what makes jump and crouch defensive verbs (D-VERBS):
# a low sweep is cleared by leaving the ground, a high swing is ducked.
#
# It also owns the three readings that turn a layer into pixels. They were
# `Actor` methods and asserted through an actor instance until the extraction;
# they are pure functions of the layer id, so they are asserted as such here.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_sweep_hits_a_grounded_target() -> void:
	var lands := HeightLayer.attack_lands(
		HeightLayer.GROUND, false, HeightLayer.AIRBORNE, HeightLayer.GROUND
	)
	assert_bool(lands).override_failure_message("a sweep should hit a grounded target").is_true()


func test_jump_clears_a_sweep() -> void:
	var lands := HeightLayer.attack_lands(
		HeightLayer.GROUND, false, HeightLayer.AIRBORNE, HeightLayer.AIRBORNE
	)
	assert_bool(lands).override_failure_message("a jump should clear a low sweep").is_false()


func test_swing_hits_a_grounded_target() -> void:
	var lands := HeightLayer.attack_lands(
		HeightLayer.GROUND, false, HeightLayer.CROUCHED, HeightLayer.GROUND
	)
	assert_bool(lands).override_failure_message("a swing should hit a grounded target").is_true()


func test_crouch_ducks_a_swing() -> void:
	var lands := HeightLayer.attack_lands(
		HeightLayer.GROUND, false, HeightLayer.CROUCHED, HeightLayer.CROUCHED
	)
	assert_bool(lands).override_failure_message("a crouch should duck a high swing").is_false()


func test_an_all_layers_attack_always_lands() -> void:
	for target_layer in [HeightLayer.CROUCHED, HeightLayer.GROUND, HeightLayer.AIRBORNE]:
		var lands := HeightLayer.attack_lands(HeightLayer.GROUND, true, null, target_layer)
		(
			assert_bool(lands)
			. override_failure_message("an all-layers attack should reach layer %d" % target_layer)
			. is_true()
		)


## All three height readings for this layer, asserted together: a 4px lift and
## an unchanged fill were too quiet on their own, so the layer now also scales
## the body. Kept in one case per layer rather than one case per reading —
## "what does airborne look like" is a single question with three answers.
func test_airborne_offsets_the_body_up_by_4px() -> void:
	var layer := HeightLayer.AIRBORNE
	assert_float(HeightLayer.offset(layer)).is_equal_approx(HeightLayer.AIRBORNE_OFFSET_PX, 0.001)
	assert_float(HeightLayer.fill_multiplier(layer)).is_equal_approx(1.0, 0.001)
	(
		assert_vector(HeightLayer.scale(layer))
		. override_failure_message("an airborne square has to read as nearer, not merely higher")
		. is_equal_approx(Vector2.ONE * HeightLayer.AIRBORNE_SCALE, Vector2.ONE * 0.001)
	)
	assert_float(HeightLayer.AIRBORNE_SCALE).is_greater(1.0)


func test_crouched_darkens_the_fill() -> void:
	var layer := HeightLayer.CROUCHED
	(
		assert_float(HeightLayer.fill_multiplier(layer))
		. override_failure_message("a crouched square has to read as lower, not identical")
		. is_less(1.0)
	)
	assert_float(HeightLayer.offset(layer)).is_equal_approx(0.0, 0.001)
	(
		assert_vector(HeightLayer.scale(layer))
		. override_failure_message("a crouched square has to read as smaller, not identical")
		. is_equal_approx(Vector2.ONE * HeightLayer.CROUCH_SCALE, Vector2.ONE * 0.001)
	)
	assert_float(HeightLayer.CROUCH_SCALE).is_less(1.0)


func test_ground_height_is_unmodified() -> void:
	var layer := HeightLayer.GROUND
	assert_float(HeightLayer.offset(layer)).is_equal_approx(0.0, 0.001)
	assert_float(HeightLayer.fill_multiplier(layer)).is_equal_approx(1.0, 0.001)
	assert_vector(HeightLayer.scale(layer)).is_equal_approx(Vector2.ONE, Vector2.ONE * 0.001)
