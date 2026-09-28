extends GdUnitTestSuite

# D-SOCIAL: a social verb is a combat verb. Persuade, intimidate and deceive
# spend the same power column a strike reads for hp, scaled by how the target
# already feels about you — soothe is the odd one out and moves disposition
# instead of ever touching will.

## The ticket's binding formula values, kept apart from `SocialParams` so a
## wrong default in the resource fails this suite instead of grading itself
## against its own mistake.
const _EXPECTED_SOOTHE_GAIN := 0.15
const _EXPECTED_DECEIVE_MULTIPLIER := 0.5
const _EXPECTED_WIS_DIVISOR := 200.0
const _EXPECTED_OBSERVED_TTL_MS := 20000

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(60.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## A hostile square is easy to threaten and hard to talk round; a friendly one
## is the reverse. Same power column, opposite factors.
func test_will_damage_scales_by_the_targets_disposition() -> void:
	var cases := [
		{"verb": "persuade", "disposition": 0.5, "factor": 1.5},
		{"verb": "persuade", "disposition": -0.5, "factor": 0.5},
		{"verb": "intimidate", "disposition": 0.5, "factor": 0.5},
		{"verb": "intimidate", "disposition": -0.5, "factor": 1.5},
	]
	for case in cases:
		var verb: String = case["verb"]
		_reset_target(case["disposition"])
		_player.verb_controller.resolve(verb, {"target": _enemy})
		var expected: float = _spec(verb).power * float(case["factor"])
		(
			assert_float(_enemy.will_max - _enemy.will)
			. override_failure_message(
				(
					"%s at disposition %s should cost %f will"
					% [verb, str(case["disposition"]), expected]
				)
			)
			. is_equal_approx(expected, 0.001)
		)


## Deceive is the one verb the target's own attention defends against: a mark
## that already has you in its `observed_by` window sees the lie coming.
func test_deceive_is_halved_when_the_target_has_the_deceiver_observed() -> void:
	var spec := _spec("deceive")
	var params := _params()

	_reset_target(0.0)
	_player.verb_controller.resolve("deceive", {"target": _enemy})
	assert_float(_enemy.will_max - _enemy.will).is_equal_approx(spec.power, 0.001)

	_reset_target(0.0)
	_enemy.mark_observed_by(_player.actor_id, params.observed_by_ttl_ms)
	_player.verb_controller.resolve("deceive", {"target": _enemy})
	(
		assert_float(_enemy.will_max - _enemy.will)
		. override_failure_message("a deceiver the target is already watching lands at half power")
		. is_equal_approx(spec.power * _EXPECTED_DECEIVE_MULTIPLIER, 0.001)
	)


func test_soothe_never_damages_will_but_raises_disposition_by_the_configured_gain() -> void:
	_reset_target(-0.5)
	_player.verb_controller.resolve("soothe", {"target": _enemy})
	(
		assert_float(_enemy.will)
		. override_failure_message("soothe is the one social verb that cannot break will")
		. is_equal_approx(_enemy.will_max, 0.001)
	)
	(
		assert_float(_enemy.disposition)
		. override_failure_message("soothe moves disposition by the configured gain")
		. is_equal_approx(-0.5 + _EXPECTED_SOOTHE_GAIN, 0.001)
	)


## Disposition is a contract range, not an accumulator — `target_kind` reads it
## and an Event carrying 1.15 would be off-contract the moment a floor did.
func test_soothe_cannot_push_disposition_past_the_contract_range() -> void:
	_reset_target(1.0)
	_player.verb_controller.resolve("soothe", {"target": _enemy})
	assert_float(_enemy.disposition).is_equal_approx(1.0, 0.001)


func test_observe_marks_observed_by_with_a_20000_tick_expiry_and_costs_no_will() -> void:
	_reset_target(-1.0)
	var ttl := _EXPECTED_OBSERVED_TTL_MS
	var at_tick := Arena.now_tick_of(_enemy)
	_player.verb_controller.resolve("observe", {"target": _enemy})

	(
		assert_float(_enemy.will)
		. override_failure_message("observe reveals, it does not attack")
		. is_equal_approx(_enemy.will_max, 0.001)
	)
	(
		assert_bool(_enemy.is_observed_by(_player.actor_id))
		. override_failure_message("observe is what puts the observer into `observed_by`")
		. is_true()
	)
	# A deadline on the run clock (D-WALL), which one resolve does not move.
	var expiry: int = int(_enemy.observed_by[_player.actor_id])
	assert_int(expiry - at_tick).is_equal(ttl)


func test_an_expired_observation_no_longer_counts() -> void:
	_enemy.mark_observed_by(_player.actor_id, _params().observed_by_ttl_ms)
	_enemy.observed_by[_player.actor_id] = Arena.now_tick_of(_enemy)
	(
		assert_bool(_enemy.is_observed_by(_player.actor_id))
		. override_failure_message("the reveal is a window, not a permanent unlock")
		. is_false()
	)


## The player's only defence against a social verb (A1's WIS attribute), as a
## flat reduction. B2 stops at the formula: nothing yet drives an NPC to open
## with one, which is C4's job.
func test_wis_defense_reduces_social_damage_to_the_player() -> void:
	var spec := _spec("intimidate")
	var divisor := _EXPECTED_WIS_DIVISOR
	for wis: float in [0.0, 100.0, 200.0]:
		_enemy.mana_component.reset()
		_enemy.cooldowns.clear()
		_player.will = _player.will_max
		_player.disposition = 0.0
		_player.wis = wis
		_enemy.verb_controller.resolve("intimidate", {"target": _player})
		var expected := spec.power * maxf(0.0, 1.0 - wis / divisor)
		(
			assert_float(_player.will_max - _player.will)
			. override_failure_message(
				"WIS %f should scale social damage by (1 - WIS/%f)" % [wis, divisor]
			)
			. is_equal_approx(expected, 0.001)
		)


func test_a_social_verb_still_emits_a_contract_event() -> void:
	_reset_target(0.0)
	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})
	assert_array(ContractLoader.validate("event", event)).is_empty()
	(
		assert_float(event["ctx"]["target_will_pct"])
		. override_failure_message("the ctx snapshot is taken before the cost is paid")
		. is_equal_approx(100.0, 0.001)
	)


func _spec(verb: String) -> VerbSpec:
	return _player.verb_controller.verb_params.get_spec(verb)


func _params() -> SocialParams:
	return _player.verb_controller.social_params


## Puts the target back at full will on a known disposition, with the attacker's
## pool and cooldowns cleared, so each row of a table starts from the same place.
func _reset_target(disposition: float) -> void:
	_player.mana_component.reset()
	_player.cooldowns.clear()
	_enemy.will = _enemy.will_max
	_enemy.disposition = disposition
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.observed_by.clear()
