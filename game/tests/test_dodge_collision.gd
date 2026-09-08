extends GdUnitTestSuite

# A dodge is an evasion, not a phase shift. Dropping the actor bit off the
# rolling body's mask is what lets a roll cross the square it rolls into instead
# of stopping dead against it -- and the bit has to come back the moment the
# window closes, including when the body it rolled into is still underneath it.
#
# Kept apart from `test_dodge_iframes.gd`, which owns the damage-negation half of
# the same window, for the same channel separation `test_dodge_trail.gd` keeps
# between the dodge and strike visuals.

## Long enough that a roll started from a standstill clears a square 40px away
## at walk speed. The shipped 260ms only barely does under a headless frame
## budget, which would make the case a timing coin flip rather than a reading.
const _LONG_WINDOW_MS := 600
## Short enough to close while the two squares are still inside one another,
## which is the only case the push-out exists for.
const _SHORT_WINDOW_MS := 80
## A ceiling on the drive loop, so a window that never closes fails an assertion
## instead of hanging the suite.
const _MAX_DRIVE_FRAMES := 240
## Physics frames driven past the window's close, giving `MovementComponent` the
## tick it restores the mask -- and resolves any leftover overlap -- on.
const _RESTORE_FRAMES := 3
## Enough frames to be unmistakably under way without covering the gap to the
## square ahead: a roll's direction is read off the velocity it already had.
const _RUN_UP_FRAMES := 6
## Far enough that a stopped roll and a completed one are unmistakably different
## positions, close enough that the window covers it.
const _GAP_PX := 40.0
## Two 24px squares this far apart are already inside one another.
const _OVERLAP_PX := 8.0
const _WALL_HALF_PX := 12.0
const _WALL_LENGTH_PX := 400.0
## Centered on where the roll-direction push-out step lands from
## `_wall_adjacent_overlap_start()` -- close enough that a push-out step along
## the roll direction (two 24px squares' combined half-extent,
## `half_extent() * 2.0` == 24px) lands inside the wall, forcing the fallback
## direction to be the one that actually clears the overlap.
const _WALL_BEHIND_PUSH_OUT_X := 64.0
## Somewhere else entirely, for the cases that want no second body in the way.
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
	# Left to itself the square spends the real frames this suite waits out
	# approaching and attacking, which moves the very body a roll is aimed at.
	# Its movement component is frozen too: that is a child node with a
	# `_physics_process` of its own, so stopping the square alone would still
	# leave `move_and_slide` running underneath it.
	_enemy.set_physics_process(false)
	_enemy.movement_component.set_physics_process(false)
	_enemy.global_position = Vector2(_GAP_PX, 0.0)


func after_test() -> void:
	_release_movement()
	EventSink.clear()


func test_a_dodge_into_an_enemy_ends_on_the_far_side() -> void:
	_player.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.RIGHT)

	(
		assert_float(_player.global_position.x)
		. override_failure_message("the roll stopped dead against a body it should have crossed")
		. is_greater(_enemy.global_position.x + _enemy.half_extent())
	)


## The other half of the same rule: the mask drop is scoped to the actor bit, so
## the room a roll crosses is still solid while it is crossing it.
func test_a_dodging_actor_still_collides_with_a_wall() -> void:
	var wall := _add_wall(Vector2(_GAP_PX, 0.0))
	_enemy.global_position = _OFFSCREEN
	_player.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.RIGHT)

	(
		assert_float(_player.global_position.x)
		. override_failure_message("dropping the actor bit must not let a roll through a wall")
		. is_less(wall.global_position.x - _WALL_HALF_PX)
	)


func test_a_dodge_that_ends_still_overlapping_is_pushed_to_the_nearest_clear_spot() -> void:
	_player.verb_controller.verb_params.dodge.window_ms = _SHORT_WINDOW_MS
	# The direction a roll keeps is the velocity it already had when the window
	# opened, so the body has to be under way before the press -- which is what
	# a dodge in play is. Pressed from a standstill it is the case further down.
	await _build_up_speed(_player, Vector2.RIGHT)
	_player.verb_controller.resolve("dodge", {})
	# Placed on the square and stopped there rather than driven into it: what
	# this case is about is a window closing mid-overlap, and how many frames a
	# 24px square needs to cross a 40px gap is not something a headless run pins
	# down closely enough to build an assertion on.
	_player.global_position = _enemy.global_position
	_player.movement_component.hard_stop()

	await _drive_through_window(_player, Vector2.ZERO)

	(
		assert_bool(_player.is_overlapping_actors())
		. override_failure_message("a roll that ended inside a body left it standing there")
		. is_false()
	)
	(
		assert_float(_player.global_position.x)
		. override_failure_message("the push-out went somewhere other than along the roll")
		. is_greater(_enemy.global_position.x)
	)


## The push-out step only ever queried the ACTOR layer, so a body wedged
## against another one right in front of a wall could be pushed through it
## (#86). Sandwiches the enemy between the player's push direction and a wall
## close enough that a push-out step along the roll direction lands inside it,
## so the case only reads true if the fallback direction actually clears the
## overlap on its own.
##
## Offset from the enemy rather than placed exactly on top of it: two bodies
## at the same point read "away from the other" as `Vector2.RIGHT` by
## default, which for a rightward roll would make the fallback direction
## alias the primary one and leave the wall check untested (#86 cycle 3).
## Offsetting the start makes "away" point left -- unmistakably a different
## direction from the roll -- so this case actually exercises the fallback
## path succeeding, rather than depending on `move_and_slide()`'s own
## depenetration to make the assertion pass regardless of what the push-out
## logic did.
func test_a_dodge_push_out_does_not_cross_a_wall_behind_the_body_it_clears() -> void:
	var wall := _add_wall(Vector2(_WALL_BEHIND_PUSH_OUT_X, 0.0))
	_player.verb_controller.verb_params.dodge.window_ms = _SHORT_WINDOW_MS
	await _build_up_speed(_player, Vector2.RIGHT)
	_player.verb_controller.resolve("dodge", {})
	_player.global_position = Vector2(_GAP_PX - _OVERLAP_PX, 0.0)
	_player.movement_component.hard_stop()

	# Reads the outcome the instant the window's own restore frame runs,
	# before any extra physics ticks give `move_and_slide()` room to shove the
	# two bodies apart on its own -- which is what let this case pass before
	# even while `_resolve_dodge_overlap()` logged a `push_warning` (#86 cycle
	# 3 round 3).
	await _drive_until_restore(_player, Vector2.ZERO)

	(
		assert_float(_player.global_position.x)
		. override_failure_message("the push-out crossed a wall behind the body it was clearing")
		. is_less(wall.global_position.x - _WALL_HALF_PX)
	)
	(
		assert_bool(_player.is_overlapping_actors())
		. override_failure_message(
			"the push-out gave up on the wall instead of trying another way out"
		)
		. is_false()
	)


func test_dodge_collision_mask_restores_after_the_window_closes() -> void:
	_enemy.global_position = _OFFSCREEN
	var before := _player.collision_mask

	# Asserted before the dodge as well as after it: with every body left on the
	# engine's default mask the actor bit is absent to begin with, which would
	# let the drop below read as satisfied by a body that never dropped anything.
	(
		assert_int(before & PhysicsLayers.ACTOR)
		. override_failure_message("an actor at rest has to collide with other actors")
		. is_equal(PhysicsLayers.ACTOR)
	)

	_player.verb_controller.resolve("dodge", {})

	(
		assert_int(_player.collision_mask & PhysicsLayers.ACTOR)
		. override_failure_message("an open window has to have dropped the actor bit")
		. is_equal(0)
	)

	await _drive_through_window(_player, Vector2.ZERO)

	(
		assert_int(_player.collision_mask)
		. override_failure_message("the mask a dodge dropped has to come back with the window")
		. is_equal(before)
	)


## The roll-through is `GuardedBody`'s, not `PlayerActor`'s: an NPC that dodges
## through the same `VerbController` every body shares has to cross the same way.
func test_an_npc_dodging_into_an_enemy_also_passes_through() -> void:
	var npc := auto_free(TestSupport.make_npc()) as NPCSquare
	add_child(npc)
	npc.global_position = Vector2(0.0, 200.0)
	_enemy.global_position = Vector2(_GAP_PX, 200.0)
	npc.verb_controller.verb_params.dodge.window_ms = _LONG_WINDOW_MS
	npc.verb_controller.resolve("dodge", {})

	await _drive_through_window(npc, Vector2.RIGHT)

	(
		assert_float(npc.global_position.x)
		. override_failure_message("the roll-through lives on the body, not on player input")
		. is_greater(_enemy.global_position.x + _enemy.half_extent())
	)


## A dodge pressed standing still leaves no direction to keep, so the push-out
## has nothing to follow -- and a body already inside another one when the window
## opens is exactly where a missing fallback would wedge it.
func test_a_stationary_actor_that_never_moves_during_the_window_is_still_restored() -> void:
	_enemy.global_position = Vector2(_OVERLAP_PX, 0.0)
	var before := _player.collision_mask
	_player.verb_controller.resolve("dodge", {})

	await _drive_through_window(_player, Vector2.ZERO)

	assert_int(_player.collision_mask).is_equal(before)
	(
		assert_bool(_player.is_overlapping_actors())
		. override_failure_message("a dodge pressed standing still left the body wedged in another")
		. is_false()
	)


## Holds a direction across every physics frame of the window and a few past it.
## Written against the deadline rather than a frame count because the window is
## wall-clock and a headless frame is not a duration this suite controls -- the
## same reason `test_dodge_trail.gd` waits on a real timer.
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


## Like `_drive_through_window`, but stops one frame after the window closes
## instead of driving `_RESTORE_FRAMES` further -- so an assertion right after
## reads `_resolve_dodge_overlap()`'s own outcome on the restore frame, not
## whatever `move_and_slide()` does to two still-overlapping bodies over the
## next few frames on its own.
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


## Frames of held movement before a verb is pressed, so the press lands on a body
## that is already travelling.
func _build_up_speed(actor: Actor, direction: Vector2) -> void:
	for _frame in _RUN_UP_FRAMES:
		_hold_movement(actor, direction)
		await get_tree().physics_frame


## Held on the `Input` singleton *and* written straight onto the component,
## because which of the two a body listens to is not this suite's to decide:
## `PlayerActor` re-reads `Input` every physics frame whenever it counts as the
## local player -- overwriting a directly-written direction with the empty one a
## headless run reports -- and every other body has no input path at all. Whether
## a player counts as local turns on a multiplayer peer being up, which a suite
## running beside the loopback ones cannot assume either way.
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


## Pressed actions are global state, so every exit from a drive releases them --
## including `after_test`, for a case that failed part way through one.
func _release_movement() -> void:
	for action: String in _MOVEMENT_ACTIONS:
		Input.action_release(action)


## A wall as the floor builder emits one: a bare `StaticBody2D` left on the
## engine's default layer, which is what makes this an assertion about the
## shipped walls rather than about a layer the suite chose for itself.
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
