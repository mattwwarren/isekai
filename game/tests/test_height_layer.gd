extends GdUnitTestSuite

# The height layer is what makes jump and crouch defensive verbs (D-VERBS):
# a low sweep is cleared by leaving the ground, a high swing is ducked.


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
