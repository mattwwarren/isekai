extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _compare(
	left: PracticeResolver, right: PracticeResolver, actions: Array, through: int
) -> Array:
	var pairs := []
	var arenas := []
	var holds := []
	for sim in [left, right]:
		var view: Dictionary = sim.snapshot()
		var decisions := []
		for intents in [actions, [S.strike("D")], [S.strike("unknown")]]:
			decisions.append(sim.preview(view, Practice.chart(view, intents)))
		var facts := PracticeWitness.pilot(view)
		assert_bool(facts.has("fixture") or facts.has("seed")).is_false()
		for policy in ["nearest", "intercept"]:
			decisions.append(PracticePilot.choose(facts, [], policy))
		var result := S.play(sim, actions)
		assert_bool(result.valid).is_true()
		var prefix: Array = result.trace.filter(func(row): return row.tick <= through)
		var arena := PracticeArena.new()
		arena.size = Vector2(460, 290)
		arena.reset(view)
		var hold := QuickControls.new()
		hold.begin("key", KEY_UP, Vector2i.UP, view.player)
		arena.landed.connect(hold.observe)
		arena.play(result.trace, view.tick, result.state.tick, view.pace)
		arenas.append(arena)
		holds.append(hold)
		for policy in ["nearest", "intercept"]:
			decisions.append(PracticePilot.choose(facts, prefix, policy))
		pairs.append([view, decisions, prefix, result])
	assert_array(pairs[0].slice(0, 3)).is_equal(pairs[1].slice(0, 3))
	for step in 10:
		for arena: PracticeArena in arenas:
			arena._process(through / 10000.0 / pairs[0][0].pace)
		assert_float(arenas[0].elapsed_tick()).is_equal(arenas[1].elapsed_tick())
		assert_float(arenas[0]._rate).is_equal(arenas[1]._rate)
		assert_bool(arenas[0]._camera == arenas[1]._camera).is_true()
		assert_dict(arenas[0]._positions).is_equal(arenas[1]._positions)
		assert_array(arenas[0]._flashes).is_equal(arenas[1]._flashes)
		for id in ["A", "B", "C", "D"]:
			var point: Vector2 = arenas[0].badge_rect(id).get_center()
			assert_str(arenas[0]._pick_at(point)).is_equal(arenas[1]._pick_at(point))
		assert_str(holds[0].reason).is_equal(holds[1].reason)
	for arena in arenas:
		arena.free()
	return [pairs[0][3], pairs[1][3]]


func test_unseen_position_whole_window() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.positions.D = Vector2(700, 0)
	var left := PracticeResolver.new(state)
	state.positions.D = Vector2(800, 0)
	var right := PracticeResolver.new(state)
	var results := _compare(left, right, [S.strike("A")], 1400)
	assert_dict(results[0]).is_equal(results[1])
	assert_bool(left._state.positions.D != right._state.positions.D).is_true()


func test_private_queue_and_enemy_without_sight() -> void:
	var state := Practice.active(Practice.FLANK)
	state.positions.D = Vector2(700, 0)
	var left := PracticeResolver.new(state)
	var right := PracticeResolver.new(state)
	assert_bool(PracticeWitness.opponent(state, "D").has("player")).is_false()
	assert_array(S.column(left._charts.D, "kind")).is_equal(["wait", "wait"])
	right._charts.D[0] = {"kind": "step", "direction": Vector2i.UP, "ticks": 173}
	var results := _compare(left, right, [WAIT], 1400)
	assert_dict(results[0]).is_equal(results[1])
	assert_vector(right._state.positions.D).is_equal(Vector2(700, -32))
	# A noticed foe's second order only becomes public when it begins.
	var duel := Practice.active(Practice.DUEL)
	var attack := PracticeResolver.new(duel)
	var idle := PracticeResolver.new(duel)
	idle._charts.A[1] = WAIT
	var reserve := {
		"kind": "reserve",
		"span": 1400,
		"response": "parry",
		"repeat": false,
		"prefer": Vector2i.ZERO
	}
	var pair := _compare(attack, idle, [reserve], 139)
	assert_str(S.rows(pair[0], "cue")[0].striker).is_equal("A")
	assert_array(S.rows(pair[1], "cue")).is_empty()


func test_future_draw_changes_only_on_error() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	var left := PracticeResolver.new(state)
	state.seed = 29
	var right := PracticeResolver.new(state)
	var results := _compare(left, right, [S.strike("A").merged({"push": true})], 111)
	assert_str(S.own(results[0], "impact")[0].outcome).is_equal("hit")
	assert_str(S.own(results[1], "impact")[0].outcome).is_equal("deflected")
	for result in results:
		for row in result.trace:
			for key in ["seed", "error_roll", "deflect", "misstep", "recognized", "cues", "claim"]:
				assert_bool(row.has(key)).is_false()


func test_sight_acquisition_has_no_private_history() -> void:
	var state := Practice.active(Practice.FLANK)
	var left := PracticeResolver.new(state)
	state.positions.D = Vector2(144, 0)
	var results := _compare(left, PracticeResolver.new(state), [WAIT], 699)
	var seen: Dictionary = S.rows(results[0], "sight").filter(func(r): return r.actor == "D")[0]
	assert_int(seen.tick).is_equal(700)
	assert_vector(seen.position).is_equal(Vector2(80, 0))
	for row in results[0].trace:
		if row.actor == "D":
			assert_int(row.tick).is_greater_equal(700)
			assert_int(row.start).is_greater_equal(700)
			assert_int(row.ordinal).is_zero()


func test_felt_blow_is_anonymous() -> void:
	var state := Practice.active(Practice.APPROACH)
	state.sight = 20.0
	var result := S.play(PracticeResolver.new(state), [WAIT])
	var hits := S.rows(result, "impact")
	assert_bool(hits.is_empty()).is_false()
	for hit in hits:
		assert_str(hit.actor).is_equal("unseen")
		assert_vector(hit.position).is_equal(Vector2.ZERO)
		assert_str(hit.target).is_equal("you")
		assert_bool(hit.has("aim") or hit.has("reach")).is_false()
		assert_float(hit.damage).is_greater(0.0)


func test_snapshots_carry_and_locked_marks_are_projected() -> void:
	for state: Dictionary in [
		Practice.snapshot(),
		Practice.wave(),
		Practice.comparison(Practice.SOLO, Practice.STARTER).state
	]:
		assert_bool(state.has("seed")).is_false()
		var sim := PracticeResolver.new(state)
		sim._state.private = 42
		assert_dict(sim.snapshot()).is_equal(state)
	var state := Practice.active(Practice.APPROACH, true)
	state.positions.D = Vector2(700, 0)
	state.carry = {
		"kind": "step",
		"ordinal": 1,
		"from": Vector2.ZERO,
		"to": Vector2.DOWN * 32,
		"start": -10,
		"end": 270,
		"direction": Vector2i.DOWN,
		"recognized": {"D": 44},
		"misstep": true
	}
	var sim := PracticeResolver.new(state)
	sim._defense.openings[["you", "D"]] = 450
	sim._charts.you = [
		S.strike("A").merged({"last": state.positions.A, "cues": {"D": 123}, "window": 0})
	]
	var view := sim.snapshot()
	assert_bool(view.openings.has("D")).is_false()
	assert_bool(view.locked[0].has("cues")).is_false()
	assert_bool(view.carry.has("recognized") or view.carry.has("misstep")).is_false()
	assert_bool(sim._state.carry.has("misstep")).is_true()
