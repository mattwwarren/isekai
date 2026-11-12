extends GdUnitTestSuite

# RFC 0015 B4 (proposal D-MOMENTUM) meets B3 (D-FALLBACK): mana is never discounted.
# A body paying wholly in mana pays the markup over the undiscounted unit, so a
# body out of body cannot spam one verb for cheaper mana; only the body-pool gate,
# the roll and the body charge read the discounted cost. Equal pools (body 100,
# mana 100) give markup 2.0, as in `test_mana_fallback.gd`.

const STREAK := ContractConditionChecks.EVENT_CTX_STREAK_FIELD
const FALLBACK := ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD
const RED := MomentumSupport.EVENT_CTX_RED_FIELD
const STRIKE_COST := 15.0
const MARKUP := 2.0

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	MomentumSupport.toughen(_enemy)
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _strike(aim: Dictionary = {}) -> Dictionary:
	var full := {"target": _enemy}
	for key in aim:
		full[key] = aim[key]
	return MomentumSupport.press(_player, VerbParams.STRIKE, full)


func _build_run(count: int) -> void:
	for _index in count:
		_strike()


func _short_body(body: float, mana: float = -1.0) -> void:
	_player.body_component.current = body
	_player.mana_component.current = (
		_player.mana_component.mana_params.max_mana if mana < 0.0 else mana
	)


func _ctx(pressed: Dictionary) -> Dictionary:
	return pressed["event"][ContractVocabulary.EVENT_CTX_FIELD]


func test_the_fallback_price_does_not_shrink_as_the_streak_grows() -> void:
	for expected in 7:
		_short_body(5.0)
		var pressed := _strike()
		var ctx := _ctx(pressed)
		assert_int(int(ctx[STREAK])).is_equal(expected)
		(
			assert_bool(ctx.get(FALLBACK, false))
			. override_failure_message("press %d" % expected)
			. is_true()
		)
		assert_float(pressed["body_delta"]).is_equal_approx(0.0, 0.001)
		(
			assert_float(pressed["mana_delta"])
			. override_failure_message("press %d" % expected)
			. is_equal_approx(MARKUP * STRIKE_COST, 0.001)
		)


func test_a_body_short_fallback_at_streak_four_costs_what_it_does_at_streak_zero() -> void:
	_short_body(5.0)
	var at_zero := _strike()
	_player.verb_momentum_component.reset()
	_player.body_component.reset()
	_build_run(4)
	_short_body(5.0)
	var at_four := _strike()
	assert_int(int(_ctx(at_four)[STREAK])).is_equal(4)
	assert_bool(_ctx(at_four)[FALLBACK]).is_true()
	assert_float(at_four["mana_delta"]).is_equal_approx(at_zero["mana_delta"], 0.001)
	assert_float(at_four["mana_delta"]).is_equal_approx(MARKUP * STRIKE_COST, 0.001)


func test_an_infused_fallback_at_streak_four_pays_the_full_infused_unit() -> void:
	_build_run(4)
	_short_body(5.0)
	var pressed := _strike({"infusion": "heat"})
	var ctx := _ctx(pressed)
	assert_int(int(ctx[STREAK])).is_equal(4)
	assert_bool(ctx[FALLBACK]).is_true()
	# markup 2.0 * (15 + 7.5) = 45, the same as at streak 0.
	assert_float(pressed["mana_delta"]).is_equal_approx(
		MARKUP * (STRIKE_COST + VerbPayment.INFUSION_MANA_SHARE * STRIKE_COST), 0.001
	)


func test_the_discount_keeps_a_body_that_covers_it_out_of_the_fallback() -> void:
	_build_run(4)
	_short_body(10.0)
	var pressed := _strike()
	assert_bool(_ctx(pressed).has(FALLBACK)).is_false()
	assert_bool(_ctx(pressed).has(RED)).is_false()
	assert_float(pressed["body_delta"]).is_equal_approx(STRIKE_COST * 0.6, 0.001)
	assert_float(pressed["mana_delta"]).is_equal_approx(0.0, 0.001)


func test_the_same_body_at_streak_zero_falls_back() -> void:
	_short_body(10.0)
	var pressed := _strike()
	assert_bool(_ctx(pressed)[FALLBACK]).is_true()


func test_the_fallback_gate_reads_the_undiscounted_unit() -> void:
	_build_run(4)
	# Discounted: 2.0 x 9 = 18 <= 20 would fall back. Undiscounted: 2.0 x 15 = 30 > 20.
	_short_body(5.0, 20.0)
	var pressed := _strike()
	var ctx := _ctx(pressed)
	assert_bool(ctx.has(FALLBACK)).is_false()
	assert_str(str(ctx[RED]["pool"])).is_equal("body")


func test_route_reads_the_plans_full_cost_for_the_fallback_share() -> void:
	var effective := VerbSpec.new()
	effective.cost = STRIKE_COST * 0.6
	effective.set_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META, STRIKE_COST)
	VerbPayment.begin(_player, VerbParams.STRIKE, effective, effective, {}, "")
	assert_float(VerbPayment.plan_of(effective).full_cost).is_equal_approx(STRIKE_COST, 0.001)
	_short_body(5.0, 20.0)
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.RED_BODY)
	_short_body(5.0, 30.0)
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.FALLBACK)
	_short_body(10.0)
	assert_int(VerbPayment.route(_player, effective)).is_equal(VerbPayment.Route.NORMAL)


func test_a_bare_spec_with_no_plan_reads_its_own_cost_as_the_full_cost() -> void:
	var bare := VerbSpec.new()
	bare.cost = 9.0
	_short_body(5.0, 20.0)
	assert_int(VerbPayment.route(_player, bare)).is_equal(VerbPayment.Route.FALLBACK)
	_short_body(5.0, 17.0)
	assert_int(VerbPayment.route(_player, bare)).is_equal(VerbPayment.Route.RED_BODY)
