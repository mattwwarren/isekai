extends GdUnitTestSuite

# D-RATCHET's downing-cost hijack (RFC 0007 settle-on-review 6, #376): a
# downing costs will on its own, no verb involved, and once that cost empties
# the bar a chance roll decides between death and a hijack that stands the
# body up as a D-SOCIAL break, walking with whoever downed it by default.
# `test_downed_ratchet.gd` covers the ordinal-scaled ratchet on struggle;
# this suite covers the ordinal-scaled will cost and the roll it can trigger.

const _DT := 1.0 / 60.0

var _arena: Arena
var _player: PlayerActor
var _downed_frames: Array = []


func before_test() -> void:
	EventSink.clear()
	_downed_frames = []
	EventSink.downed_submitted.connect(_record_downed)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.downed_submitted.disconnect(_record_downed)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _record_downed(payload: Dictionary) -> void:
	_downed_frames.append(payload)


## Params so the next downing empties will and the roll always hijacks, on a
## ceiling roomy enough that `_check_downed_afford_or_die` does not kill the body.
func _empty_will_on_next_downing() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 1.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING


func _assert_ordinary_downed_panel() -> void:
	assert_str(_player.will_break_state).is_empty()
	assert_bool(_player.is_dead).is_false()
	assert_bool(_player.is_downed).is_true()
	_player.screens.downed_panel()._process(0.0)
	assert_bool(_player.screens.downed_panel().visible).is_true()


# --- Resolver/params unit tests (pure functions, no arena needed) ----------


func test_downing_will_cost_is_the_base_on_the_first_downing() -> void:
	var params := DownedPanelParams.new()
	assert_float(DownedResolver.downing_will_cost_for(1, params)).is_equal_approx(
		params.downing_will_cost_base, 0.0001
	)


func test_downing_will_cost_rises_by_the_step_per_later_downing() -> void:
	var params := DownedPanelParams.new()
	var cost_at_2 := DownedResolver.downing_will_cost_for(2, params)
	var cost_at_3 := DownedResolver.downing_will_cost_for(3, params)

	assert_float(cost_at_2).is_equal_approx(
		params.downing_will_cost_base + params.downing_will_cost_step, 0.0001
	)
	assert_float(cost_at_3).is_equal_approx(
		params.downing_will_cost_base + 2.0 * params.downing_will_cost_step, 0.0001
	)
	assert_float(cost_at_3).is_greater(cost_at_2)


func test_downing_will_cost_never_exceeds_the_cap() -> void:
	var params := DownedPanelParams.new()
	assert_float(DownedResolver.downing_will_cost_for(50, params)).is_equal_approx(
		params.downing_will_cost_cap, 0.0001
	)


func test_hijack_chance_reads_the_configured_param() -> void:
	var params := DownedPanelParams.new()
	params.downing_break_hijack_chance = 0.42
	assert_float(DownedResolver.hijack_chance_for(params)).is_equal_approx(0.42, 0.0001)


func test_rolls_hijack_is_deterministic_at_the_chance_extremes() -> void:
	var always := DownedPanelParams.new()
	always.downing_break_hijack_chance = 1.0
	var never := DownedPanelParams.new()
	never.downing_break_hijack_chance = 0.0

	for seed_value: int in [1, 2, 3, 4, 5]:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		(
			assert_bool(DownedResolver.rolls_hijack(rng, always))
			. override_failure_message("a 1.0 hijack chance failed to roll hijack")
			. is_true()
		)

	for seed_value: int in [1, 2, 3, 4, 5]:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		(
			assert_bool(DownedResolver.rolls_hijack(rng, never))
			. override_failure_message("a 0.0 hijack chance rolled hijack anyway")
			. is_false()
		)


func test_duration_ms_for_covers_all_five_break_states() -> void:
	var params := SocialParams.new()
	assert_int(SocialParams.duration_ms_for(SocialParams.YIELD_STATE, params)).is_equal(
		params.yield_duration_ms
	)
	assert_int(SocialParams.duration_ms_for(SocialParams.FLEE_STATE, params)).is_equal(
		params.flee_duration_ms
	)
	(
		assert_int(SocialParams.duration_ms_for(SocialParams.EXTRACT_STATE, params))
		. override_failure_message("extract should share flee's duration, not a distinct one")
		. is_equal(params.flee_duration_ms)
	)
	assert_int(SocialParams.duration_ms_for(SocialParams.BETRAY_STATE, params)).is_equal(
		params.betray_duration_ms
	)
	assert_int(SocialParams.duration_ms_for(SocialParams.FOLLOW_STATE, params)).is_equal(
		params.follow_duration_ms
	)


# --- Integration: the downing cost, through the authority path -------------


func test_a_downing_lowers_will_by_the_configured_amount() -> void:
	var params := _player.downed_panel_params
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	assert_float(_player.will).is_equal_approx(
		_player.will_max - DownedResolver.downing_will_cost_for(1, params), 0.0001
	)


func test_a_bodys_second_downing_costs_more_will_than_its_first() -> void:
	var params := _player.downed_panel_params
	_player.will_max = 1000.0
	_player.will = _player.will_max
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var first_delta := _player.will_max - _player.will
	var will_before_second := _player.will

	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var second_delta := will_before_second - _player.will

	assert_float(second_delta).is_equal_approx(
		DownedResolver.downing_will_cost_for(2, params), 0.0001
	)
	assert_float(second_delta).is_greater(first_delta)


func test_a_downing_that_does_not_empty_will_falls_through_to_the_ordinary_panel() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	assert_bool(_player.is_downed).is_true()
	assert_float(_player.will).is_greater(0.0)


func test_a_will_broken_downing_still_reports_the_downed_frame() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 1.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max

	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.take_damage(1.0e6, "enemy:downer")

	assert_int(_downed_frames.size()).is_equal(1)
	var frame: Dictionary = _downed_frames[0]
	assert_int(int(frame["downing_ordinal"])).is_equal(1)


## Seeded branch 1 of the death-vs-hijack roll: a will-emptying downing that
## always hijacks stands the body back up as a D-SOCIAL break instead of
## killing it. `TestSupport.down_player`'s `is_downed == true` postcondition
## does not hold here -- this branch clears `is_downed` synchronously within
## the same `take_damage` call -- so the blow is landed directly.
func test_a_downing_that_empties_will_and_always_hijacks_drives_the_body_instead_of_dying() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 1.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max

	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.take_damage(1.0e6, "enemy:downer")

	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_false()
	assert_str(_player.will_break_state).is_equal(params.downing_break_hijack_state)
	(
		assert_str(_player.attention_id)
		. override_failure_message("a follow hijack should point at whoever downed the body")
		. is_equal(_player.downed_by)
	)
	assert_float(_player.will).is_equal_approx(_player.will_max, 0.0001)
	assert_float(_player.hp).is_equal_approx(params.hijack_stand_hp, 0.0001)
	_player.screens.downed_panel()._process(0.0)
	(
		assert_bool(_player.screens.downed_panel().visible)
		. override_failure_message("the downed panel stayed open on a hijacked body")
		. is_false()
	)


## #871 (D-RATCHET, D-SOCIAL): a downing from the body's own mana self-bleed has
## no downer but itself, so a hijack roll has nothing to follow. It falls through
## to the ordinary downed panel instead of leaving a break with a null target.
func test_a_self_bleed_downing_that_empties_will_never_hijacks() -> void:
	_empty_will_on_next_downing()

	_player.take_damage(1.0e6, _player.actor_id)

	_assert_ordinary_downed_panel()


## #871: the ownerless variant of the self-bleed case, on a fresh body (a second
## blow on a downed body is a no-op). An empty `downed_by` is also "no other
## downer".
func test_an_ownerless_downing_that_empties_will_never_hijacks() -> void:
	_empty_will_on_next_downing()

	_player.take_damage(1.0e6, "")

	_assert_ordinary_downed_panel()


## Settled P2's `is_opponent_of` fix: a hijacked body standing at
## `hijack_stand_hp` is targetable during and after its break, not soft-locked
## at `hp == 0` (`Actor.is_opponent_of` rejects `hp <= 0.0` before ever
## reaching `is_targetable()`).
func test_a_hijacked_body_is_an_opponent_during_and_after_the_break() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 1.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max
	var other: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:opponent", Vector2(200.0, 0.0))
	)

	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.take_damage(1.0e6, "enemy:downer")

	(
		assert_bool(other.is_opponent_of(_player))
		. override_failure_message("a hijacked body was not an opponent during its break")
		. is_true()
	)

	# The clock reaches the break's deadline (D-WALL).
	_player.will_break_until_ms = Arena.now_tick_of(_player)
	_player.verb_controller._physics_process(_DT)

	assert_str(_player.will_break_state).is_empty()
	(
		assert_bool(other.is_opponent_of(_player))
		. override_failure_message("a hijacked body was not an opponent once its break ended")
		. is_true()
	)


## Seeded branch 2 of the death-vs-hijack roll: a will-emptying downing that
## always kills dies with nothing kept, the same door D-DOWNED's own
## unpayable fallthrough uses. Direct `take_damage`, for the same postcondition
## reason as the hijack test above.
func test_a_downing_that_empties_will_and_always_kills_dies_with_nothing_kept() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 0.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max

	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.take_damage(1.0e6, "enemy:downer")

	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	assert_bool(_player._pending_death_was_let_go).is_false()


# --- Panel display -----------------------------------------------------------


func test_the_panel_shows_the_death_and_hijack_break_odds() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 0.3
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	assert_str(panel._status.text).contains("70%")
	assert_str(panel._status.text).contains("30%")
