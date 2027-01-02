extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func test_mutual_lethal_stops_after_instant() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	# B and C hit at 280, leaving exactly D's incoming damage.
	state.player_hp = 27.0
	var result := S.play(PracticeResolver.new(state), ["A", "B", "C", "D"].map(S.strike))
	assert_str(result.state.terminal).is_equal("defeat")
	assert_int(result.state.tick).is_equal(1190)
	assert_float(result.state.player_hp).is_zero()
	assert_float(result.state.hp.D).is_zero()
	assert_array(S.column(S.rows(result, "defeat"), "tick")).is_equal([140, 490, 840, 1190, 1190])
	assert_int(result.trace.back().tick).is_equal(1190)
	assert_int(result.state.cycles).is_equal(3)
	assert_array(S.rows(result, "reaction")).is_empty()


func test_two_contacts_one_death_and_order_independence() -> void:
	var state := Practice.active()
	state.positions.A = Vector2(36, 0)
	state.hp.B = 0.0
	state.hp.D = 0.0
	var sim := PracticeResolver.new(state)
	var reversed := PracticeResolver.new(S.reverse_rank(state))
	var actions := [S.strike("A")]
	var result := S.play(sim, actions)
	assert_dict(S.play(reversed, actions)).is_equal(result)
	var claims := S.rows(result, "impact").filter(func(r): return r.target == "A")
	assert_array(S.column(claims, "tick")).is_equal([280, 280])
	assert_int(S.rows(result, "defeat").size()).is_equal(1)
	state.dex = 70.0
	var earlier := S.play(PracticeResolver.new(state), actions)
	assert_array(S.column(S.rows(earlier, "impact"), "target")).is_equal(["A", "you", "you"])


func test_contested_paid_response_is_stable() -> void:
	var state := Practice.active()
	state.positions.A = Vector2(36, 0)
	for candidate in range(1, 5000):
		state.seed = candidate
		var sim := PracticeResolver.new(state)
		var result := S.play(sim, [S.strike("A")])
		var replies := S.rows(result, "reaction").filter(func(r): return r.actor == "A")
		if replies.is_empty():
			continue
		assert_int(replies.size()).is_equal(1)
		assert_dict(S.play(PracticeResolver.new(S.reverse_rank(state)), [S.strike("A")])).is_equal(
			result
		)
		return
	fail("No contested response in seed range")


func test_real_odds_debits_and_tired_defender() -> void:
	for reaction in ["none", "counter", "block", "dodge"]:
		var state := Practice.active(Practice.APPROACH, true)
		state.seed = S.seed_for({"you:1:A": reaction})
		assert_int(state.seed).is_greater(0)
		var sim := PracticeResolver.new(state)
		var result := S.play(sim, [S.strike("A")])
		var hit: Dictionary = S.own(result, "impact")[0]
		var replies := S.rows(result, "reaction")
		assert_bool(hit.has("cost")).is_false()
		if reaction == "none":
			assert_float(result.state.hp.A).is_zero()
			assert_array(replies).is_empty()
			continue
		assert_int(replies.size()).is_equal(1)
		assert_str(replies[0].outcome).is_equal(reaction)
		assert_str(replies[0].actor).is_equal("A")
		var cost := Practice.PARAMS.get_spec(Clash.REACTION_VERBS[reaction]).cost
		assert_float(replies[0].cost).is_equal(cost)
		assert_float(sim._pools.A.current).is_equal_approx(150.0 - 30.0 - cost + 8.4, 0.001)
		var damage := 12.0 * Attack.gap_multiplier(51, 50) * 0.7 if reaction == "block" else 0.0
		assert_float(hit.damage).is_equal_approx(damage, 0.001)
		var poor := PracticeResolver.new(state)
		poor._pools.A.current = 0
		assert_array(S.rows(S.play(poor, [S.strike("A")]), "reaction")).is_empty()


func test_unaware_or_disabled_never_pays() -> void:
	for status in ["unaware", "staggered", "stumbled", "broken", "shock"]:
		var state := Practice.active(Practice.BROKEN, true)
		if status == "unaware":
			state.aggro = 20.0
		else:
			state.status = {"A": status}
		var result := S.play(PracticeResolver.new(state), [S.strike("A")])
		assert_array(S.rows(result, "reaction")).is_empty()
		assert_float(result.state.hp.A).is_zero()


func test_only_own_completion_renews_allowance() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.hp.A = 1000.0
	state.seed = S.seed_for({"you:1:A": "dodge", "you:2:A": "block", "you:3:A": "block"})
	assert_int(state.seed).is_greater(0)
	var sim := PracticeResolver.new(state)
	var actions := [S.strike("A"), S.strike("A"), S.strike("A")]
	var result := S.play(sim, actions)
	assert_array(S.column(S.rows(result, "reaction"), "tick")).is_equal([140, 840])
	var hold := {
		"kind": "wait",
		"start": -1,
		"end": 2000,
		"ordinal": 1,
		"from": state.positions.A,
		"to": state.positions.A
	}
	sim = PracticeResolver.new(state, {"A": hold})
	S.play(sim, [S.strike("A")])
	assert_bool(sim._spent.has("A")).is_true()
	S.play(sim, [WAIT])
	assert_bool(sim._spent.has("A")).is_false()


func test_chip_and_backlash() -> void:
	for hp in [4.0, 100.0]:
		var state := Practice.active(Practice.BROKEN, true)
		state.positions.D = Vector2(40, 40)
		state.player_hp = hp
		var result := S.play(PracticeResolver.new(state), [S.strike("A")])
		var chip: Dictionary = S.own(result, "rung")[0]
		assert_str(chip.outcome).is_equal("chip")
		assert_float(chip.damage).is_equal(4.0)
		assert_int(chip.delay).is_equal(350 if hp > 4 else 0)
	var wave := Practice.active(Practice.ACTIVE_WAVE, true)
	wave.player_hp = 500.0
	wave.seed = Practice.ROUTE_SEED
	wave.positions.A = Vector2(-32, 0)
	var sim := PracticeResolver.new(wave)
	var result := S.play(sim, [S.strike("A"), WAIT, WAIT])
	assert_str(S.own(result, "rung")[0].outcome).is_equal("backlash")
	assert_int(sim._drift.you).is_equal(1)
	var before := sim.snapshot()
	var plan := sim.preview(before, Practice.chart(before, [S.point(Vector2.DOWN * 72), WAIT]))
	assert_float(plan.marks[0].reach).is_equal_approx(38.4, 0.001)
	S.play(sim, [WAIT])
	assert_int(sim._drift.you).is_zero()


func test_elapsed_refill_idle_cap_and_death() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.body = 0.0
	var sim := PracticeResolver.new(state)
	for i in 32:
		sim.preview(sim.snapshot(), Practice.chart(sim.snapshot(), [WAIT]))
	assert_float(sim.snapshot().body).is_zero()
	var tired := S.play(sim, [S.strike("A")])
	assert_str(S.own(tired, "impact")[0].outcome).is_equal("shortfall")
	assert_float(tired.state.body).is_equal_approx(8.4, 0.0001)
	var split := S.play(PracticeResolver.new(state), [WAIT, WAIT, WAIT, WAIT])
	assert_float(split.state.body).is_equal_approx(tired.state.body, 0.0001)
	state.body = Practice.BODY.max_body
	assert_float(S.play(PracticeResolver.new(state), [WAIT]).state.body).is_equal(state.body)
	sim = PracticeResolver.new(state)
	S.play(sim, [S.strike("A")])
	assert_float(sim._pools.A.current).is_equal_approx(135.84, 0.001)


func test_none_does_not_reserve_and_turned_has_no_delay() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.hp = {"A": 100.0}
	state.positions = {"A": state.positions.A}
	state.seed = S.seed_for({"you:1:A": "none", "you:2:A": "counter"})
	var result := S.play(PracticeResolver.new(state), [S.strike("A"), S.strike("A"), WAIT])
	assert_array(S.column(S.rows(result, "reaction"), "tick")).is_equal([490])
	assert_array(S.column(S.own(result, "rung"), "outcome")).is_equal(["turned"])
	assert_int(S.own(result, "start").back().tick).is_equal(700)


func test_speed_and_pursuit_use_fight_refill() -> void:
	var state := Practice.active(Practice.ACTIVE_WAVE, true)
	state.speed = 2.0
	state.player_hp = 500.0
	var sim := PracticeResolver.new(state)
	sim._pools.A.current = 0.0
	var result := S.play(sim, [WAIT])
	var moves := S.rows(result, "arrival").filter(func(row): return row.actor == "A")
	assert_int(moves.front().tick).is_equal(350)
	assert_float(sim._pools.A.current).is_equal_approx(8.4, 0.0001)
