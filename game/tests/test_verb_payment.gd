extends GdUnitTestSuite

# RFC 0015 B3 (D-FALLBACK, D-INFUSE, D-RED): the pure arithmetic of what a verb costs
# and which pool pays for it. `VerbPayment.route` is the one routing rule; every row of
# the truth table in the plan is pinned here, and the rows the arithmetic cannot reach
# are shown unreachable by sweep.
#
# Fixtures: a player in an arena with the default pools (body 150, mana 100). The
# authored strike costs 15, so the infusion mana is 7.5 and the markup at the default
# ratio is 2.0.

const AUTHORED_COST := 15.0
const INFUSION := 7.5
const EPS := 0.001

## The four booleans of the routing rule, as (B, I, Fp, Fi), for the 10 reachable rows.
const REACHABLE := [
	[true, true, true, true],
	[true, true, true, false],
	[true, true, false, false],
	[true, false, true, false],
	[true, false, false, false],
	[false, true, true, true],
	[false, true, true, false],
	[false, true, false, false],
	[false, false, true, false],
	[false, false, false, false],
]

var _arena: Arena
var _player: PlayerActor
var _authored: VerbSpec


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	auto_free(fight["enemy"])
	_authored = _player.verb_controller.verb_params.get_spec("strike")


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A per-resolution copy of the authored strike with its body cost moved, as a skill
## fold or a D-VERBMOD offset would leave it.
func _effective(cost: float) -> VerbSpec:
	var spec: VerbSpec = _authored.duplicate()
	spec.cost = cost
	return spec


## The plan a heat-infused strike resolves with, begun against `effective`.
func _infused(effective: VerbSpec) -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	VerbPayment.begin(_player, "strike", _authored, effective, {"infusion": "heat"}, "")


func _set_pools(body: float, mana: float) -> void:
	_player.body_component.current = body
	_player.mana_component.current = mana


## The 4-tuple (B, I, Fp, Fi) of the routing rule for `effective`, read through the
## pools' own affordability, not through `VerbPayment`'s routing.
func _booleans(effective: VerbSpec) -> Array:
	var plan := VerbPayment.plan_of(effective)
	var infusion := 0.0 if plan == null else plan.infusion_mana
	var cost := effective.cost
	var markup := VerbPayment.fallback_markup(
		_player.mana_component.mana_params.max_mana, _player.body_component.body_params.max_body
	)
	var body := _player.body_component.can_spend(cost)
	var infuse := infusion == 0.0 or _player.mana_component.can_spend(infusion)
	var plain := cost > 0.0 and _player.mana_component.can_spend(markup * cost)
	var infused := cost > 0.0 and _player.mana_component.can_spend(markup * (cost + infusion))
	return [body, infuse, plain, infused]


# --- The markup ------------------------------------------------------------------


func test_the_markup_is_top_at_or_below_a_one_to_one_ratio() -> void:
	assert_float(VerbPayment.fallback_markup(100.0, 150.0)).is_equal_approx(2.0, EPS)
	assert_float(VerbPayment.fallback_markup(150.0, 150.0)).is_equal_approx(2.0, EPS)


func test_the_markup_is_bottom_at_a_two_to_one_ratio_and_beyond() -> void:
	assert_float(VerbPayment.fallback_markup(300.0, 150.0)).is_equal_approx(1.25, EPS)
	assert_float(VerbPayment.fallback_markup(600.0, 150.0)).is_equal_approx(1.25, EPS)


func test_the_markup_is_linear_between_and_hits_the_midpoint_at_one_and_a_half() -> void:
	assert_float(VerbPayment.fallback_markup(225.0, 150.0)).is_equal_approx(1.625, EPS)


func test_a_body_with_no_maximum_is_guarded_not_divided_by() -> void:
	assert_float(VerbPayment.fallback_markup(100.0, 0.0)).is_equal_approx(1.25, EPS)
	assert_float(VerbPayment.fallback_markup(0.0, 0.0)).is_equal_approx(2.0, EPS)


# --- The routing rule, every reachable row --------------------------------------


func test_each_reachable_row_routes_as_the_truth_table_says() -> void:
	# [body, mana, effective cost, expected route] with the authored cost 15 and an
	# infused strike unless noted. Rows 6 and 14 move the effective cost below the
	# authored one, while the infusion stays half the authored cost.
	var rows := [
		[150.0, 100.0, 15.0, VerbPayment.Route.NORMAL],  # row 1
		[150.0, 40.0, 15.0, VerbPayment.Route.NORMAL],  # row 2
		[150.0, 20.0, 15.0, VerbPayment.Route.NORMAL],  # row 4
		[150.0, 6.5, 3.0, VerbPayment.Route.RED_MANA],  # row 6
		[150.0, 5.0, 15.0, VerbPayment.Route.RED_MANA],  # row 8
		[10.0, 100.0, 15.0, VerbPayment.Route.FALLBACK],  # row 9
		[10.0, 40.0, 15.0, VerbPayment.Route.RED_BODY],  # row 10
		[10.0, 20.0, 15.0, VerbPayment.Route.RED_BODY],  # row 12
		[2.0, 6.5, 3.0, VerbPayment.Route.RED_BODY],  # row 14
		[10.0, 5.0, 15.0, VerbPayment.Route.RED_BODY],  # row 16
	]
	for row: Array in rows:
		var effective := _effective(row[2])
		_set_pools(row[0], row[1])
		_infused(effective)
		(
			assert_int(VerbPayment.route(_player, effective))
			. override_failure_message("body %s mana %s cost %s" % [row[0], row[1], row[2]])
			. is_equal(row[3])
		)


func test_the_reachable_rows_are_exactly_the_ten_the_truth_table_names() -> void:
	var seen := {}
	for body: float in [-5.0, 0.0, 2.0, 10.0, 150.0]:
		for mana in range(-10, 201):
			for cost: float in [0.0, 3.0, 15.0, 30.0]:
				_set_pools(body, float(mana))
				var effective := _effective(cost)
				_infused(effective)
				seen[_booleans(effective)] = true
	for tuple: Array in seen:
		(
			assert_bool(REACHABLE.has(tuple))
			. override_failure_message("an impossible row occurred: %s" % str(tuple))
			. is_true()
		)
	assert_int(seen.size()).is_equal(REACHABLE.size())


func test_a_cost_zero_verb_never_falls_back_and_rolls_red_against_body() -> void:
	_set_pools(-5.0, 100.0)
	var effective := _effective(0.0)
	_infused(effective)
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.RED_BODY)
	assert_bool(VerbPayment.can_start(_player, effective)).is_false()


# --- Plain verbs ------------------------------------------------------------------


func test_a_plain_verb_with_body_pays_body() -> void:
	_set_pools(150.0, 100.0)
	var effective := _effective(AUTHORED_COST)
	VerbPayment.begin(_player, "strike", _authored, effective, {}, "")
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.NORMAL)
	assert_bool(VerbPayment.can_start(_player, effective)).is_true()


func test_a_plain_verb_short_in_body_with_mana_covering_it_falls_back() -> void:
	_set_pools(10.0, 100.0)
	var effective := _effective(AUTHORED_COST)
	VerbPayment.begin(_player, "strike", _authored, effective, {}, "")
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.FALLBACK)


func test_a_plain_verb_short_in_both_pools_rolls_red_against_body() -> void:
	_set_pools(10.0, 5.0)
	var effective := _effective(AUTHORED_COST)
	VerbPayment.begin(_player, "strike", _authored, effective, {}, "")
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.RED_BODY)


func test_a_plain_verb_never_routes_to_a_mana_red_even_with_mana_in_the_red() -> void:
	_set_pools(150.0, -50.0)
	var effective := _effective(AUTHORED_COST)
	VerbPayment.begin(_player, "strike", _authored, effective, {}, "")
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.NORMAL)


# --- The charge -------------------------------------------------------------------


func test_a_normal_infused_press_pays_body_the_cost_and_mana_the_infusion() -> void:
	_set_pools(150.0, 100.0)
	var effective := _effective(AUTHORED_COST)
	_infused(effective)
	VerbPayment.charge(_player, effective)
	assert_float(_player.body_component.current).is_equal_approx(150.0 - AUTHORED_COST, EPS)
	assert_float(_player.mana_component.current).is_equal_approx(100.0 - INFUSION, EPS)


func test_a_fallback_charges_the_whole_infused_unit_in_mana_and_marks_it_paid() -> void:
	_set_pools(10.0, 100.0)
	var effective := _effective(AUTHORED_COST)
	_infused(effective)
	VerbPayment.charge(_player, effective)
	# markup 2.0 * (15 + 7.5) = 45 in mana, body untouched.
	assert_float(_player.body_component.current).is_equal_approx(10.0, EPS)
	assert_float(_player.mana_component.current).is_equal_approx(100.0 - 45.0, EPS)
	assert_bool(VerbPayment.plan_of(effective).fallback_paid).is_true()


func test_a_refused_route_charges_nothing_and_marks_no_fallback() -> void:
	_set_pools(10.0, 5.0)
	var effective := _effective(AUTHORED_COST)
	_infused(effective)
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.RED_BODY)
	assert_bool(VerbPayment.plan_of(effective).fallback_paid).is_false()


# --- The infusion basis (R6) ------------------------------------------------------


func test_the_infusion_mana_is_half_the_authored_cost_not_the_effective_one() -> void:
	# A skill fold or B4's discount lowers the effective cost to 7.5. The infusion must
	# still be half the undiscounted 15, not half the discounted 7.5 (3.75).
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	var fresh := _effective(7.5)
	VerbPayment.begin(_player, "strike", _authored, fresh, {"infusion": "heat"}, "")
	assert_float(VerbPayment.plan_of(fresh).infusion_mana).is_equal_approx(INFUSION, EPS)
	assert_bool(absf(VerbPayment.plan_of(fresh).infusion_mana - 3.75) > EPS).is_true()


# --- Plan begin --------------------------------------------------------------------


func test_an_unheld_type_gives_a_plain_plan() -> void:
	var effective := _effective(AUTHORED_COST)
	var carried := VerbPayment.begin(
		_player, "strike", _authored, effective, {"infusion": "heat"}, ""
	)
	var plan := VerbPayment.plan_of(effective)
	assert_str(plan.type).is_empty()
	assert_float(plan.infusion_mana).is_equal_approx(0.0, EPS)
	assert_str(carried).is_empty()


func test_dark_gives_a_plain_plan_even_if_named() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect({"damage_type": "dark"})])
	var effective := _effective(AUTHORED_COST)
	VerbPayment.begin(_player, "strike", _authored, effective, {"infusion": "dark"}, "")
	assert_str(VerbPayment.plan_of(effective).type).is_empty()


func test_a_non_infusable_verb_gives_a_plain_plan() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	var dodge: VerbSpec = _player.verb_controller.verb_params.get_spec("dodge")
	var effective: VerbSpec = dodge.duplicate()
	VerbPayment.begin(_player, "dodge", dodge, effective, {"infusion": "heat"}, "")
	assert_str(VerbPayment.plan_of(effective).type).is_empty()


func test_a_valid_infused_strike_returns_the_infusion_type_over_a_skill_type() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	var effective := _effective(AUTHORED_COST)
	var carried := VerbPayment.begin(
		_player, "strike", _authored, effective, {"infusion": "heat"}, "chill"
	)
	assert_str(carried).is_equal("heat")


func test_a_social_verb_keeps_the_strike_type_it_was_given() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	var persuade: VerbSpec = _player.verb_controller.verb_params.get_spec("persuade")
	var effective: VerbSpec = persuade.duplicate()
	var carried := VerbPayment.begin(
		_player, "persuade", persuade, effective, {"infusion": "heat"}, "chill"
	)
	assert_str(carried).is_equal("chill")
