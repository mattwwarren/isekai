extends GdUnitTestSuite

# Descent and warp are the two ways a floor ends. Both triggers are driven
# through their public `touch()` rather than real physics frames — the same
# split `EnemySquare.tick()` and `Arena.evaluate_floor_clear()` already use, so
# a suite decides when the check runs instead of waiting one out.

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_arena.floor_loader.load_floor(0)


func after_test() -> void:
	EventSink.clear()


func test_the_first_floor_is_built_and_indexed_on_startup() -> void:
	assert_str(_arena.last_floor_error()).is_empty()
	assert_int(_arena.floor_index).is_equal(0)
	assert_bool(_stairs() != null).override_failure_message("no stairs on the floor").is_true()
	assert_bool(_checkpoint() != null).override_failure_message("no checkpoint").is_true()


## The stairs are the floor's ending, not a shortcut past it: while anything
## hostile still stands, touching them does nothing.
func test_the_stairs_are_inert_until_the_floor_is_clear() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:blocker", Vector2(200.0, 0.0)))
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	assert_bool(_stairs().touch(_player)).is_false()
	assert_int(_arena.floor_index).is_equal(0)


func test_touching_the_stairs_on_a_cleared_floor_descends_one_floor() -> void:
	_clear_the_floor()
	assert_bool(_arena.is_floor_cleared()).is_true()
	assert_bool(_stairs().touch(_player)).is_true()
	assert_int(_arena.floor_index).is_equal(1)
	assert_str(_arena.last_floor_error()).is_empty()
	# The floor left behind is retired with `queue_free`, so give the frame that
	# actually runs it — otherwise it survives this suite as an orphan.
	await get_tree().process_frame


func test_touching_a_checkpoint_records_the_room_as_visited() -> void:
	assert_dict(_arena.visited_checkpoints).is_empty()
	var checkpoint := _checkpoint()
	assert_bool(checkpoint.touch(_player)).is_true()
	assert_array(_arena.visited_checkpoints.keys()).is_equal(
		[Arena.checkpoint_key(0, checkpoint.room_id)]
	)


## Warping to somewhere you have never stood is how a checkpoint stops being a
## checkpoint, so the menu lists only what has actually been touched.
func test_the_warp_menu_lists_only_visited_checkpoints() -> void:
	var menu := _menu_for(_player)
	assert_array(menu.entries()).is_empty()

	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	menu.refresh()
	assert_array(menu.entries()).is_equal([Arena.checkpoint_key(0, checkpoint.room_id)])


func test_selecting_a_visited_checkpoint_teleports_the_player_to_it() -> void:
	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	_player.global_position = Vector2(-400.0, -200.0)

	var menu := _menu_for(_player)
	assert_bool(menu.select(Arena.checkpoint_key(0, checkpoint.room_id))).is_true()
	assert_vector(_player.global_position).is_equal_approx(checkpoint.global_position, Vector2.ONE)


## One player's warp is one player's move. The menu only ever exists on the
## local player's own client, but `warp_to` runs on the server, where every
## connected body is in reach — so the destination has to be told *whose* warp
## it is rather than sweeping `Actors` for anything player-shaped.
func test_warping_moves_only_the_player_who_chose_it() -> void:
	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	_player.global_position = Vector2(-400.0, -200.0)

	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	var stayed_put := Vector2(360.0, 180.0)
	other.global_position = stayed_put

	var menu := _menu_for(_player)
	assert_bool(menu.select(Arena.checkpoint_key(0, checkpoint.room_id))).is_true()
	assert_vector(_player.global_position).is_equal_approx(checkpoint.global_position, Vector2.ONE)
	(
		assert_vector(other.global_position)
		. override_failure_message("a second player was dragged along by someone else's warp")
		. is_equal_approx(stayed_put, Vector2.ONE)
	)


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	_arena.evaluate_floor_clear()


## The same two fields `PlayerActor._attach_warp_menu` sets. Built here rather
## than by attaching a real menu under the body, so the suite drives `select()`
## without a local peer for `is_local_player()` to agree with.
func _menu_for(player: PlayerActor) -> WarpMenu:
	var menu: WarpMenu = auto_free(WarpMenu.new())
	add_child(menu)
	menu.arena = _arena
	menu.player = player
	menu.refresh()
	return menu


func _stairs() -> Stairs:
	return _arena.find_child("Stairs", true, false) as Stairs


func _checkpoint() -> Checkpoint:
	return _arena.find_child("Checkpoint", true, false) as Checkpoint
