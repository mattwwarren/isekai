extends GdUnitTestSuite

# D-BODYFILL (#1258): in a fight every body's pool refills slowly for the fight
# time each consumed decision covers. The hostile stands in reach but out of
# strike range, and decisions are `pass_player_turn`, which costs no body and
# moves nobody, so the refill is the only thing that moves a pool.

const _GAP_PX := 90.0
const _FAR := Vector2(4000.0, 4000.0)
const _FULL_TURN := 4.2  # 6 per second over one 700-tick interval
const _HALF_TURN := 2.1

var _arena: Arena
var _turns: TurnBasedCombat
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_turns = _arena.turn_controller
	_turns.enabled = true
	_player = _add_player("player:1", Vector2.ZERO)
	_enemy = _add_enemy("enemy:near", _GAP_PX)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_first_ever_decision_refills_nothing_and_each_later_one_an_interval() -> void:
	_player.body_component.current = 0.0
	_decide(_player)
	_assert_body(_player, 0.0)
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_decide(_player)
	_assert_body(_player, 2.0 * _FULL_TURN)


func test_a_body_that_walked_before_the_fight_refills_on_its_opening_decision() -> void:
	_player.global_position = _FAR
	_turns.advance_out_of_fight(_player)
	assert_int(_player.turns_taken).is_equal(1)
	_player.global_position = Vector2.ZERO
	_player.body_component.current = 0.0
	_decide(_player)
	_assert_body(_player, _FULL_TURN)


func test_a_hostile_in_the_fight_refills_as_the_player_does() -> void:
	_warm_up()
	_enemy.body_component.current = 0.0
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(_enemy, _FULL_TURN)


func test_mana_does_not_refill_in_a_fight() -> void:
	_warm_up()
	TestSupport.set_pools(_player, 0.0, 30.0)
	TestSupport.set_pools(_enemy, 0.0, 30.0)
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	assert_float(_player.mana_component.current).is_equal_approx(30.0, 0.001)
	assert_float(_enemy.mana_component.current).is_equal_approx(30.0, 0.001)


func test_a_body_in_the_red_climbs_through_zero() -> void:
	_warm_up()
	_player.body_component.current = -6.0
	_decide(_player)
	_assert_body(_player, -6.0 + _FULL_TURN)
	_decide(_player)
	_assert_body(_player, -6.0 + 2.0 * _FULL_TURN)


func test_a_full_body_stays_at_its_maximum() -> void:
	_warm_up()
	_player.body_component.reset()
	_decide(_player)
	_assert_body(_player, _player.body_component.body_params.max_body)


func test_a_hostile_beyond_reach_of_every_player_gains_nothing() -> void:
	var distant := _add_enemy("enemy:distant", 2000.0)
	_warm_up()
	distant.body_component.current = 0.0
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(distant, 0.0)


func test_a_yielded_or_soothed_hostile_gains_nothing() -> void:
	var yielded := _add_enemy("enemy:yielded", _GAP_PX)
	yielded.disposition = 0.0
	var soothed := _add_enemy("enemy:soothed", _GAP_PX)
	soothed.disposition = 1.0
	_warm_up()
	yielded.body_component.current = 0.0
	soothed.body_component.current = 0.0
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(yielded, 0.0)
	_assert_body(soothed, 0.0)


func test_the_killing_beat_refills_nothing() -> void:
	_warm_up()
	_enemy.hp = 0.0
	_decide(_player)
	_assert_body(_player, 0.0)


func test_two_players_share_one_interval_per_rotation() -> void:
	var other := _join_second_player()
	_decide(_player)
	_assert_body(_player, _HALF_TURN)
	_assert_body(other, _HALF_TURN)
	_decide(other)
	_assert_body(_player, _FULL_TURN)
	_assert_body(other, _FULL_TURN)
	_assert_body(_enemy, _FULL_TURN)


func test_the_slowest_queued_player_sets_the_rotation() -> void:
	var other := _join_second_player()
	other.speed = 2.0
	_decide(_player)
	_decide(other)
	_assert_body(_player, _FULL_TURN)
	_assert_body(other, _FULL_TURN)


func test_a_player_walking_outside_neither_stalls_nor_inflates_the_refill() -> void:
	var walker := _add_player("player:2", _FAR)
	_warm_up()
	_enemy.body_component.current = 0.0
	for decision: int in range(1, 4):
		for _step: int in 3:
			_turns.advance_out_of_fight(walker)
		assert_int(_turns.current_tick).is_greater(_player.next_at)
		_assert_body(_player, (decision - 1) * _FULL_TURN)
		_assert_body(_enemy, (decision - 1) * _FULL_TURN)
		_decide(_player)
		_assert_body(_player, decision * _FULL_TURN)
		_assert_body(_enemy, decision * _FULL_TURN)


func test_a_player_in_reach_but_not_in_the_queue_gains_nothing() -> void:
	var bystander := _add_player("player:2", Vector2(0.0, 40.0))
	_warm_up()
	bystander.body_component.current = 0.0
	assert_bool(_turns.is_combat_for(bystander)).is_true()
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(bystander, 0.0)


func test_a_downed_player_gains_only_from_decisions_after_it_rejoins() -> void:
	var other := _join_second_player()
	other.is_downed = true
	_turns._remove_from_queue(other)
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(other, 0.0)
	other.is_downed = false
	_turns._begin_or_join_battle(other)
	_assert_body(other, 0.0)
	_decide(_player)
	_assert_body(other, _HALF_TURN)


func test_an_idle_protected_player_gains_only_from_decisions_after_it_rejoins() -> void:
	var other := _join_second_player()
	assert_bool(_turns._idle_bound.protect(other)).is_true()
	_turns._remove_from_queue(other)
	_decide(_player)
	_assert_body(_player, _FULL_TURN)
	_assert_body(other, 0.0)
	_turns._release_and_join(other, TurnIdleBound.REASON_DECISION)
	_assert_body(other, 0.0)
	_decide(_player)
	_assert_body(other, _HALF_TURN)


## A peer's disconnect can free a queued body before the per-frame sweep drops it.
func test_a_freed_queue_entry_does_not_cost_the_deciding_player_its_refill() -> void:
	var other := _join_second_player()
	other.free()
	_decide(_player)
	_assert_body(_player, _HALF_TURN)


func test_a_faster_player_refills_for_its_own_shorter_interval() -> void:
	_player.speed = 2.0
	_warm_up()
	_decide(_player)
	_assert_body(_player, 6.0 * 350.0 / 1000.0)


func _add_player(actor_id: String, at: Vector2) -> PlayerActor:
	var player: PlayerActor = TestSupport.make_player(actor_id)
	_arena.actors.add_child(player, true)
	player.global_position = at
	return player


func _add_enemy(actor_id: String, gap_px: float) -> EnemySquare:
	var enemy := TestSupport.add_enemy_to_arena(_arena, actor_id, Vector2.ZERO)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	TestSupport.place_at_edge_gap(enemy, _player, gap_px)
	return enemy


## One turn-consuming decision by `player`, asserted to have been consumed.
func _decide(player: PlayerActor) -> void:
	_turns._begin_or_join_battle(player)
	var taken := player.turns_taken
	_turns.pass_player_turn(player)
	assert_int(player.turns_taken).is_equal(taken + 1)


## The player's first decision, which has no interval behind it, then empties it.
func _warm_up() -> void:
	_decide(_player)
	_player.body_component.current = 0.0


## A second player beside the first, each having taken one turn, everyone empty.
func _join_second_player() -> PlayerActor:
	var other := _add_player("player:2", Vector2(0.0, 40.0))
	_turns._begin_or_join_battle(_player)
	_turns._begin_or_join_battle(other)
	_decide(_player)
	_decide(other)
	for body: Actor in [_player, other, _enemy]:
		body.body_component.current = 0.0
	return other


func _assert_body(actor: Actor, expected: float) -> void:
	assert_float(actor.body_component.current).is_equal_approx(expected, 0.001)
