extends GdUnitTestSuite

# Block is the one verb that still answers at zero stamina: an exhausted player
# who cannot dodge, strike or talk still has to have *something* to press.

const GATED_VERBS := [
	"dodge",
	"sprint",
	"strike",
	"parry",
	"persuade",
	"intimidate",
	"deceive",
	"soothe",
]


func test_starts_full() -> void:
	var component: StaminaComponent = auto_free(TestSupport.make_stamina_component())
	assert_float(component.current).is_equal_approx(component.stamina_params.max_stamina, 0.001)


func test_spending_reduces_and_clamps_at_zero() -> void:
	var component: StaminaComponent = auto_free(TestSupport.make_stamina_component())
	assert_bool(component.spend(30.0)).is_true()
	assert_float(component.current).is_equal_approx(70.0, 0.001)
	assert_bool(component.spend(200.0)).is_false()
	assert_float(component.current).is_equal_approx(0.0, 0.001)


func test_regeneration_waits_out_the_delay() -> void:
	var component: StaminaComponent = auto_free(TestSupport.make_stamina_component())
	var params := component.stamina_params
	component.spend(50.0)
	component.tick(params.regen_delay_s * 0.5)
	(
		assert_float(component.current)
		. override_failure_message("stamina regenerated before the delay elapsed")
		. is_equal_approx(50.0, 0.001)
	)
	component.tick(params.regen_delay_s * 0.5)
	component.tick(1.0)
	(
		assert_float(component.current)
		. override_failure_message("stamina should regenerate %f/s once idle" % params.regen_per_s)
		. is_equal_approx(50.0 + params.regen_per_s, 0.5)
	)


func test_regeneration_delay_restarts_on_every_spend() -> void:
	var component: StaminaComponent = auto_free(TestSupport.make_stamina_component())
	component.spend(50.0)
	for _tick in 5:
		component.tick(component.stamina_params.regen_delay_s * 0.5)
		component.spend(1.0)
	(
		assert_float(component.current)
		. override_failure_message("chaining spends should never let the delay elapse")
		. is_equal_approx(45.0, 0.001)
	)


func test_regeneration_stops_at_the_ceiling() -> void:
	var component: StaminaComponent = auto_free(TestSupport.make_stamina_component())
	component.spend(5.0)
	component.tick(100.0)
	assert_float(component.current).is_equal_approx(component.stamina_params.max_stamina, 0.001)


func test_exhaustion_gates_the_costed_verbs() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var stamina: StaminaComponent = player.stamina_component
	stamina.spend(stamina.stamina_params.max_stamina)
	for verb in GATED_VERBS:
		var event: Dictionary = player.verb_controller.resolve(verb, {})
		(
			assert_str(event["outcome"])
			. override_failure_message("%s should fail at zero stamina" % verb)
			. is_equal("fail")
		)


## D-AUTH: `_physics_process` guards on `is_multiplayer_authority()` so a peer
## never ticks regen for a body it does not own. Every other case here calls
## `tick`/`spend` directly, so nothing else in this suite would catch a
## deleted guard.
func test_physics_process_is_a_no_op_without_authority() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.set_multiplayer_authority(2)
	var stamina: StaminaComponent = player.stamina_component
	stamina.spend(30.0)
	var before := stamina.current
	stamina._physics_process(stamina.stamina_params.regen_delay_s + 1.0)
	(
		assert_float(stamina.current)
		. override_failure_message("a non-authority peer must not regen this body's stamina")
		. is_equal_approx(before, 0.001)
	)


func test_block_and_movement_survive_exhaustion() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var stamina: StaminaComponent = player.stamina_component
	stamina.spend(stamina.stamina_params.max_stamina)
	var event: Dictionary = player.verb_controller.resolve("block", {})
	(
		assert_str(event["outcome"])
		. override_failure_message("block is the exhausted player's last answer")
		. is_equal("success")
	)
	var moved := player.movement_component.step_velocity(Vector2.ZERO, Vector2.RIGHT, 1.0 / 60.0)
	(
		assert_bool(moved.length() > 0.0)
		. override_failure_message("movement is never gated on stamina")
		. is_true()
	)
