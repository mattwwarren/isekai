extends GdUnitTestSuite

# Acceptance 2 of RFC 0015 B1 (proposal D-BODYCOST, A1's red rule): a verb short in
# body rolls red against the body deficit, the Event's `red` names the pool, and
# the failure and success consequences follow A1's `fight._resolve_red_*` in the
# rolled pool's own units.

const POINT_RAMP := 0.001
const SEED := 1

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _params: ExhaustionParams


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = SEED
	_params = _player.exhaustion_component.exhaustion_params
	_params.onset_ramp = POINT_RAMP


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## Certain failure without a pinned seed: steeper odds drive the chance to zero,
## which is only reached at high exhaustion, so the exhaustion is set there too.
func _arm_certain_failure(exhaustion: float) -> void:
	_params.steeper_odds_delta = -1.0
	_params.steeper_odds_floor = 0.0
	_player.exhaustion_component.current = exhaustion
	_player.cooldowns.clear()
	TestSupport.drain_mana(_player)


func test_a_short_body_rolls_against_the_body_deficit_and_names_the_pool() -> void:
	_player.body_component.current = -20.0
	TestSupport.drain_mana(_player)
	var event := _player.verb_controller.resolve("dodge", {})
	var red: Dictionary = event["ctx"]["red"]
	assert_str(red["pool"]).is_equal("body")
	assert_float(red["deficit_pct"]).is_equal_approx(
		RedRoll.deficit_pct(-20.0, _player.body_component.body_params.max_body), 0.001
	)


func test_an_empty_mana_pool_with_a_full_body_makes_no_roll_at_all() -> void:
	_player.mana_component.current = -50.0
	var event := _player.verb_controller.resolve("dodge", {})
	assert_bool(event["ctx"].has("red")).is_false()
	assert_float(_player.mana_component.current).is_equal_approx(-50.0, 0.001)


func test_a_successful_roll_deepens_body_by_the_cost_and_leaves_mana_unchanged() -> void:
	# A deficit of zero is a literal certainty, so the roll is never in doubt.
	_player.body_component.current = 5.0
	TestSupport.drain_mana(_player)
	var mana_before := _player.mana_component.current
	var cost := _player.verb_controller.modified_spec("dodge").cost
	var event := _player.verb_controller.resolve("dodge", {})
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_float(_player.body_component.current).is_equal_approx(5.0 - cost, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(mana_before, 0.001)


func test_a_failed_roll_changes_neither_pool_and_credits_exhaustion() -> void:
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	var body_before := _player.body_component.current
	var mana_before := _player.mana_component.current
	var gain := _params.gain_per_failure

	var event := _player.verb_controller.resolve("dodge", {})

	assert_bool(event["ctx"]["red"]["success"]).is_false()
	assert_float(_player.body_component.current).is_equal_approx(body_before, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(mana_before, 0.001)
	assert_float(_player.exhaustion_component.current).is_equal_approx(gain, 0.001)


func test_bodily_harm_self_damage_is_the_body_deficit_not_a_percentage() -> void:
	_arm_certain_failure(_params.bodily_harm_at + 1.0)
	_player.body_component.current = -90.0
	TestSupport.drain_mana(_player)
	var hp_before := _player.hp

	var event := _player.verb_controller.resolve("dodge", {})

	assert_str(event["outcome"]).is_equal("fail")
	assert_float(hp_before - _player.hp).is_equal_approx(90.0, 0.001)


func test_the_same_seed_reproduces_the_same_outcome_in_two_fresh_arenas() -> void:
	var first := _roll_once(7)
	var second := _roll_once(7)
	assert_bool(first["success"]).is_equal(second["success"])
	assert_float(first["chance"]).is_equal_approx(second["chance"], 0.0001)
	assert_float(first["body_pct"]).is_equal_approx(second["body_pct"], 0.0001)


func test_the_red_record_validates_against_the_contract_with_the_pool_enum() -> void:
	_player.body_component.current = -20.0
	TestSupport.drain_mana(_player)
	var event := _player.verb_controller.resolve("dodge", {})
	assert_array(ContractLoader.validate("event", event)).is_empty()


## One short-body dodge in a fresh arena seeded with `seed_value`, read back as the
## fields the determinism pin compares.
func _roll_once(seed_value: int) -> Dictionary:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var fight := TestSupport.make_combat_arena(arena)
	var body: PlayerActor = auto_free(fight["player"])
	auto_free(fight["enemy"])
	arena.run_state.run_seed = seed_value
	body.body_component.current = -20.0
	TestSupport.drain_mana(body)
	var event := body.verb_controller.resolve("dodge", {})
	var red: Dictionary = event["ctx"]["red"]
	return {
		"success": red["success"],
		"chance": red["chance"],
		"body_pct": body.body_component.percent(),
	}
