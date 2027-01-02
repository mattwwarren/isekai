extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const EARLY := "crossing-early-3"
const LATE := "crossing-late-3"
const PULL := {"kind": "strike", "target": "A", "pull": true}
const WAIT := {"kind": "wait"}


func test_early_sighting_stops_paid_swing_without_contact() -> void:
	var state := Practice.active(EARLY)
	var result := S.play(PracticeResolver.new(state), [PULL])
	assert_bool(result.valid).is_true()
	assert_array(S.column(S.own(result, "start"), "cost")).is_equal([15.0])
	var observations := S.own(result, "pull")
	assert_array(S.column(observations, "tick")).is_equal([278])
	assert_str(observations[0].outcome).is_equal("pulled")
	assert_vector(observations[0].position).is_equal(Vector2(32, 0))
	assert_int(observations[0].end).is_equal(700)
	for phase in ["release", "impact", "opening"]:
		assert_array(S.own(result, phase)).is_empty()
	assert_array(S.rows(result, "reaction")).is_empty()
	assert_dict(result.state.hp).is_equal(state.hp)
	assert_int(result.state.impacts).is_zero()
	assert_int(result.state.cycles).is_equal(1)
	assert_array(S.column(S.own(result, "complete"), "tick")).is_equal([700])
	state.positions.B = Vector2(32, 0)
	var immediate := S.play(PracticeResolver.new(state), [PULL])
	assert_array(S.column(S.own(immediate, "pull"), "tick")).is_equal([0])
	assert_int(S.own(immediate, "start")[0].index).is_less(S.own(immediate, "pull")[0].index)


func test_release_and_impact_are_both_too_late() -> void:
	for tick in [279, 280]:
		var state := Practice.active(LATE)
		var sim := PracticeResolver.new(state)
		if tick == 279:
			sim._charts.B[0].ticks = tick
		var result := S.play(sim, [PULL])
		assert_array(S.column(S.own(result, "pull"), "tick")).is_equal([tick])
		assert_str(S.own(result, "pull")[0].outcome).is_equal("too late")
		assert_array(S.column(S.own(result, "release"), "tick")).is_equal([279])
		var hit: Dictionary = S.own(result, "impact")[0]
		assert_int(hit.tick).is_equal(280)
		assert_str(hit.target).is_equal("B")
		assert_str(hit.intended).is_equal("A")
		assert_float(hit.damage).is_equal(12.0)
		assert_float(result.state.hp.B).is_zero()
		assert_float(result.state.hp.A).is_equal(state.hp.A)


func test_place_unmarked_and_only_visible_reachable_first_friend() -> void:
	var state := Practice.active(EARLY)
	var ordinary := S.play(PracticeResolver.new(state), [S.strike("A")])
	assert_array(S.own(ordinary, "pull")).is_empty()
	assert_str(S.own(ordinary, "impact")[0].target).is_equal("B")
	var place := S.point(Vector2(72, 0)).merged({"pull": true})
	(
		assert_array(S.column(S.own(S.play(PracticeResolver.new(state), [place]), "pull"), "tick"))
		. is_equal([278])
	)
	for change in ["off", "wall", "dead", "far", "behind", "blind"]:
		var altered := state.duplicate(true)
		match change:
			"off":
				altered.positions.B = Vector2(32, 32)
			"wall":
				altered.obstacles.post = Vector2(16, 0)
			"dead":
				altered.hp.B = 0.0
			"far":
				altered.positions.B = Vector2(120, -32)
			"behind":
				altered.positions.A = Vector2(30, 0)
				altered.positions.B = Vector2(60, -32)
			"blind":
				altered.sight = 20.0
		var result := S.play(PracticeResolver.new(altered), [place])
		assert_bool(result.valid).is_true()
		assert_array(S.own(result, "pull")).is_empty()
		assert_int(S.own(result, "impact").size()).is_equal(1)


func test_pulled_carry_keeps_payment_refill_ordinal_and_recovery() -> void:
	var state := Practice.active(EARLY)
	var crossing := {
		"kind": "step",
		"ordinal": 1,
		"from": state.positions.B,
		"to": Vector2(32, 0),
		"start": -1,
		"end": 1398
	}
	var sim := PracticeResolver.new(state, {"B": crossing})
	var before := sim.snapshot()
	var chart := Practice.chart(before, [WAIT, WAIT, WAIT, WAIT, PULL])
	var first := sim.resolve(before, chart)
	assert_dict(sim.resolve(before, chart)).is_equal(first)
	var start: Dictionary = S.own(first, "start").back()
	assert_int(start.tick).is_equal(1120)
	assert_float(start.body).is_equal(135.0)
	assert_int(start.ordinal).is_equal(5)
	assert_float(first.state.body).is_equal_approx(136.68, 0.001)
	assert_str(first.state.carry.phase).is_equal("recovery")
	assert_bool(first.state.carry.has("impact")).is_false()
	assert_int(first.state.ready).is_equal(1820)
	var next := S.play(sim, [WAIT])
	assert_array(S.column(S.own(next, "complete"), "ordinal")).is_equal([5])
	assert_array(S.column(S.own(next, "start"), "tick")).is_equal([1820])
	assert_array(S.own(next, "impact")).is_empty()
	state.body = 0.0
	var poor := S.play(PracticeResolver.new(state), [PULL])
	assert_array(S.own(poor, "pull")).is_empty()
	assert_str(S.own(poor, "impact")[0].outcome).is_equal(Practice.SHORTFALL)
	assert_int(S.own(poor, "complete")[0].tick).is_equal(700)


func test_pull_envelope_hidden_world_and_permutation() -> void:
	var initial := Practice.active(EARLY)
	var sim := PracticeResolver.new(initial)
	var state := sim.snapshot()
	for invalid in [
		PULL.merged({"tick": 0}),
		PULL.merged({"pull": 1}, true),
		PULL.merged({"pull": false}, true),
		PULL.merged({"point": Vector2.ZERO}),
		WAIT.merged({"pull": true}),
		S.point(Vector2.INF).merged({"pull": true})
	]:
		assert_bool(S.play(sim, [invalid]).valid).is_false()
		assert_dict(sim.snapshot()).is_equal(state)
	assert_bool(S.play(PracticeResolver.new(Practice.active()), [PULL]).valid).is_false()
	var reversed := PracticeResolver.new(S.reverse_rank(initial))
	assert_dict(S.play(sim, [PULL])).is_equal(S.play(reversed, [PULL]))
	initial.sight = 1.0
	var hidden := PracticeResolver.new(initial)
	initial.positions.B = Vector2(150, -32)
	var changed := PracticeResolver.new(initial)
	var chart := Practice.chart(
		hidden.snapshot(), [S.point(Vector2.UP * 60).merged({"pull": true})]
	)
	assert_dict(hidden.snapshot()).is_equal(changed.snapshot())
	assert_dict(hidden.preview(hidden.snapshot(), chart)).is_equal(
		changed.preview(changed.snapshot(), chart)
	)
	assert_dict(hidden.resolve(hidden.snapshot(), chart)).is_equal(
		changed.resolve(changed.snapshot(), chart)
	)


func test_friend_neither_holds_clear_nor_joins_hostile_counter() -> void:
	var state := Practice.active(EARLY, true)
	var result := S.play(PracticeResolver.new(state), [S.strike("A")])
	assert_str(result.state.terminal).is_equal("clear")
	assert_int(result.state.tick).is_equal(350)
	assert_float(result.state.hp.B).is_greater(0)
	(
		assert_array(
			S.rows(result, "start").filter(func(r): return r.actor == "B" and r.kind == "strike")
		)
		. is_empty()
	)
	state.positions.A = Vector2(120, 0)
	var sim := PracticeResolver.new(state)
	var view := sim.snapshot()
	assert_int(sim.preview(view, Practice.chart(view, [WAIT])).exposure).is_zero()
	state = Practice.active(EARLY)
	state.hp.C = 10.0
	state.positions.C = Vector2(0, 60)
	for counter in ["A", "B"]:
		# Keep B in reach but off the ray for A's counter.
		state.positions.B = Vector2(32, 32 if counter == "A" else -32)
		var found := false
		for candidate in range(1, 500):
			state.seed = candidate
			var attempt := S.play(PracticeResolver.new(state), [S.strike("A")])
			var rungs := S.own(attempt, "rung")
			if rungs.is_empty():
				continue
			var reaction: Dictionary = S.rows(attempt, "reaction")[0]
			assert_str(reaction.actor).is_equal(counter)
			assert_float(reaction.cost).is_equal(Practice.PARAMS.parry.cost)
			assert_str(rungs[0].outcome).is_equal(Clash.TURNED if counter == "A" else Clash.STUMBLE)
			assert_int(rungs[0].delay).is_equal(0 if counter == "A" else 700)
			found = true
			break
		assert_bool(found).is_true()
