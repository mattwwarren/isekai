extends GdUnitTestSuite

# D-SOCIAL: will at zero is not death, it is a decision — and which verb emptied
# the bar picks which decision. Each case here tips a primed target with one
# verb and asserts the state, its duration, and that will came back full.

## The ticket's binding break-duration values, kept apart from `SocialParams`
## so a wrong default in the resource fails this suite instead of grading
## itself against its own mistake.
const _EXPECTED_YIELD_DURATION_MS := 30000
const _EXPECTED_FLEE_DURATION_MS := 12000
const _EXPECTED_BETRAY_DURATION_MS := 15000
const _EXPECTED_FOLLOW_DURATION_MS := 60000
## Where `_prime_break` sets the clock before a tipping verb resolves.
const _PRIMED_TICK := 5000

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


func test_persuade_breaks_into_yield() -> void:
	_prime_break(-0.5)
	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_equal("yield")
	_assert_break_lasts(_EXPECTED_YIELD_DURATION_MS)
	(
		assert_float(_enemy.disposition)
		. override_failure_message("a yield lifts a hostile disposition to at worst neutral")
		. is_equal_approx(0.0, 0.001)
	)
	(
		assert_str(_enemy.disposition_kind())
		. override_failure_message("a yielded square no longer counts against a floor clear")
		. is_not_equal("hostile")
	)
	(
		assert_bool(_enemy.dialogue_affordance_open)
		. override_failure_message("yielding is what opens the dialogue affordance (a B2 stub)")
		. is_true()
	)


func test_the_dialogue_affordance_closes_when_the_yield_expires() -> void:
	_prime_break(-0.5)
	_player.verb_controller.resolve("persuade", {"target": _enemy})
	_arena.turn_controller.current_tick = _enemy.will_break_until_ms
	_enemy.tick(0.016)

	assert_bool(_enemy.is_will_broken()).is_false()
	assert_str(_enemy.will_break_state).is_empty()
	(
		assert_bool(_enemy.dialogue_affordance_open)
		. override_failure_message("the affordance belongs to the yield and does not outlive it")
		. is_false()
	)


func test_intimidate_below_half_hp_breaks_into_flee() -> void:
	_prime_break(-0.5)
	_enemy.hp = _enemy.hp_max * 0.4
	var event: Dictionary = _player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_equal("flee")
	_assert_break_lasts(_EXPECTED_FLEE_DURATION_MS)


## Extract is the interrogation branch, so it needs something to extract. An
## empty pocket falls back to the same run for the door.
func test_intimidate_above_half_hp_without_a_rumor_falls_back_to_flee() -> void:
	_prime_break(-0.5)
	_enemy.hp = _enemy.hp_max
	_enemy.rumors.clear()
	_player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal("flee")


func test_intimidate_above_half_hp_with_a_rumor_extracts_it() -> void:
	_prime_break(-0.5)
	_enemy.hp = _enemy.hp_max
	_enemy.rumors.clear()
	_enemy.rumors.assign([_rumor()])
	assert_bool(_enemy.has_rumor()).is_true()

	var event: Dictionary = _player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_equal("extract")
	(
		assert_bool(_enemy.has_rumor())
		. override_failure_message("an extracted rumor is spent, not copied")
		. is_false()
	)
	(
		assert_array(_player.rumors)
		. override_failure_message("the point of extract is that the interrogator learns it")
		. contains([_rumor()])
	)


## Every other break-state test here targets an `EnemySquare`, whose overridden
## `set_attention()` keeps `attack_target` in sync — so none of them exercises
## the base `Actor.set_attention()` that `SocialResolution._focus()` actually depends on for a
## `PlayerActor`, which has no such field to sync. B2's "one scripted
## intimidate from the test enemy" wisdom-defense stub (ticket Comment 1).
func test_intimidate_breaks_a_players_will_via_the_base_set_attention() -> void:
	_player.will = 1.0
	_player.disposition = 0.0
	_player.wis = 0.0
	_enemy.mana_component.reset()
	_enemy.cooldowns.clear()
	var event: Dictionary = _enemy.verb_controller.resolve("intimidate", {"target": _player})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_player.will_break_state).is_equal("flee")
	(
		assert_str(_player.attention_id)
		. override_failure_message("the base Actor.set_attention() should just set attention_id")
		. is_equal(_enemy.actor_id)
	)


## The betrayed square turns on whatever hostile is nearest *it* — not on the
## deceiver, who is precisely who it stops watching.
func test_deceive_breaks_into_betray_against_the_nearest_other_hostile() -> void:
	var near: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(90.0, 0.0))
	)
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:far", Vector2(400.0, 0.0)))
	_prime_break(-0.5)

	var event: Dictionary = _player.verb_controller.resolve("deceive", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_equal("betray")
	_assert_break_lasts(_EXPECTED_BETRAY_DURATION_MS)
	assert_object(_enemy.attack_target).is_same(near)
	(
		assert_str(_enemy.attention_id)
		. override_failure_message("a betrayal is a change of attention, and observe reveals it")
		. is_equal(near.actor_id)
	)


## Soothe cannot break will at all, so `follow` is not a break in the same sense
## — it is what enough accumulated goodwill eventually turns into.
func test_soothe_enters_follow_once_disposition_crosses_the_threshold() -> void:
	var params := _params()
	_enemy.will = _enemy.will_max
	_enemy.disposition = 0.0
	_arena.turn_controller.current_tick = _PRIMED_TICK

	var attempts := 0
	var last_attempt_tick := _PRIMED_TICK
	while _enemy.disposition < params.follow_disposition_threshold and attempts < 40:
		_player.mana_component.reset()
		_player.cooldowns.clear()
		# Each out-of-fight soothe spends the body's turn on the clock (#443),
		# so the break begins on the tick of the attempt that crossed.
		last_attempt_tick = _arena.turn_controller.current_tick
		_player.verb_controller.resolve("soothe", {"target": _enemy})
		attempts += 1

	assert_str(_enemy.will_break_state).is_equal("follow")
	_assert_break_lasts(_EXPECTED_FOLLOW_DURATION_MS, last_attempt_tick)
	(
		assert_float(_enemy.will)
		. override_failure_message("soothe never spends will, so following cannot have cost any")
		. is_equal_approx(_enemy.will_max, 0.001)
	)
	assert_str(_enemy.disposition_kind()).is_equal("friendly")


func test_every_break_resets_will_to_full() -> void:
	for verb: String in ["persuade", "intimidate", "deceive"]:
		_prime_break(-0.5)
		_player.verb_controller.resolve(verb, {"target": _enemy})
		(
			assert_float(_enemy.will)
			. override_failure_message("%s left the target broken *and* empty" % verb)
			. is_equal_approx(_enemy.will_max, 0.001)
		)


## A break must reset the combat FSM, not just the will/break-state fields:
## a square already mid-telegraph against one target that then gets deceived
## into betraying a different one must not keep reporting the old windup as
## incoming, and must open a fresh telegraph against the new target rather
## than springing an unwarned strike from the stale one.
func test_a_stale_telegraph_does_not_survive_a_break_into_betray() -> void:
	var near: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(90.0, 0.0))
	)
	_prime_break(-0.5)
	_enemy.begin_telegraph(0, _player)
	_enemy._telegraph_filled = true

	_player.verb_controller.resolve("deceive", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal("betray")
	(
		assert_float(_enemy.telegraph_progress())
		. override_failure_message("the stale windup must not keep reading as a filled bar")
		. is_equal_approx(0.0, 0.001)
	)
	(
		assert_bool(_enemy.is_telegraphing_at(_player))
		. override_failure_message(
			"the break's new target is not the square it was telegraphing at"
		)
		. is_false()
	)

	_enemy.tick(0.016)

	(
		assert_bool(_enemy.is_telegraphing_at(near))
		. override_failure_message("betrayal should open a fresh telegraph against the new target")
		. is_true()
	)
	(
		assert_float(_enemy.telegraph_progress())
		. override_failure_message("a freshly opened telegraph should not read as already filled")
		. is_less(1.0)
	)


## Cycle 5 MUST_FIX: B2's "NPC using a social verb on the player" stub had no
## gameplay-reachable trigger, only a hand-called unit test. This drives it
## through the arena's own `tick()` path — the same one `_physics_process`
## calls on the authority — with the player positioned inside the fixture
## enemy's aggro radius from `before_test()`, and checks the trigger fires
## exactly once even as the player keeps standing in range.
func test_enemy_intimidates_the_player_once_on_first_aggro_contact() -> void:
	_enemy.tick(0.016)

	var intimidates := _events_for_verb("intimidate")
	assert_array(intimidates).has_size(1)
	assert_str(intimidates[0]["actor"]).is_equal(_enemy.actor_id)
	assert_str(intimidates[0]["target"]).is_equal(_player.actor_id)

	_enemy.tick(0.016)
	(
		assert_array(_events_for_verb("intimidate"))
		. override_failure_message("the one-shot must not re-fire while still in aggro range")
		. has_size(1)
	)


## Cycle 6 fix: round-6 review found the trigger gated on the 320px aggro
## radius instead of intimidate's own 220px `VerbSpec.range`, so a `resolve()`
## call between those two would fail its internal range gate while the one-shot
## was already spent — the NPC-initiated intimidate then never landed for that
## enemy's whole life in the common approach case. 300px sits inside the old
## aggro radius but outside intimidate's reach; 200px is inside it.
func test_enemy_intimidate_one_shot_only_consumes_once_in_intimidates_own_range() -> void:
	_enemy.global_position = Vector2.ZERO
	_player.global_position = Vector2(324.0, 0.0)  # edge distance 300px

	_enemy.tick(0.016)

	(
		assert_array(_events_for_verb("intimidate"))
		. override_failure_message(
			(
				"300px is inside the aggro radius but outside intimidate's own range, so the"
				+ " one-shot must not consume yet"
			)
		)
		. is_empty()
	)
	(
		assert_bool(_enemy._has_intimidated)
		. override_failure_message("an out-of-range attempt must leave the shot armed")
		. is_false()
	)

	_player.global_position = Vector2(224.0, 0.0)  # edge distance 200px
	_enemy.tick(0.016)

	var intimidates := _events_for_verb("intimidate")
	assert_array(intimidates).has_size(1)
	assert_str(intimidates[0]["actor"]).is_equal(_enemy.actor_id)
	assert_str(intimidates[0]["target"]).is_equal(_player.actor_id)
	(
		assert_str(intimidates[0]["outcome"])
		. override_failure_message("once in range the intimidate must actually land")
		. is_equal("success")
	)
	assert_bool(_enemy._has_intimidated).is_true()


func _events_for_verb(verb: String) -> Array:
	var matches: Array = []
	for event: Dictionary in EventSink.events():
		if event["verb"] == verb:
			matches.append(event)
	return matches


func _params() -> SocialParams:
	return _player.verb_controller.social_params


## Leaves the target one point of will short of breaking, so a single resolve is
## what tips it — the break path is what these cases are about, not the grind
## down to it.
func _prime_break(disposition: float) -> void:
	_player.mana_component.reset()
	_player.cooldowns.clear()
	_enemy.disposition = disposition
	_enemy.will = 1.0
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.dialogue_affordance_open = false
	# Off zero, so a deadline stamped from anything but the clock cannot pass.
	_arena.turn_controller.current_tick = _PRIMED_TICK


## A break's duration is a count of clock ticks from the tick it began on
## (D-WALL), so it is exact: nothing moves the clock inside one resolve.
func _assert_break_lasts(duration_ms: int, started_at: int = _PRIMED_TICK) -> void:
	assert_bool(_enemy.is_will_broken()).is_true()
	(
		assert_int(_enemy.will_break_until_ms - started_at)
		. override_failure_message("the break should run for %d ticks" % duration_ms)
		. is_equal(duration_ms)
	)


## Persuade's yield extracts a rumor too. The acceptance criterion names both
## verbs -- "a successful intimidate or persuade returns one" -- but only
## intimidate's flight branch ever did, so a yielded square kept what it knew.
func test_persuade_extracts_a_rumor_on_yield() -> void:
	_prime_break(-0.5)
	_enemy.rumors.assign([_rumor()])
	assert_bool(_enemy.has_rumor()).is_true()

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_equal("yield")
	(
		assert_bool(_enemy.has_rumor())
		. override_failure_message("an extracted rumor is spent, not copied")
		. is_false()
	)
	(
		assert_array(_player.rumors)
		. override_failure_message("a square talked round gives up what it knows")
		. contains([_rumor()])
	)


## The discriminator: yielding with nothing to give up is still a yield.
func test_persuade_yields_without_a_rumor_to_extract() -> void:
	_prime_break(-0.5)
	_enemy.rumors.clear()

	_player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal("yield")
	assert_array(_player.rumors).is_empty()


func _rumor() -> Dictionary:
	return {
		"id": "rumor:0:0",
		"about": "floor",
		"subject": "0",
		"text": "the warden keeps the third key",
	}
