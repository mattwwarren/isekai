extends GdUnitTestSuite

# D-RATCHET (RFC 0007 B4): a body's struggle chance falls the more times it has
# been downed this run. The count is run-scoped -- it survives meditation and
# clears only on a new run -- and only struggle is ratcheted; aggress, escape
# and call out keep their own chances (or no chance, for call out) regardless
# of how many times the body has gone down.

## Ceiling far past any option's cost, so a single downing is always the
## emptying blow and repeated downings never fall through to death instead.
const _ROOMY_CEILING := 1000.0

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


# --- Resolver unit tests (pure function, no arena needed) -----------------


func test_struggle_chance_is_unchanged_before_the_engage_point() -> void:
	var params := DownedPanelParams.new()
	assert_float(DownedResolver.struggle_chance_for(1, params)).is_equal_approx(
		params.struggle_chance, 0.0001
	)


func test_struggle_chance_falls_at_and_past_the_engage_point() -> void:
	var params := DownedPanelParams.new()
	var chance_at_2 := DownedResolver.struggle_chance_for(2, params)
	var chance_at_3 := DownedResolver.struggle_chance_for(3, params)

	assert_float(chance_at_2).is_equal_approx(params.struggle_chance - params.ratchet_step, 0.0001)
	assert_float(chance_at_3).is_equal_approx(
		params.struggle_chance - 2.0 * params.ratchet_step, 0.0001
	)
	assert_float(chance_at_3).is_less(chance_at_2)


func test_struggle_chance_never_falls_below_the_floor() -> void:
	var params := DownedPanelParams.new()
	assert_float(DownedResolver.struggle_chance_for(50, params)).is_equal_approx(
		params.ratchet_floor, 0.0001
	)


func test_with_the_engage_parameter_set_past_the_current_downing_chance_is_unchanged() -> void:
	var params := DownedPanelParams.new()
	params.ratchet_engage_at = 10
	assert_float(DownedResolver.struggle_chance_for(5, params)).is_equal_approx(
		params.struggle_chance, 0.0001
	)


func test_only_struggle_is_ratcheted() -> void:
	var params := DownedPanelParams.new()
	assert_float(DownedResolver.chance_for("aggress", params, 5)).is_equal_approx(
		params.aggress_chance, 0.0001
	)
	assert_float(DownedResolver.chance_for("escape", params, 5)).is_equal_approx(
		params.escape_chance, 0.0001
	)


# --- RunState counter tests -------------------------------------------------


func test_record_downing_counts_from_one_and_increments_per_call() -> void:
	assert_int(_arena.run_state.record_downing("player:test")).is_equal(1)
	assert_int(_arena.run_state.record_downing("player:test")).is_equal(2)
	assert_int(_arena.run_state.record_downing("player:test")).is_equal(3)
	assert_int(_arena.run_state.downing_count("player:test")).is_equal(3)


func test_downing_counts_are_independent_per_actor() -> void:
	_arena.run_state.record_downing("player:a")
	_arena.run_state.record_downing("player:b")
	_arena.run_state.record_downing("player:b")

	assert_int(_arena.run_state.downing_count("player:a")).is_equal(1)
	assert_int(_arena.run_state.downing_count("player:b")).is_equal(2)


func test_meditation_does_not_clear_the_downing_count() -> void:
	_build(0)
	_player.downed_panel_params.struggle_chance = 1.0
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	assert_bool(_player.is_downed).is_false()
	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(1)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(1)


func test_starting_a_new_run_clears_the_downing_count() -> void:
	_arena.run_state.record_downing(_player.actor_id)
	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(1)

	_arena.run_state.start_run(4242)

	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(0)


## A co-op rebirth clears only the reborn body's count (D-RATCHET, RFC 0007 B3):
## the party's run goes on, so `start_run()` never runs for it.
func test_clearing_one_downing_count_leaves_the_others_alone() -> void:
	_arena.run_state.record_downing("player:a")
	_arena.run_state.record_downing("player:b")
	_arena.run_state.record_downing("player:b")

	_arena.run_state.clear_downing_count("player:b")

	assert_int(_arena.run_state.downing_count("player:b")).is_equal(0)
	assert_int(_arena.run_state.downing_count("player:a")).is_equal(1)
	assert_int(_arena.run_state.record_downing("player:b")).is_equal(1)


## A body that already took its First Loan this run is offered it again after a
## death that kept nothing (D-LOAN) — the once-per-run gate the join-time arm
## keeps does not apply to a rebirth.
func test_a_rebirth_arms_the_origin_again_after_the_loan_was_taken() -> void:
	_arena.run_state.start_run(4242, true)
	(
		assert_bool(
			_arena.run_state.choose_origin(_player, "leaning:swift", "skill:loan:borrowed-step")
		)
		. is_true()
	)
	assert_bool(_arena.run_state._origin_pending_for(_player)).is_false()
	assert_bool(_arena.run_state._arm_origin_for(_player)).is_false()

	assert_bool(_arena.run_state._arm_origin_for_rebirth(_player)).is_true()

	assert_bool(_arena.run_state._origin_pending_for(_player)).is_true()


# --- Integration: the downed frame carries the count -----------------------


func test_the_downed_frame_carries_the_downing_ordinal() -> void:
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	assert_int(_downed_frames.size()).is_equal(1)
	var first: Dictionary = _downed_frames[0]
	assert_int(int(first["downing_ordinal"])).is_equal(1)
	assert_array(ContractLoader.validate("downed", first)).is_empty()
	var wrapped_first := {"type": "downed", "seq": 1, "payload": first}
	assert_array(ContractLoader.validate("link_message", wrapped_first)).is_empty()

	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	assert_int(_downed_frames.size()).is_equal(2)
	var second: Dictionary = _downed_frames[1]
	assert_int(int(second["downing_ordinal"])).is_equal(2)
	assert_array(ContractLoader.validate("downed", second)).is_empty()
	var wrapped_second := {"type": "downed", "seq": 2, "payload": second}
	assert_array(ContractLoader.validate("link_message", wrapped_second)).is_empty()


# --- Integration: a downing struggles out at a lower chance, through the ---
# --- authority path ---------------------------------------------------------


## Acceptance criterion 1: a fixed ratchet that guarantees a first downing's
## struggle lands and a second downing's cannot, so the outcome the authority
## actually resolves differs between the two without needing to replicate the
## resolver's own RNG seeding by hand. Also pins the floor clamp: the second
## downing's chance is exactly `ratchet_floor`, never below it.
func test_a_bodys_second_downing_struggles_out_at_a_lower_chance_than_its_first() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 1.0
	params.ratchet_engage_at = 2
	params.ratchet_step = 1.0
	params.ratchet_floor = 0.0
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	assert_float(DownedResolver.struggle_chance_for(1, params)).is_equal_approx(1.0, 0.0001)
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	assert_bool(_player.is_downed).is_false()

	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var second_chance := DownedResolver.struggle_chance_for(
		_arena.run_state.downing_count(_player.actor_id), params
	)
	assert_float(second_chance).is_equal_approx(params.ratchet_floor, 0.0001)
	assert_float(second_chance).is_greater_equal(params.ratchet_floor)

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)

	(
		assert_bool(_player.is_downed)
		. override_failure_message(
			"the second downing's struggle landed although its ratcheted chance was zero"
		)
		. is_true()
	)


## Acceptance criterion 3, end to end: with the engage point set past a body's
## current downing, the ratchet never touches its struggle chance, on the
## first downing and the second alike -- proven by a step large enough that a
## mistaken engagement would flip a guaranteed success into a guaranteed
## failure.
func test_ratchet_engage_past_current_downing_leaves_struggle_unaffected_end_to_end() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 1.0
	params.ratchet_engage_at = 5
	params.ratchet_step = 1.0
	params.ratchet_floor = 0.0
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	(
		assert_bool(_player.is_downed)
		. override_failure_message("the first downing's struggle chance was affected early")
		. is_false()
	)

	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	assert_int(_arena.run_state.downing_count(_player.actor_id)).is_equal(2)

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	(
		assert_bool(_player.is_downed)
		. override_failure_message("the second downing's struggle chance was affected early")
		. is_false()
	)


## #360, end to end: the panel's own struggle button shows a lower chance after
## a second downing, the same ratchet the resolver already applies to the roll
## — two direct downings, no panel resolution between them, matching
## `test_the_downed_frame_carries_the_downing_ordinal` above.
func test_the_downed_panels_struggle_button_shows_a_lower_chance_after_a_second_downing() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.9
	params.ratchet_engage_at = 2
	params.ratchet_step = 0.3
	params.ratchet_floor = 0.0
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var first_expected := (
		"%d%%" % roundi(DownedResolver.chance_for(DownedResolver.STRUGGLE, params, 1) * 100.0)
	)
	assert_str(panel.button_for(DownedResolver.STRUGGLE).text).contains(first_expected)

	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	panel._process(0.0)
	var second_expected := (
		"%d%%" % roundi(DownedResolver.chance_for(DownedResolver.STRUGGLE, params, 2) * 100.0)
	)
	assert_str(panel.button_for(DownedResolver.STRUGGLE).text).contains(second_expected)
	(
		assert_int(roundi(DownedResolver.chance_for(DownedResolver.STRUGGLE, params, 2) * 100.0))
		. is_less(roundi(DownedResolver.chance_for(DownedResolver.STRUGGLE, params, 1) * 100.0))
	)


func _build(floor: int) -> void:
	_arena.build_floor(_floor_doc(floor))


func _floor_doc(floor: int) -> Dictionary:
	return {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		"spawns": [TestSupport.make_hostile_spawn("room:1", 0, 1)],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}


func _record_downed(payload: Dictionary) -> void:
	_downed_frames.append(payload)
