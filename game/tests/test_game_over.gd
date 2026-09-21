extends GdUnitTestSuite

## A live death that owes more proficiency than the actor can sacrifice ends the
## run. The empty-skills decay fixture remains a valid contract document and is
## still covered by `test_death_and_decay.gd`; this suite covers the arena's
## gameplay decision and its terminal presentation.

var _arena: Arena
var _player: PlayerActor


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:game-over"))
	_arena.actors.add_child(_player, true)
	_arena.run_state.start_run(20260911)


func test_a_positive_debt_with_no_skills_ends_the_run() -> void:
	_arena._floor_loaded = true
	(
		_arena
		. _on_debt_received(
			{
				"actor": _player.actor_id,
				"floor": 0,
				"pending_decay": 10.0,
				"skills": [],
			}
		)
	)

	assert_bool(_player.is_game_over).is_true()
	assert_str(_player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_NO_SACRIFICE)
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	assert_bool(_player.is_targetable()).is_false()
	_player.local_surfaces._attach_game_over_screen()
	_player._watch_game_over()
	assert_bool(_player.screens.is_game_over_screen_open()).is_true()


func test_a_debt_with_a_skill_keeps_the_decay_decision_alive() -> void:
	(
		_arena
		. _on_debt_received(
			{
				"actor": _player.actor_id,
				"floor": 1,
				"pending_decay": 15.0,
				"skills": [{"skill_id": "skill:test", "name": "Test Skill", "proficiency": 25.0}],
			}
		)
	)

	assert_bool(_player.is_game_over).is_false()
	assert_float(_player.decay_pending).is_equal_approx(15.0, 0.001)
	assert_int(_player.decay_seq).is_equal(1)
	assert_array(_player.decay_skills).has_size(1)


func test_game_over_screen_is_terminal_and_offers_a_new_run() -> void:
	var layer := CanvasLayer.new()
	add_child(auto_free(layer))
	var screen := GameOverScreen.new()
	layer.add_child(auto_free(screen))
	screen.open(null, GameOverFlow.GAME_OVER_NO_SACRIFICE, 3)

	assert_bool(screen.is_open()).is_true()
	var panel := screen.get_node_or_null("Panel") as ColorRect
	assert_bool(panel != null).is_true()
	if panel == null:
		return
	var restart := panel.get_node_or_null("RestartButton") as Button
	assert_bool(restart != null).is_true()
	if restart == null:
		return
	assert_str(restart.text).is_equal("Start a new run")
	screen.close()
	assert_bool(screen.is_open()).is_false()
