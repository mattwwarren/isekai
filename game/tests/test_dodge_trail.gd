extends GdUnitTestSuite

# A dodge that reads as a teleport is a dodge nobody can learn to time. The
# trail is three afterimages spaced across the roll, each fading on its own
# clock, so the i-frame window has a shape on screen instead of only in
# `GuardedBody.iframe_until_ms`.
#
# The channels are asserted apart here as well as together: a dodge must never
# draw a strike arc and a strike must never leave an afterimage, which is the
# same separation `test_hit_feedback.gd` polices between the strike and social
# channels.

## A real timer, not a frame count: the spacing under test is wall-clock, and a
## headless frame is not a duration this suite controls. Slack is generous in
## the same direction for every case — long enough that a slow frame cannot
## fail an assertion, short enough that it stays inside the window it is aimed
## at.
const _SLACK_MS := 50
## One headless frame either side of the spacing. Wider on the late side because
## a `SceneTreeTimer` fires on the first frame at or after its deadline, so it
## can only ever overshoot.
const _EARLY_SLACK_MS := 20
const _LATE_SLACK_MS := 60
const _STRIKE_SHAPE := "sweep"
## Longer than both the 130ms wait and the 200ms fade, so a clock that credits a
## stalled frame's time as delta both finishes the wait and fades the first image
## on the next tick. Stands in for the slow frame a suite switch costs (#257).
const _STALLED_FRAME_MS := 200

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	# Left to itself the square spends the real frames this suite waits out
	# attacking, which lands verbs the counts below never asked for.
	_enemy = auto_free(TestSupport.make_enemy("enemy:test")) as EnemySquare
	add_child(_enemy)
	_enemy.set_physics_process(false)
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)
	await _settle_clock()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_dodge_press_spawns_three_afterimages() -> void:
	var params := _player.feedback_params
	_player.verb_controller.resolve("dodge", {})

	await _wait_ms(2 * params.dodge_afterimage_interval_ms + _SLACK_MS)

	(
		assert_int(_telegraph().active_afterimage_count())
		. override_failure_message("a dodge draws the whole trail, not just its first frame")
		. is_equal(params.dodge_afterimage_count)
	)


## The trail spaces itself on `Time.get_ticks_msec()` but fades each image on a
## `Tween`, and this suite waits on a `SceneTreeTimer`: two engine-delta clocks
## against one wall clock. The frame after a stall can report the whole stall as
## delta, which fades the first image and finishes the wait with no wall time
## passed. In a full run that stall is the one the previous suite leaves behind
## (#257); here it is staged, and `before_test` settles the same way.
func test_a_dodge_after_a_stalled_frame_still_draws_the_whole_trail() -> void:
	var params := _player.feedback_params
	OS.delay_msec(_STALLED_FRAME_MS)
	await _settle_clock()
	_player.verb_controller.resolve("dodge", {})

	await _wait_ms(2 * params.dodge_afterimage_interval_ms + _SLACK_MS)

	(
		assert_int(_telegraph().active_afterimage_count())
		. override_failure_message("the wait finished on engine time, before the trail was due")
		. is_equal(params.dodge_afterimage_count)
	)


func test_afterimages_are_spawned_40ms_apart() -> void:
	var params := _player.feedback_params
	_player.verb_controller.resolve("dodge", {})

	await _wait_ms(2 * params.dodge_afterimage_interval_ms + _SLACK_MS)

	var stamps := _telegraph().active_afterimage_spawned_at_ms()
	assert_array(stamps).has_size(params.dodge_afterimage_count)
	for index in range(1, stamps.size()):
		var gap: int = int(stamps[index]) - int(stamps[index - 1])
		(
			assert_int(gap)
			. override_failure_message(
				(
					"afterimage %d landed %dms after its predecessor, not ~%dms"
					% [index, gap, params.dodge_afterimage_interval_ms]
				)
			)
			. is_between(
				params.dodge_afterimage_interval_ms - _EARLY_SLACK_MS,
				params.dodge_afterimage_interval_ms + _LATE_SLACK_MS
			)
		)


func test_each_afterimage_frees_itself_after_its_fade() -> void:
	var params := _player.feedback_params
	_player.verb_controller.resolve("dodge", {})

	await _wait_ms(
		(
			params.dodge_afterimage_fade_ms
			+ params.dodge_afterimage_interval_ms * params.dodge_afterimage_count
			+ 2 * _SLACK_MS
		)
	)

	(
		assert_int(_telegraph().active_afterimage_count())
		. override_failure_message("an afterimage that never frees itself is a leak, not a trail")
		. is_equal(0)
	)


func test_a_strike_does_not_spawn_a_dodge_afterimage() -> void:
	var params := _player.feedback_params
	_player.verb_controller.resolve("strike", {"target": _enemy, "shape": _STRIKE_SHAPE})

	await _wait_ms(2 * params.dodge_afterimage_interval_ms + _SLACK_MS)

	(
		assert_int(_telegraph().active_afterimage_count())
		. override_failure_message("the dodge channel must not answer a strike")
		. is_equal(0)
	)


func test_a_dodge_does_not_spawn_a_strike_arc() -> void:
	_player.verb_controller.resolve("dodge", {})

	await _wait_ms(_SLACK_MS)

	(
		assert_object(_telegraph().active_strike_arc())
		. override_failure_message("the strike channel must not answer a dodge")
		. is_null()
	)


func _telegraph() -> VerbTelegraphComponent:
	return _player.verb_telegraph_component


## Every case starts from a clock that is in step, whatever the suite before
## this one left banked. See `TestSupport.settle_engine_clock`.
func _settle_clock() -> void:
	await TestSupport.settle_engine_clock(self)


func _wait_ms(milliseconds: int) -> void:
	await get_tree().create_timer(milliseconds / 1000.0).timeout
