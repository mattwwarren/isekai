extends GdUnitTestSuite

# #1165: which local surface draws over which. CanvasLayers sharing a `layer` draw in tree
# order, so the order `PlayerLocalSurfaces.attach_all()` attaches them in is the draw order,
# and `PlayerScreens.active_touch_surface()` mirrors it. The build screen draws over the docked
# battle bar (so its in-fight line is readable) and over the pool panel's number column.
# Setup follows test_pool_panel.gd. No test here hits a model (D-LLM).

const SEED := 20261116
const DESKTOP := StatusSupport.DESKTOP

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	_arena.run_state.start_run(SEED)
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	var build := _player.screens.build_screen()
	if build != null:
		build.visible = false
	TestSupport.assert_input_flag_clear(self)


func _index(layer_name: String) -> int:
	var layer := _player.get_node_or_null(layer_name)
	assert_object(layer).override_failure_message("no %s" % layer_name).is_not_null()
	return layer.get_index()


func _pool() -> PoolPanel:
	return _player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _assert_below(lower: String, upper: String) -> void:
	(
		assert_int(_index(lower))
		. override_failure_message("%s should be attached before (drawn under) %s" % [lower, upper])
		. is_less(_index(upper))
	)


# --- Tree order ---------------------------------------------------------------


func test_the_build_screen_draws_over_the_battle_bar_and_the_pool_panel_under_both() -> void:
	_assert_below(PlayerLocalSurfaces.BATTLE_ACTION_LAYER, PlayerLocalSurfaces.BUILD_LAYER)
	_assert_below(PlayerLocalSurfaces.POOL_PANEL_LAYER, PlayerLocalSurfaces.BATTLE_ACTION_LAYER)
	_assert_below(PlayerLocalSurfaces.POOL_PANEL_LAYER, PlayerLocalSurfaces.BUILD_LAYER)


func test_the_pairs_the_reorder_leaves_alone_keep_their_order() -> void:
	_assert_below(PlayerLocalSurfaces.DEATH_LAYER, PlayerLocalSurfaces.RUN_EVENT_LAYER)
	_assert_below(PlayerLocalSurfaces.RUN_EVENT_LAYER, PlayerLocalSurfaces.BUILD_LAYER)
	_assert_below(PlayerLocalSurfaces.BUILD_LAYER, PlayerLocalSurfaces.LEVEL_UP_LAYER)
	_assert_below(PlayerLocalSurfaces.DEATH_LAYER, PlayerLocalSurfaces.BATTLE_ACTION_LAYER)
	_assert_below(PlayerLocalSurfaces.RUN_EVENT_LAYER, PlayerLocalSurfaces.BATTLE_ACTION_LAYER)
	_assert_below(PlayerLocalSurfaces.BATTLE_ACTION_LAYER, PlayerLocalSurfaces.TURN_STRIP_LAYER)
	_assert_below(PlayerLocalSurfaces.POOL_PANEL_LAYER, PlayerLocalSurfaces.DEATH_LAYER)
	_assert_below(PlayerLocalSurfaces.POOL_PANEL_LAYER, PlayerLocalSurfaces.RUN_EVENT_LAYER)


## The bar goes under the level-up screen because the build screen is over the bar and under
## the level-up screen, and draw order is a total order. The two are never visible together.
func test_the_bar_is_under_the_level_up_screen_and_hides_while_one_is_pending() -> void:
	_assert_below(PlayerLocalSurfaces.BATTLE_ACTION_LAYER, PlayerLocalSurfaces.LEVEL_UP_LAYER)
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	assert_bool(menu.visible).is_true()

	_arena.run_state.level_ups_pending[_player.actor_id] = 1
	menu._process(0.0)

	assert_bool(menu.visible).is_false()


# --- The touch registry mirrors the tree order --------------------------------


func test_the_touch_registry_returns_the_later_attached_of_any_two_visible_modals() -> void:
	var paths := [
		PlayerLocalSurfaces.LEVEL_UP_SCREEN_PATH,
		PlayerLocalSurfaces.BUILD_SCREEN_PATH,
		PlayerLocalSurfaces.RUN_EVENT_SCREEN_PATH,
		PlayerLocalSurfaces.DEATH_OVERLAY_PATH,
	]
	for first: String in paths:
		for second: String in paths:
			if first == second:
				continue
			var a := _player.get_node(first) as Control
			var b := _player.get_node(second) as Control
			a.visible = true
			b.visible = true
			var expected := a if a.get_parent().get_index() > b.get_parent().get_index() else b
			(
				assert_object(_player.screens.active_touch_surface())
				. override_failure_message("%s over %s" % [first, second])
				. is_same(expected)
			)
			a.visible = false
			b.visible = false


# --- The in-fight line and the pool numbers ------------------------------------


## The build screen's status line sits inside the docked bar's panel by design (the bar is
## 1080 wide at the bottom of a 1152x648 viewport), so only draw order keeps it readable.
func test_the_in_fight_status_line_is_inside_the_bar_and_the_build_screen_is_over_it() -> void:
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(DESKTOP)
	var screen := _player.screens.build_screen()
	screen._fit_to(DESKTOP)
	screen.open()
	await StatusSupport.settle(self)
	menu._process(0.0)
	assert_bool(menu.visible).is_true()

	var status := screen.get_node("Panel/Status") as Control
	var bar := menu.get_node("Panel") as Control
	(
		assert_bool(StatusSupport.scaled_rect(status).intersects(StatusSupport.scaled_rect(bar)))
		. override_failure_message(
			"the line no longer sits over the bar; the order assertion below is moot"
		)
		. is_true()
	)
	assert_int(screen.get_parent().get_index()).is_greater(menu.get_parent().get_index())


func test_in_a_fight_no_pool_number_is_under_the_build_panel() -> void:
	var menu := StatusSupport.enter_fight(self, _arena, _player)
	menu._fit_to(DESKTOP)
	_pool()._fit_to(DESKTOP)
	var screen := _player.screens.build_screen()
	screen._fit_to(DESKTOP)
	screen.open()
	await StatusSupport.settle(self)
	menu._process(0.0)

	var panel := screen.get_node("Panel") as Control
	assert_float(_pool().scale.x).is_equal_approx(1.0, 0.001)
	assert_float(panel.position.x).is_equal_approx(256.0, 0.5)
	var numbers := StatusSupport.number_label_rects(_pool())
	assert_int(numbers.size()).is_equal(PoolReadout.POOLS.size())
	for rect: Rect2 in numbers:
		assert_float(rect.size.x).is_greater(0.0)
		(
			assert_bool(rect.intersects(panel.get_global_rect()))
			. override_failure_message("a pool number %s is under the build panel" % rect)
			. is_false()
		)
