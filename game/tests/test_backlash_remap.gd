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


## Stamps the first canned backlash carrying `op` onto the player.
func _apply(op: String) -> void:
	for backlash: Dictionary in BacklashCatalog.canned():
		if str(backlash.get("op", "")) == op:
			BacklashRemap.apply(_player, backlash, _rng(11))
			return
	fail("no canned backlash carries op %s" % op)


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng
