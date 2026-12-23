extends GdUnitTestSuite

## A stumble owed by a hostile that is talked out of its hostility before it loses
## the turn (#1274, D-LADDER). The clock stops committing it, so the lost action has
## to move to the run clock. The rung is injected inside a real clocked strike: no
## shipped beat lets a non-player counter a clocked hostile.

const ROOMY_HP := ClashSupport.ROOMY_HP
const STRIKER_SPOT := Vector2(40.0, 0.0)
## Inside every player's combat reach and outside the husk's strike reach.
const OUT_OF_STRIKE_GAP := 100.0

var _arena: Arena
var _player: PlayerActor
var _other: PlayerActor
var _striker: EnemySquare
var _npc: NPCSquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.make_player()
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_other = TestSupport.add_player_to_arena(self, _arena, "player:other")
	_other.global_position = Vector2(0.0, 40.0)
	_striker = _add_husk("enemy:0", STRIKER_SPOT)
	_npc = TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, -40.0))
	for body: Actor in [_player, _other, _striker]:
		body.hp_max = ROOMY_HP
		body.hp = ROOMY_HP


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_soothed_striker_recovers_with_the_run_clock() -> void:
	_stumble_in_a_clocked_strike(-0.4)

	_press(_other, "soothe")

	_assert_off_the_clock()
	var interval := TimelineClock.interval(_striker)
	assert_int(_striker.stagger_remaining_ms()).is_equal(interval)
	var deadline := _striker.stagger_until_tick
	TestSupport.set_tick(_arena, deadline - 1)
	assert_bool(_striker.is_staggered()).is_true()
	TestSupport.set_tick(_arena, deadline)
	assert_bool(_striker.is_staggered()).is_false()
	assert_int(_striker.turns_taken).is_equal(1)


func test_a_second_soothe_renews_nothing() -> void:
	var bystander := _add_husk("enemy:1", Vector2.ZERO)
	TestSupport.place_at_edge_gap(bystander, _player, OUT_OF_STRIKE_GAP)
	_stumble_in_a_clocked_strike(-0.4)
	_press(_other, "soothe")
	var deadline := _striker.stagger_until_tick
	assert_int(deadline).is_greater(0)
	var disposition := _striker.disposition

	_press(_player, "soothe")

	assert_float(_striker.disposition).is_greater(disposition)
	assert_int(_striker.stagger_until_tick).is_equal(deadline)
	assert_int(_striker.stumbled_until_turn).is_equal(0)


func test_a_longer_stagger_outlasts_the_converted_stumble() -> void:
	_stumble_in_a_clocked_strike(-0.4)
	_striker.stagger(3 * TimelineClock.interval(_striker))
	var deadline := _striker.stagger_until_tick

	_press(_other, "soothe")

	_assert_off_the_clock()
	assert_int(_striker.stagger_until_tick).is_equal(deadline)
	TestSupport.set_tick(_arena, deadline)
	assert_bool(_striker.is_staggered()).is_false()


## Out of strike reach, so no tell is pending and the countered strike's own turn is
## never committed: the body owes one lost action, not two turns' worth of ticks.
func test_a_striker_soothed_before_it_commits_owes_one_interval() -> void:
	TestSupport.place_at_edge_gap(_striker, _player, OUT_OF_STRIKE_GAP)
	_striker.disposition = -0.4
	_start_battle()
	Clash.land_rung(_striker, _npc, Clash.STUMBLE_PRESSURE)
	assert_int(_striker.turns_taken).is_equal(0)
	assert_int(_striker.stumbled_until_turn).is_equal(2)

	_press(_player, "soothe")

	assert_str(_striker.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)
	var interval := TimelineClock.interval(_striker)
	assert_int(_striker.stagger_remaining_ms()).is_equal(interval)
	TestSupport.set_tick(_arena, _striker.stagger_until_tick)
	assert_bool(_striker.is_staggered()).is_false()
	assert_int(_striker.turns_taken).is_equal(0)


func test_a_persuaded_striker_recovers_with_the_run_clock() -> void:
	_striker.will = 1.0
	_stumble_in_a_clocked_strike(-0.4)

	_press(_other, "persuade")

	assert_str(_striker.will_break_state).is_equal(SocialParams.YIELD_STATE)
	_assert_off_the_clock()
	assert_int(_striker.stagger_remaining_ms()).is_equal(TimelineClock.interval(_striker))
	TestSupport.set_tick(_arena, _striker.stagger_until_tick)
	assert_bool(_striker.is_staggered()).is_false()


func test_a_still_hostile_striker_keeps_its_turn_stumble() -> void:
	_stumble_in_a_clocked_strike(-1.0)

	_press(_other, "soothe")

	assert_bool(_arena.turn_controller.should_pause_enemy(_striker)).is_true()
	assert_int(_striker.stumbled_until_turn).is_equal(2)
	assert_int(_striker.stagger_until_tick).is_equal(0)
	TestSupport.set_tick(
		_arena, _arena.turn_controller.current_tick + 10 * TimelineClock.interval(_striker)
	)
	assert_bool(_striker.is_staggered()).is_true()


## The tell prepared before the soothe still lands and spends the lost turn, so there
## is nothing left to convert.
func test_a_solo_soothe_after_the_tell_is_prepared_charges_nothing_more() -> void:
	_other.free()
	_stumble_in_a_clocked_strike(-0.4)
	EventSink.clear()

	_press(_player, "soothe")

	var outcomes := TestSupport.strike_events().map(
		func(event: Dictionary) -> String: return event["outcome"]
	)
	assert_array(outcomes).is_equal(["fail"])
	assert_str(_striker.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)
	assert_int(_striker.turns_taken).is_equal(2)
	assert_int(_striker.stagger_until_tick).is_equal(0)
	assert_bool(_striker.is_staggered()).is_false()


## A player is normally neutral, and its stumble counts its own decisions.
func test_a_soothed_player_keeps_its_turn_stumble() -> void:
	_start_battle()
	_other.stumble()

	_player.verb_controller.request_verb("soothe", {"target": _other})

	assert_int(_player.turns_taken).is_equal(1)
	assert_int(_other.stumbled_until_turn).is_equal(2)
	assert_int(_other.stagger_until_tick).is_equal(0)


func _add_husk(actor_id: String, at: Vector2) -> EnemySquare:
	var husk := TestSupport.add_enemy_to_arena(_arena, actor_id, at)
	husk.set_physics_process(false)
	husk.archetype = "husk"
	return husk


func _start_battle() -> void:
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	if is_instance_valid(_other):
		_arena.turn_controller._begin_or_join_battle(_other)


## The first player observes, and the striker's answering strike stumbles it inside
## its own resolution, before its beat commits that turn.
func _stumble_in_a_clocked_strike(disposition: float) -> void:
	_striker.disposition = disposition
	var landed := [false]
	var counter := func(event: Dictionary) -> void:
		if not landed[0] and event["actor"] == _striker.actor_id:
			landed[0] = true
			Clash.land_rung(_striker, _npc, Clash.STUMBLE_PRESSURE)
	EventSink.event_submitted.connect(counter)
	_start_battle()
	_press(_player, "observe")
	EventSink.event_submitted.disconnect(counter)

	assert_bool(landed[0]).is_true()
	assert_bool(_arena.turn_controller.should_pause_enemy(_striker)).is_true()
	assert_int(_striker.turns_taken).is_equal(1)
	assert_int(_striker.stumbled_until_turn).is_equal(2)


## One social verb on the striker, through the entry point a real press takes.
func _press(player: PlayerActor, verb: String) -> void:
	assert_bool(_arena.turn_controller.can_player_act(player)).is_true()
	player.verb_controller.request_verb(verb, {"target": _striker})


func _assert_off_the_clock() -> void:
	assert_str(_striker.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)
	assert_bool(_arena.turn_controller.should_pause_enemy(_striker)).is_false()
	assert_int(_striker.turns_taken).is_equal(1)
