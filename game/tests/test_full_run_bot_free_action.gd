extends GdUnitTestSuite

## #1318: a backlash can turn a turn button into a free verb (D-BACKLASH). A free
## verb spends no turn, so the backlash never runs out, and a full-run bot that
## presses the same button every tick repeats it until the frame limit. Every
## case pins the state in a bare arena: no floor is generated and no frame is
## awaited, so generation drift cannot reach it.

const STUCK_REASON := "stuck-free-action:strike"
## The panel shuffle the bot held in the run that timed out.
const RECORDED_MAPPING := {
	"dodge": "block",
	"strike": "sneak",
	"block": "observe",
	"parry": "soothe",
	"sprint": "dodge",
	"jump": "persuade",
	"crouch": "intimidate",
	"sneak": "strike",
	"observe": "sprint",
	"persuade": "crouch",
	"intimidate": "deceive",
	"deceive": "parry",
	"soothe": "jump",
}

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _bot: FullRunBot


func before_test() -> void:
	_stand()


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## A fresh fight at turn 49 with the turn clock on, replacing any earlier one.
func _stand() -> void:
	if is_instance_valid(_arena):
		_bot.free()
		_arena.free()
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.turn_controller.enabled = true
	_player.collision_layer = 0
	_player.collision_mask = 0
	_player.turns_taken = 49
	_bot = auto_free(FullRunBot.new())
	_bot.quit_on_finish = false
	_bot.actor = _player
	add_child(_bot)
	_bot.set_physics_process(false)
	_bot._arena = _arena


func _rng() -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	return rng


## A panel shuffle drawn at turn 48 and read at turn 49, carrying `mapping`.
func _shuffle(mapping: Dictionary) -> void:
	var backlash := {
		"id": "backlash:panel-shuffle",
		"op": ContractBacklashChecks.OP_PANEL_SHUFFLE,
		"duration_turns": 3,
	}
	_player.turns_taken = 48
	BacklashRemap.apply(_player, backlash, _rng())
	_player.turns_taken = 49
	_player.active_backlash_data[BacklashRemap.MAPPING_KEY] = mapping.duplicate()


func _substitute(from: String, to: String, turns := 2) -> void:
	var backlash := {
		"id": "backlash:test-substitute",
		"op": ContractBacklashChecks.OP_VERB_SUBSTITUTE,
		"from": from,
		"to": to,
		"duration_turns": turns,
	}
	BacklashRemap.apply(_player, backlash, _rng())


func _player_events() -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool: return event.get("actor") == _player.actor_id
	)


func _player_verbs() -> Array:
	return _player_events().map(func(event: Dictionary) -> String: return event.get("verb"))


## The player verbs without the reaction a resolved block emits in the same beat.
func _pressed_verbs() -> Array:
	return _player_verbs().filter(func(verb: String) -> bool: return verb != "parry")


func _decide(count: int) -> void:
	for _decision in count:
		_bot._fight(_enemy)


## `_decide`, asserting after each decision that no stance was left on.
func _decide_standing(count: int) -> void:
	for decision in count:
		_bot._fight(_enemy)
		_assert_stance_neutral("decision %d" % (decision + 1))


func _assert_stance_neutral(after: String) -> void:
	(
		assert_int(_player.movement_component.mode)
		. override_failure_message("movement stance left on after %s" % after)
		. is_equal(MovementComponent.Mode.WALK)
	)
	(
		assert_int(_player.height_layer)
		. override_failure_message("height stance left on after %s" % after)
		. is_equal(HeightLayer.GROUND)
	)


func test_the_recorded_shuffle_runs_out_instead_of_repeating_sneak() -> void:
	_shuffle(RECORDED_MAPPING)

	_decide_standing(5)

	assert_array(_player_verbs()).contains_exactly(["sneak", "sneak", "strike"])
	assert_int(_player.turns_taken).is_equal(52)
	assert_str(_player.active_backlash_op).is_empty()
	assert_bool(_bot._finished).is_false()


func test_the_defence_opening_strike_does_not_repeat_a_free_press() -> void:
	_bot.defend = true
	_shuffle(RECORDED_MAPPING)
	# Recorded after the turn count is set: an opening lapses two turns from here.
	_player.opening_component.record(_enemy)

	_decide_standing(5)

	assert_array(_player_verbs()).contains_exactly(["sneak", "sneak", "dodge"])
	assert_int(_player.turns_taken).is_equal(52)


func test_a_free_dodge_falls_through_to_the_strike() -> void:
	_bot.defend = true
	_substitute("dodge", "sneak")
	_arena.turn_controller.begin_battle(_player)
	var before := _player.global_position

	_decide(1)
	_assert_stance_neutral("the free dodge")
	_decide(1)

	assert_array(_player_verbs()).contains_exactly(["sneak", "strike"])
	assert_int(_player.turns_taken).is_equal(50)
	assert_vector(_player.global_position).is_equal(before)


func test_every_defence_verb_coming_out_free_still_spends_the_turn() -> void:
	_bot.defend = true
	_shuffle({"strike": "sneak", "dodge": "crouch", "block": "parry"})
	_arena.turn_controller.begin_battle(_player)

	_decide_standing(4)

	assert_array(_player_verbs()).contains_exactly(["crouch", "sneak", "parry"])
	assert_int(_player.turns_taken).is_equal(50)


func test_a_genuine_free_action_is_emitted_once_and_fabricates_no_turn() -> void:
	_substitute("strike", "parry", 1)
	var before := _player.global_position

	_decide(1)

	assert_array(_player_verbs()).contains_exactly(["parry"])
	assert_int(_player.turns_taken).is_equal(49)
	assert_vector(_player.global_position).is_equal(before)

	_decide(2)

	assert_array(_player_verbs()).contains_exactly(["parry", "strike"])
	assert_int(_player.turns_taken).is_equal(51)


func test_presses_that_spend_a_turn_are_repeated_as_before() -> void:
	var before := _player.global_position

	_decide(3)

	assert_array(_player_verbs()).contains_exactly(["strike", "strike", "strike"])
	assert_int(_player.turns_taken).is_equal(52)
	assert_vector(_player.global_position).is_equal(before)

	_stand()
	_substitute("strike", "block")
	before = _player.global_position

	_decide(3)

	assert_array(_pressed_verbs()).contains_exactly(["block", "block", "strike"])
	assert_int(_player.turns_taken).is_equal(52)
	assert_vector(_player.global_position).is_equal(before)


func test_a_step_that_cannot_spend_the_turn_fails_the_run_after_a_bound() -> void:
	# A hostile on the body's own spot leaves no direction to step in.
	_enemy.global_position = _player.global_position
	_substitute("strike", "sneak")

	for _decision in 40:
		if _bot._finished:
			break
		_bot._fight(_enemy)

	assert_str(_bot.last_result.get("status", "")).is_equal("failed")
	assert_str(_bot.last_result.get("reason", "")).is_equal(STUCK_REASON)
	assert_int(_bot.last_result.get("floors", -1)).is_equal(0)
	assert_array(_player_verbs()).contains_exactly(["sneak"])
	assert_int(_player.turns_taken).is_equal(49)
	_assert_stance_neutral("the obstruction")


func test_a_press_refused_while_queued_is_not_counted_as_free() -> void:
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	other.global_position = Vector2(0.0, 40.0)
	_arena.turn_controller.begin_battle(other)
	_shuffle(RECORDED_MAPPING)

	_decide(30)

	assert_array(_player_verbs()).is_empty()
	assert_bool(_bot._finished).is_false()

	_arena.turn_controller.pass_player_turn(other)
	_decide(1)

	assert_array(_player_verbs()).contains_exactly(["sneak"])
	_assert_stance_neutral("the first admitted press")


func test_the_stall_bound_counts_one_turn_at_a_time() -> void:
	var on_top := _player.global_position
	_enemy.global_position = on_top
	_substitute("strike", "sneak")
	# The free press, then one step short of the bound.
	_decide(20)
	_enemy.global_position = on_top + Vector2(40.0, 0.0)

	_decide(1)

	assert_int(_player.turns_taken).is_equal(50)
	assert_bool(_bot._finished).is_false()

	_enemy.global_position = _player.global_position
	_decide(20)

	assert_bool(_bot._finished).is_false()

	_decide(1)

	assert_str(_bot.last_result.get("reason", "")).is_equal(STUCK_REASON)


func test_waiting_on_another_body_after_a_free_press_is_not_a_stall() -> void:
	_substitute("strike", "sneak")
	_decide(1)
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	other.global_position = Vector2(0.0, 40.0)
	_arena.turn_controller.begin_battle(other)

	_decide(30)

	assert_array(_player_verbs()).contains_exactly(["sneak"])
	assert_bool(_bot._finished).is_false()


func test_a_hostile_that_is_gone_leaves_no_direction_to_step() -> void:
	_substitute("strike", "sneak")
	_decide(1)
	_enemy.disposition = 1.0

	_decide(20)

	assert_str(_bot.last_result.get("reason", "")).is_equal(STUCK_REASON)


func test_a_jump_that_spent_the_turn_is_not_let_go() -> void:
	_substitute("strike", "jump")

	_decide(1)

	assert_int(_player.turns_taken).is_equal(50)
	assert_int(_player.height_layer).is_equal(HeightLayer.AIRBORNE)


func test_a_stance_held_before_a_free_press_is_kept() -> void:
	_player.movement_component.mode = MovementComponent.Mode.SPRINT
	_player.height_layer = HeightLayer.CROUCHED
	_substitute("strike", "parry")

	_decide(1)

	assert_array(_player_verbs()).contains_exactly(["parry"])
	assert_int(_player.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)
	assert_int(_player.height_layer).is_equal(HeightLayer.CROUCHED)


func test_off_the_turn_clock_a_press_is_repeated_as_before() -> void:
	_arena.turn_controller.enabled = false
	_substitute("strike", "sneak")
	var before := _player.global_position

	_decide(2)

	assert_array(_player_verbs()).contains_exactly(["sneak", "sneak"])
	assert_vector(_player.global_position).is_equal(before)


## Five decisions from the recorded state on a fresh fight: what the body did
## after each, then what it pressed.
func _replay_recorded() -> Array:
	_stand()
	_shuffle(RECORDED_MAPPING)
	var trace: Array = []
	for _decision in 5:
		_bot._fight(_enemy)
		trace.append([_player.turns_taken, _player.global_position, _player.hp])
	for event: Dictionary in _player_events():
		trace.append([event.get("verb"), event.get("outcome")])
	return trace


func test_the_recorded_state_replays_identically_and_reaches_the_strike() -> void:
	var first := _replay_recorded()
	var second := _replay_recorded()

	assert_array(second).is_equal(first)
	assert_str(first.back()[0]).is_equal("strike")


func test_a_player_can_leave_the_recorded_shuffle_by_other_presses() -> void:
	_shuffle(RECORDED_MAPPING)

	_player.request_battle_action("dodge")
	assert_int(_player.turns_taken).is_equal(50)
	_arena.turn_controller.request_player_move_step(_player, Vector2.LEFT)
	assert_int(_player.turns_taken).is_equal(51)
	_player.request_battle_action("strike", _enemy)
	assert_int(_player.turns_taken).is_equal(52)

	assert_array(_pressed_verbs()).contains_exactly(["block", "strike"])


func test_a_stance_put_on_by_a_free_press_is_let_go(
	remapped: String, _test_parameters := [["crouch"], ["sprint"], ["sneak"]]
) -> void:
	_substitute("strike", remapped)

	_decide(1)

	assert_array(_player_verbs()).contains_exactly([remapped])
	assert_int(_player.turns_taken).is_equal(49)
	_assert_stance_neutral("a strike that came out as %s" % remapped)
