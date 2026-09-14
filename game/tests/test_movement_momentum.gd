extends GdUnitTestSuite

# D-MOVE: velocity plus friction, never `position += speed`. The point of the
# suite is that the coast after a sprint is a *number in a Resource*, so a slide
# verb can be added later by changing that number rather than the movement code.

const STEP := 1.0 / 60.0
const MAX_FRAMES := 600
const RELATIVE_TOLERANCE := 0.15


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_acceleration_reaches_the_sprint_ceiling() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	var params := component.movement_params
	component.mode = MovementComponent.Mode.SPRINT
	var velocity := _accelerate_to_top_speed(component)
	(
		assert_float(velocity.length())
		. override_failure_message("sprint should cap at %f" % params.sprint_max_speed)
		. is_equal_approx(params.sprint_max_speed, 0.5)
	)


func test_walking_caps_below_sprinting() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	component.mode = MovementComponent.Mode.WALK
	var walk := _accelerate_to_top_speed(component).length()
	component.mode = MovementComponent.Mode.SNEAK
	var sneak := _accelerate_to_top_speed(component).length()
	assert_float(walk).is_equal_approx(component.movement_params.walk_max_speed, 0.5)
	assert_float(sneak).is_equal_approx(component.movement_params.sneak_max_speed, 0.5)
	assert_bool(sneak < walk).is_true()


## speed_scale is what EnemySquare's approach state uses to move at a fraction
## of a walk without inventing a fourth Mode; the multiplier itself has no
## other direct coverage.
func test_speed_scale_multiplies_the_mode_ceiling() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	var params := component.movement_params
	component.mode = MovementComponent.Mode.WALK
	component.speed_scale = 0.5
	(
		assert_float(component.max_speed())
		. override_failure_message("speed_scale should scale the mode ceiling directly")
		. is_equal_approx(params.walk_max_speed * 0.5, 0.001)
	)


func test_velocity_decays_at_the_configured_friction() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	var params := component.movement_params
	component.mode = MovementComponent.Mode.SPRINT
	var velocity := _accelerate_to_top_speed(component)
	var after := component.step_velocity(velocity, Vector2.ZERO, STEP)
	var expected := velocity.length() - params.ground_friction * STEP
	(
		assert_float(after.length())
		. override_failure_message(
			"one frictional frame should shed %f px/s" % (params.ground_friction * STEP)
		)
		. is_equal_approx(expected, 0.001)
	)


func test_a_sprinting_body_keeps_momentum_after_input_stops() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	var params := component.movement_params
	var travelled := _coast_distance(component)
	var ideal := params.sprint_max_speed * params.sprint_max_speed / (2.0 * params.ground_friction)
	(
		assert_float(travelled)
		. override_failure_message(
			"coasted %f px, expected roughly %f px (v^2 / 2a)" % [travelled, ideal]
		)
		. is_between(ideal * (1.0 - RELATIVE_TOLERANCE), ideal * (1.0 + RELATIVE_TOLERANCE))
	)


func test_the_coast_distance_is_a_parameter_not_a_constant() -> void:
	var component: MovementComponent = auto_free(TestSupport.make_movement_component())
	var baseline := _coast_distance(component)
	component.movement_params.ground_friction /= 2.0
	var slippery := _coast_distance(component)
	var ratio := slippery / baseline
	(
		assert_float(ratio)
		. override_failure_message(
			"halving ground_friction should roughly double the coast, got %fx" % ratio
		)
		. is_between(1.8, 2.2)
	)


## D-AUTH: `_physics_process` guards on `is_multiplayer_authority()` so a peer
## never simulates a body it does not own. `step_velocity` is pure and every
## other case here calls it directly, so nothing else in this suite would
## catch a deleted guard.
func test_physics_process_is_a_no_op_without_authority() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.set_multiplayer_authority(2)
	var component := player.movement_component
	component.input_direction = Vector2.RIGHT
	var before_velocity := player.velocity
	var before_position := player.position
	component._physics_process(STEP)
	(
		assert_vector(player.velocity)
		. override_failure_message("a non-authority peer must not simulate this body's velocity")
		. is_equal_approx(before_velocity, Vector2(0.001, 0.001))
	)
	(
		assert_vector(player.position)
		. override_failure_message("a non-authority peer must not move this body")
		. is_equal_approx(before_position, Vector2(0.001, 0.001))
	)


## Freezing `input_direction` only stops the body accelerating; friction still
## carries whatever it already had, which is a corpse sliding for the length of
## the death beat (#83). Driven through a real `PlayerActor` rather than
## `make_movement_component()`, whose component has no parent body to write a
## velocity onto.
func test_movement_component_hard_stop_zeroes_velocity() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var component := player.movement_component
	player.velocity = Vector2(240.0, -180.0)

	component.hard_stop()

	(
		assert_vector(player.velocity)
		. override_failure_message("a hard stop left the body coasting")
		. is_equal_approx(Vector2.ZERO, Vector2(0.001, 0.001))
	)


func _accelerate_to_top_speed(component: MovementComponent) -> Vector2:
	var velocity := Vector2.ZERO
	for _frame in MAX_FRAMES:
		var next := component.step_velocity(velocity, Vector2.RIGHT, STEP)
		if is_equal_approx(next.length(), velocity.length()):
			return next
		velocity = next
	return velocity


## Integrates position the same way `_physics_process` does — one friction step,
## then travel at the post-friction velocity — so the assertion is about the
## component's arithmetic and not about the physics server.
func _coast_distance(component: MovementComponent) -> float:
	component.mode = MovementComponent.Mode.SPRINT
	var velocity := _accelerate_to_top_speed(component)
	var travelled := 0.0
	for _frame in MAX_FRAMES:
		velocity = component.step_velocity(velocity, Vector2.ZERO, STEP)
		travelled += velocity.length() * STEP
		if velocity.is_zero_approx():
			break
	return travelled
