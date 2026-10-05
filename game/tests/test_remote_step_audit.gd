extends GdUnitTestSuite

# The server's judge of a remote body's steps (#497, D-AUTH, D-TURN), with no
# network: a displacement is measured against the accepted anchor, walked out of
# a fight, held for its paired move RPC in one, and reverted when it is not a
# legal step. "NONE held" is `KIND_NONE` with `is_held` true; HOLD is not a kind.

const _ID := "player:2"
const _OTHER_ID := "player:3"
const _AT := Vector2(100.0, 100.0)
const _STEP := Vector2(32.0, 0.0)

var _audit: RemoteStepAudit


func before_test() -> void:
	_audit = RemoteStepAudit.new()


func test_first_sight_records_the_anchor_and_charges_nothing() -> void:
	assert_vector(_audit.anchor_of(_ID, _AT)).is_equal(_AT)
	# `anchor_of` creates no state: the first judge is still a first sight.
	var result := _audit.judge(_ID, _AT + _STEP, _ctx())

	_assert_kind(result, RemoteStepAudit.KIND_NONE)
	assert_int(int(result[RemoteStepAudit.KEY_STEPS])).is_equal(0)
	assert_bool(bool(result[RemoteStepAudit.KEY_NOTIFY])).is_false()
	assert_bool(_audit.is_held(_ID)).is_false()
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT + _STEP)


func test_a_step_out_of_a_fight_is_one_walked_turn() -> void:
	_audit.judge(_ID, _AT, _ctx())

	var result := _audit.judge(_ID, _AT + _STEP, _ctx())

	_assert_walk(result, 1)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(_AT + _STEP)


func test_a_part_step_carries_its_remainder_into_the_next_walk() -> void:
	_audit.judge(_ID, _AT, _ctx())

	_assert_walk(_audit.judge(_ID, _AT + Vector2(20.0, 0.0), _ctx()), 0)
	_assert_walk(_audit.judge(_ID, _AT + Vector2(40.0, 0.0), _ctx()), 1)
	# 8 px carried, so 24 more completes the next step.
	_assert_walk(_audit.judge(_ID, _AT + Vector2(64.0, 0.0), _ctx()), 1)


func test_a_jump_past_the_warp_threshold_is_rebased_free_even_into_reach() -> void:
	_audit.judge(_ID, _AT, _ctx())
	var far := _AT + Vector2(RemoteStepAudit.WARP_PX + 1.0, 0.0)

	var result := _audit.judge(_ID, far, _ctx())
	_assert_kind(result, RemoteStepAudit.KIND_NONE)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(far)

	var into_reach := _audit.judge(_ID, far * 2.0, _ctx({RemoteStepAudit.CTX_ENDS_IN_COMBAT: true}))
	_assert_kind(into_reach, RemoteStepAudit.KIND_NONE)
	assert_vector(into_reach[RemoteStepAudit.KEY_TO]).is_equal(far * 2.0)
	assert_bool(_audit.is_held(_ID)).is_false()


func test_charged_steps_per_audit_are_clamped_and_the_excess_is_dropped() -> void:
	_audit.judge(_ID, _AT, _ctx())
	_assert_walk(_audit.judge(_ID, _AT + Vector2(31.0, 0.0), _ctx()), 0)

	# 31 + 65 is three steps unclamped.
	_assert_walk(_audit.judge(_ID, _AT + Vector2(96.0, 0.0), _ctx()), 2)
	# Nothing was banked, so the next 31 px is still short of a step.
	_assert_walk(_audit.judge(_ID, _AT + Vector2(127.0, 0.0), _ctx()), 0)


func test_a_step_into_reach_is_held_like_a_step_in_a_fight() -> void:
	var on_turn := _into_reach({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, on_turn)

	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT)
	assert_bool(_audit.settle_decision(_ID, _AT + _STEP, false)).is_true()
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT + _STEP)
	assert_bool(_audit.is_held(_ID)).is_false()

	_audit.judge(_OTHER_ID, _AT, _into_reach())
	_assert_kind(_audit.judge(_OTHER_ID, _AT + _STEP, _into_reach()), RemoteStepAudit.KIND_REVERT)


func test_a_join_step_into_a_running_fight_is_held_and_an_over_leash_one_reverted() -> void:
	var joining := _into_reach({RemoteStepAudit.CTX_MAY_JOIN: true})
	_audit.judge(_ID, _AT, joining)
	_assert_held(_audit.judge(_ID, _AT + _STEP, joining))

	_audit.judge(_OTHER_ID, _AT, joining)
	var over := _audit.judge(_OTHER_ID, _AT + Vector2(40.0, 0.0), joining)
	_assert_kind(over, RemoteStepAudit.KIND_REVERT)
	assert_vector(over[RemoteStepAudit.KEY_TO]).is_equal(_AT)


## R15: `judge` has no opener branch; the caller pairs the hold with
## `settle_decision(..., false)`, which leaves no credit behind.
func test_a_no_battle_opener_is_held_and_its_pairing_leaves_no_credit() -> void:
	var opener := _into_reach({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, opener)
	_assert_held(_audit.judge(_ID, _AT + _STEP, opener))

	assert_bool(_audit.settle_decision(_ID, _AT + _STEP, false)).is_true()
	assert_bool(_audit.is_held(_ID)).is_false()

	var off_turn := _in_fight()
	_assert_kind(_audit.judge(_ID, _AT + _STEP * 2.0, off_turn), RemoteStepAudit.KIND_REVERT)


func test_a_held_join_step_is_reverted_by_a_non_move_decision() -> void:
	var joining := _into_reach({RemoteStepAudit.CTX_MAY_JOIN: true})
	_audit.judge(_ID, _AT, joining)
	_assert_held(_audit.judge(_ID, _AT + _STEP, joining))

	var result := _audit.settle_non_move(_ID, _AT + _STEP)

	_assert_kind(result, RemoteStepAudit.KIND_REVERT)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(_AT)
	assert_bool(_audit.is_held(_ID)).is_false()


func test_an_off_turn_step_is_reverted_and_notifies_once_per_cooldown() -> void:
	_audit.judge(_ID, _AT, _in_fight())

	var first := _audit.judge(_ID, _AT + _STEP, _in_fight())
	_assert_kind(first, RemoteStepAudit.KIND_REVERT)
	assert_vector(first[RemoteStepAudit.KEY_TO]).is_equal(_AT)
	assert_bool(bool(first[RemoteStepAudit.KEY_NOTIFY])).is_true()
	(
		assert_bool(bool(_audit.judge(_ID, _AT + _STEP, _in_fight())[RemoteStepAudit.KEY_NOTIFY]))
		. is_false()
	)

	for _tick: int in RemoteStepAudit.CORRECTION_COOLDOWN_TICKS - 1:
		_audit.tick()
	(
		assert_bool(bool(_audit.judge(_ID, _AT + _STEP, _in_fight())[RemoteStepAudit.KEY_NOTIFY]))
		. is_false()
	)
	_audit.tick()
	(
		assert_bool(bool(_audit.judge(_ID, _AT + _STEP, _in_fight())[RemoteStepAudit.KEY_NOTIFY]))
		. is_true()
	)


func test_an_on_turn_step_is_held_until_its_move_rpc_pairs_it() -> void:
	var on_turn := _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, on_turn)

	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))

	assert_bool(_audit.settle_decision(_ID, _AT + _STEP, true)).is_true()
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT + _STEP)
	assert_bool(_audit.is_held(_ID)).is_false()


## The caller names `over_leash` ahead of `off_turn` from the distance it
## measured; the pure verdict is REVERT either way.
func test_a_step_past_the_leash_is_reverted_whether_or_not_it_was_legal() -> void:
	var over := _AT + Vector2(40.0, 0.0)
	assert_float(over.distance_to(_AT)).is_greater(RemoteStepAudit.LEASH_PX)
	_audit.judge(_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	_assert_kind(
		_audit.judge(_ID, over, _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})),
		RemoteStepAudit.KIND_REVERT
	)
	assert_bool(_audit._credit_ticks.has(_ID)).is_false()

	_audit.judge(_OTHER_ID, _AT, _in_fight())
	_assert_kind(_audit.judge(_OTHER_ID, over, _in_fight()), RemoteStepAudit.KIND_REVERT)


func test_a_held_step_whose_turn_has_gone_is_reverted() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_assert_held(_audit.judge(_ID, _AT + _STEP, _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})))

	var result := _audit.judge(_ID, _AT + _STEP, _in_fight())

	_assert_kind(result, RemoteStepAudit.KIND_REVERT)
	assert_bool(_audit.is_held(_ID)).is_false()


func test_a_held_step_walked_back_leaves_nothing_for_a_verb_to_revert() -> void:
	var on_turn := _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, on_turn)
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	var back := _AT + Vector2(0.3, 0.0)

	_assert_kind(_audit.judge(_ID, back, on_turn), RemoteStepAudit.KIND_NONE)
	assert_bool(_audit.is_held(_ID)).is_false()
	_assert_kind(_audit.settle_non_move(_ID, back), RemoteStepAudit.KIND_NONE)


func test_an_rpc_first_decision_leaves_credit_for_one_off_turn_step() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	assert_bool(_audit.settle_decision(_ID, _AT, true)).is_false()

	var result := _audit.judge(_ID, _AT + _STEP, _in_fight())

	_assert_kind(result, RemoteStepAudit.KIND_NONE)
	assert_bool(_audit.is_held(_ID)).is_false()
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT + _STEP)


func test_an_rpc_first_join_leaves_credit_for_its_step_into_reach() -> void:
	var joining := _into_reach({RemoteStepAudit.CTX_MAY_JOIN: true})
	_audit.judge(_ID, _AT, joining)
	assert_bool(_audit.settle_decision(_ID, _AT, true)).is_false()

	_assert_kind(_audit.judge(_ID, _AT + _STEP, joining), RemoteStepAudit.KIND_NONE)
	assert_bool(_audit.is_held(_ID)).is_false()
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(_AT + _STEP)


func test_no_credit_is_left_when_the_decision_could_not_earn_it() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	assert_bool(_audit.settle_decision(_ID, _AT, false)).is_false()

	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)


func test_credit_admits_one_step_only() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_NONE)

	_assert_kind(_audit.judge(_ID, _AT + _STEP * 2.0, _in_fight()), RemoteStepAudit.KIND_REVERT)


func test_credit_expires_after_the_witness_window() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	for _tick: int in RemoteStepAudit.WITNESS_WINDOW_TICKS:
		_audit.tick()

	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)


## R7(f): a credit never reaches another body, a later turn, a re-sighted body,
## or a body that was free-rebased or frozen in between.
func test_no_stale_credit_carries_over() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_audit.judge(_OTHER_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	_assert_kind(_audit.judge(_OTHER_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)

	_audit.forget_missing([_OTHER_ID])
	_audit.judge(_ID, _AT, _in_fight())
	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)

	_audit.settle_decision(_ID, _AT, true)
	_assert_kind(
		_audit.judge(_ID, _AT + _STEP, _in_fight({RemoteStepAudit.CTX_FROZEN: true})),
		RemoteStepAudit.KIND_REVERT
	)
	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)

	_audit.settle_decision(_ID, _AT, true)
	_audit.judge(_ID, _AT + _STEP, _ctx({RemoteStepAudit.CTX_FREE_REBASE: true}))
	assert_bool(_audit._credit_ticks.has(_ID)).is_false()


func test_unused_credit_ticked_out_admits_nothing_on_a_later_turn() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	for _tick: int in RemoteStepAudit.WITNESS_WINDOW_TICKS + 5:
		_audit.tick()

	_assert_kind(_audit.judge(_ID, _AT + _STEP, _in_fight()), RemoteStepAudit.KIND_REVERT)
	assert_bool(_audit._credit_ticks.has(_ID)).is_false()


func test_a_non_move_decision_reverts_a_held_step_and_ignores_a_settled_one() -> void:
	var on_turn := _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, on_turn)
	_assert_kind(_audit.settle_non_move(_ID, _AT), RemoteStepAudit.KIND_NONE)

	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	var reverted := _audit.settle_non_move(_ID, _AT + _STEP)
	_assert_kind(reverted, RemoteStepAudit.KIND_REVERT)
	assert_vector(reverted[RemoteStepAudit.KEY_TO]).is_equal(_AT)
	assert_bool(bool(reverted[RemoteStepAudit.KEY_NOTIFY])).is_true()
	assert_bool(_audit.is_held(_ID)).is_false()

	# Held again within the cooldown: the revert does not notify a second time.
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	(
		assert_bool(bool(_audit.settle_non_move(_ID, _AT + _STEP)[RemoteStepAudit.KEY_NOTIFY]))
		. is_false()
	)

	# Held, then already back at the anchor when the decision lands.
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))
	var at_anchor := _audit.settle_non_move(_ID, _AT)
	_assert_kind(at_anchor, RemoteStepAudit.KIND_NONE)
	assert_bool(bool(at_anchor[RemoteStepAudit.KEY_NOTIFY])).is_false()
	assert_bool(_audit.is_held(_ID)).is_false()


func test_a_held_step_that_leaves_the_fight_on_its_own_turn_is_walked() -> void:
	var on_turn := _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})
	_audit.judge(_ID, _AT, on_turn)
	_assert_held(_audit.judge(_ID, _AT + _STEP, on_turn))

	on_turn[RemoteStepAudit.CTX_ENDS_IN_COMBAT] = false
	_assert_walk(_audit.judge(_ID, _AT + _STEP, on_turn), 1)
	assert_bool(_audit.is_held(_ID)).is_false()


func test_a_dead_body_is_rebased_free_and_then_given_a_warp_window() -> void:
	_assert_free_rebase_then_window()


func test_a_game_over_body_is_rebased_free_and_then_given_a_warp_window() -> void:
	# The same `free_rebase` key: the caller derives it from `is_game_over`.
	_assert_free_rebase_then_window()


func test_a_downed_body_is_reverted_with_no_charge_and_no_window() -> void:
	_audit.judge(_ID, _AT, _ctx())
	_audit.settle_decision(_ID, _AT, true)
	var frozen := _ctx({RemoteStepAudit.CTX_FROZEN: true})

	var result := _audit.judge(_ID, _AT + Vector2(20.0, 0.0), frozen)

	_assert_kind(result, RemoteStepAudit.KIND_REVERT)
	assert_int(int(result[RemoteStepAudit.KEY_STEPS])).is_equal(0)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(_AT)
	assert_bool(_audit._credit_ticks.has(_ID)).is_false()
	# The frozen 20 px was not walked, so 20 px more stays short of a step.
	_assert_walk(_audit.judge(_ID, _AT + Vector2(20.0, 0.0), _ctx()), 0)
	# No window followed, so an off-turn in-fight step is judged at once.
	_assert_kind(
		_audit.judge(_ID, _AT + Vector2(52.0, 0.0), _in_fight()), RemoteStepAudit.KIND_REVERT
	)

	var both := _ctx({RemoteStepAudit.CTX_FROZEN: true, RemoteStepAudit.CTX_FREE_REBASE: true})
	var rebased := _audit.judge(_ID, _AT + Vector2(300.0, 0.0), both)
	_assert_kind(rebased, RemoteStepAudit.KIND_NONE)
	assert_vector(rebased[RemoteStepAudit.KEY_TO]).is_equal(_AT + Vector2(300.0, 0.0))


func test_a_level_up_paused_body_is_reverted_instead_of_walked() -> void:
	var frozen := _ctx({RemoteStepAudit.CTX_FROZEN: true})
	_audit.judge(_ID, _AT, frozen)
	_assert_kind(_audit.judge(_ID, _AT + Vector2(0.4, 0.0), frozen), RemoteStepAudit.KIND_NONE)

	var result := _audit.judge(_ID, _AT + _STEP, frozen)

	_assert_kind(result, RemoteStepAudit.KIND_REVERT)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(_AT)
	_assert_walk(_audit.judge(_ID, _AT + _STEP, _ctx()), 1)


func test_the_rebase_hook_opens_a_window_a_frozen_body_never_reads() -> void:
	var placed := _AT + Vector2(500.0, 0.0)
	_audit.judge(_ID, _AT, _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true}))
	_assert_held(_audit.judge(_ID, _AT + _STEP, _in_fight({RemoteStepAudit.CTX_MAY_DECIDE: true})))

	_audit.rebase(_ID, placed, true)
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(placed)
	assert_bool(_audit.is_held(_ID)).is_false()
	_assert_kind(_audit.judge(_ID, placed + _STEP, _in_fight()), RemoteStepAudit.KIND_NONE)
	for _tick: int in RemoteStepAudit.WITNESS_WINDOW_TICKS:
		_audit.tick()
	_assert_kind(_audit.judge(_ID, placed + _STEP * 2.0, _in_fight()), RemoteStepAudit.KIND_REVERT)

	var frozen := _in_fight({RemoteStepAudit.CTX_FROZEN: true})
	_audit.rebase(_OTHER_ID, placed, true)
	var stale := _audit.judge(_OTHER_ID, _AT, frozen)
	_assert_kind(stale, RemoteStepAudit.KIND_REVERT)
	assert_vector(stale[RemoteStepAudit.KEY_TO]).is_equal(placed)
	assert_bool(_audit.is_held(_OTHER_ID)).is_false()
	_assert_kind(_audit.judge(_OTHER_ID, placed, frozen), RemoteStepAudit.KIND_NONE)


func _assert_free_rebase_then_window() -> void:
	_audit.judge(_ID, _AT, _in_fight())
	_audit.settle_decision(_ID, _AT, true)
	var far := _AT + Vector2(300.0, 0.0)

	var result := _audit.judge(_ID, far, _ctx({RemoteStepAudit.CTX_FREE_REBASE: true}))

	_assert_kind(result, RemoteStepAudit.KIND_NONE)
	assert_vector(result[RemoteStepAudit.KEY_TO]).is_equal(far)
	assert_bool(_audit.is_held(_ID)).is_false()
	assert_bool(_audit._credit_ticks.has(_ID)).is_false()
	# The first audit after it opens the window: a big in-fight jump is rebased.
	var jumped := far + Vector2(300.0, 0.0)
	_assert_kind(_audit.judge(_ID, jumped, _in_fight()), RemoteStepAudit.KIND_NONE)
	assert_vector(_audit.anchor_of(_ID, Vector2.ZERO)).is_equal(jumped)
	for _tick: int in RemoteStepAudit.WITNESS_WINDOW_TICKS:
		_audit.tick()
	_assert_kind(
		_audit.judge(_ID, jumped + Vector2(40.0, 0.0), _in_fight()), RemoteStepAudit.KIND_REVERT
	)


func _ctx(overrides: Dictionary = {}) -> Dictionary:
	var ctx := {
		RemoteStepAudit.CTX_FREE_REBASE: false,
		RemoteStepAudit.CTX_FROZEN: false,
		RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR: false,
		RemoteStepAudit.CTX_ENDS_IN_COMBAT: false,
		RemoteStepAudit.CTX_MAY_DECIDE: false,
		RemoteStepAudit.CTX_MAY_JOIN: false,
	}
	ctx.merge(overrides, true)
	return ctx


## A fight at the anchor and at the new position, off turn unless overridden.
func _in_fight(overrides: Dictionary = {}) -> Dictionary:
	var ctx := _ctx(
		{RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR: true, RemoteStepAudit.CTX_ENDS_IN_COMBAT: true}
	)
	ctx.merge(overrides, true)
	return ctx


## No fight at the anchor, one at the new position, illegal unless overridden.
func _into_reach(overrides: Dictionary = {}) -> Dictionary:
	var ctx := _ctx({RemoteStepAudit.CTX_ENDS_IN_COMBAT: true})
	ctx.merge(overrides, true)
	return ctx


func _assert_kind(result: Dictionary, kind: String) -> void:
	assert_str(str(result[RemoteStepAudit.KEY_KIND])).is_equal(kind)


func _assert_walk(result: Dictionary, steps: int) -> void:
	_assert_kind(result, RemoteStepAudit.KIND_WALK)
	assert_int(int(result[RemoteStepAudit.KEY_STEPS])).is_equal(steps)


func _assert_held(result: Dictionary) -> void:
	_assert_kind(result, RemoteStepAudit.KIND_NONE)
	assert_bool(_audit.is_held(_ID)).is_true()
