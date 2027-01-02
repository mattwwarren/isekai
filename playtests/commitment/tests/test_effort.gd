extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}
const BACK := {"kind": "step", "direction": Vector2i.DOWN}
const RIGHT := {"kind": "step", "direction": Vector2i.RIGHT}
const BAR := {
	"kind": "reserve", "span": 700, "response": "parry", "prefer": Vector2i.ZERO, "repeat": false
}


func _push(action: Dictionary) -> Dictionary:
	return action.merged({"push": true})


func _burst(order := "DEFCG") -> Array:
	var actions := []
	for id in order:
		actions.append(_push(S.strike(id)))
	return actions


func test_comfortable_by_omission() -> void:
	for fast in [false, true]:
		var sim := PracticeResolver.new(Practice.wave(fast))
		var result := S.play(sim, [S.strike("D"), BACK])
		assert_array(S.column(S.own(result, "start"), "cost")).is_equal([15.0, 0.0])
		assert_array(S.column(S.own(result, "start"), "end")).is_equal(
			[350, 630] if fast else [700, 1120]
		)
		assert_array(S.own(result, "debt")).is_empty()
		assert_int(result.state.strain).is_zero()


func test_intent_only_and_atomic() -> void:
	var sim := PracticeResolver.new(Practice.active())
	var initial := sim.snapshot()
	for action in [WAIT, BAR, BACK, S.strike("A")]:
		for field in [
			{"push": false},
			{"push": 1},
			{"push": "true"},
			{"duration": 1},
			{"result": "hit"},
			{"debt": 0},
			{"push": true}
		]:
			if field.get("push") is bool and field.push and action.kind in ["strike", "step"]:
				continue
			var bad := S.play(sim, [WAIT, action.merged(field)])
			assert_bool(bad.valid).is_false()
			assert_array(bad.trace).is_empty()
			assert_dict(sim.snapshot()).is_equal(initial)
			assert_dict(sim._receipts).is_empty()


func test_preview_does_not_read_draws() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	var sim := PracticeResolver.new(state)
	state.seed = 29
	var other := PracticeResolver.new(state)
	var before := sim.snapshot()
	var chart := Practice.chart(before, _burst("A"))
	var estimate := sim.preview(before, chart)
	var frozen: Dictionary = sim._charts.duplicate(true)
	for i in 10:
		assert_dict(other.preview(other.snapshot(), chart)).is_equal(estimate)
		assert_dict(sim.preview(before, chart)).is_equal(estimate)
	assert_dict(sim._charts).is_equal(frozen)
	assert_dict(sim.snapshot()).is_equal(before)
	assert_dict(sim.resolve(before, chart)).is_equal(
		S.play(PracticeResolver.new(Practice.active(Practice.APPROACH, true)), _burst("A"))
	)
	var changed := S.play(other, _burst("A"))
	assert_str(S.own(changed, "impact")[0].outcome).is_equal("deflected")
	assert_array(S.rows(changed, "reaction")).is_empty()
	for row in changed.trace:
		for field in ["error_roll", "misstep", "deflect", "recognized", "seed"]:
			assert_bool(row.has(field)).is_false()


func test_project_mixed_effort_and_half_open_boundary() -> void:
	var state := Practice.wave(true)
	var sim := PracticeResolver.new(state)
	var view := sim.preview(state, Practice.chart(state, _burst("DEFC")))
	assert_int(view.saved).is_equal(280)
	assert_int(view.strain).is_equal(504)
	assert_int(view.ordinary).is_equal(672)
	assert_int(view.debt).is_equal(224)
	assert_float(view.price).is_equal(80.0)
	assert_int(view.ready).is_equal(1344)
	view = sim.preview(state, Practice.chart(state, _burst() + [WAIT]))
	assert_bool(view.valid).is_false()
	assert_int(view.marks[4].impact).is_equal(1232)
	assert_int(view.marks[5].start).is_equal(1680)
	assert_int(view.occupancy).is_equal(280)
	view = sim.preview(state, Practice.chart(state, _burst("DEFCGA")))
	assert_int(view.marks[5].start).is_equal(1400)
	assert_bool(view.valid).is_false()
	assert_int(view.ready).is_equal(1680)
	view = sim.preview(
		state, Practice.chart(state, [_push(BACK), S.strike("D"), BACK] + _burst("E"))
	)
	assert_array(S.column(view.marks, "start")).is_equal([0, 252, 602, 882])
	assert_float(view.price).is_equal(38.0)
	assert_int(view.ready).is_equal(1218)
	var pass_step := _push(RIGHT.merged({"pass": true}))
	var gap := PracticeResolver.new(Practice.active(Practice.GAP, true))
	var pass_view := gap.preview(gap.snapshot(), Practice.chart(gap.snapshot(), [pass_step]))
	assert_int(pass_view.marks[0].end).is_equal(420)
	assert_vector(pass_view.marks[0].to).is_equal(Vector2(64, 0))
	assert_vector(S.play(gap, [pass_step]).state.player).is_equal(Vector2(96, 0))
	var sealed := PracticeResolver.new(Practice.active(Practice.SEALED, true))
	assert_vector(S.play(sealed, [pass_step]).state.player).is_equal(Vector2(16, 0))


func test_overshoot_rebase_clip_and_crossing() -> void:
	var state := Practice.wave(true)
	state.seed = 5
	for wall in [Vector2(0, 72), Vector2(24, 64)]:
		var sim := PracticeResolver.new(state)
		sim._obstacles.wall = wall
		var result := S.play(sim, [_push(BACK), BACK])
		var at := Vector2(0, 48 if wall.x == 0 else 64)
		assert_vector(S.own(result, "arrival")[0].position).is_equal(at)
		assert_vector(S.own(result, "start")[1].position).is_equal(at)
	var active := Practice.active(Practice.WAITING, true)
	var route := [_push(RIGHT), _push(S.point(Vector2(0, 80))).merged({"section": "reached"})]
	var skipped := S.play(PracticeResolver.new(active), route)
	assert_vector(skipped.state.player).is_equal(Vector2(64, 0))
	assert_int(S.own(skipped, "skip").size()).is_equal(1)
	assert_int(skipped.state.ordinal).is_equal(1)
	for reversed in [false, true]:
		state.positions.A = Vector2(-32, 48)
		var path := {
			"kind": "step",
			"from": state.positions.A,
			"to": Vector2(32, 48),
			"start": 0,
			"end": 210,
			"ordinal": 1
		}
		var sim := PracticeResolver.new(S.reverse_rank(state) if reversed else state, {"A": path})
		assert_str(S.own(S.play(sim, [_push(BACK)]), "arrival")[0].reason).is_equal("Crossing")


func test_late_error_breaks_burst_once_and_locks_successor() -> void:
	var sim := PracticeResolver.new(Practice.wave(true))
	var late := S.play(sim, _burst("DEGCF"))
	var hit: Dictionary = S.own(late, "impact").back()
	assert_str(hit.outcome).is_equal("deflected")
	assert_float(hit.damage).is_zero()
	assert_float(late.state.hp.F).is_equal(10.0)
	assert_int(hit.delay).is_equal(350)
	assert_int(late.state.ready).is_equal(2030)
	var view := sim.preview(late.state, Practice.chart(late.state, [WAIT]))
	assert_int(view.ordinary).is_zero()
	assert_int(view.debt).is_equal(280)
	assert_int(view.marks[0].start).is_equal(2030)
	assert_array(S.column(S.own(S.play(sim, [WAIT]), "debt"), "delay")).is_equal([280])
	sim = PracticeResolver.new(Practice.wave(true))
	var earlier := S.play(sim, _burst("DEFGC"))
	assert_int(earlier.state.locked[0].end).is_equal(1694)
	var next := S.play(sim, [WAIT])
	assert_array(S.column(S.own(next, "start"), "tick")).is_equal([1694, 2030])
	assert_array(S.column(S.own(next, "debt"), "delay")).is_equal([224, 56])
	var state := Practice.active(Practice.APPROACH, true)
	state.seed = 29
	sim = PracticeResolver.new(state)
	sim._defense.openings[["you", "A"]] = 1500
	var miss := S.play(sim, _burst("A"))
	assert_int(miss.state.openings.A).is_equal(1500)
	assert_float(miss.state.hp.A).is_equal(10.0)
	assert_array(S.rows(miss, "reaction")).is_empty()


func test_skips_cost_nothing_attempts_keep_price() -> void:
	var actions := S.route("reached")
	actions[1] = _push(actions[1])
	actions[2] = _push(actions[2])
	var result := S.play(PracticeResolver.new(Practice.active(Practice.BROKEN, true)), actions)
	assert_array(S.column(S.own(result, "start"), "cost")).is_equal([15.0, 3.0, 0.0])
	assert_array(S.column(S.own(result, "start"), "ordinal")).is_equal([1, 2, 3])
	assert_array(S.column(S.own(result, "debt"), "delay")).is_equal([42])
	assert_int(S.own(result, "skip").size()).is_equal(1)
	assert_int(S.own(result, "debt")[0].strain).is_equal(350)
	var empty := S.play(PracticeResolver.new(Practice.wave(true)), _burst("A"))
	assert_str(S.own(empty, "impact")[0].outcome).is_equal("empty")
	assert_float(S.own(empty, "start")[0].cost).is_equal(20.0)
	assert_int(S.own(empty, "debt")[0].delay).is_equal(56)
	var cross := Practice.active(Practice.EARLY)
	cross.positions.B = Vector2(32, 0)
	var pull := _push(S.strike("A").merged({"pull": true}))
	var stop := S.play(PracticeResolver.new(cross), [pull, _push(BACK)])
	assert_array(S.own(stop, "impact")).is_empty()
	assert_array(S.column(S.own(stop, "start"), "tick")).is_equal([0, 616])
	assert_array(S.column(S.own(stop, "start"), "cost")).is_equal([20.0, 3.0])
	assert_array(S.column(S.own(stop, "debt"), "delay")).is_equal([56, 42])


func test_shortfall_charges_time_and_strain_only() -> void:
	for state in [Practice.wave(true), Practice.active(Practice.GAP, true)]:
		for strike in [false, true]:
			state.body = 15.0 if strike else 2.0
			var action := S.strike("A") if strike else BACK
			if not strike and state.incoming:
				action = RIGHT.merged({"pass": true})
			var result := S.play(PracticeResolver.new(state), [_push(action)])
			var start: Dictionary = S.own(result, "start")[0]
			assert_float(start.cost).is_zero()
			assert_int(start.strain).is_equal(350)
			assert_bool(start.end > 0).is_true()
			var phase := "impact" if strike else "arrival"
			assert_str(S.own(result, phase)[0].outcome).is_equal("shortfall")
			assert_vector(result.state.player).is_equal(Vector2.ZERO)
			assert_float(result.state.hp.A).is_equal(10.0)
			assert_float(result.state.body).is_equal_approx(state.body + 8.4, 0.00001)
			assert_bool(result.state.has("mana")).is_false()
			assert_int(S.own(result, "debt")[0].delay).is_equal(56 if strike else 42)


func test_elapsed_strain_decay_interruptions_and_opening_expiry() -> void:
	var state := Practice.active(Practice.WAITING, true)
	var sim := PracticeResolver.new(state)
	sim._defense.openings[["you", "A"]] = 310
	var result := S.play(sim, _burst("A") + [BAR])
	assert_int(S.own(result, "opening")[0].tick).is_equal(310)
	assert_int(S.own(result, "prepare")[0].tick).is_equal(336)
	assert_int(result.state.strain).is_zero()
	for next in [WAIT, BACK]:
		var other := S.play(PracticeResolver.new(state), _burst("A") + [next])
		assert_int(S.own(other, "start")[1].tick).is_equal(336)
		assert_int(other.state.strain).is_zero()
	var counter := S.play(
		PracticeResolver.new(Practice.active(Practice.BROKEN, true)), _burst("A") + [_push(BACK)]
	)
	assert_array(S.column(S.own(counter, "rung"), "delay")).is_equal([350])
	assert_array(S.column(S.own(counter, "start"), "tick")).is_equal([0, 686])
	var clean := S.play(PracticeResolver.new(Practice.wave(true)), _burst())
	assert_array(S.column(S.own(clean, "start"), "strain")).is_equal([350, 532, 714, 896, 1078])
	assert_int(clean.state.strain).is_equal(910)
	assert_int(PracticeEffort.risk(910)).is_greater(PracticeEffort.risk(0))
	assert_int(PracticeEffort.risk(5000)).is_equal(50)
	var noisy := PracticeResolver.new(state)
	noisy._defense.openings[["you", "A"]] = 119
	noisy._defense.openings[["A", "you"]] = 1277
	var split := S.play(noisy, _burst("AAAAA"))
	var plain := S.play(PracticeResolver.new(state), _burst("AAAAA"))
	assert_int(split.state.strain).is_equal(plain.state.strain)
	assert_float(split.state.body).is_equal(plain.state.body)
	assert_int(S.play(noisy, [WAIT]).state.strain).is_zero()
	# A has no completed action between these two eligible contacts.
	# The player's debt cannot renew A's paid response.
	var held := Practice.active(Practice.BROKEN, true)
	var hold := {
		"kind": "wait",
		"ordinal": 1,
		"start": -1,
		"end": 2000,
		"from": held.positions.A,
		"to": held.positions.A
	}
	var defender := PracticeResolver.new(held, {"A": hold})
	var exchange := S.play(defender, _burst("A") + [S.strike("A")])
	assert_array(S.column(S.rows(exchange, "reaction"), "tick")).is_equal([112])
	assert_array(S.column(S.own(exchange, "debt"), "delay")).is_equal([56])
	assert_str(S.own(exchange, "impact")[1].outcome).is_equal("hit")
	assert_float(defender._pools.A.current).is_equal_approx(144.284, 0.0001)


func test_carry_receipts_and_new_chart_cannot_extend_burst() -> void:
	var state := Practice.wave(true)
	var sim := PracticeResolver.new(state)
	var chart := Practice.chart(state, _burst())
	var first := sim.resolve(state, chart)
	assert_dict(sim.resolve(state, chart)).is_equal(first)
	assert_dict(S.play(PracticeResolver.new(S.reverse_rank(state)), _burst())).is_equal(first)
	assert_bool(sim.resolve(state, Practice.chart(state, [WAIT])).valid).is_false()
	assert_str(first.state.carry.kind).is_equal("debt")
	assert_int(first.state.ready).is_equal(1680)
	assert_int(S.own(first, "debt")[0].tick).is_equal(1400)
	var next := S.play(sim, [_push(BACK)])
	assert_int(S.own(next, "start")[0].tick).is_equal(1680)
	assert_int(S.own(next, "start")[0].ordinal).is_equal(6)
	for start in [1288, 1289, 2800]:
		var active := Practice.active(Practice.WAITING, true)
		active.carry = {
			"kind": "wait",
			"start": -1,
			"end": start,
			"ordinal": 1,
			"from": Vector2.ZERO,
			"to": Vector2.ZERO
		}
		sim = PracticeResolver.new(active)
		assert_int(sim.snapshot().tick).is_equal(2800 if start == 2800 else 0)
		var before := S.play(sim, _burst("A"))
		if start == 2800:
			continue
		assert_int(before.state.ready).is_equal(start + 336)
		assert_int(before.state.locked[0].end).is_equal(start + 336)
		assert_bool(before.state.carry.has("deflect")).is_false()
		var after := S.play(sim, [WAIT])
		assert_array(S.column(S.own(before, "impact") + S.own(after, "impact"), "tick")).is_equal(
			[start + 112]
		)
		assert_int(S.own(after, "start")[0].tick).is_equal(start + 336)


func test_clear_pays_tail_and_defeat_stops_clock() -> void:
	var state := Practice.wave(true)
	for id in state.hp:
		if id != "D":
			state.hp[id] = 0.0
	var clear := S.play(PracticeResolver.new(state), _burst("DD") + [WAIT])
	assert_int(clear.state.kill_tick).is_equal(112)
	assert_int(clear.state.kill_debt).is_equal(56)
	assert_str(S.own(clear, "impact")[1].outcome).is_equal("empty")
	assert_int(clear.state.first_free).is_equal(952)
	assert_float(clear.state.free_body).is_equal_approx(115.712, 0.0001)
	assert_int(clear.state.tick).is_equal(1400)
	var active := Practice.active(Practice.APPROACH, true)
	active.player_hp = 9.0
	var sim := PracticeResolver.new(active)
	var loss := S.play(sim, [WAIT] + _burst("A"))
	assert_str(loss.state.terminal).is_equal("defeat")
	assert_int(loss.state.tick).is_equal(280)
	assert_array(S.own(loss, "start")).has_size(1)
	assert_float(loss.state.body).is_equal(150.0)
	# B's first hit lands at 280. Start 168 ticks late for a reciprocal kill.
	active.hp = {"B": 10.0}
	active.positions = {"B": active.positions.B}
	active.carry = {
		"kind": "wait",
		"start": -1,
		"end": 168,
		"ordinal": 1,
		"from": Vector2.ZERO,
		"to": Vector2.ZERO
	}
	sim = PracticeResolver.new(active)
	sim._defense.openings[["you", "B"]] = 350
	loss = S.play(sim, _burst("B"))
	assert_str(loss.state.terminal).is_equal("defeat")
	assert_float(loss.state.hp.B).is_zero()
	assert_int(loss.state.tick).is_equal(280)
	assert_int(loss.state.debt).is_equal(56)
	assert_float(loss.state.body).is_equal_approx(130.672, 0.0001)
	assert_int(loss.trace.back().tick).is_equal(280)
	# Finish a stride at 210. Death 20 ticks into debt retains the unpaid 22.
	active.carry = {}
	active.positions.B = Vector2(0, -32)
	active.speed = 280.0 / 230.0
	sim = PracticeResolver.new(active)
	loss = S.play(sim, [_push(BACK)])
	assert_str(loss.state.terminal).is_equal("defeat")
	assert_int(loss.state.tick).is_equal(230)
	assert_int(loss.state.debt).is_equal(22)


func test_matched_long_wave_and_extra_swing() -> void:
	for push in [false, true]:
		var route := _burst("DEFC") if push else ["D", "E", "F", "C"].map(S.strike)
		var sim := PracticeResolver.new(Practice.wave(true))
		var result := S.play(sim, route)
		assert_int(result.state.first_free).is_equal(1344 if push else 1400)
		assert_float(result.state.body).is_equal_approx(78.4 if push else 98.4, 0.0001)
		assert_int(result.state.cycles).is_equal(4)
		assert_array(S.column(S.own(result, "impact"), "outcome")).is_equal(
			["hit", "hit", "hit", "hit"]
		)
		# H is still out of reach at 2072. Give it its own window in both runs.
		for order in ["GB", "H", "", "AI"]:
			var actions := _burst(order) if push else Array(order.split("")).map(S.strike)
			result = S.play(sim, [WAIT] if order.is_empty() else actions)
			assert_bool(result.valid).is_true()
		assert_int(Practice.enemies(result.state)).is_zero()
		assert_int(result.state.cycles).is_equal(9)
		assert_int(result.state.kill_tick).is_equal(5992 if push else 6090)
		assert_int(result.state.kill_debt).is_equal(112 if push else 0)
		assert_int(result.state.first_free).is_equal(6272 if push else 6300)
		assert_float(result.state.free_body).is_equal_approx(7.632 if push else 52.8, 0.0001)
		assert_bool(S.play(sim, [WAIT]).valid).is_false()
		var active := S.play(
			PracticeResolver.new(Practice.active(Practice.ACTIVE_WAVE, true)), route
		)
		assert_int(active.state.strikes).is_equal(4)
		assert_int(active.state.impacts).is_equal(3 if push else 4)
		assert_int(active.state.cycles).is_equal(3 if push else 4)
		assert_int(active.state.ready).is_equal(1694 if push else 1400)
		assert_float(active.state.player_hp).is_equal(28.0 if push else 46.0)
	var extra := S.play(PracticeResolver.new(Practice.wave(true)), _burst())
	assert_array(S.column(S.own(extra, "start"), "tick")).is_equal([0, 280, 560, 840, 1120])
	assert_array(S.column(S.own(extra, "impact"), "tick")).is_equal([112, 392, 672, 952, 1232])
	assert_int(extra.state.cycles).is_equal(5)
	assert_float(extra.state.body).is_equal_approx(58.4, 0.0001)
	assert_int(extra.state.ready).is_equal(1680)
