extends GdUnitTestSuite

# A dodge is an evasion, not a phase shift. Dropping the actor bit off the
# rolling body's mask lets a roll cross the square it meets, and the bit comes
# back when the window closes even if the bodies are still overlapping.

const _LONG_WINDOW_MS := 600
const _SHORT_WINDOW_MS := 80
const _MAX_DRIVE_FRAMES := 240
const _RESTORE_FRAMES := 3
const _RUN_UP_FRAMES := 6
const _GAP_PX := 40.0
const _OVERLAP_PX := 8.0
const _WALL_HALF_PX := 12.0
const _WALL_LENGTH_PX := 400.0
const _WALL_BEHIND_PUSH_OUT_X := 64.0
const _OFFSCREEN := Vector2(0.0, -600.0)
const _MOVEMENT_ACTIONS := ["move_left", "move_right", "move_up", "move_down"]

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.make_enemy()) as EnemySquare
	add_child(_enemy)
	_enemy.set_physics_process(false)
	_enemy.movement_component.set_physics_process(false)
	_enemy.global_position = Vector2(_GAP_PX, 0.0)


func after_test() -> void:
	_release_movement()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_dodge_into_an_enemy_ends_on_the_far_side() -> void:
	_player.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.RIGHT)

	assert_float(_player.global_position.x).is_greater(
		_enemy.global_position.x + _enemy.half_extent()
	)


func test_a_dodging_actor_still_collides_with_a_wall() -> void:
	var wall := _add_wall(Vector2(_GAP_PX, 0.0))
	_enemy.global_position = _OFFSCREEN
	_player.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.RIGHT)

	assert_float(_player.global_position.x).is_less(wall.global_position.x - _WALL_HALF_PX)


func test_a_dodge_that_ends_still_overlapping_is_pushed_clear() -> void:
	_player.verb_controller.verb_params.dodge.window_ms = _SHORT_WINDOW_MS
	await _build_up_speed(_player, Vector2.RIGHT)
	_player.verb_controller.resolve("dodge", {})
	_player.global_position = _enemy.global_position
	_player.movement_component.hard_stop()

	await _drive_through_window(_player, Vector2.ZERO)

	assert_bool(_player.is_overlapping_actors()).is_false()
	assert_float(_player.global_position.x).is_greater(_enemy.global_position.x)


func test_a_dodge_push_out_does_not_cross_a_wall() -> void:
	var wall := _add_wall(Vector2(_WALL_BEHIND_PUSH_OUT_X, 0.0))
	_player.verb_controller.verb_params.dodge.window_ms = _SHORT_WINDOW_MS
	await _build_up_speed(_player, Vector2.RIGHT)
	_player.verb_controller.resolve("dodge", {})
	_player.global_position = Vector2(_GAP_PX - _OVERLAP_PX, 0.0)
	_player.movement_component.hard_stop()

	await _drive_until_restore(_player, Vector2.ZERO)

	assert_float(_player.global_position.x).is_less(wall.global_position.x - _WALL_HALF_PX)
	assert_bool(_player.is_overlapping_actors()).is_false()


func test_dodge_collision_mask_restores_after_the_window_closes() -> void:
	_enemy.global_position = _OFFSCREEN
	var before := _player.collision_mask
	assert_int(before & PhysicsLayers.ACTOR).is_equal(PhysicsLayers.ACTOR)

	_player.verb_controller.resolve("dodge", {})
	assert_int(_player.collision_mask & PhysicsLayers.ACTOR).is_equal(0)

	await _drive_through_window(_player, Vector2.ZERO)

	assert_int(_player.collision_mask).is_equal(before)


func test_an_npc_dodging_into_an_enemy_also_passes_through() -> void:
	var npc := auto_free(TestSupport.make_npc()) as NPCSquare
	add_child(npc)
	npc.global_position = Vector2(0.0, 200.0)
	_enemy.global_position = Vector2(_GAP_PX, 200.0)
	npc.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	npc.verb_controller.resolve("dodge", {})

	await _drive_through_window(npc, Vector2.RIGHT)

	assert_float(npc.global_position.x).is_greater(_enemy.global_position.x + _enemy.half_extent())


func test_a_stationary_actor_is_restored_clear_after_a_dodge() -> void:
	_enemy.global_position = Vector2(_OVERLAP_PX, 0.0)
	var before := _player.collision_mask
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.ZERO)

	assert_int(_player.collision_mask).is_equal(before)
	assert_bool(_player.is_overlapping_actors()).is_false()


func _drive_through_window(actor: Actor, direction: Vector2) -> void:
	var frames := 0
	while actor.is_iframe_active() and frames < _MAX_DRIVE_FRAMES:
		_hold_movement(actor, direction)
		await get_tree().physics_frame
		frames += 1
	for _extra in _RESTORE_FRAMES:
		_hold_movement(actor, direction)
		await get_tree().physics_frame
	_release_movement()
	actor.movement_component.input_direction = Vector2.ZERO


func _drive_until_restore(actor: Actor, direction: Vector2) -> void:
	var frames := 0
	while actor.is_iframe_active() and frames < _MAX_DRIVE_FRAMES:
		_hold_movement(actor, direction)
		await get_tree().physics_frame
		frames += 1
	_hold_movement(actor, direction)
	await get_tree().physics_frame
	_release_movement()
	actor.movement_component.input_direction = Vector2.ZERO


func _build_up_speed(actor: Actor, direction: Vector2) -> void:
	for _frame in _RUN_UP_FRAMES:
		_hold_movement(actor, direction)
		await get_tree().physics_frame


func _hold_movement(actor: Actor, direction: Vector2) -> void:
	actor.movement_component.input_direction = direction
	_release_movement()
	if direction.x > 0.0:
		Input.action_press("move_right")
	elif direction.x < 0.0:
		Input.action_press("move_left")
	if direction.y > 0.0:
		Input.action_press("move_down")
	elif direction.y < 0.0:
		Input.action_press("move_up")


func _release_movement() -> void:
	for action: String in _MOVEMENT_ACTIONS:
		Input.action_release(action)


func _add_wall(at: Vector2) -> StaticBody2D:
	var wall: StaticBody2D = auto_free(StaticBody2D.new())
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(_WALL_HALF_PX * 2.0, _WALL_LENGTH_PX)
	shape.shape = box
	wall.add_child(shape)
	add_child(wall)
	wall.global_position = at
	return wall
