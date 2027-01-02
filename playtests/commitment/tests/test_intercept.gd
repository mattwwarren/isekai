extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const ORDER := ["A", "B", "D", "C"]


func test_matched_intercept_or_paid_miss() -> void:
	for fixture in [Practice.APPROACH, Practice.LATE]:
		var sim := PracticeResolver.new(Practice.active(fixture, true))
		var state := sim.snapshot()
		var actions := ORDER.map(S.strike)
		var chart := Practice.chart(state, actions)
		var plan := sim.preview(state, chart)
		assert_array(S.column(plan.marks, "start")).is_equal([0, 350, 700, 1050])
		assert_int(plan.ready).is_equal(1400)
		var result := S.play(sim, actions)
		var impacts := S.own(result, "impact")
		assert_array(S.column(impacts, "tick")).is_equal([140, 490, 840, 1190])
		var late: bool = fixture == Practice.LATE
		assert_array(S.column(impacts, "target")).is_equal(["A", "B", "" if late else "D", "C"])
		assert_array(S.column(S.own(result, "start"), "cost")).is_equal([15.0, 15.0, 15.0, 15.0])
		assert_int(S.rows(result, "arrival")[0].tick).is_equal(841 if late else 840)
		var release: Dictionary = S.own(result, "release")[2]
		assert_int(release.tick).is_equal(839)
		assert_vector(release.aim).is_equal(Vector2(96, 40).normalized())
		assert_vector(impacts[2].aim).is_equal(release.aim)
		assert_str(impacts[2].outcome).is_equal("empty" if late else "hit")
		assert_float(result.state.hp.D).is_equal(10.0 if late else 0.0)
		assert_int(S.own(result, "complete").back().tick).is_equal(1400)
		assert_dict(sim.resolve(state, chart)).is_equal(result)


func test_place_and_obstruction() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	var actions := [S.strike("A"), S.strike("B"), S.point(Vector2(64, 40))]
	var result := S.play(PracticeResolver.new(state), actions)
	assert_str(S.own(result, "impact")[2].target).is_equal("D")
	state.positions.A = Vector2(36, 0)
	var first := S.play(PracticeResolver.new(state), [S.strike("C")])
	assert_str(S.own(first, "impact")[0].target).is_equal("A")
	assert_float(first.state.hp.C).is_equal(10.0)
	state.obstacles = {"wall": Vector2(32, 0)}
	var blocked := S.play(PracticeResolver.new(state), [S.point(Vector2(72, 0))])
	assert_str(S.own(blocked, "impact")[0].reason).is_equal("Obstructed")
	assert_array(S.rows(blocked, "reaction")).is_empty()


func test_tracking_limit_lost_sight_and_release() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	for angle in [10.0, 80.0]:
		var swing := {
			"from": Vector2.ZERO,
			"target": "C",
			"last": state.positions.C,
			"start": 0,
			"release": 139,
			"reach": 64.0
		}
		PracticeAim.begin(swing)
		state.positions.C = Vector2(72, 0).rotated(deg_to_rad(angle))
		PracticeAim.track(state, "you", swing, 70)
		assert_float(rad_to_deg(swing.aim.angle())).is_equal_approx(minf(angle, 15.11), 0.1)
		var aimed: Vector2 = swing.aim
		for hidden in [Vector2(500, 100), Vector2(500, -100)]:
			state.positions.C = hidden
			PracticeAim.track(state, "you", swing, 139)
			assert_vector(swing.aim).is_equal(aimed)
		state.positions.C = Vector2(72, 0)
		PracticeAim.track(state, "you", swing, 140)
		assert_vector(swing.aim).is_equal(aimed)


func test_unseen_inputs_and_bad_envelopes() -> void:
	var initial := Practice.active(Practice.APPROACH, true)
	initial.positions.D = Vector2(500, 0)
	var sim := PracticeResolver.new(initial)
	var state := sim.snapshot()
	assert_bool(state.positions.has("D")).is_false()
	assert_bool(state.has("seed")).is_false()
	for bad in [
		S.strike("D"),
		S.point(Vector2(INF, 0)),
		S.point(Vector2(NAN, 0)),
		S.strike("A").merged({"point": Vector2.ZERO}),
		S.strike("A").merged({"start": 7}),
		{"kind": "wait", "section": "reached"},
		{"kind": "wait", "section": 1},
		{"kind": "wait", "section": "maybe"}
	]:
		assert_bool(S.play(sim, [bad]).valid).is_false()
		assert_dict(sim.snapshot()).is_equal(state)
	var chart := Practice.chart(state, [S.strike("A")])
	assert_bool(sim.resolve(state, chart.merged({"revision": -1}, true)).valid).is_false()
	var before := sim.preview(state, chart)
	initial.positions.D = Vector2(0, -600)
	var other := PracticeResolver.new(initial)
	other._charts.D = []
	assert_dict(other.snapshot()).is_equal(state)
	assert_dict(other.preview(state, chart)).is_equal(before)
	assert_dict(sim.resolve(state, chart)).is_equal(other.resolve(state, chart))


func test_point_moves_arrival_without_extra_cycle() -> void:
	for dex in [68, 69]:
		var state := Practice.active(Practice.APPROACH)
		state.dex = float(dex)
		var actions := []
		for i in 5:
			actions.append({"kind": "step", "direction": Vector2i.DOWN})
		var result := S.play(PracticeResolver.new(state), actions)
		assert_int(S.own(result, "start").size()).is_equal(5)
		var arrivals := S.own(result, "arrival")
		assert_int(arrivals.size()).is_equal(4)
		assert_int(arrivals[0].tick).is_equal(294 if dex == 68 else 287)


func test_person_moves_at_release_or_after_it() -> void:
	for tick in [139, 140]:
		var state := Practice.active(Practice.APPROACH, true)
		var path := {
			"kind": "step",
			"from": state.positions.B,
			"to": Vector2(32, -72),
			"ordinal": 1,
			"start": tick - 700,
			"end": tick
		}
		var result := S.play(PracticeResolver.new(state, {"B": path}), [S.strike("B")])
		var release: Dictionary = S.own(result, "release")[0]
		var hit: Dictionary = S.own(result, "impact")[0]
		assert_vector(hit.aim).is_equal(release.aim)
		assert_str(hit.target).is_equal("B" if tick == 139 else "")
		assert_vector(hit.observed).is_equal(path.to)
		if tick == 140:
			assert_vector(release.aim).is_equal(Vector2.UP)
			assert_str(hit.reason).is_equal("Off line")


func test_frozen_bearing_after_loss_and_hidden_source() -> void:
	var state := Practice.active(Practice.APPROACH, true)
	state.sight = 75.0
	var path := {
		"kind": "step",
		"from": state.positions.B,
		"to": Vector2(32, -72),
		"ordinal": 1,
		"start": -630,
		"end": 70
	}
	var first := S.play(PracticeResolver.new(state, {"B": path}), [S.strike("B")])
	path.to = Vector2(-32, -72)
	var second := S.play(PracticeResolver.new(state, {"B": path}), [S.strike("B")])
	assert_dict(first).is_equal(second)
	assert_vector(S.own(first, "release")[0].aim).is_equal(Vector2.UP)
	assert_str(S.own(first, "impact")[0].reason).is_equal("Sight lost")
	assert_bool(first.state.positions.has("B")).is_false()
