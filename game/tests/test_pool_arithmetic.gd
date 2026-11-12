extends GdUnitTestSuite

# The shared pool arithmetic in isolation (RFC 0015 B1). `BodyComponent` and
# `ManaComponent` both delegate here, so these pin the rule once; the component
# suites pin only what each pool adds on top.


func _pool(maximum: float, current: float, regen := 0.0) -> PoolArithmetic:
	var pool := PoolArithmetic.new()
	pool.maximum = maximum
	pool.current = current
	pool.regen_per_second = regen
	return pool


func test_an_affordable_spend_lowers_the_pool_and_reports_true() -> void:
	var pool := _pool(100.0, 80.0)
	assert_bool(pool.spend(30.0)).is_true()
	assert_float(pool.current).is_equal_approx(50.0, 0.001)


func test_an_unaffordable_spend_reports_false_and_still_drains_into_the_red() -> void:
	var pool := _pool(100.0, 20.0)
	assert_bool(pool.spend(50.0)).is_false()
	assert_float(pool.current).is_equal_approx(-30.0, 0.001)


func test_the_deficit_floors_at_one_full_pool_below_zero() -> void:
	var pool := _pool(100.0, 0.0)
	pool.spend(1000.0)
	assert_float(pool.current).is_equal_approx(-100.0, 0.001)


func test_refund_caps_at_maximum() -> void:
	var pool := _pool(100.0, 90.0)
	pool.refund(50.0)
	assert_float(pool.current).is_equal_approx(100.0, 0.001)


func test_refund_climbs_out_of_the_red() -> void:
	var pool := _pool(100.0, -40.0)
	pool.refund(10.0)
	assert_float(pool.current).is_equal_approx(-30.0, 0.001)


func test_can_spend_is_false_while_in_the_red() -> void:
	var pool := _pool(100.0, -1.0)
	assert_bool(pool.can_spend(0.5)).is_false()


func test_recharge_adds_rate_times_elapsed_seconds_through_the_red() -> void:
	var pool := _pool(100.0, -50.0, 18.0)
	pool.recharge_out_of_combat(1000)
	assert_float(pool.current).is_equal_approx(-32.0, 0.001)


func test_percent_is_signed_and_clamped() -> void:
	assert_float(_pool(200.0, 100.0).percent()).is_equal_approx(50.0, 0.001)
	assert_float(_pool(100.0, -50.0).percent()).is_equal_approx(-50.0, 0.001)
	assert_float(_pool(100.0, -100.0).percent()).is_equal_approx(-100.0, 0.001)


func test_percent_of_a_zero_maximum_is_zero() -> void:
	assert_float(_pool(0.0, 0.0).percent()).is_equal_approx(0.0, 0.001)
