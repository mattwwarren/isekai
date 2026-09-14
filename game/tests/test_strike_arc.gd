extends GdUnitTestSuite

# Where the swing reached, drawn for exactly as long as the swing had. The arc
# is the attacker's own read of a strike — it spawns on the body that swung, not
# on the body that was hit, which is what keeps it apart from the white body
# flash `test_hit_feedback.gd` polices.
#
# A whiff still draws: knowing the swing went out and missed is the entire
# lesson a miss has to teach. Only a strike that never became a swing — one the
# gate refused — draws nothing, because there was no reach to report.

const _STRIKE_SHAPE := "sweep"
const _SLACK_MS := 60
## Long enough that the i-frame is still open when the swing resolves, so the
## whiff under test is a dodged swing rather than a race with the clock.
const _IFRAME_MS := 2000

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:test")) as EnemySquare
	add_child(_enemy)
	_enemy.set_physics_process(false)
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_landed_strike_spawns_a_red_tinted_arc_for_the_window() -> void:
	var params := _player.feedback_params
	var before_hp := _enemy.hp
	_strike()
	(
		assert_float(_enemy.hp)
		. override_failure_message("the strike has to land for this case to be about a landed one")
		. is_less(before_hp)
	)

	await _settle()

	var arc := _telegraph().active_strike_arc()
	(
		assert_object(arc)
		. override_failure_message("a landed swing has to leave an arc behind it")
		. is_not_null()
	)
	TestSupport.assert_color(
		self, arc.color, params.strike_arc_landed_color, "a landed swing's arc reads red"
	)

	await _wait_ms(_window_ms() + _SLACK_MS)

	(
		assert_object(_telegraph().active_strike_arc())
		. override_failure_message("the arc lives for the strike's own window_ms, not longer")
		. is_null()
	)


func test_a_whiffed_strike_spawns_a_white_arc() -> void:
	var params := _player.feedback_params
	# Dodged, not out of range: the gate still passes, so `_swing()` runs and
	# fails on the i-frame check — which is the only way to reach a post-gate
	# strike failure from a test.
	_enemy.open_iframes(_IFRAME_MS)
	var before_hp := _enemy.hp
	_strike()
	(
		assert_float(_enemy.hp)
		. override_failure_message("an i-framed target must not take the hit")
		. is_equal_approx(before_hp, 0.001)
	)

	await _settle()

	var arc := _telegraph().active_strike_arc()
	(
		assert_object(arc)
		. override_failure_message("a whiff is a reading too — the swing still went out")
		. is_not_null()
	)
	TestSupport.assert_color(
		self, arc.color, params.strike_arc_color, "a whiffed swing's arc stays untinted white"
	)
	(
		assert_float(arc.color.a)
		. override_failure_message("the arc is a trace over the fight, not a solid shape in it")
		. is_equal_approx(params.strike_arc_alpha, 0.001)
	)


func test_the_arc_points_toward_the_target() -> void:
	_enemy.global_position = _player.global_position + Vector2(0.0, 40.0)
	# Measured at the swing, not after the settle: the arc reports where the
	# strike reached at the moment it resolved, and both bodies keep being
	# stepped by physics across the frames the component needs to notice it.
	var toward := (_enemy.global_position - _player.global_position).normalized()
	_strike()

	await _settle()

	var arc := _telegraph().active_strike_arc()
	assert_object(arc).is_not_null()
	(
		assert_vector(arc.direction)
		. override_failure_message("the arc has to point where the swing actually reached")
		. is_equal_approx(toward, Vector2(0.001, 0.001))
	)
	(
		assert_vector(_player.last_strike_direction)
		. override_failure_message("the arc must read the same breadcrumb the swing stamped")
		. is_equal_approx(toward, Vector2(0.001, 0.001))
	)


func test_the_arc_radius_and_span_match_the_spec() -> void:
	var params := _player.feedback_params
	_strike()

	await _settle()

	var arc := _telegraph().active_strike_arc()
	assert_object(arc).is_not_null()
	assert_float(arc.radius_px).is_equal_approx(params.strike_arc_radius_px, 0.001)
	assert_float(arc.degrees).is_equal_approx(params.strike_arc_degrees, 0.001)


## The arc reports where a swing reached, so a press that never became a swing
## has nothing to report. A target-less strike fails `_gate()`'s range check
## before `_apply()` runs — the same construction that keeps a gated social verb
## from drawing a ring.
func test_a_target_less_strike_gate_failure_spawns_no_arc() -> void:
	var event: Dictionary = _player.verb_controller.resolve("strike", {})
	assert_str(event["outcome"]).is_equal("fail")

	await _settle()

	(
		assert_object(_telegraph().active_strike_arc())
		. override_failure_message("a refused press is not a swing, so it draws no reach")
		. is_null()
	)


func test_a_second_strike_replaces_the_first_arc_rather_than_stacking() -> void:
	_strike()
	await _settle()
	assert_int(_live_arc_count()).is_equal(1)

	_strike()
	await _settle()

	(
		assert_int(_live_arc_count())
		. override_failure_message("a second swing takes the arc over, it does not stack a new one")
		. is_equal(1)
	)


## The cooldown and the pool are cleared first because what is under test is the
## arc, not the gate — a second press inside strike's 420ms cooldown would be
## refused before it ever became a swing.
func _strike() -> void:
	_player.cooldowns.clear()
	_player.stamina_component.reset()
	_player.verb_controller.resolve("strike", {"target": _enemy, "shape": _STRIKE_SHAPE})


func _telegraph() -> VerbTelegraphComponent:
	return _player.verb_telegraph_component


func _window_ms() -> int:
	return _player.verb_controller.verb_params.strike.window_ms


## Counted off the component's own children rather than through
## `active_strike_arc()`, which reports one node by construction and so could
## never observe a second one stacking behind it.
func _live_arc_count() -> int:
	var count := 0
	for child in _telegraph().get_children():
		if child is StrikeArc and not child.is_queued_for_deletion():
			count += 1
	return count


## Three frames, the same wait `test_hit_feedback.gd` uses and for the same
## reason: `VerbTelegraphComponent` diffs the breadcrumb in its own `_process`,
## which runs after the actor's, so a verb resolved between frames is noticed on
## the next tick and drawn on the one after it. A single frame is a race the
## suite happens to win about half the time.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _wait_ms(milliseconds: int) -> void:
	await get_tree().create_timer(milliseconds / 1000.0).timeout
