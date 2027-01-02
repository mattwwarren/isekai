extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func _reserve(span := 1400, prefer := Vector2i.ZERO, repeat := false) -> Dictionary:
	return {
		"kind": "reserve", "response": "parry", "span": span, "repeat": repeat, "prefer": prefer
	}


func _dodge(span := 1400) -> Dictionary:
	return _reserve(span).merged({"response": "dodge", "evade": Vector2i.DOWN}, true)


func _hold(at: Vector2, end: int) -> Dictionary:
	return {"kind": "wait", "ordinal": 1, "start": -1, "end": end, "from": at, "to": at}


func test_authority_and_receipt() -> void:
	var sim := PracticeResolver.new(Practice.active("charge-3"))
	var state := sim.snapshot()
	for bad in [
		_reserve(-1),
		_reserve(0),
		_reserve(1401),
		_reserve(9223372036854775807),
		_reserve().merged({"cost": 1}),
		_reserve().merged({"mastery": true}),
		_reserve().merged({"span": 1.0}, true),
		_reserve().merged({"repeat": 1}, true),
		_reserve(200, Vector2i.ONE),
		_dodge().merged({"evade": Vector2i.ZERO}, true),
		_reserve().merged({"response": "dodge"}, true),
		_reserve().merged({"target": "C"}),
		_reserve().merged({"section": "reached"}),
		_reserve().merged({"start": 1})
	]:
		assert_bool(S.play(sim, [bad]).valid).is_false()
	assert_bool(S.play(sim, [WAIT, _reserve()]).valid).is_false()
	assert_bool(S.play(PracticeResolver.new(Practice.wave()), [_reserve()]).valid).is_false()
	assert_dict(sim.snapshot()).is_equal(state)
	var chart := Practice.chart(state, [_reserve()])
	assert_dict(sim.preview(state, chart)).is_equal(sim.preview(state, chart))
	var saved := chart.duplicate(true)
	var first := sim.resolve(state, chart)
	assert_bool(first.valid).is_true()
	chart.actions[0].span = 20
	assert_bool(sim.resolve(state, chart).valid).is_false()
	assert_dict(sim.resolve(state, saved)).is_equal(first)
	assert_dict(sim.snapshot()).is_equal(first.state)


func test_unused_booking_has_no_ordinal_or_debit() -> void:
	var idle := S.play(PracticeResolver.new(Practice.active("wait-3")), [_reserve()])
	assert_int(idle.state.tick).is_equal(1400)
	assert_int(idle.state.get("ordinal", 0)).is_zero()
	assert_array(S.column(S.own(idle, "ready"), "ordinal")).is_equal([0])
	assert_array(S.column(S.own(idle, "unused"), "ordinal")).is_equal([0])
	assert_array(S.own(idle, "start")).is_empty()
	assert_float(idle.state.body).is_equal(150.0)
	var charge := S.play(PracticeResolver.new(Practice.active("charge-3")), [_reserve()])
	assert_array(S.column(S.own(charge, "defense"), "ordinal")).is_equal([1])


func test_dodge_sweep_and_payment() -> void:
	for blocked in [false, true]:
		var state := Practice.active("charge-3")
		if blocked:
			state.obstacles = {"wall": Vector2(0, 32)}
		var result := S.play(PracticeResolver.new(state), [_dodge()])
		assert_array(S.column(S.own(result, "ready"), "tick")).is_equal([70])
		assert_array(S.column(S.own(result, "start"), "tick")).is_equal([700])
		assert_array(S.column(S.own(result, "start"), "cost")).is_equal([22.0])
		assert_array(S.column(S.own(result, "arrival"), "tick")).is_equal([980])
		assert_array(S.column(S.own(result, "recovery"), "tick")).is_equal([1120])
		assert_vector(result.state.player).is_equal(Vector2.ZERO if blocked else Vector2(0, 32))
		assert_int(result.state.openings.size()).is_equal(0 if blocked else 1)
		assert_float(result.state.player_hp).is_equal(82.0 if blocked else 100.0)


func test_novice_returns_only_on_success_and_staggers() -> void:
	var state := Practice.active("charge-3")
	state.positions.B = Vector2(0, -32)
	state.hp.B = 80.0
	var sim := PracticeResolver.new(state, {"B": _hold(state.positions.B, 3000)})
	var first := S.play(sim, [_reserve(1400, Vector2i.RIGHT)])
	assert_array(S.column(S.own(first, "start"), "cost")).is_equal([10.0, 15.0])
	assert_array(S.column(S.own(first, "start"), "tick")).is_equal([700, 1120])
	assert_int(S.own(first, "release")[0].tick).is_equal(1399)
	assert_str(S.own(first, "impact")[0].target).is_equal("C")
	assert_array(S.rows(first, "rung")).is_empty()
	assert_array(S.rows(first, "reaction")).is_empty()
	assert_int(first.state.ready).is_equal(1820)
	var next := S.play(sim, [WAIT])
	var starts := S.rows(next, "start").filter(func(row): return row.actor == "C")
	assert_int(starts.front().tick).is_equal(1680)
	assert_int(S.own(next, "complete")[0].tick).is_equal(1820)
	state.body = 0.0
	var failed := S.play(PracticeResolver.new(state), [_reserve()])
	assert_array(S.own(failed, "return")).is_empty()
	assert_array(S.own(failed, "opening")).is_empty()
	assert_array(S.rows(failed, "stagger")).is_empty()
	# A bystander steps into the paid parry's line before impact.
	state.body = 150.0
	state.positions.B = Vector2(32, -32)
	var path := _hold(state.positions.B, 900).merged({"kind": "step", "to": Vector2(32, 0)}, true)
	var intercepted := S.play(
		PracticeResolver.new(state, {"B": path}), [_reserve(1400, Vector2i.RIGHT)]
	)
	assert_str(S.own(intercepted, "defense")[0].outcome).is_equal("parry failed")
	assert_array(S.column(S.own(intercepted, "start"), "cost")).is_equal([10.0])
	assert_array(S.rows(intercepted, "stagger")).is_empty()
	assert_array(S.own(intercepted, "return")).is_empty()
	# The return spends the opening at 1260. The next two arrivals
	# straddle the stagger deadline, with paid draws seeded on both.
	var fast := Practice.active("charge-3", true)
	fast.seed = S.seed_for({"you:3:C": "block", "you:4:C": "block"}, 1)
	var duel := PracticeResolver.new(fast)
	S.play(duel, [_reserve(1400, Vector2i.RIGHT)])
	var after := S.play(duel, [S.strike("C"), S.strike("C")])
	assert_array(S.column(S.rows(after, "reaction"), "tick")).is_equal([1960])


func test_single_motion_mastery_and_shortfalls() -> void:
	for body in [0.0, 10.0, 150.0]:
		var state := Practice.active("charge-3")
		state.mastery = true
		state.body = body
		var sim := PracticeResolver.new(state)
		var result := S.play(sim, [_reserve()])
		assert_int(result.state.ordinal).is_equal(1)
		assert_int(result.state.strikes).is_zero()
		assert_array(S.column(S.own(result, "start"), "cost")).is_equal(
			[0.0 if body == 0 else 10.0]
		)
		assert_float(result.state.body).is_equal_approx(
			minf(body + 4.2, 150.0) + 4.2 - (10.0 if body else 0.0), 0.001
		)
		assert_float(sim._pools.A.current).is_equal_approx(139.2, 0.001)
		if body:
			assert_int(S.own(result, "impact")[0].tick).is_equal(1050)
			assert_int(S.own(result, "recovery")[0].tick).is_equal(1190)
		else:
			assert_array(S.own(result, "impact")).is_empty()
			assert_int(S.own(result, "recovery")[0].tick).is_equal(1120)
	var poor := Practice.active("charge-3")
	poor.body = 10.0
	var novice := S.play(PracticeResolver.new(poor), [_reserve()])
	assert_array(S.column(S.own(novice, "start"), "cost")).is_equal([10.0, 0.0])
	assert_str(S.own(novice, "impact")[0].outcome).is_equal("shortfall")
	assert_int(novice.state.ready).is_equal(1820)


func test_repeat_requires_new_cue_after_rearming() -> void:
	for repeat in [false, true]:
		var state := Practice.active("spaced-3", true)
		var result := S.play(PracticeResolver.new(state), [_reserve(1400, Vector2i.ZERO, repeat)])
		assert_array(S.column(S.own(result, "trigger"), "tick")).is_equal(
			[140, 1120] if repeat else [140]
		)
		assert_array(S.column(S.own(result, "ready"), "tick")).is_equal(
			[70, 980] if repeat else [70]
		)
	var early := S.play(
		PracticeResolver.new(Practice.active("spaced-3")),
		[_reserve(100), _reserve(1300, Vector2i.ZERO, true)]
	)
	assert_array(S.column(S.own(early, "trigger"), "tick")).is_equal([1120])
	assert_str(S.own(early, "cue")[0].outcome).is_equal("missed cue")
	for body in [0.0, 150.0]:
		var setup := Practice.active("spaced-3", true)
		setup.body = body
		setup.positions.C = Vector2(64, 0)
		var sim := PracticeResolver.new(setup, {"C": _hold(setup.positions.C, 500)})
		var busy := S.play(sim, [_reserve(1400, Vector2i.ZERO, true)])
		assert_array(S.column(S.own(busy, "trigger"), "tick")).is_equal([140, 1200])
		assert_str(S.own(busy, "cue")[1].outcome).is_equal("missed cue")


func test_preference_falls_back_without_waiting() -> void:
	var state := Practice.active("spaced-3")
	for side in [Vector2i.RIGHT, Vector2i.UP, Vector2i.ZERO]:
		var result := S.play(PracticeResolver.new(state), [_reserve(1400, side)])
		assert_str(S.own(result, "trigger")[0].striker).is_equal("A")
	# The first glimpse comes after the player's step, only 110 ticks
	# before contact. The swing cannot be claimed again at readiness.
	var hidden := Practice.active("duel-3")
	hidden.positions.A = Vector2(80, 0)
	hidden.sight = 60.0
	var sim := PracticeResolver.new(hidden, {"A": _hold(hidden.positions.A, 250)})
	var late := S.play(sim, [{"kind": "step", "direction": Vector2i.RIGHT}, _reserve(980)])
	assert_int(S.own(late, "cue")[0].tick).is_equal(420)
	assert_array(S.column(S.own(late, "trigger"), "tick")).is_equal([950])
	assert_str(S.own(late, "cue")[0].outcome).is_equal("missed cue")
	var swings := {}
	for id in ["A", "C"]:
		swings[id] = {
			"ordinal": 1,
			"window": 0,
			"cues":
			{
				"you":
				{
					"tick": 1 if id == "A" else 2,
					"side": Vector2i.LEFT if id == "A" else Vector2i.RIGHT
				}
			}
		}
	for ids in [["A", "C"], ["C", "A"]]:
		for side in [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ZERO]:
			var ordered: Array = ImpactBatch.order(state, "you", ids, swings, side)
			assert_str(ordered.front()).is_equal("C" if side == Vector2i.RIGHT else "A")

	swings.A.cues.you.tick = 2
	assert_array(ImpactBatch.order(state, "you", ["C", "A"], swings, Vector2i.ZERO)).is_equal(
		ImpactBatch.order(state, "you", ["A", "C"], swings, Vector2i.ZERO)
	)


func test_two_qualified_blows_one_answer_both_seeded_winners() -> void:
	var state := Practice.active("charge-3")
	var winners := {}
	for seed_value in range(1, 65):
		state.seed = seed_value
		var result := S.play(PracticeResolver.new(state), [_reserve()])
		assert_dict(S.play(PracticeResolver.new(S.reverse_rank(state)), [_reserve()])).is_equal(
			result
		)
		assert_array(S.column(S.own(result, "cue"), "tick")).is_equal([700, 700])
		assert_int(S.own(result, "trigger").size()).is_equal(1)
		assert_float(result.state.player_hp).is_equal(91.0)
		winners[S.own(result, "trigger")[0].striker] = true
		if winners.size() == 2:
			break
	assert_int(winners.size()).is_equal(2)
	for side in [Vector2i.RIGHT, Vector2i.LEFT]:
		var result := S.play(PracticeResolver.new(state), [_reserve(1400, side)])
		assert_str(S.own(result, "trigger")[0].striker).is_equal(
			"A" if side == Vector2i.LEFT else "C"
		)


func test_counterfighters_settle_later_and_stop_on_lethal_batch() -> void:
	var sim := PracticeResolver.new(Practice.active("duel-3", true))
	var first := S.play(sim, [_reserve(1260), S.strike("A")])
	assert_array(S.column(S.rows(first, "defense"), "tick")).is_equal([420, 1400])
	assert_int(S.own(first, "impact")[0].tick).is_equal(700)
	assert_int(first.state.ready).is_equal(2100)
	assert_str(first.state.locked[0].kind).is_equal("stagger")
	assert_int(first.state.locked[0].start).is_equal(1610)
	var second := S.play(sim, [WAIT])
	assert_int(S.rows(second, "impact")[0].tick).is_equal(1820)
	assert_bool(second.trace.size() < 100).is_true()
	var lethal := Practice.active(Practice.APPROACH, true)
	lethal.player_hp = 27.0
	var final := S.play(PracticeResolver.new(lethal), ["A", "B", "C", "D"].map(S.strike))
	assert_str(final.state.terminal).is_equal("defeat")
	assert_int(final.trace.back().tick).is_equal(1190)
	assert_float(final.state.hp.D).is_zero()


func test_fixed_booking_survives_skip_and_loses_delayed_ticks() -> void:
	var state := Practice.active(Practice.BROKEN, true)
	for span in [280, 420, 490]:
		var result := S.play(PracticeResolver.new(state), [S.strike("A"), _reserve(span), WAIT])
		assert_int(S.own(result, "start").back().tick).is_equal(maxi(700, 350 + span))
		assert_int(S.own(result, "missed").size()).is_equal(0 if span == 490 else 1)
		assert_array(S.column(S.own(result, "start"), "cost")).is_equal([15.0, 0.0])
	state.reactions = false
	var route := S.route("reached")
	route[0] = S.point(Vector2.DOWN * 64)
	route[3] = _reserve(280)
	var gap := S.play(PracticeResolver.new(state), route + [WAIT])
	assert_int(S.own(gap, "skip")[0].tick).is_equal(630)
	assert_int(S.own(gap, "ready")[0].tick).is_equal(1050)
	assert_int(S.own(gap, "start").back().tick).is_equal(1260)


func test_exclusive_close_and_paid_carry() -> void:
	for tick in [1399, 1400]:
		var state := Practice.active("duel-3")
		var sim := PracticeResolver.new(state, {"A": _hold(state.positions.A, tick)})
		var first := S.play(sim, [_dodge()])
		assert_int(first.state.ready).is_equal(1819 if tick == 1399 else 1400)
		var next := S.play(sim, [WAIT])
		assert_int(S.own(next, "start")[0].tick).is_equal(first.state.ready)
		assert_array(S.column(S.own(next, "start"), "cost")).is_equal([0.0])
		assert_array(S.column(S.own(next, "arrival"), "tick")).is_equal(
			[1679] if tick == 1399 else []
		)
		if tick == 1399:
			assert_float(next.state.body).is_equal_approx(136.406, 0.001)
	# A slow wind-up occupies two whole additional windows. No new chart
	# can interrupt the paid motion, and the arrival is settled only once.
	var slow := Practice.active("duel-3")
	slow.speed = 0.1
	var busy := PracticeResolver.new(slow, {"A": _hold(slow.positions.A, 1399)})
	var locked := S.play(busy, [_dodge()])
	assert_int(locked.state.tick).is_equal(4200)
	assert_int(locked.state.ready).is_equal(4339)
	assert_array(S.column(S.own(locked, "arrival"), "tick")).is_equal([4199])
	assert_array(S.column(S.own(locked, "start"), "cost")).is_equal([22.0])
	assert_int(S.own(S.play(busy, [WAIT]), "start")[0].tick).is_equal(4339)
	var late := Practice.active("duel-3")
	var carried := PracticeResolver.new(late, {"A": _hold(late.positions.A, 1050)})
	var parry := S.play(carried, [_reserve()])
	assert_int(parry.state.ready).is_equal(2170)
	assert_int(parry.state.locked[0].start).is_equal(1470)
	assert_int(S.own(S.play(carried, [WAIT]), "impact")[0].tick).is_equal(1750)
	late.mastery = true
	late.hp.A = 10.0
	var master := PracticeResolver.new(late, {"A": _hold(late.positions.A, 1100)})
	var prefix := S.play(master, [_reserve()])
	assert_int(prefix.state.ready).is_equal(1590)
	assert_str(prefix.state.carry.phase).is_equal("return")
	for key in ["cost", "recognized", "claim", "cues", "seed", "integrated"]:
		assert_bool(prefix.state.carry.has(key)).is_false()
	var clear := S.play(master, [WAIT])
	assert_str(clear.state.terminal).is_equal("clear")
	assert_int(S.own(clear, "impact")[0].tick).is_equal(1450)
	assert_int(S.own(clear, "recovery")[0].tick).is_equal(1590)
	assert_array(S.column(S.own(clear, "start"), "cost")).is_equal([0.0])
	assert_float(clear.state.body).is_equal_approx(144.62, 0.001)


func test_opening_suppresses_one_eligible_draw() -> void:
	var initial := Practice.active("charge-3", true)
	initial.seed = S.seed_for({"you:2:A": "dodge", "you:3:A": "block"}, 1)
	for held in [true, false]:
		var sim := PracticeResolver.new(initial)
		var first := S.play(sim, [_dodge().merged({"prefer": Vector2i.LEFT}, true)])
		assert_bool(first.state.openings.has("A")).is_true()
		if not held:
			sim._defense.openings.clear()
		var next := S.play(sim, [S.strike("A"), S.strike("A")])
		assert_int(S.rows(next, "reaction")[0].tick).is_equal(1890 if held else 1540)
		assert_dict(next.state.openings).is_empty()


func test_pair_refresh_and_exact_expiry() -> void:
	var state := Practice.active("charge-3", true)
	var refresh := PracticeResolver.new(state)
	var held: Dictionary = refresh._defense.openings
	held[["you", "A"]] = 1100
	held[["you", "C"]] = 2200
	held[["C", "you"]] = 2500
	var result := S.play(refresh, [_dodge().merged({"prefer": Vector2i.LEFT}, true)])
	assert_dict(result.state.openings).is_equal({"A": 2380, "C": 2200})
	assert_str(S.own(result, "opening")[0].outcome).is_equal("refreshed")
	# Both rays missed. Even C's reverse pair remains intact.
	assert_int(held.size()).is_equal(3)
	assert_int(held[["C", "you"]]).is_equal(2500)
	refresh._spent.A = true
	var next_hits := S.play(refresh, [S.point(Vector2.DOWN * 64), S.strike("A")])
	assert_array(S.column(S.own(next_hits, "opening"), "tick")).is_equal([1890, 2200])
	assert_str(S.own(next_hits, "opening")[0].outcome).is_equal("spent")
	assert_dict(held).is_empty()
	# Expiry precedes the batch. Contact at expiry loses protection,
	# while contact a tick earlier spends it and suppresses the seeded draw.
	var contact := Practice.active("duel-3", true)
	contact.seed = S.seed_for({"you:1:A": "block"})
	for expiry in [140, 141]:
		var edge := PracticeResolver.new(contact)
		edge._defense.openings[["you", "A"]] = expiry
		var hit := S.play(edge, [S.strike("A")])
		assert_str(S.own(hit, "opening")[0].outcome).is_equal(
			"expired" if expiry == 140 else "spent"
		)
		assert_int(S.rows(hit, "reaction").size()).is_equal(1 if expiry == 140 else 0)
	var sim := PracticeResolver.new(Practice.active("wait-3"))
	var pairs: Dictionary = sim._defense.openings
	pairs[["you", "A"]] = 1401
	pairs[["A", "you"]] = 1399
	var first := S.play(sim, [WAIT])
	assert_int(first.state.openings.A).is_equal(1401)
	assert_int(pairs.size()).is_equal(1)
	var next := S.play(sim, [WAIT])
	assert_int(S.own(next, "opening")[0].tick).is_equal(1401)
	assert_int(S.own(next, "opening")[0].ordinal).is_zero()
	assert_dict(next.state.openings).is_empty()


func test_cues_and_allowance_stay_private() -> void:
	var initial := Practice.active("charge-3")
	initial.sight = 32.0
	var sim := PracticeResolver.new(initial)
	var result := S.play(sim, [_reserve()])
	assert_array(S.own(result, "cue")).is_empty()
	assert_dict(result.state.positions).is_empty()
	assert_bool(result.state.has("seed")).is_false()
	for row in result.trace:
		assert_bool(row.has("cues") or row.has("recognized") or row.has("seed")).is_false()
	# A draws on the first strike during preparation, dodges the second
	# by choice, then faces another seeded block after dodge recovery.
	var duel := Practice.active("duel-3", true)
	duel.seed = S.seed_for({"you:1:A": "block", "you:3:A": "block"})
	var rival := PracticeResolver.new(duel)
	rival._charts.A = [_dodge().merged({"start": 0, "end": 1400})]
	var first := S.play(rival, [S.strike("A"), S.strike("A"), S.strike("A")])
	assert_array(S.column(S.rows(first, "reaction"), "tick")).is_equal([140])
	assert_array(S.column(S.rows(first, "defense"), "tick")).is_equal([490])
	assert_array(S.column(S.rows(first, "recovery"), "tick")).is_equal([630])
	assert_str(S.own(first, "impact")[2].outcome).is_equal("hit")
	assert_bool(rival._spent.has("A")).is_true()
	assert_dict(first.state.openings).is_empty()
	var fresh := PracticeResolver.new(duel)
	assert_dict(fresh._defense.bookings).is_empty()
	assert_dict(fresh._defense.openings).is_empty()
	assert_dict(fresh._spent).is_empty()
