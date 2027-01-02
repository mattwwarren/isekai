extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const PASS := {"kind": "step", "direction": Vector2i.RIGHT, "pass": true}
const WAIT := {"kind": "wait"}
const GAP := "gap-3"
const SEALED := "sealed-3"


func test_fast_pass_clears_before_the_guard_can_close() -> void:
	var sim := PracticeResolver.new(Practice.active(GAP, true))
	var before := sim.snapshot()
	var view := sim.preview(before, Practice.chart(before, [PASS]))
	assert_bool(view.valid).is_true()
	assert_vector(view.marks[0].to).is_equal(Vector2(64, 0))
	assert_int(view.ready).is_equal(560)
	var result := S.play(sim, [PASS])
	assert_vector(result.state.player).is_equal(Vector2(64, 0))
	assert_vector(result.state.positions.A).is_equal(Vector2(40, 8))
	assert_float(S.own(result, "start")[0].cost).is_zero()
	assert_array(S.column(S.own(result, "arrival"), "tick")).is_equal([560])


func test_swept_body_clips_even_when_center_and_endpoints_are_free() -> void:
	for y in [0, -23, 23]:
		var state := Practice.active(SEALED, true)
		state.obstacles.wall = Vector2(40, y)
		var result := S.play(PracticeResolver.new(state), [PASS])
		assert_vector(result.state.player).is_equal(Vector2(16, 0))
		assert_str(S.own(result, "arrival")[0].outcome).is_equal("blocked")
	var near := Practice.active(SEALED)
	near.obstacles.nearer = Vector2(30, 5)
	assert_vector(S.play(PracticeResolver.new(near), [PASS]).state.player).is_equal(Vector2(6, 0))


func test_first_reach_before_at_and_after_clearance() -> void:
	for reach in [839, 840, 841]:
		var state := Practice.active(GAP)
		state.speed = 700.0 / (2 * (reach - 490))
		var result := S.play(PracticeResolver.new(state), [PASS])
		var row: Dictionary = S.own(result, "arrival")[0]
		assert_int(row.tick).is_equal(840)
		assert_int(row.ready).is_equal(840)
		assert_str(row.reason).is_equal("Contested" if reach <= 840 else "")
		if reach <= 840:
			assert_int(row.intercept).is_equal(reach)
		assert_vector(row.position).is_equal(Vector2(16 if reach <= 840 else 64, 0))
		assert_float(absf(row.position.x - result.state.positions.A.x)).is_equal(24.0)
		assert_int(S.rows(result, "arrival").back().tick).is_equal(2 * reach - 490)


func test_intercept_requires_perception_readiness_and_a_free_step() -> void:
	for change in ["blind", "slow", "busy", "dead", "blocked", "brief"]:
		var state := Practice.active(GAP)
		var phases := {}
		match change:
			"blind":
				state.notice = 0.0
			"slow":
				state.speed = 0.5
			"busy", "brief":
				phases.A = {
					"kind": "wait",
					"start": -1,
					"end": 491 if change == "busy" else 100,
					"from": state.positions.A,
					"to": state.positions.A,
					"ordinal": 1
				}
			"dead":
				state.hp.A = 0.0
				state.hp.C = 10.0
				state.positions.C = Vector2(200, 0)
			"blocked":
				state.speed = 2.0
				state.obstacles.extra = Vector2(60, 25)
		var result := S.play(PracticeResolver.new(state, phases), [PASS])
		assert_vector(result.state.player).is_equal(Vector2(16 if change == "brief" else 64, 0))
	for until in [100, 491]:
		var delayed := PracticeResolver.new(Practice.active(GAP))
		delayed._defense.stagger.A = until
		var outcome := S.play(delayed, [PASS])
		var guard := S.rows(outcome, "start").filter(func(r): return r.actor == "A")
		assert_int(guard[0].tick).is_equal(maxi(490, until))
		assert_vector(outcome.state.player).is_equal(Vector2(16 if until == 100 else 64, 0))


func test_failure_skips_conditional_rebases_and_carries_once() -> void:
	var actions := [PASS, WAIT.merged({"section": "reached"}), WAIT.merged({"section": "always"})]
	var result := S.play(PracticeResolver.new(Practice.active(GAP)), actions)
	assert_array(S.column(S.own(result, "skip"), "tick")).is_equal([840])
	assert_vector(S.own(result, "start").back().position).is_equal(Vector2(16, 0))
	var sim := PracticeResolver.new(Practice.active(GAP))
	var state := sim.snapshot()
	var chart := Practice.chart(state, [WAIT, WAIT, WAIT, PASS])
	var first := sim.resolve(state, chart)
	assert_dict(sim.resolve(state, chart)).is_equal(first)
	assert_bool(first.state.carry["pass"]).is_true()
	assert_int(first.state.ready).is_equal(1680)
	var next := S.play(sim, [PASS])
	assert_array(S.column(S.own(next, "arrival"), "tick")).is_equal([1680, 2520])
	assert_str(S.own(next, "arrival")[0].reason).is_equal("Contested")
	assert_vector(next.state.player).is_equal(Vector2(16, 0))
	assert_str(S.own(next, "arrival")[1].outcome).is_equal("blocked")


func test_pass_is_explicit_and_preview_ignores_private_occupancy() -> void:
	var initial := Practice.active(GAP)
	initial.sight = 1.0
	var sim := PracticeResolver.new(initial)
	var state := sim.snapshot()
	for invalid in [
		PASS.merged({"pass": 1}, true),
		PASS.merged({"pass": false}, true),
		PASS.merged({"direction": Vector2i.LEFT}, true),
		WAIT.merged({"pass": true}),
		PASS.merged({"landing": Vector2.ZERO})
	]:
		assert_bool(S.play(sim, [invalid]).valid).is_false()
		assert_dict(sim.snapshot()).is_equal(state)
	assert_bool(S.play(PracticeResolver.new(Practice.active()), [PASS]).valid).is_false()
	var chart := Practice.chart(state, [PASS])
	initial.obstacles.hidden = Vector2(42, 0)
	var hidden := PracticeResolver.new(initial)
	assert_dict(hidden.snapshot()).is_equal(state)
	assert_dict(hidden.preview(state, chart)).is_equal(sim.preview(state, chart))
	var stop: Dictionary = S.own(sim.resolve(state, chart), "arrival")[0]
	assert_str(stop.reason).is_equal("Stopped")
	assert_bool(stop.has("intercept")).is_false()
	var reversed := PracticeResolver.new(Practice.active(GAP))
	var forward := PracticeResolver.new(Practice.active(GAP))
	for instance in [forward, reversed]:
		instance._charts.you.append(PASS)
		instance._start_due([])
		instance._state.tick = 490
		instance._settle([])
		instance._start_due([])
	reversed._pending = {"A": reversed._pending.A, "you": reversed._pending.you}
	for instance in [forward, reversed]:
		instance._state.tick = 840
		instance._settle([])
	assert_vector(reversed._state.player).is_equal(Vector2(16, 0))
	assert_vector(forward._state.player).is_equal(reversed._state.player)
