extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const PROFILES := ["Starter", "Dexterity", "Strength", "Balanced", "Unspent"]
const ROOMS := [
	Practice.REVISION,
	Practice.SOLO,
	Practice.WAVE_REVISION,
	Practice.ACTIVE_WAVE,
	Practice.APPROACH,
	Practice.LATE,
	Practice.BROKEN,
	Practice.CHARGE,
	Practice.WAITING,
	Practice.SPACED,
	Practice.DUEL,
	Practice.GAP,
	Practice.SEALED,
	Practice.FLANK,
	Practice.SPLIT
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_same_inputs_except_placement() -> void:
	var totals := [
		[50.0, 50.0, 50.0],
		[70.0, 51.0, 50.0],
		[51.0, 70.0, 50.0],
		[57.0, 57.0, 57.0],
		[50.0, 50.0, 50.0]
	]
	for layout in ROOMS:
		var base: Dictionary = Practice.comparison(layout, "Starter").state
		for i in PROFILES.size():
			var trial := Practice.comparison(layout, PROFILES[i])
			assert_str(trial.profile).is_equal(PROFILES[i])
			assert_int(trial.budget).is_equal(0 if i == 0 else 21)
			assert_int(trial.unspent).is_equal(21 if i == 4 else 0)
			var state: Dictionary = trial.state
			assert_array([state.dex, state.str, state.con]).is_equal(totals[i])
			assert_dict(state.merged({"dex": 50.0, "str": 50.0, "con": 50.0}, true)).is_equal(base)
			state.hp.clear()
			assert_bool(Practice.comparison(layout, PROFILES[i]).state.hp.is_empty()).is_false()
			assert_bool(base.hp.is_empty()).is_false()


func test_solo_command_and_active_draw() -> void:
	for profile in PROFILES:
		var sim := PracticeResolver.new(Practice.comparison(Practice.SOLO, profile).state)
		assert_dict(sim.snapshot().positions).is_equal({"A": Vector2(0, -52)})
		var result := S.play(sim, [S.strike("A")])
		assert_array(S.column(result.trace, "actor")).is_equal(["you", "you"])
		assert_float(result.state.hp.A).is_zero()
		assert_int(result.state.tick).is_equal(1400)
		assert_float(result.trace[0].cost).is_equal(15.0)
		assert_float(result.trace[1].damage).is_equal_approx(
			12.0 * Attack.gap_multiplier(result.state.str, 50.0), 0.0001
		)
		assert_int(result.state.kill_tick).is_equal(result.trace[1].tick)
		var i := PROFILES.find(profile)
		assert_int(result.trace[0].end).is_equal([700, 350, 676, 549, 700][i])
		assert_int(result.trace[1].tick).is_equal([280, 140, 270, 220, 280][i])
	var active := Practice.active(Practice.APPROACH, true)
	active.seed = S.seed_for({"you:1:A": "dodge"})
	var live := S.play(PracticeResolver.new(active), [S.strike("A")])
	assert_str(S.rows(live, "reaction")[0].outcome).is_equal("dodge")
	assert_float(live.state.hp.A).is_equal(10.0)


func test_incoming_and_counter_use_striker_constitution() -> void:
	for profile in ["Dexterity", "Balanced"]:
		var initial: Dictionary = Practice.comparison(Practice.BROKEN, profile).state
		initial.positions.D = Vector2(40, 40)
		var fast: bool = profile == "Dexterity"
		assert_str(ImpactBatch._rung(initial, "you", "A")).is_equal("chip" if fast else "stumble")
		var result := S.play(PracticeResolver.new(initial), [{"kind": "wait"}])
		var power := float(LocalFloorGenerator.hostile_strike_power(0))
		var blow: Dictionary = S.rows(result, "impact").filter(func(row): return row.target == "you")[0]
		assert_float(blow.damage).is_equal_approx(
			power * Attack.gap_multiplier(50.0, 50.0 if fast else 57.0), 0.0001
		)
		if fast:
			var counter := S.play(PracticeResolver.new(initial), [S.strike("A")])
			assert_str(S.own(counter, "rung")[0].outcome).is_equal("chip")


func test_new_geometry_and_visible_acquisition() -> void:
	var expected := [
		{"A": Vector2(-48, 0), "B": Vector2(0, -80), "C": Vector2(64, 32), "D": Vector2(112, 0)},
		{"A": Vector2(0, -64), "B": Vector2(-96, 32), "C": Vector2(96, 32), "D": Vector2(0, 128)}
	]
	for i in 2:
		var initial: Dictionary = (
			Practice.comparison([Practice.FLANK, Practice.SPLIT][i], "Starter").state
		)
		assert_dict(initial.positions).is_equal(expected[i])
		assert_bool(PracticeAim.sees(initial, "D", "you")).is_true()
		var sim := PracticeResolver.new(initial)
		assert_bool(sim.snapshot().hp.has("D")).is_false()
		assert_bool(sim.snapshot().hp.has("A")).is_true()
		var result := S.play(sim, [{"kind": "wait"}])
		assert_array(S.column(S.rows(result, "sight"), "actor")).contains(["D"])


func test_fixed_then_exchange_openings_and_follow_observations() -> void:
	var records := []
	for layout in ROOMS:
		var order := ["A"] if layout == Practice.REVISION else [S.strike("A")]
		if layout in [Practice.WAVE_REVISION, Practice.ACTIVE_WAVE]:
			order = [S.strike("E")]
		if layout in Practice.PASSAGES:
			order = [{"kind": "step", "direction": Vector2i.RIGHT, "pass": true}]
		for profile in PROFILES:
			var sim := PracticeResolver.new(Practice.comparison(layout, profile).state)
			var result := S.play(sim, order)
			assert_bool(result.valid).is_true()
			assert_dict(sim._receipts.values()[0].chart).is_equal(
				Practice.chart(sim._receipts.values()[0].before, order)
			)
			records.append([layout, profile, order, result])
	assert_int(records.size()).is_equal(75)
	var rejected := []
	var trials := []
	for layout in ROOMS:
		for tactic in ["nearest", "intercept"]:
			for profile in PROFILES:
				var sim := PracticeResolver.new(Practice.comparison(layout, profile).state)
				var history := []
				var status := "unfinished"
				for window in 3:
					var view := sim.snapshot()
					var actions := PracticePilot.choose(
						PracticeWitness.pilot(view), history, tactic
					)
					var result := S.play(sim, actions)
					(
						assert_bool(result.valid)
						. override_failure_message(str([layout, profile, actions, result.reason]))
						. is_true()
					)
					if window == 0:
						for receiver in PROFILES:
							var other := PracticeResolver.new(
								Practice.comparison(layout, receiver).state
							)
							var before := other.snapshot()
							var chart := Practice.chart(before, actions)
							var plan := other.preview(before, chart)
							var exchange := other.resolve(before, chart)
							assert_bool(exchange.valid).is_equal(plan.valid)
							if not exchange.valid:
								assert_dict(other.snapshot()).is_equal(before)
								assert_str(exchange.reason).is_equal(plan.reason)
								rejected.append(
									[layout, profile, receiver, actions, exchange.reason]
								)
							else:
								assert_dict(other._receipts.values()[0].chart).is_equal(chart)
					history = result.trace
					if (
						result.state.get("terminal", "") != ""
						or result.state.hp.values().max() == 0
					):
						status = result.state.get("terminal", "clear")
						break
				trials.append([layout, profile, tactic, status])
	assert_int(trials.size()).is_equal(150)
	var capacity_error := false
	for entry in rejected:
		if entry[1] == "Dexterity" and entry[2] == "Starter" and entry[4].contains("outside"):
			capacity_error = true
	assert_bool(capacity_error).is_true()
	print(
		"Three-window trials unfinished ",
		trials.filter(func(r): return r[3] == "unfinished").size(),
		", exchanged charts rejected ",
		rejected.size()
	)


func test_literal_orders_and_timing() -> void:
	var sim := PracticeResolver.new(Practice.wave(true))
	var actions := PracticePilot.choose(PracticeWitness.pilot(sim.snapshot()), [], "nearest")
	assert_array(actions).is_equal(["E", "D", "F", "C"].map(S.strike))
	var result := S.play(sim, actions)
	assert_array(S.column(S.own(result, "start"), "tick")).is_equal([0, 350, 700, 1050])
	assert_array(S.column(S.own(result, "impact"), "tick")).is_equal([140, 490, 840, 1190])
	assert_array(S.column(S.own(result, "impact"), "outcome")).is_equal(
		["hit", "hit", "hit", "hit"]
	)
	assert_int(result.state.ready).is_equal(1400)
	assert_vector(result.state.player).is_equal(Vector2.ZERO)
	var slow := S.play(PracticeResolver.new(Practice.wave()), actions)
	assert_str(slow.reason).is_equal("Action 3 starts outside this window.")
	assert_array(slow.trace).is_empty()
	# A witnessed retreat puts the closest fighter outside estimated reach.
	var view := PracticeResolver.new(Practice.active(Practice.APPROACH, true)).snapshot()
	view.positions = {"A": Vector2(-64, 0), "B": Vector2(0, -72)}
	view.hp = {"A": 10.0, "B": 10.0}
	view.motion = {"A": Vector2(-32, 0)}
	var facts := PracticeWitness.pilot(view)
	assert_array(PracticePilot.choose(facts, [], "nearest")).is_equal(
		[S.strike("A"), S.strike("B")]
	)
	assert_array(PracticePilot.choose(facts, [], "intercept")).is_equal([S.strike("B")])
	var moving := PracticeResolver.new(Practice.active(Practice.CHARGE))
	var next := S.play(moving, [{"kind": "wait"}])
	var plan := moving.preview(next.state, Practice.chart(next.state, [S.strike("A")]))
	assert_vector(next.state.positions.A).is_equal(Vector2(-64, 0))
	assert_vector(plan.estimates.A).is_equal(Vector2(-32, 0))
