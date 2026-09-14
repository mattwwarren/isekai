extends GdUnitTestSuite

# Acceptance criterion 3: the scripted play driver, with one fixture skill
# granted at start, shows a different outcome for the same input schedule than
# with none.
#
# `game/tools/play/play_driver.gd` itself presses real `Input` actions and needs
# a display, so D-TEST's headless CI gate cannot run it. This mirrors its
# dodge/strike beats by calling `VerbController.request_verb` directly — the same
# authority entry point the input layer reaches — and asserts on the `EventSink`
# streams rather than on frames, which is strictly stronger evidence than an
# eyeballed capture.
#
# The divergence is a real outcome change, not just a breadcrumb: the fixture
# skill widens `verb.strike.range`, and the enemy stands at a distance only the
# widened reach covers.

## Beyond base `verb_params.strike.range` (64px), inside the widened reach.
const STRIKE_GAP_PX := 100.0
const RANGE_WIDENING_PX := 100.0
## `play_driver.gd`'s own opening beats, reduced to the verbs that reach the
## authority: three dodges (which is also `dodge_burst`'s count) then a strike.
const SCHEDULE := ["dodge", "dodge", "dodge", "strike"]


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _reaching_skill() -> Dictionary:
	return (
		TestSupport
		. make_skill(
			{
				"id": "skill:long-reach",
				"proficiency": 100.0,
				"effects":
				[
					{
						"target": "verb.strike.range",
						"op": "add",
						"value": RANGE_WIDENING_PX,
						"when": null,
						"duration": "instant",
					}
				],
			}
		)
	)


## Runs SCHEDULE for one actor and returns the events it emitted, in order.
## `at` keeps the two runs' bodies apart so neither run's peers are the other's.
func _run_schedule(actor_id: String, at: Vector2) -> Array:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	add_child(player)
	player.global_position = at
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("%s:mark" % actor_id))
	add_child(enemy)
	var gap := STRIKE_GAP_PX + player.half_extent() + enemy.half_extent()
	enemy.global_position = at + Vector2(gap, 0.0)

	for verb in SCHEDULE:
		var aim := {"shape": "swing", "target": enemy} if verb == "strike" else {}
		player.verb_controller.request_verb(verb, aim)

	var emitted: Array = []
	for event: Dictionary in EventSink.events():
		if event["actor"] == actor_id:
			emitted.append(event)
	return emitted


func _outcomes(events: Array) -> Array:
	var out: Array = []
	for event: Dictionary in events:
		out.append("%s/%s" % [str(event["verb"]), str(event["outcome"])])
	return out


func test_the_same_schedule_diverges_once_a_skill_is_granted() -> void:
	var ungranted := _run_schedule("player:bare", Vector2.ZERO)

	SkillLedger.apply_grant("player:skilled", _reaching_skill())
	var granted := _run_schedule("player:skilled", Vector2(0.0, 2000.0))

	assert_array(ungranted).has_size(SCHEDULE.size())
	assert_array(granted).has_size(SCHEDULE.size())
	(
		assert_array(_outcomes(granted))
		. override_failure_message(
			(
				"the same schedule must resolve differently with a skill granted: bare=%s skilled=%s"
				% [str(_outcomes(ungranted)), str(_outcomes(granted))]
			)
		)
		. is_not_equal(_outcomes(ungranted))
	)


func test_without_the_grant_the_strike_falls_short() -> void:
	var events := _run_schedule("player:bare", Vector2.ZERO)

	(
		assert_str(str(events[-1]["outcome"]))
		. override_failure_message("%.0fpx is outside the base 64px strike reach" % STRIKE_GAP_PX)
		. is_equal("fail")
	)


func test_with_the_grant_the_widened_reach_lands_the_same_strike() -> void:
	SkillLedger.apply_grant("player:skilled", _reaching_skill())

	var events := _run_schedule("player:skilled", Vector2.ZERO)

	assert_str(str(events[-1]["outcome"])).is_equal("success")
	(
		assert_array(events[-1]["skills_fired"])
		. override_failure_message("the strike is the resolution dodge_burst completes behind")
		. contains_exactly(["skill:long-reach"])
	)
