extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func test_block_and_section_cost() -> void:
	for condition in ["always", "reached"]:
		var sim := PracticeResolver.new(Practice.active(Practice.BROKEN, true))
		var result := S.play(sim, S.route(condition))
		var starts := S.own(result, "start")
		var paid: bool = condition == "always"
		assert_array(S.column(starts, "tick")).is_equal(
			[0, 700, 980, 1330] if paid else [0, 700, 980]
		)
		assert_array(S.column(starts, "cost")).is_equal(
			[15.0, 0.0, 15.0, 0.0] if paid else [15.0, 0.0, 0.0]
		)
		assert_str(starts.back().kind).is_equal("wait")
		assert_int(S.own(result, "skip").size()).is_equal(0 if paid else 1)
		assert_array(S.column(S.own(result, "rung"), "outcome")).is_equal(["stumble"])
		var step: Dictionary = S.own(result, "arrival")[0]
		assert_str(step.reason).is_equal("Occupied")
		assert_int(step.tick).is_equal(980)
		assert_vector(step.position).is_equal(Vector2.ZERO)
		assert_vector(starts[2].position).is_equal(Vector2.ZERO)
		assert_float(result.state.hp.A).is_equal(10.0)
		assert_float(result.state.hp.B).is_equal(0.0 if paid else 10.0)


func test_seventy_ticks_owed() -> void:
	var sim := PracticeResolver.new(Practice.active(Practice.APPROACH, true))
	var first := S.play(sim, [WAIT, WAIT, WAIT, WAIT, S.strike("A")])
	assert_int(first.state.ready - first.state.tick).is_equal(70)
	assert_int(first.state.strikes).is_equal(1)
	assert_int(first.state.cycles).is_zero()
	assert_int(S.own(first, "impact")[0].tick).is_equal(1260)
	var second := S.play(sim, [WAIT])
	assert_int(S.own(second, "complete")[0].tick).is_equal(1470)
	assert_int(S.own(second, "start")[0].tick).is_equal(1470)
	assert_int(second.state.cycles).is_equal(1)
	assert_array(S.own(second, "impact")).is_empty()


func test_due_at_close_and_paid_impact_carried_once() -> void:
	for due in [1400, 1401]:
		var state := Practice.active(Practice.APPROACH, true)
		state.ready = due - 140
		state.carry = {
			"kind": "wait",
			"start": -1,
			"end": state.ready,
			"ordinal": 1,
			"from": Vector2.ZERO,
			"to": Vector2.ZERO
		}
		var sim := PracticeResolver.new(state)
		var before := sim.snapshot()
		var request := Practice.chart(before, [S.strike("A")])
		var first := sim.resolve(before, request)
		assert_int(S.own(first, "impact").size()).is_equal(1 if due == 1400 else 0)
		var second := S.play(sim, [WAIT])
		assert_dict(sim.resolve(before, request)).is_equal(first)
		assert_array(S.column(S.own(first, "impact") + S.own(second, "impact"), "tick")).is_equal(
			[due]
		)
		assert_array(S.column(S.own(second, "start"), "cost")).is_equal([0.0])


func test_delayed_tail_precedes_new_chart() -> void:
	var sim := PracticeResolver.new(Practice.active(Practice.BROKEN, true))
	var first := S.play(sim, [S.strike("A"), WAIT, WAIT, WAIT, WAIT])
	assert_int(first.state.ready).is_equal(1820)
	var second := S.play(sim, [WAIT])
	assert_array(S.column(S.own(second, "start"), "tick")).is_equal([1540, 1820])
	assert_int(second.state.ordinal).is_equal(6)


func test_locked_spans_and_clear_drain_recovery() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.hp = {"A": 10.0}
	state.positions = {"A": state.positions.A}
	state.seed = S.seed_for({"you:2:A": "none"}, 2)
	state.ready = 2800
	state.carry = {
		"kind": "wait",
		"start": -1,
		"end": 2800,
		"ordinal": 1,
		"from": Vector2.ZERO,
		"to": Vector2.ZERO
	}
	var sim := PracticeResolver.new(state)
	assert_int(sim.snapshot().tick).is_equal(2800)
	var result := S.play(sim, [S.strike("A"), WAIT, WAIT, WAIT, S.strike("A")])
	assert_str(result.state.terminal).is_equal("clear")
	assert_int(result.state.cycles).is_equal(2)
	assert_str(S.own(result, "impact").back().reason).is_equal("Already down")
	assert_dict(result.state.carry).is_empty()
	assert_bool(S.play(sim, [WAIT]).valid).is_false()


func test_stumble_shifts_start_onto_close_and_never_repays() -> void:
	var state := Practice.active(Practice.BROKEN, true)
	# A is the third strike. Neither empty place changes the pressure.
	state.seed = S.seed_for({"you:3:A": "counter"})
	var sim := PracticeResolver.new(state)
	var air := S.point(Vector2(0, 64))
	var first := S.play(sim, [air, air, S.strike("A"), WAIT])
	assert_array(S.column(S.own(first, "start"), "tick")).is_equal([0, 350, 700, 1400])
	assert_int(first.state.carry.end).is_equal(1680)
	assert_int(first.state.cycles).is_equal(3)
	var next := S.play(sim, [WAIT])
	assert_array(S.column(S.own(next, "start"), "tick")).is_equal([1680])
	assert_array(S.own(next, "rung")).is_empty()
	assert_int(next.state.strikes).is_equal(3)


func test_late_skip_does_not_drop_fresh_chart() -> void:
	var state := Practice.active(Practice.BROKEN, true)
	state.seed = S.seed_for({"you:3:A": "counter"})
	var sim := PracticeResolver.new(state)
	var route := S.route("reached")
	route.pop_back()
	var first := S.play(sim, [WAIT, WAIT] + route)
	assert_int(first.state.carry.end).is_equal(1540)
	assert_int(first.state.locked.size()).is_equal(1)
	var next := S.play(sim, [WAIT])
	assert_int(S.own(next, "skip")[0].tick).is_equal(1540)
	assert_int(S.own(next, "start")[0].tick).is_equal(1540)
	assert_str(S.own(next, "start")[0].kind).is_equal("wait")
