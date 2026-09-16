extends GdUnitTestSuite

# The pool itself, in isolation. Nothing here regenerates — D-MANA leaves
# refilling to meditation and death — and nothing here stops at zero, because
# spending past empty is the whole of D-RED.
#
# What a verb does about an empty pool is `test_verb_controller_red.gd`'s; this
# suite only pins the arithmetic underneath it.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_starts_full() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	assert_float(component.current).is_equal_approx(component.mana_params.max_mana, 0.001)


## The old behaviour clamped at zero, which flattened exactly the reading D-RED
## prices its roll against. The new floor is one full pool below zero — the same
## cap the oracle simulator uses (D-SPLIT).
func test_spending_past_empty_goes_negative_instead_of_clamping_at_zero() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	assert_bool(component.spend(30.0)).is_true()
	assert_float(component.current).is_equal_approx(70.0, 0.001)
	(
		assert_bool(component.spend(100.0))
		. override_failure_message("a spend the pool cannot cover still reports unaffordable")
		. is_false()
	)
	(
		assert_float(component.current)
		. override_failure_message("the pool must record the deficit, not clamp it away")
		. is_equal_approx(-30.0, 0.001)
	)


func test_the_deficit_floors_at_one_full_pool() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	component.spend(component.mana_params.max_mana * 5.0)
	(
		assert_float(component.current)
		. override_failure_message("D-RED caps the deficit at one pool; the floor holds it there")
		. is_equal_approx(-component.mana_params.max_mana, 0.001)
	)


## `mana_pct` is a signed percentage in `contract/schema/event.json`, floored at
## -100 rather than 0 — a body in the red has to be able to say so.
## The same delta rule `PlayerActor.apply_vitals` carries, at the layer that
## actually owns the field. A frame states an absolute bonus; only the change
## since the last one moves the pool, which is what keeps `RunState`'s survival
## upgrade and `DebugLoadout`'s dev flag — both of which write this same field on
## their own — from being silently discarded by the next refresh.
func test_apply_max_mana_bonus_applies_as_a_delta_against_the_last_bonus() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	var base := component.mana_params.max_mana

	component.apply_max_mana_bonus(20.0)
	assert_float(component.mana_params.max_mana).is_equal_approx(base + 20.0, 0.001)

	component.apply_max_mana_bonus(20.0)
	(
		assert_float(component.mana_params.max_mana)
		. override_failure_message("a repeated bonus is the same growth restated, not more of it")
		. is_equal_approx(base + 20.0, 0.001)
	)

	component.apply_max_mana_bonus(35.0)
	(
		assert_float(component.mana_params.max_mana)
		. override_failure_message("a larger bonus is worth its difference, not its whole self")
		. is_equal_approx(base + 35.0, 0.001)
	)

	component.apply_max_mana_bonus(5.0)
	(
		assert_float(component.mana_params.max_mana)
		. override_failure_message("a decayed refresh walks the same delta back down")
		. is_equal_approx(base + 5.0, 0.001)
	)


func test_percent_reports_negative_in_the_red() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	component.spend(150.0)
	assert_float(component.percent()).is_equal_approx(-50.0, 0.001)
	component.spend(1000.0)
	(
		assert_float(component.percent())
		. override_failure_message("percent must stay inside the contract's [-100, 100]")
		. is_equal_approx(-100.0, 0.001)
	)


func test_can_spend_refuses_once_the_pool_is_short() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	component.spend(90.0)
	assert_bool(component.can_spend(10.0)).is_true()
	assert_bool(component.can_spend(10.1)).is_false()


func test_reset_refills_from_any_depth() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	component.spend(500.0)
	component.reset()
	assert_float(component.current).is_equal_approx(component.mana_params.max_mana, 0.001)


func test_refund_never_overfills() -> void:
	var component: ManaComponent = auto_free(TestSupport.make_mana_component())
	component.spend(10.0)
	component.refund(50.0)
	assert_float(component.current).is_equal_approx(component.mana_params.max_mana, 0.001)


## Out of combat a verb costs nothing at all (D-MANA), so a body standing alone
## can press anything it likes at any depth without the pool moving.
func test_a_verb_out_of_combat_is_free() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var mana: ManaComponent = player.mana_component
	mana.spend(mana.mana_params.max_mana)
	var before := mana.current
	var event: Dictionary = player.verb_controller.resolve("dodge", {})
	(
		assert_str(event["outcome"])
		. override_failure_message("an empty pool cannot refuse a verb outside a fight")
		. is_equal("success")
	)
	(
		assert_float(mana.current)
		. override_failure_message("mana is spent only in combat (D-MANA)")
		. is_equal_approx(before, 0.001)
	)


func test_movement_is_never_gated_on_mana() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.mana_component.spend(player.mana_component.mana_params.max_mana)
	var moved := player.movement_component.step_velocity(Vector2.ZERO, Vector2.RIGHT, 1.0 / 60.0)
	assert_bool(moved.length() > 0.0).is_true()


## An exhausted player who cannot read their own bar is being asked to guess.
func test_the_mana_bar_tracks_percent() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.mana_component.spend(30.0)
	player._update_bars()
	var bar: ProgressBar = player.get_node("ManaBar")
	(
		assert_float(bar.value)
		. override_failure_message("the drawn bar drifted from the pool it reports")
		. is_equal_approx(player.mana_component.percent() / 100.0, 0.001)
	)
