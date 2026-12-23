extends GdUnitTestSuite

# What a backlash does to a press, and — the half that makes it a bounded loss
# of control rather than a punishment — that it stops.

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## The permutation is drawn from the seeded stream the backfire already used, so
## two processes replaying the same seed scramble the panel the same way. An
## unseeded shuffle would desync the two even while `red.backlash_id` matched.
func test_the_shuffled_panel_is_seeded_not_arbitrary() -> void:
	var verbs := _player.verb_controller.verb_params.verbs()
	var first := BacklashRemap.shuffled_mapping(verbs, _rng(88))
	var second := BacklashRemap.shuffled_mapping(verbs, _rng(88))
	assert_dict(first).is_equal(second)
	(
		assert_dict(BacklashRemap.shuffled_mapping(verbs, _rng(89)))
		. override_failure_message("a different seed has to scramble the panel differently")
		. is_not_equal(first)
	)


func test_the_shuffled_panel_is_a_permutation_of_the_thirteen() -> void:
	var verbs := _player.verb_controller.verb_params.verbs()
	var mapping := BacklashRemap.shuffled_mapping(verbs, _rng(5))
	assert_int(mapping.size()).is_equal(verbs.size())
	var landed := {}
	for verb: String in verbs:
		assert_bool(mapping.has(verb)).is_true()
		landed[mapping[verb]] = true
	(
		assert_int(landed.size())
		. override_failure_message("a shuffle that loses a verb is not a permutation")
		. is_equal(verbs.size())
	)


func test_a_shuffled_press_comes_out_as_whatever_the_panel_says() -> void:
	_apply("panel_shuffle")
	var mapping: Dictionary = _player.active_backlash_data[BacklashRemap.MAPPING_KEY]
	for verb: String in _player.verb_controller.verb_params.verbs():
		assert_str(BacklashRemap.remap_verb(_player, verb)).is_equal(str(mapping[verb]))


func test_a_substitution_swaps_only_the_verb_it_names() -> void:
	_apply("verb_substitute")
	var from := str(_player.active_backlash_data["from"])
	var to := str(_player.active_backlash_data["to"])
	assert_str(BacklashRemap.remap_verb(_player, from)).is_equal(to)
	for verb: String in _player.verb_controller.verb_params.verbs():
		if verb == from:
			continue
		(
			assert_str(BacklashRemap.remap_verb(_player, verb))
			. override_failure_message(
				"%s is not the substituted verb and must pass through" % verb
			)
			. is_equal(verb)
		)


func test_a_drifting_aim_carries_exactly_the_authored_magnitude() -> void:
	_apply("aim_drift")
	var magnitude := float(_player.active_backlash_data["magnitude"])
	var drifted := BacklashRemap.remap_aim(_player, {"shape": "swing"})
	assert_float(BacklashRemap.drift_of(drifted)).is_equal_approx(magnitude, 0.0001)
	(
		assert_str(str(drifted["shape"]))
		. override_failure_message("drift perturbs the aim, it does not replace it")
		. is_equal("swing")
	)


func test_a_body_with_no_backlash_passes_every_press_through() -> void:
	assert_str(BacklashRemap.remap_verb(_player, "strike")).is_equal("strike")
	var aim := {"shape": "sweep"}
	assert_dict(BacklashRemap.remap_aim(_player, aim)).is_equal(aim)
	assert_float(BacklashRemap.drift_of(aim)).is_equal_approx(0.0, 0.0001)


## D-BACKLASH: a backlash lasts a bounded number of the body's own turns — no
## wall-clock fallback, so the deadline is a `turns_taken` target and nothing
## else.
func test_a_backlash_lasts_its_duration_in_the_bodys_own_turns() -> void:
	_player.turns_taken = 3
	var backlash := {
		"id": "backlash:test", "op": "aim_drift", "magnitude": 0.4, "duration_turns": 2
	}
	BacklashRemap.apply(_player, backlash, _rng(1))
	assert_int(_player.active_backlash_until_turn).is_equal(5)


## Acceptance: a bare fixture — no `Arena`, so no turn controller and no clock —
## still counts a backlash out in the body's own turns, with no millisecond path.
func test_a_backlash_in_a_bare_fixture_lasts_its_turns_on_the_test_clock() -> void:
	var bare: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(bare)
	var backlash := {
		"id": "backlash:test", "op": "aim_drift", "magnitude": 0.4, "duration_turns": 2
	}
	BacklashRemap.apply(bare, backlash, _rng(1))
	var clock := TimelineClock.new()

	clock.advance(bare)
	BacklashRemap.expire_if_due(bare)
	(
		assert_str(bare.active_backlash_op)
		. override_failure_message("one of two turns spent must leave the backlash standing")
		. is_equal("aim_drift")
	)

	clock.advance(bare)
	BacklashRemap.expire_if_due(bare)
	assert_str(bare.active_backlash_op).is_empty()
	assert_str(bare.active_backlash_id).is_empty()
	assert_dict(bare.active_backlash_data).is_empty()


## The run-scoped clock and the battle's `turn_index` are not what a backlash
## counts: only the carrying body's own turns spend it.
func test_other_bodies_turns_do_not_spend_a_backlash() -> void:
	_arena.turn_controller.enabled = true
	_apply("panel_shuffle")
	_arena.turn_controller.turn_index = 99
	_arena.turn_controller.current_tick = 99_000
	BacklashRemap.expire_if_due(_player)
	assert_str(_player.active_backlash_op).is_equal("panel_shuffle")
	_player.turns_taken = _player.active_backlash_until_turn
	BacklashRemap.expire_if_due(_player)
	assert_str(_player.active_backlash_op).is_empty()


func test_expiry_restores_the_unshuffled_panel() -> void:
	_apply("panel_shuffle")
	_player.turns_taken = _player.active_backlash_until_turn
	BacklashRemap.expire_if_due(_player)
	for verb: String in _player.verb_controller.verb_params.verbs():
		assert_str(BacklashRemap.remap_verb(_player, verb)).is_equal(verb)


## A soothed body strikes from the real-time state machine, so the clock never
## counts its turns. Each action it takes is still one of its own (D-BACKLASH).
func test_a_soothed_bodys_backlash_expires_on_its_own_actions() -> void:
	var striker := _off_clock_striker()
	striker.disposition = -1.0
	BacklashRemap.apply(striker, _drift(2), _rng(1))
	striker.disposition = 1.0

	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_equal("aim_drift")
	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_empty()
	assert_int(striker.turns_taken).is_equal(0)


## `turn_count` would never move here: the press comes out as a non-turn verb.
func test_a_strike_remapped_to_a_non_turn_verb_still_expires_off_the_clock() -> void:
	var striker := _off_clock_striker()
	var backlash := {
		"id": "backlash:test",
		"op": "verb_substitute",
		"from": "strike",
		"to": "sneak",
		"duration_turns": 2,
	}
	BacklashRemap.apply(striker, backlash, _rng(1))

	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_equal("verb_substitute")
	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_empty()
	assert_array(_events_by(striker).map(_verb_of)).is_equal(["sneak", "sneak"])


func test_turns_on_and_off_the_clock_spend_one_backlash() -> void:
	var striker := _off_clock_striker()
	striker.disposition = -1.0
	BacklashRemap.apply(striker, _drift(3), _rng(1))
	TimelineClock.new().advance(striker)
	striker.disposition = 1.0

	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_equal("aim_drift")
	_drive(striker, 1)
	assert_str(striker.active_backlash_op).is_empty()


func test_a_landed_off_clock_intimidate_spends_a_backlash_turn() -> void:
	var striker := _off_clock_striker()
	striker._has_intimidated = false
	BacklashRemap.apply(striker, _drift(3), _rng(1))
	var deadline := striker.active_backlash_until_turn

	striker.tick(1.0)
	assert_array(_events_by(striker).map(_verb_of)).is_equal(["intimidate"])
	assert_bool(striker._has_intimidated).is_true()
	assert_int(striker.active_backlash_until_turn).is_equal(deadline - 1)


## A failed intimidate retries every physics frame, so counting it would end a
## backlash within frames. The ticks are short, so no strike cycle completes.
func test_a_failed_off_clock_intimidate_spends_no_backlash_turn() -> void:
	var striker := _off_clock_striker()
	striker._has_intimidated = false
	BacklashRemap.apply(striker, _drift(3), _rng(1))
	var deadline := striker.active_backlash_until_turn
	striker.stagger(1_000_000)

	for _frame: int in 5:
		striker.tick(0.01)

	var events := _events_by(striker)
	assert_array(events.map(_verb_of)).is_equal(
		["intimidate", "intimidate", "intimidate", "intimidate", "intimidate"]
	)
	for event: Dictionary in events:
		assert_str(event["outcome"]).is_equal("fail")
	assert_int(striker.active_backlash_until_turn).is_equal(deadline)


func test_an_off_clock_body_that_takes_no_action_keeps_its_backlash() -> void:
	var striker := _off_clock_striker()
	BacklashRemap.apply(striker, _drift(1), _rng(1))
	_arena.turn_controller.current_tick = 99_000
	BacklashRemap.expire_if_due(striker)
	assert_str(striker.active_backlash_op).is_equal("aim_drift")


## `TurnBasedCombat` commits this action on the clock; counting it here as well
## would spend two turns for one.
func test_an_on_clock_turn_attack_is_not_counted_twice() -> void:
	var striker := _off_clock_striker()
	striker.disposition = -1.0
	BacklashRemap.apply(striker, _drift(2), _rng(1))
	var deadline := striker.active_backlash_until_turn

	assert_bool(striker.prepare_turn_attack(_player)).is_true()
	assert_dict(striker.resolve_turn_attack()).is_not_empty()
	assert_int(striker.active_backlash_until_turn).is_equal(deadline)


func test_spending_a_turn_without_a_backlash_changes_nothing() -> void:
	BacklashRemap.spend_off_clock_turn(_player)
	assert_str(_player.active_backlash_id).is_empty()
	assert_str(_player.active_backlash_op).is_empty()
	assert_dict(_player.active_backlash_data).is_empty()
	assert_int(_player.active_backlash_until_turn).is_equal(0)


## Stamps the first canned backlash carrying `op` onto the player.
func _apply(op: String) -> void:
	for backlash: Dictionary in BacklashCatalog.canned():
		if str(backlash.get("op", "")) == op:
			BacklashRemap.apply(_player, backlash, _rng(11))
			return
	fail("no canned backlash carries op %s" % op)


## A soothed square in reach of the player, off the enabled turn clock. Its
## first-aggro intimidate is already spent, so no action is taken unasked.
func _off_clock_striker() -> EnemySquare:
	var striker := TestSupport.add_enemy_to_arena(_arena, "enemy:0", Vector2(40.0, 0.0))
	striker.set_physics_process(false)
	striker._has_intimidated = true
	striker.disposition = 1.0
	_arena.turn_controller.enabled = true
	_player.hp_max = 1.0e6
	_player.hp = 1.0e6
	assert_bool(_arena.turn_controller.should_pause_enemy(striker)).is_false()
	return striker


## Runs the state machine until it has taken `count` more actions. Any verb
## counts, because a backlash can remap the strike.
func _drive(striker: EnemySquare, count: int) -> void:
	var target := _events_by(striker).size() + count
	for _step: int in 10 * count:
		striker.tick(1.0)
		if _events_by(striker).size() >= target:
			return
	fail("the striker did not take %d actions" % count)


func _events_by(actor: Actor) -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool: return event["actor"] == actor.actor_id
	)


func _verb_of(event: Dictionary) -> String:
	return event["verb"]


func _drift(turns: int) -> Dictionary:
	return {"id": "backlash:test", "op": "aim_drift", "magnitude": 0.4, "duration_turns": turns}


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng
