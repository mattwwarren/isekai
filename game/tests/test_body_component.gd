extends GdUnitTestSuite

# The body pool's arithmetic in isolation (RFC 0015 B1, proposal D-POOLS). It
# mirrors `test_mana_component.gd`: the verb-side behaviour (what a verb pays from
# body, and what the red does about it) lives in `test_body_pool_verbs.gd` and
# `test_body_red.gd`.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_starts_full_at_the_base_maximum() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	assert_float(component.body_params.max_body).is_equal_approx(150.0, 0.001)
	assert_float(component.current).is_equal_approx(150.0, 0.001)


func test_spending_past_empty_goes_negative_instead_of_clamping_at_zero() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	assert_bool(component.spend(30.0)).is_true()
	assert_float(component.current).is_equal_approx(120.0, 0.001)
	(
		assert_bool(component.spend(200.0))
		. override_failure_message("a spend the pool cannot cover still reports unaffordable")
		. is_false()
	)
	(
		assert_float(component.current)
		. override_failure_message("the pool must record the deficit, not clamp it away")
		. is_equal_approx(-80.0, 0.001)
	)


func test_the_deficit_floors_at_one_full_pool() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.spend(component.body_params.max_body * 5.0)
	assert_float(component.current).is_equal_approx(-150.0, 0.001)
	assert_bool(component.is_at_floor()).is_true()


func test_can_spend_is_the_affordability_check() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	assert_bool(component.can_spend(150.0)).is_true()
	assert_bool(component.can_spend(150.5)).is_false()


func test_reset_restores_the_full_pool() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.spend(400.0)
	component.reset()
	assert_float(component.current).is_equal_approx(150.0, 0.001)


func test_refund_never_overfills() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.spend(10.0)
	component.refund(1000.0)
	assert_float(component.current).is_equal_approx(150.0, 0.001)


func test_percent_is_signed_and_floors_at_minus_one_hundred() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.spend(75.0)
	assert_float(component.percent()).is_equal_approx(50.0, 0.001)
	component.spend(1000.0)
	assert_float(component.percent()).is_equal_approx(-100.0, 0.001)


func test_recharge_out_of_combat_adds_rate_times_ticks_and_ignores_no_time() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.spend(100.0)
	component.recharge_out_of_combat(0)
	assert_float(component.current).is_equal_approx(50.0, 0.001)
	component.recharge_out_of_combat(-500)
	assert_float(component.current).is_equal_approx(50.0, 0.001)
	component.recharge_out_of_combat(1000)
	assert_float(component.current).is_equal_approx(68.0, 0.001)


func test_recharge_in_combat_adds_the_slow_rate_through_zero_and_caps() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.current = -3.0
	component.recharge_in_combat(0)
	assert_float(component.current).is_equal_approx(-3.0, 0.001)
	component.recharge_in_combat(-500)
	assert_float(component.current).is_equal_approx(-3.0, 0.001)
	component.recharge_in_combat(1000)
	assert_float(component.current).is_equal_approx(3.0, 0.001)
	component.recharge_in_combat(1000000)
	assert_float(component.current).is_equal_approx(150.0, 0.001)


func test_the_in_combat_rate_is_six_and_slower_than_out_of_combat() -> void:
	var shipped: BodyParams = load("res://resources/defaults/body_params.tres")
	for params: BodyParams in [BodyParams.new(), shipped]:
		assert_float(params.in_combat_regen_per_second).is_equal_approx(6.0, 0.001)
		assert_float(params.in_combat_regen_per_second).is_less(
			params.out_of_combat_regen_per_second
		)


func test_the_default_regen_rate_is_the_mana_rate() -> void:
	var body := BodyParams.new()
	var mana := ManaParams.new()
	assert_float(body.out_of_combat_regen_per_second).is_equal_approx(
		mana.out_of_combat_regen_per_second, 0.001
	)


func test_apply_vitals_repeated_frame_is_a_no_op() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	assert_float(component.body_params.max_body).is_equal_approx(170.0, 0.001)


func test_apply_vitals_a_smaller_bonus_lowers_the_maximum_by_the_difference() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 5.0))
	assert_float(component.body_params.max_body).is_equal_approx(155.0, 0.001)


func test_apply_vitals_clamps_current_under_a_shrunk_maximum() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	component.current = 170.0
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 0.0))
	assert_float(component.current).is_equal_approx(150.0, 0.001)


func test_an_absent_body_bonus_means_zero_and_decays_a_granted_one() -> void:
	var component: BodyComponent = auto_free(TestSupport.make_body_component())
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 12.0))
	assert_float(component.body_params.max_body).is_equal_approx(162.0, 0.001)
	component.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0))
	assert_float(component.body_params.max_body).is_equal_approx(150.0, 0.001)


func test_body_params_is_duplicated_per_instance_so_two_actors_never_share() -> void:
	var first: BodyComponent = auto_free(BodyComponent.new())
	var second: BodyComponent = auto_free(BodyComponent.new())
	add_child(first)
	add_child(second)
	first.body_params.max_body = 999.0
	assert_bool(first.body_params == second.body_params).is_false()
	assert_float(second.body_params.max_body).is_equal_approx(150.0, 0.001)
