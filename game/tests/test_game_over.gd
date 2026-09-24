extends GdUnitTestSuite

## The last living body dying with nothing left to sacrifice ends the run (D-DEATH,
## RFC 0007 B3). This suite covers that terminal decision and its presentation;
## `test_let_go_and_rebirth.gd` covers the co-op and let-go branches.

var _arena: Arena
var _player: PlayerActor


func after_test() -> void:
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func before_test() -> void:
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:game-over"))
	_arena.actors.add_child(_player, true)
	_arena.run_state.start_run(20260911)


func test_the_last_body_dying_with_nothing_left_ends_the_run() -> void:
	_arena._floor_loaded = true
	_player.hp_max = 1.0
	_player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, _arena)

	assert_bool(_player.is_game_over).is_true()
	assert_str(_player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_NO_SACRIFICE)
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	assert_bool(_player.is_targetable()).is_false()
	_player.local_surfaces._attach_game_over_screen()
	_player._watch_game_over()
	assert_bool(_player.screens.is_game_over_screen_open()).is_true()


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
