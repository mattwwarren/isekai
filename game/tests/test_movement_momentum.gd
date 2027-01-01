extends GdUnitTestSuite

# D-MOVE: velocity plus friction, never `position += speed`. The point of the
# suite is that the coast after a sprint is a *number in a Resource*, so a slide
# verb can be added later by changing that number rather than the movement code.

const STEP := 1.0 / 60.0
const MAX_FRAMES := 600
const RELATIVE_TOLERANCE := 0.15
const WALL_SIDES: Array[Vector2] = [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]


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


func test_a_board_step_can_leave_an_exact_npc_overlap_in_each_direction() -> void:
	var player := _add_board_step_player()
	var npc := _add_step_obstacle(Vector2.ZERO)

	for direction: Vector2 in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		player.global_position = npc.global_position
		await TestSupport.advance_one_physics_frame(self)
		var step := direction * PlayerActor.TURN_MOVE_STEP_PX
		assert_bool(player.movement_component.turn_step(direction, step.length())).is_true()
		assert_vector(player.global_position).is_equal_approx(
			npc.global_position + step, Vector2.ONE * 0.001
		)
		assert_array(player.get_collision_exceptions()).is_empty()


func test_a_board_step_from_an_overlap_still_stops_at_a_wall() -> void:
	var player := _add_board_step_player()
	_add_step_obstacle(Vector2.ZERO)
	var wall := auto_free(StaticBody2D.new()) as StaticBody2D
	var collision := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(4.0, 100.0)
	collision.shape = box
	wall.add_child(collision)
	add_child(wall)
	wall.global_position.x = player.half_extent() + box.size.x * 0.5
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_bool(
			player.movement_component.turn_step(Vector2.RIGHT, PlayerActor.TURN_MOVE_STEP_PX)
		)
		. is_false()
	)
	assert_vector(player.global_position).is_equal(Vector2.ZERO)
	assert_array(player.get_collision_exceptions()).is_empty()


func test_a_board_step_from_an_overlap_treats_a_touching_npc_as_solid() -> void:
	var player := _add_board_step_player()
	_add_step_obstacle(Vector2.ZERO)
	var touching := _add_step_obstacle(Vector2.RIGHT * player.half_extent() * 2.0)
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_bool(
			player.movement_component.turn_step(Vector2.RIGHT, PlayerActor.TURN_MOVE_STEP_PX)
		)
		. is_false()
	)
	assert_vector(player.global_position).is_equal(Vector2.ZERO)

	player.add_collision_exception_with(touching)
	(
		assert_bool(
			player.movement_component.turn_step(Vector2.RIGHT, PlayerActor.TURN_MOVE_STEP_PX)
		)
		. is_true()
	)
	assert_array(player.get_collision_exceptions()).contains_exactly([touching])


## Top-down walls on every side: a push at 45 degrees slides at walk speed.
func test_a_body_slides_along_a_wall_at_walk_speed() -> void:
	for into: Vector2 in WALL_SIDES:
		var track := await _push_wall(into, 45.0)
		var late: float = track["at"][60] - track["at"][30]
		# Walk speed over the ticks that ran: a stalled main loop pays back several
		# ticks in one await.
		var ticks: int = track["tick"][60] - track["tick"][30]
		var expected: float = track["walk"] * ticks / Engine.physics_ticks_per_second
		(
			assert_float(late)
			. override_failure_message("45 deg into %s: %.3f px over frames 31-60" % [into, late])
			. is_between(expected * 0.95, expected * 1.05)
		)


func test_a_shallow_angle_push_still_slides_along_a_wall() -> void:
	for into: Vector2 in WALL_SIDES:
		var track := await _push_wall(into, 10.0)
		var total: float = track["at"][-1]
		(
			assert_float(total)
			. override_failure_message("10 deg into %s: %.3f px along the wall" % [into, total])
			. is_greater(48.0)
		)


func test_a_head_on_push_into_a_wall_does_not_drift() -> void:
	for into: Vector2 in WALL_SIDES:
		var track := await _push_wall(into, 0.0)
		var drift: float = track["worst_abs"]
		(
			assert_float(drift)
			. override_failure_message("head-on into %s drifted %.4f px" % [into, drift])
			. is_less(0.5)
		)


func test_a_body_slides_past_a_standing_body() -> void:
	# The direction the mover pushes in: from above, from below and from one side.
	for into: Vector2 in [Vector2.DOWN, Vector2.UP, Vector2.RIGHT]:
		for degrees: float in [45.0, 10.0]:
			var track := await _push_body(into, degrees)
			var total: float = track["at"][-1]
			var min_gap: float = track["min_gap"]
			(
				assert_float(min_gap)
				. override_failure_message(
					"%s deg into %s: overlapped, gap %.3f" % [degrees, into, min_gap]
				)
				. is_greater_equal(-0.1)
			)
			if degrees == 45.0:
				(
					assert_float(total)
					. override_failure_message(
						"45 deg into %s: only %.3f px along the body" % [into, total]
					)
					. is_greater(24.0)
				)


## Root physics off: the movement component alone drives it.
func _add_slider(at: Vector2) -> EnemySquare:
	var mover: EnemySquare = auto_free(TestSupport.make_enemy("enemy:slider"))
	add_child(mover)
	mover.global_position = at
	mover.set_physics_process(false)
	return mover


## A long wall whose near face is `gap` px from the origin toward `into`.
func _add_wall(into: Vector2, gap: float) -> StaticBody2D:
	var wall := auto_free(StaticBody2D.new()) as StaticBody2D
	var collision := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(32.0, 1000.0) if into.x != 0.0 else Vector2(1000.0, 32.0)
	collision.shape = box
	wall.add_child(collision)
	add_child(wall)
	wall.global_position = into * (gap + 16.0)
	return wall


func _push_wall(into: Vector2, degrees: float) -> Dictionary:
	var mover := _add_slider(Vector2.ZERO)
	var wall := _add_wall(into, mover.half_extent())
	var track := await _drive(mover, into, degrees, 60)
	mover.free()
	wall.free()
	await TestSupport.advance_one_physics_frame(self)
	return track


func _push_body(into: Vector2, degrees: float) -> Dictionary:
	var npc := _add_step_obstacle(Vector2.ZERO)
	var mover := _add_slider(-into * npc.half_extent() * 2.0)
	var track := await _drive(mover, into, degrees, 30, npc)
	mover.free()
	npc.free()
	await TestSupport.advance_one_physics_frame(self)
	return track


## Holds `input_direction` at `degrees` off `into`; `at` is the tangential
## travel after each frame, `tick` the physics tick it was read on, `min_gap` the
## closest the mover came to `body`.
func _drive(
	mover: Actor, into: Vector2, degrees: float, frames: int, body: Actor = null
) -> Dictionary:
	await TestSupport.advance_one_physics_frame(self)
	var start := mover.global_position
	var tangent := into.orthogonal()
	var angle := deg_to_rad(degrees)
	var component := mover.movement_component
	component.input_direction = into * cos(angle) + tangent * sin(angle)
	var at: Array[float] = [0.0]
	var tick: Array[int] = [Engine.get_physics_frames()]
	var worst := 0.0
	var min_gap := INF
	for _frame: int in frames:
		await TestSupport.advance_one_physics_frame(self)
		var along := (mover.global_position - start).dot(tangent)
		at.append(along)
		tick.append(Engine.get_physics_frames())
		worst = maxf(worst, absf(along))
		if body != null:
			var delta := (mover.global_position - body.global_position).abs()
			min_gap = minf(
				min_gap, maxf(delta.x, delta.y) - mover.half_extent() - body.half_extent()
			)
	return {
		"at": at,
		"tick": tick,
		"worst_abs": worst,
		"min_gap": min_gap,
		"walk": component.max_speed(),
	}


func _add_board_step_player() -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.set_physics_process(false)
	player.movement_component.set_physics_process(false)
	return player


func _add_step_obstacle(at: Vector2) -> NPCSquare:
	var npc: NPCSquare = auto_free(TestSupport.make_npc())
	add_child(npc)
	npc.global_position = at
	npc.set_physics_process(false)
	npc.movement_component.set_physics_process(false)
	return npc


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
