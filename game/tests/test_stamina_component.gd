extends GdUnitTestSuite

# Block is the one verb that still answers at zero stamina: an exhausted player
# who cannot dodge, strike or talk still has to have *something* to press.

const STEP := 1.0 / 60.0
const SPRINT_FRAMES := 30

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


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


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


## D-AUTH: `current` replicates from the server now, so the only node allowed
## to tick its regen is whichever one actually holds server authority —
## VerbController, not the body (the body's own authority belongs to the
## owning peer, split apart from VerbController's precisely so a client can
## never write this property). `VerbController._physics_process` is where
## that tick lives; nothing else in this suite would catch a deleted guard.
func test_regen_is_a_no_op_without_verb_controller_authority() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.verb_controller.set_multiplayer_authority(2)
	var stamina: StaminaComponent = player.stamina_component
	stamina.spend(30.0)
	var before := stamina.current
	player.verb_controller._physics_process(stamina.stamina_params.regen_delay_s + 1.0)
	(
		assert_float(stamina.current)
		. override_failure_message(
			"a non-authority VerbController must not regen this body's stamina"
		)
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


## Sprint's cost is 4/s, not 4 — the same held-stance shape as block. A flat
## charge on the press would read identically for a one-frame tap and a
## ten-second run, which is why both hold lengths are asserted here.
func test_sprint_drains_per_second_instead_of_charging_on_press() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var rate: float = player.verb_controller.verb_params.sprint.cost
	var before := player.stamina_component.current
	player.verb_controller.resolve("sprint", {})
	(
		assert_float(player.stamina_component.current)
		. override_failure_message("entering the sprint stance is not itself a charge")
		. is_equal_approx(before, 0.001)
	)
	var short_hold := _hold_sprint(player, SPRINT_FRAMES)
	(
		assert_float(short_hold)
		. override_failure_message("holding sprint should drain %f/s" % rate)
		. is_equal_approx(rate * SPRINT_FRAMES * STEP, 0.001)
	)
	var long_hold := _hold_sprint(player, SPRINT_FRAMES * 2)
	(
		assert_float(long_hold)
		. override_failure_message("twice the hold should cost twice as much")
		. is_equal_approx(short_hold * 2.0, 0.001)
	)


## Gating the press alone would let a sprint that started full run forever once
## the bar emptied under it, so the drain has to end the stance too.
func test_an_emptied_pool_ends_a_held_sprint() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.verb_controller.resolve("sprint", {})
	assert_int(player.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)
	player.stamina_component.current = 0.5
	_hold_sprint(player, SPRINT_FRAMES)
	assert_float(player.stamina_component.current).is_equal_approx(0.0, 0.001)
	(
		assert_int(player.movement_component.mode)
		. override_failure_message("an empty bar should drop a held sprint back to a walk")
		. is_equal(MovementComponent.Mode.WALK)
	)


## An exhausted player who cannot read their own bar is being asked to guess.
func test_the_stamina_bar_tracks_percent() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.stamina_component.spend(30.0)
	player._update_bars()
	var bar: ProgressBar = player.get_node("StaminaBar")
	(
		assert_float(bar.value)
		. override_failure_message("the drawn bar drifted from the pool it reports")
		. is_equal_approx(player.stamina_component.percent() / 100.0, 0.001)
	)


## Drives the controller's own `_physics_process`, since that is where a held
## stance's per-second cost is taken.
func _hold_sprint(player: PlayerActor, frames: int) -> float:
	var before := player.stamina_component.current
	for _frame in frames:
		player.verb_controller._physics_process(STEP)
	return before - player.stamina_component.current
