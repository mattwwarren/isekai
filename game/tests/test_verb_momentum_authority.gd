extends GdUnitTestSuite

# Acceptance 3 of RFC 0015 B4 (proposal D-MOMENTUM): the streak is authority-side
# state (D-AUTH), a pure function of the decision sequence (D-WALL). It replays
# identically, a client-supplied streak is ignored, and nothing replicates it by
# synchronizer or RPC from this node (its owner's panel reads it from `StatusFeed`,
# RFC 0018 H2, #1085).

const STREAK := ContractConditionChecks.EVENT_CTX_STREAK_FIELD
const COMPONENT_PATH := "res://actors/verb_momentum_component.gd"
const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const SEED := 4242

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_stand_up()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _stand_up() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	_arena.run_state.run_seed = SEED
	MomentumSupport.toughen(_enemy)


func _script(order: Array) -> Array:
	var steps: Array = []
	for step: String in order:
		match step:
			"strike":
				steps.append({"verb": VerbParams.STRIKE, "aim": {"target": _enemy}})
			"dodge":
				steps.append({"verb": VerbParams.DODGE, "aim": {}})
			"miss":
				steps.append({"verb": VerbParams.STRIKE, "aim": {"target": null}})
			"hit":
				steps.append({"hit": 5.0})
	return steps


func _fresh_run(order: Array) -> Array:
	EventSink.clear()
	_stand_up()
	return MomentumSupport.run_script(_player, _script(order))


func test_the_same_decisions_replay_to_the_same_streaks_and_costs() -> void:
	var order := [
		"strike", "strike", "strike", "dodge", "strike", "miss", "hit", "strike", "strike"
	]
	var first := _fresh_run(order)
	var second := _fresh_run(order)
	assert_int(first.size()).is_equal(8)
	assert_array(second).is_equal(first)
	var streaks: Array = first.map(func(row: Dictionary) -> int: return int(row["streak"]))
	assert_array(streaks).is_equal([0, 1, 2, 0, 0, 1, 0, 1])


func test_a_different_order_gives_a_different_record() -> void:
	var first := _fresh_run(["strike", "strike", "strike", "dodge"])
	var second := _fresh_run(["dodge", "strike", "strike", "strike"])
	assert_array(second).is_not_equal(first)


func test_the_component_source_reads_no_clock_and_no_rng() -> void:
	var text := FileAccess.get_file_as_string(COMPONENT_PATH)
	assert_str(text).is_not_empty()
	for banned: String in ["Time.", "randf", "randi", "RandomNumberGenerator", "OS."]:
		assert_bool(text.contains(banned)).override_failure_message(banned).is_false()


func test_the_component_declares_no_rpc() -> void:
	var text := FileAccess.get_file_as_string(COMPONENT_PATH)
	assert_str(text).is_not_empty()
	assert_bool(text.contains("@rpc")).is_false()


func test_a_client_supplied_streak_in_the_aim_is_ignored() -> void:
	var pressed := MomentumSupport.press(_player, VerbParams.STRIKE, {"target": _enemy, STREAK: 9})
	assert_int(int(pressed["event"]["ctx"][STREAK])).is_equal(0)
	assert_float(pressed["body_delta"]).is_equal_approx(15.0, 0.001)


func test_no_synchronizer_replicates_any_momentum_state() -> void:
	var banned := ["VerbMomentumComponent"]
	MomentumSupport.assert_not_replicated(
		self, _player, "ServerStateSynchronizer", PLAYER_SCENE, banned
	)
	MomentumSupport.assert_not_replicated(
		self, _player, "PredictedStateSynchronizer", PLAYER_SCENE, banned
	)
	MomentumSupport.assert_not_replicated(
		self, _enemy, "MultiplayerSynchronizer", ENEMY_SCENE, banned
	)


func test_damage_on_a_non_authority_peer_does_not_move_the_run() -> void:
	_player.verb_controller.resolve(VerbParams.STRIKE, {"target": _enemy})
	var momentum := _player.verb_momentum_component
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(1)
	_arena.set_multiplayer_authority(2)
	momentum.note_damage(5.0)
	_arena.set_multiplayer_authority(1)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(1)
	momentum.note_damage(5.0)
	assert_int(momentum.streak_for(VerbParams.STRIKE)).is_equal(0)


func test_the_run_accessors_read_the_verb_and_the_raw_length() -> void:
	var momentum := _player.verb_momentum_component
	assert_str(momentum.run_verb()).is_empty()
	assert_int(momentum.run_length()).is_equal(0)
	for _press: int in 6:
		momentum.discount(_player.verb_controller.modified_spec(VerbParams.STRIKE), "strike")
		momentum.settle(VerbParams.STRIKE, {"ctx": {}, "outcome": "success"})
	assert_str(momentum.run_verb()).is_equal(VerbParams.STRIKE)
	assert_int(momentum.run_length()).is_equal(6)
	momentum.reset()
	assert_str(momentum.run_verb()).is_empty()
	assert_int(momentum.run_length()).is_equal(0)
