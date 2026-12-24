extends GdUnitTestSuite

## Where the words over a ranked body stand once the screen's own panels and a whole
## encounter are in the way (RFC 0021 B4, #1290): observe's stack can always be read by the
## player who observed, and a rank word never seems to name the body beside its own. The
## real arena, camera and local surfaces, in a viewport of each size the game is captured at,
## with the panels' rects read off their own nodes. `test_rank_look.gd` and
## `test_observe_weakness.gd` cover the words themselves and where they stand in the open.

const RankLook := preload("res://ui/rank_look.gd")
const HudCover := preload("res://ui/hud_cover.gd")
const WordRoom := preload("res://ui/word_room.gd")
const DESKTOP := Vector2(1152.0, 648.0)
const PHONE := Vector2(844.0, 390.0)
const PACK: Array[String] = ["unique", "grunt", "grunt", "grunt", "grunt"]
const HEAVIES: Array[String] = ["heavy", "heavy", "grunt", "grunt"]
const SPENDS: Array[String] = ["big_blow", "might", "speed"]
const SCALES := {"heavy": 1.25, "rare": 1.5, "unique": 1.5}
## A room the camera frames at the zoom the captured rooms have.
const ROOM := Rect2(-160.0, -160.0, 320.0, 320.0)
const ZOOM := 2.0
const BARS := ["BodyBar", "HpBar", "WillBar", "ManaBar", "TelegraphBar"]
## A word this near another body reads as that body's.
const READS_AS_ITS_OWN_PX := 6.0
## And so does one straight under it with less than about a word's height between.
const READS_AS_NAMED_UNDER_PX := 14.0

var _arena: Arena
var _player: PlayerActor
var _viewport: SubViewport


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()


func after_test() -> void:
	DamageNumbers.clear()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Observe's stack ------------------------------------------------------------


## Level with the player on either side, above, and above to the side: everywhere the top
## panels hide what stands over the body's bars.
func test_on_a_phone_the_whole_stack_is_read_beside_and_below_the_player() -> void:
	for at: Vector2 in [
		Vector2(-90.0, 0.0),
		Vector2(90.0, 0.0),
		Vector2(50.0, 0.0),
		Vector2(40.0, 0.0),
		Vector2(0.0, -64.0),
		Vector2(60.0, -64.0),
		Vector2(0.0, -90.0),
		Vector2(0.0, 70.0),
	]:
		for ranks: Array[String] in [["unique"] as Array[String], PACK, HEAVIES]:
			await _build(PHONE, ranks, at)
			_assert_stack_is_read("%s at %s" % [ranks, at])
			_arena.free()


## The same bodies on a desktop screen: under the turn list, and low enough for the battle
## bar.
func test_on_a_desktop_the_whole_stack_is_read() -> void:
	for at: Vector2 in [
		Vector2(-61.0, 79.0),
		Vector2(-40.0, 70.0),
		Vector2(90.0, 0.0),
		Vector2(0.0, -120.0),
		Vector2(0.0, -75.0)
	]:
		for ranks: Array[String] in [["unique"] as Array[String], PACK]:
			await _build(DESKTOP, ranks, at)
			_assert_stack_is_read("%s at %s" % [ranks, at])
			_arena.free()


## Weakness, lean and spends together, the tallest stack there is, for a heavy level with the
## player and above on a phone.
func test_a_heavys_three_lines_are_read_level_and_above_on_a_phone() -> void:
	for at: Vector2 in [
		Vector2(-90.0, 0.0), Vector2(90.0, 0.0), Vector2(0.0, -84.0), Vector2(60.0, -60.0)
	]:
		var bodies := await _build(PHONE, HEAVIES, at, -1)
		assert_str(Clash.lean_of(bodies[0].archetype)).is_not_empty()
		bodies[0].resist = {"chill": -0.25}
		_observe(bodies[0])
		await _settle()
		assert_array(_readout().placed_stacks()[0]["lines"]).has_size(3)
		_assert_stack_is_read("three lines at %s" % at)
		_arena.free()


## The two heavies and two grunts low enough on a desktop for the battle bar.
func test_a_desktop_observed_heavy_low_by_the_bar_is_read() -> void:
	var bodies := await _build(DESKTOP, HEAVIES, Vector2(-40.0, 80.0))
	_assert_stack_is_read("a heavy by the bar")
	_assert_words_name_their_own("a heavy by the bar", bodies)


## What another player observed is theirs to read, on this screen as before.
func test_another_players_observe_places_no_stack() -> void:
	var bodies := await _build(PHONE, PACK, Vector2(0.0, -64.0), -1)
	var ttl := _player.verb_controller.social_params.observed_by_ttl_ms
	bodies[0].mark_observed_by("player:other", ttl)
	assert_bool(bodies[0].is_observed_by("player:other")).is_true()
	assert_array(_readout().placed_stacks()).is_empty()


## Observe outlasts the body leaving the screen. Its stack stays with it: at the edge it would
## seem to be about something there.
func test_an_observed_body_off_the_screen_keeps_its_stack_with_it() -> void:
	var bodies := await _build(PHONE, ["unique"], Vector2(600.0, 0.0))
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_array(stack["lines"]).is_equal(WeaknessReadout.placed_lines_over(bodies[0]))
	assert_array(Array(stack["link"])).is_empty()


## The search for a place is the dear part, and the readout draws every frame.
func test_an_unchanged_frame_is_not_searched_again() -> void:
	var bodies := await _build(PHONE, PACK, Vector2(-90.0, 0.0), -1)
	_observe(bodies[0])
	var first := _readout().placed_stacks()
	assert_array(Array(first[0]["link"])).is_not_empty()
	assert_array(_readout().placed_stacks()).is_equal(first)
	assert_int(_readout()._searches).is_equal(1)
	bodies[0].global_position += Vector2(4.0, 0.0)
	assert_array(_readout().placed_stacks()).is_not_equal(first)
	assert_int(_readout()._searches).is_equal(2)


## A grunt in the row under the heavies has its own stack where they stand.
func test_a_body_under_another_has_its_stack_clear_of_it() -> void:
	for size: Vector2 in [DESKTOP, PHONE]:
		var bodies := await _build(size, HEAVIES, Vector2(-80.0, 0.0), 3)
		assert_float(bodies[3].global_position.y).is_greater(bodies[0].global_position.y)
		_assert_stack_is_read("the lower grunt at %s" % size)
		_arena.free()


func test_two_observed_bodies_do_not_share_a_place() -> void:
	for size: Vector2 in [DESKTOP, PHONE]:
		var bodies := await _build(size, HEAVIES, Vector2(-90.0, 0.0))
		_observe(bodies[1])
		var stacks := _readout().placed_stacks()
		assert_array(stacks).has_size(2)
		assert_bool(_stack_rect(stacks[0]).intersects(_stack_rect(stacks[1]))).is_false()
		_arena.free()


## In the open the stack stands where it always has, over the bars, with nothing drawn to
## tie it to its body.
func test_a_stack_nothing_covers_stays_over_its_body() -> void:
	var bodies := await _build(DESKTOP, ["unique"], Vector2(90.0, 0.0))
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_array(stack["lines"]).is_equal(WeaknessReadout.placed_lines_over(bodies[0]))
	assert_array(Array(stack["link"])).is_empty()


## Moved off its place, a line runs from the stack to the body it is about, and no other.
func test_a_moved_stack_is_tied_to_its_own_body() -> void:
	var bodies := await _build(PHONE, PACK, Vector2(-90.0, 0.0))
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_array(stack["lines"]).is_not_equal(WeaknessReadout.placed_lines_over(bodies[0]))
	var link: PackedVector2Array = stack["link"]
	assert_int(link.size()).is_equal(2)
	assert_bool(_stack_rect(stack).grow(1.0).has_point(link[0])).is_true()
	_assert_link_is_clear("moved", stack)
	assert_int(_readout().z_index).is_greater(bodies[1].z_index)


## Moved only up over its own word, a stack still heads its body's column, and a line would
## only be drawn through that word.
func test_a_stack_raised_over_its_own_word_is_not_tied() -> void:
	var bodies := await _build(DESKTOP, PACK, Vector2(-100.0, 40.0))
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_float(_word(bodies[0]).end.y).is_less(_with_bars(bodies[0]).position.y)
	assert_float(_stack_rect(stack).end.y).is_less(_word(bodies[0]).position.y)
	assert_array(Array(stack["link"])).is_empty()


## Level with the player on a desktop, its word is all that is in the stack's place, and the
## room straight over that word is clear.
func test_a_stack_with_room_above_its_word_goes_straight_up() -> void:
	var bodies := await _build(DESKTOP, PACK, Vector2(-100.0, -2.0))
	var stack: Dictionary = _readout().placed_stacks()[0]
	var home := _stack_rect({"lines": WeaknessReadout.placed_lines_over(bodies[0])})
	var rect := _stack_rect(stack)
	assert_float(rect.position.x).is_equal_approx(home.position.x, 0.1)
	assert_float(rect.end.y).is_less(_word(bodies[0]).position.y)
	assert_array(Array(stack["link"])).is_empty()


## The rule is for a body whose points bought something. One without keeps its weakness and
## lean where they have always been, panels or not.
func test_a_body_with_no_spends_is_not_moved() -> void:
	var bodies := await _build(PHONE, ["grunt"], Vector2(0.0, -64.0), -1)
	bodies[0].spends = []
	bodies[0].resist = {"heat": -0.5}
	_observe(bodies[0])
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_array(stack["lines"]).is_equal(WeaknessReadout.placed_lines_over(bodies[0]))
	assert_array(Array(stack["link"])).is_empty()
	assert_int(_readout().z_index).is_equal(0)


## Nothing to say is no stack: a place held for it would push another body's words about.
func test_a_body_with_nothing_to_say_has_no_stack() -> void:
	var bodies := await _build(PHONE, ["grunt"], Vector2(-90.0, 0.0), -1)
	bodies[0].spends = []
	bodies[0].archetype = ""
	_observe(bodies[0])
	assert_array(WeaknessReadout.lines_over(bodies[0])).is_empty()
	assert_array(_readout().placed_stacks()).is_empty()


func test_a_moved_stack_still_closes_with_the_window() -> void:
	var bodies := await _build(PHONE, PACK, Vector2(0.0, -64.0))
	assert_array(_readout().placed_stacks()).has_size(1)
	TestSupport.set_tick(_arena, int(bodies[0].observed_by[_player.actor_id]))
	assert_array(_readout().placed_stacks()).is_empty()


## On a touch screen too large for the one-row layout the social circles open above the
## others, over the room; the stack leaves them too.
func test_the_stack_leaves_the_open_social_circles() -> void:
	var bodies := await _build(DESKTOP, ["unique"], Vector2(100.0, 0.0), -1)
	_add_touch(DESKTOP)
	await _settle()
	var circle := _controls().social_button_center("persuade")
	var home := _viewport.get_canvas_transform().affine_inverse() * circle
	bodies[0].global_position = home + Vector2(0.0, 66.0)
	_observe(bodies[0])
	assert_array(Array(_readout().placed_stacks()[0]["link"])).is_empty()
	_controls()._social_menu_open = true
	var stack := _stack_rect(_readout().placed_stacks()[0])
	var radius := TouchLayout.button_radius(_controls())
	for action: String in TouchControls.SOCIAL_ACTIONS:
		var centre := _controls().social_button_center(action)
		assert_bool(StatusSupport.circle_misses_rect(centre, radius, _on_screen(stack))).is_true()


## A phone's body-state slot is a panel of its own, left in the band under the pools.
func test_the_stack_leaves_the_body_state_slot() -> void:
	await _build(PHONE, ["unique"], Vector2(-150.0, 22.0), -1)
	var pool := _player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	StatusSupport.six_states(_player)
	StatusSupport.quiet(_player, pool)
	await _settle()
	var slot := StatusSupport.scaled_rect(pool.status_strip())
	assert_bool(slot.has_area() and pool.status_strip().is_visible_in_tree()).is_true()
	_observe(_arena.actors.get_child(-1) as EnemySquare)
	var stack := _stack_rect(_readout().placed_stacks()[0])
	assert_bool(_on_screen(stack).intersects(slot)).is_false()


## The touch status line is up only while a fight has turns, and holds its room only then.
func test_the_status_line_holds_no_place_outside_a_fight() -> void:
	await _build(PHONE, ["grunt"], Vector2(90.0, 0.0), -1)
	var on_screen := TouchLayout.status_rect(_controls(), HudCover.WIDEST_STATUS_PX)
	var line := _viewport.get_canvas_transform().affine_inverse() * on_screen
	var covers := func(rect: Rect2) -> bool: return rect.encloses(line)
	assert_bool(HudCover.world_rects(_player).any(covers)).is_true()
	_arena.turn_controller.enabled = false
	assert_bool(TurnStrip.is_active(_arena, _player)).is_false()
	assert_bool(HudCover.world_rects(_player).any(covers)).is_false()


## A small circle's cost chips hang below it, and are the button's as much as its name is.
func test_the_cost_chips_are_part_of_the_buttons() -> void:
	await _build(PHONE, ["grunt"], Vector2(90.0, 0.0), -1)
	var rects := HudCover.world_rects(_player)
	for action: String in _controls().visible_button_actions():
		var chip := _controls().button_center(action) + Vector2(0.0, TouchVerbCost.SECOND_ROW_Y_PX)
		var at := _viewport.get_canvas_transform().affine_inverse() * chip
		assert_bool(rects.any(func(rect: Rect2) -> bool: return rect.has_point(at))).is_true()


## A grunt's empty word is no word: it holds no place, at the world's origin or elsewhere.
func test_a_grunts_empty_word_holds_no_place() -> void:
	var bodies := await _build(DESKTOP, ["grunt"], Vector2(0.0, 60.0), -1)
	_player.global_position = Vector2(60.0, 60.0)
	await _settle()
	_observe(bodies[0])
	var stack: Dictionary = _readout().placed_stacks()[0]
	assert_bool(_stack_rect(stack).has_point(Vector2.ZERO)).is_true()
	assert_array(Array(stack["link"])).is_empty()


# --- The room to stand in ---------------------------------------------------------


func test_a_place_prefers_the_body_then_its_usual_place() -> void:
	var view := Rect2(0.0, 0.0, 400.0, 400.0)
	var body := Rect2(180.0, 170.0, 40.0, 40.0)
	var home := Rect2(170.0, 150.0, 60.0, 20.0)
	var none: Array[Rect2] = []
	assert_that(WordRoom.nearest(home, body, view, none, none)).is_equal(home)
	# A clear usual place is kept, though there is room nearer the body.
	var apart := Rect2(180.0, 220.0, 40.0, 40.0)
	assert_that(WordRoom.nearest(home, apart, view, none, none)).is_equal(home)
	# The right half of the usual place is taken, so it shifts left and no further.
	var right: Array[Rect2] = [Rect2(215.0, 0.0, 185.0, 178.0)]
	assert_that(WordRoom.nearest(home, body, view, right, none)).is_equal(
		Rect2(154.0, 150.0, 60.0, 20.0)
	)


func test_with_no_clear_place_it_keeps_out_of_the_panels_only() -> void:
	var view := Rect2(0.0, 0.0, 400.0, 400.0)
	var body := Rect2(180.0, 180.0, 40.0, 40.0)
	var home := Rect2(170.0, 150.0, 60.0, 20.0)
	var top: Array[Rect2] = [Rect2(0.0, 0.0, 400.0, 200.0)]
	var all: Array[Rect2] = [view]
	var place := WordRoom.nearest(home, body, view, top, all)
	assert_float(place.position.y).is_greater_equal(200.0)
	assert_that(WordRoom.nearest(home, body, view, all, all)).is_equal(home)


# --- The rank word --------------------------------------------------------------


## Two heavies and two grunts, as the spawner stands them: at the lower right corner the
## first word sat under one grunt and the second on the other.
func test_a_heavys_word_does_not_read_as_a_grunts() -> void:
	for size: Vector2 in [DESKTOP, PHONE]:
		for at: Vector2 in [Vector2(-80.0, 0.0), Vector2(30.0, 50.0), Vector2(60.0, -40.0)]:
			var bodies := await _build(size, HEAVIES, at, -1)
			_assert_words_name_their_own("%s at %s" % [size, at], bodies)
			_arena.free()


func test_a_rares_and_a_uniques_word_do_not_read_as_a_grunts() -> void:
	for size: Vector2 in [DESKTOP, PHONE]:
		for rank: String in ["rare", "unique"]:
			var bodies := await _build(
				size, [rank, "grunt", "grunt", "grunt", "grunt"], Vector2(-80.0, 0.0), -1
			)
			_assert_words_name_their_own("%s at %s" % [rank, size], bodies)
			_arena.free()


## The desktop observe frame: the unique low enough that the battle bar has its corners.
func test_a_word_the_battle_bar_would_cover_goes_over_the_bars() -> void:
	var bodies := await _build(DESKTOP, PACK, Vector2(-40.0, 80.0))
	_assert_words_name_their_own("low on a desktop", bodies)
	var word := _word(bodies[0])
	assert_float(word.end.y).is_less(_with_bars(bodies[0]).position.y)
	assert_bool(word.intersects(_stack_rect(_readout().placed_stacks()[0]))).is_false()


## Alone it is the bar and nothing else that has both corners. A phone has no such bar there.
func test_only_a_bar_that_is_up_moves_a_word() -> void:
	var low := await _build(DESKTOP, ["unique"], Vector2(-40.0, 80.0), -1)
	assert_float(_word(low[0]).end.y).is_less(_with_bars(low[0]).position.y)
	_arena.free()
	var bodies := await _build(PHONE, ["unique"], Vector2(-60.0, 40.0), -1)
	assert_float(_word(bodies[0]).position.x).is_greater(_drawn(bodies[0]).end.x)


## The next body's bars are as much in the way as the body under them.
func test_a_word_leaves_the_next_bodys_bars() -> void:
	var bodies := await _build(DESKTOP, ["heavy"], Vector2(80.0, 0.0), -1)
	var grunt := _stand("grunt", bodies[0].global_position + Vector2(30.0, 62.0), 1)
	await _settle()
	assert_bool(_word(bodies[0]).intersects(_with_bars(grunt))).is_false()


## A larger body's corner is far enough down that its word clears the grunt beside it and
## stands straight under that grunt, which is where the grunt's own name would be.
func test_a_word_is_not_left_under_the_next_body() -> void:
	for rank: String in ["heavy", "rare", "unique"]:
		var bodies := await _build(DESKTOP, [rank], Vector2(80.0, 0.0), -1)
		bodies.append(_stand("grunt", bodies[0].global_position + Vector2(Arena.TILE_PX, 0.0), 1))
		await _settle()
		_assert_words_name_their_own("%s left of a grunt" % rank, bodies)
		assert_float(_word(bodies[0]).end.x).is_less(_drawn(bodies[0]).position.x)
		_arena.free()


## Alone in the open, the word keeps its corner; a body to the lower right sends it to the
## other one.
func test_a_word_leaves_its_corner_only_for_a_reason() -> void:
	var bodies := await _build(DESKTOP, ["heavy"], Vector2(80.0, 0.0), -1)
	var body := bodies[0]
	assert_float(_word(body).position.x).is_greater(_drawn(body).end.x)
	assert_float(_word(body).position.y).is_greater(_drawn(body).end.y)

	_stand("grunt", body.global_position + Vector2(Arena.TILE_PX, Arena.TILE_PX), 1)
	await _settle()
	assert_float(_word(body).end.x).is_less(_drawn(body).position.x)
	assert_float(_word(body).position.y).is_greater(_drawn(body).end.y)


## Nothing around the body is free, so the word is written on it.
func test_a_word_with_nowhere_to_stand_is_on_its_body() -> void:
	var bodies := await _build(PHONE, PACK, Vector2(-60.0, 0.0), -1)
	assert_vector(_word(bodies[0]).get_center()).is_equal_approx(
		bodies[0].global_position, Vector2.ONE * 0.6
	)


## Two words never share a place: the lower heavy's only free spot is where the upper one's
## word already is.
func test_a_word_leaves_another_word_its_place() -> void:
	var bodies := await _build(DESKTOP, ["heavy"], Vector2(-80.0, -60.0), -1)
	var at := bodies[0].global_position + Vector2(40.0, 80.0)
	var lower := _stand("heavy", at, 1)
	for index: int in 3:
		_stand("grunt", at + FloorSpawner.ENTRY_SPAWN_OFFSETS[index], index + 2)
	await _settle()
	assert_float(_word(bodies[0]).position.x).is_greater(_drawn(bodies[0]).end.x)
	assert_bool(_word(lower).intersects(_word(bodies[0]))).is_false()


## Off the screen there is nothing to stand clear of.
func test_a_body_off_the_screen_keeps_its_words_corner() -> void:
	var bodies := await _build(PHONE, ["rare"], Vector2(600.0, 0.0), -1)
	assert_float(_word(bodies[0]).position.x).is_greater(_drawn(bodies[0]).end.x)


## With no rank in view the panels are not read at all: with one renamed away, a read would
## be an error.
func test_with_no_rank_in_view_the_screen_is_not_read() -> void:
	await _build(DESKTOP, ["grunt"], Vector2(-80.0, 0.0), -1)
	var layer := _player.get_node(PlayerLocalSurfaces.POOL_PANEL_LAYER)
	layer.name = "Elsewhere"
	_player.get_node("RankWordPlacer")._process(0.0)
	layer.name = PlayerLocalSurfaces.POOL_PANEL_LAYER
	assert_object(_player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH)).is_not_null()


## A bar that is not shown takes no room.
func test_a_hidden_bar_is_no_part_of_a_body() -> void:
	var bodies := await _build(DESKTOP, ["heavy"], Vector2(-80.0, 0.0), -1)
	var shown := RankLook.region_of(bodies[0])
	assert_that(shown).is_equal(_with_bars(bodies[0]))
	(bodies[0].get_node("BodyBar") as Control).visible = false
	assert_that(RankLook.region_of(bodies[0])).is_equal(_with_bars(bodies[0]))
	assert_float(RankLook.region_of(bodies[0]).get_area()).is_less(shown.get_area())


# --- Support --------------------------------------------------------------------


## The real arena in a viewport of `size`, the local player at its origin with the touch
## controls on a phone, and an encounter of `ranks` whose strongest stands at `at`, the rest
## where the spawner puts them. `observed` is the body observed, through the real verb.
func _build(size: Vector2, ranks: Array[String], at: Vector2, observed := 0) -> Array[EnemySquare]:
	_viewport = auto_free(SubViewport.new())
	_viewport.size = Vector2i(size)
	add_child(_viewport)
	_arena = auto_free(TestSupport.make_arena())
	_viewport.add_child(_arena)
	_arena.floor_state.room_rects["room:1"] = ROOM
	_player = TestSupport.add_player_to_arena(self, _arena, "player:reader")
	_player.global_position = Vector2.ZERO
	if size == PHONE:
		_add_touch(size)
	var bodies: Array[EnemySquare] = []
	for index: int in ranks.size():
		var offset := Vector2.ZERO
		if index > 0:
			offset = FloorSpawner.ENTRY_SPAWN_OFFSETS[index - 1]
		bodies.append(_stand(ranks[index], at + offset, index))
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	await _settle()
	assert_vector(_viewport.get_canvas_transform().get_scale()).is_equal(Vector2.ONE * ZOOM)
	if observed >= 0:
		_observe(bodies[observed])
		await _settle()
	return bodies


func _add_touch(size: Vector2) -> void:
	var panel := _player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	StatusSupport.touch_rig(_player, panel, size, true)
	_player.screens.battle_action_menu().touch_controls_active = true


func _stand(rank: String, at: Vector2, index: int) -> EnemySquare:
	var body: EnemySquare = auto_free(TestSupport.make_enemy("enemy:%d" % index))
	body.rank = rank
	body.spends = SPENDS.duplicate()
	body.archetype = "husk"
	_arena.actors.add_child(body, true)
	body.global_position = at
	body.set_physics_process(false)
	return body


func _observe(body: EnemySquare) -> void:
	body.mark_observed_by(
		_player.actor_id, _player.verb_controller.social_params.observed_by_ttl_ms
	)
	assert_bool(body.is_observed_by(_player.actor_id)).is_true()


## The camera takes a physics tick and the panels up to three frames.
func _settle() -> void:
	await get_tree().physics_frame
	await get_tree().physics_frame
	await StatusSupport.settle(self)


func _readout() -> WeaknessReadout:
	return _player.get_node(WeaknessReadout.NODE_NAME) as WeaknessReadout


func _controls() -> TouchControls:
	return _player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls


func _assert_stack_is_read(label: String) -> void:
	var stacks := _readout().placed_stacks()
	assert_array(stacks).override_failure_message(label).has_size(1)
	var texts: Array = (stacks[0]["lines"] as Array).map(
		func(line: Dictionary) -> String: return line["text"]
	)
	assert_array(texts).is_equal(WeaknessReadout.lines_over(stacks[0]["body"]))
	var rect := _stack_rect(stacks[0])
	(
		assert_array(_covering(rect))
		. override_failure_message("%s: %s" % [label, _covering(rect)])
		. is_empty()
	)
	# Tied to its body unless it still stands over it: no lower than usual, and centred on it.
	var body: EnemySquare = stacks[0]["body"]
	var home := _stack_rect({"lines": WeaknessReadout.placed_lines_over(body)})
	var over := (
		rect.position.y <= home.position.y
		and absf(rect.get_center().x - body.global_position.x) < _drawn(body).size.x * 0.5
	)
	(
		assert_bool((stacks[0]["link"] as PackedVector2Array).is_empty())
		. override_failure_message("%s: the line to its body" % label)
		. is_equal(over)
	)
	_assert_link_is_clear(label, stacks[0])
	for child: Node in _arena.actors.get_children():
		if child is Actor:
			var other := child as Actor
			(
				assert_bool(rect.intersects(_with_bars(other)))
				. override_failure_message("%s: meets %s" % [label, other.actor_id])
				. is_false()
			)
			if other == stacks[0]["body"] or other == _player:
				continue
			(
				assert_bool(rect.grow(READS_AS_ITS_OWN_PX).intersects(_drawn(other)))
				. override_failure_message("%s: reads as %s's" % [label, other.actor_id])
				. is_false()
			)


## A line ends on its own body and no other, and neither it nor its dot is on a rank word.
## Walked point by point, so it shares no geometry with the code that picks it.
func _assert_link_is_clear(label: String, stack: Dictionary) -> void:
	var link: PackedVector2Array = stack["link"]
	if link.is_empty():
		return
	var body: EnemySquare = stack["body"]
	assert_bool(_drawn(body).has_point(link[1])).override_failure_message(label).is_true()
	var steps := ceili(link[0].distance_to(link[1]) * 4.0) + 1
	for child: Node in _arena.actors.get_children():
		if child != body and child is Actor:
			var on_it := _drawn(child as Actor).has_point(link[1])
			assert_bool(on_it).override_failure_message(label).is_false()
		if not child is EnemySquare or (child.get_node("RankLabel") as Label).text.is_empty():
			continue
		var word := _word(child as EnemySquare)
		var nearest := INF
		for step: int in steps + 1:
			var point := link[0].lerp(link[1], float(step) / steps)
			nearest = minf(nearest, point.distance_to(point.clamp(word.position, word.end)))
		(
			assert_float(nearest)
			. override_failure_message("%s: the line is on %s's word" % [label, child.name])
			. is_greater_equal(
				WeaknessReadout.LINK_DOT_PX if child == body else WeaknessReadout.LINK_WIDTH_PX
			)
		)


## Each shown rank word meets no other body and stands well nearer its own, and no panel
## has it unless the panel has its body too.
func _assert_words_name_their_own(label: String, bodies: Array[EnemySquare]) -> void:
	for body: EnemySquare in bodies:
		var word := _word(body)
		if (body.get_node("RankLabel") as Label).text.is_empty():
			continue
		if _covering(_drawn(body)).is_empty():
			assert_array(_covering(word)).override_failure_message(label).is_empty()
		var on_its_body := word.get_center().distance_to(body.global_position) < 1.0
		for other: EnemySquare in bodies:
			if other == body or on_its_body:
				continue
			var where := "%s: %s's word %s by %s" % [label, body.actor_id, word, other.actor_id]
			(
				assert_bool(word.intersects(_with_bars(other)))
				. override_failure_message(where)
				. is_false()
			)
			(
				assert_bool(word.grow(READS_AS_ITS_OWN_PX).intersects(_drawn(other)))
				. override_failure_message(where)
				. is_false()
			)
			var under := _drawn(other)
			under.size.y += READS_AS_NAMED_UNDER_PX
			(
				assert_bool(word.intersects(under))
				. override_failure_message("under it: %s" % where)
				. is_false()
			)


## What on the player's screen covers the world rect `rect`, each read off its own node or
## circle.
func _covering(rect: Rect2) -> Array[String]:
	var found: Array[String] = []
	var at := _on_screen(rect)
	if not Rect2(Vector2.ZERO, Vector2(_viewport.size)).encloses(at):
		found.append("off the screen")
	var turn := _player.get_node(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip
	if turn.panel_rect().intersects(at):
		found.append("turn strip")
	var pool := _player.get_node(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	var controls := _controls()
	if controls == null:
		if StatusSupport.scaled_rect(pool.get_node("Panel") as Control).intersects(at):
			found.append("pool panel")
		var menu := _player.screens.battle_action_menu()
		assert_bool(menu.visible).is_true()
		if StatusSupport.scaled_rect(menu._panel).intersects(at):
			found.append("battle bar")
		return found
	if StatusSupport.top_row_rect(pool).intersects(at):
		found.append("pool row")
	var width := (
		ThemeDB
		. fallback_font
		. get_string_size(
			controls.turn_status_text(),
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			TouchControls.LABEL_FONT_SIZE
		)
		. x
	)
	if TouchLayout.status_rect(controls, width).intersects(at):
		found.append("status line")
	found.append_array(StatusSupport.discs_touching(controls, at))
	for action: String in controls.visible_button_actions():
		var chips := controls.button_center(action) + Vector2(-20.0, 0.0)
		var drop := TouchVerbCost.SECOND_ROW_Y_PX + VerbCostChip.CHIP_HEIGHT_PX * 0.5
		if Rect2(chips, Vector2(40.0, drop)).intersects(at):
			found.append("%s's cost" % action)
	return found


func _on_screen(rect: Rect2) -> Rect2:
	return _viewport.get_canvas_transform() * rect


func _stack_rect(stack: Dictionary) -> Rect2:
	var font := ThemeDB.fallback_font
	var rect := Rect2()
	for line: Dictionary in stack["lines"]:
		var size := font.get_string_size(
			line["text"], HORIZONTAL_ALIGNMENT_LEFT, -1.0, WeaknessReadout.FONT_SIZE
		)
		var top := Vector2(0.0, font.get_ascent(WeaknessReadout.FONT_SIZE))
		var own := Rect2(line["at"] - top, size)
		rect = own if not rect.has_area() else rect.merge(own)
	return rect


func _word(body: EnemySquare) -> Rect2:
	var label := body.get_node("RankLabel") as Label
	return Rect2(label.global_position, label.get_minimum_size())


## The body at rest, not mid-squash.
func _drawn(body: Actor) -> Rect2:
	var rank := (body as EnemySquare).rank if body is EnemySquare else ""
	var size := (
		(body.get_node("VisualOffset/Body") as ColorRect).size * float(SCALES.get(rank, 1.0))
	)
	return Rect2(body.global_position - size * 0.5, size)


func _with_bars(body: Actor) -> Rect2:
	var rect := _drawn(body)
	for bar: String in BARS:
		var control := body.get_node_or_null(bar) as Control
		if control != null and control.visible:
			rect = rect.merge(Rect2(body.global_position + control.position, control.size))
	return rect
