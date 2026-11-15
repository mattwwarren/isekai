extends GdUnitTestSuite

# Descent and warp are the two ways a floor ends. Both triggers are driven
# through their public `touch()` rather than real physics frames — the same
# split `EnemySquare.tick()` and `Arena.evaluate_floor_clear()` already use, so
# a suite decides when the check runs instead of waiting one out.

var _arena: Arena
var _player: PlayerActor
var _capture: TestSupport.LogCapture = null


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_arena.floor_loader.load_floor(0)


func after_test() -> void:
	TestSupport.stop_log_capture(_capture)
	_capture = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_first_floor_is_built_and_indexed_on_startup() -> void:
	assert_str(_arena.last_floor_error()).is_empty()
	assert_int(_arena.floor_index).is_equal(0)
	assert_bool(_stairs() != null).override_failure_message("no stairs on the floor").is_true()
	assert_bool(_checkpoint() != null).override_failure_message("no checkpoint").is_true()


func test_stairs_down_have_a_directional_landmark() -> void:
	var stairs := _stairs()
	assert_object(stairs).is_not_null()
	if stairs == null:
		return
	assert_object(stairs.get_node_or_null(FloorTrigger.STAIR_MARKER_NAME)).is_not_null()
	var title := stairs.get_node_or_null(FloorTrigger.TITLE_NAME) as Label
	assert_object(title).is_not_null()
	if title == null:
		return
	assert_str(title.text).is_equal("STAIRS DOWN")
	var subtitle := stairs.get_node_or_null(FloorTrigger.SUBTITLE_NAME) as Label
	assert_object(subtitle).is_not_null()
	if subtitle == null:
		return
	assert_str(subtitle.text).is_equal("CLEAR FLOOR FIRST")


## Draw order is child order in a `Node2D`, and a floor appended after `Actors`
## paints its room and corridor fills over every body standing on it — the
## player and the hollows go invisible until they walk into a gap.
func test_the_floor_is_drawn_under_the_actors_standing_on_it() -> void:
	var floor_root := _arena.get_node_or_null("Floor")
	assert_bool(floor_root != null).override_failure_message("no floor was built").is_true()
	if floor_root == null:
		return
	(
		assert_int(_arena.actors.get_index())
		. override_failure_message("the floor is drawn over the actors standing on it")
		. is_greater(floor_root.get_index())
	)
	# The other end of the same sandwich: a real floor replaces the placeholder
	# ground (D-FLOOR), so pushing it all the way to index 0 would fix the actors
	# by burying the floor under `FloorFill` instead.
	(
		assert_int(floor_root.get_index())
		. override_failure_message("the placeholder ground is drawn over the real floor")
		. is_greater(_arena.get_node("FloorFill").get_index())
	)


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
	assert_str((_stairs().get_node(FloorTrigger.SUBTITLE_NAME) as Label).text).is_equal(
		"STEP HERE TO DESCEND"
	)
	assert_bool(_stairs().touch(_player)).is_true()
	assert_int(_arena.floor_index).is_equal(1)
	assert_str(_arena.last_floor_error()).is_empty()
	# The floor left behind is retired with `queue_free`, so give the frame that
	# actually runs it — otherwise it survives this suite as an orphan.
	await get_tree().process_frame


## A descent that left the player standing at the old floor's coordinates would
## drop them in whatever the new floor happens to have built there — a wall, a
## corridor, or nothing at all.
func test_descending_puts_the_player_in_the_new_floors_entry_room() -> void:
	_clear_the_floor()
	_player.global_position = Vector2(420.0, -260.0)

	assert_bool(_stairs().touch(_player)).is_true()

	assert_int(_arena.floor_index).is_equal(1)
	assert_vector(_player.global_position).is_equal_approx(
		_arena.floor_state.entry_room_center(), Vector2.ONE
	)
	await get_tree().process_frame


func test_party_descent_does_not_bounce_back_up_on_entry_collision() -> void:
	var second_player: PlayerActor = auto_free(TestSupport.make_player("player:second"))
	_arena.actors.add_child(second_player, true)
	_clear_the_floor()

	assert_bool(_stairs().touch(_player)).is_true()
	assert_int(_arena.floor_index).is_equal(1)
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs_up).is_not_null()

	await _settle_physics()

	assert_int(_arena.floor_index).is_equal(1)
	assert_float(_player.global_position.distance_to(second_player.global_position)).is_greater(
		Arena.TILE_PX
	)
	assert_bool(stairs_up.get_overlapping_bodies().has(_player)).is_false()
	assert_bool(stairs_up.get_overlapping_bodies().has(second_player)).is_false()


## `"10:room:0"` sorts before `"2:room:0"` as text. The bug was inert while
## cross-floor warps were refused outright; it is a mis-aimed warp now that they
## are not.
func test_the_warp_menu_orders_checkpoints_by_floor_number_not_by_text() -> void:
	_arena.floor_state.visited_checkpoints[FloorState.checkpoint_key(10, "room:0")] = true
	_arena.floor_state.visited_checkpoints[FloorState.checkpoint_key(2, "room:0")] = true

	var menu := _menu_for(_player)

	assert_array(menu.entries()).is_equal(
		[FloorState.checkpoint_key(2, "room:0"), FloorState.checkpoint_key(10, "room:0")]
	)


func test_touching_a_checkpoint_records_the_room_as_visited() -> void:
	assert_dict(_arena.floor_state.visited_checkpoints).is_empty()
	var checkpoint := _checkpoint()
	assert_bool(checkpoint.touch(_player)).is_true()
	assert_array(_arena.floor_state.visited_checkpoints.keys()).is_equal(
		[FloorState.checkpoint_key(0, checkpoint.room_id)]
	)


## Warping to somewhere you have never stood is how a checkpoint stops being a
## checkpoint, so the menu lists only what has actually been touched.
func test_the_warp_menu_lists_only_visited_checkpoints() -> void:
	var menu := _menu_for(_player)
	assert_array(menu.entries()).is_empty()

	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	menu.refresh()
	assert_array(menu.entries()).is_equal([FloorState.checkpoint_key(0, checkpoint.room_id)])


func test_selecting_a_visited_checkpoint_teleports_the_player_to_it() -> void:
	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	_player.global_position = Vector2(-400.0, -200.0)

	var menu := _menu_for(_player)
	assert_bool(menu.select(FloorState.checkpoint_key(0, checkpoint.room_id))).is_true()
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
	assert_bool(menu.select(FloorState.checkpoint_key(0, checkpoint.room_id))).is_true()
	assert_vector(_player.global_position).is_equal_approx(checkpoint.global_position, Vector2.ONE)
	(
		assert_vector(other.global_position)
		. override_failure_message("a second player was dragged along by someone else's warp")
		. is_equal_approx(stayed_put, Vector2.ONE)
	)


## A second `warp_to` for the same player, before the first ever resolves (here
## because both targets are floors the offline sandbox does not have, so each
## load fails synchronously and leaves its entry pending), must replace the
## stale entry rather than pile up beside it — the array this replaced a plain
## `Dictionary` with lost that self-bounding property as a side effect, and an
## oracle outage or a player mashing retry is exactly when it would show.
func test_warping_twice_before_either_resolves_leaves_one_pending_entry() -> void:
	var first_key := FloorState.checkpoint_key(5, "room:0")
	var second_key := FloorState.checkpoint_key(6, "room:0")
	_arena.floor_state.visited_checkpoints[first_key] = true
	_arena.floor_state.visited_checkpoints[second_key] = true

	assert_bool(_arena.warp_to(first_key, _player)).is_true()
	assert_bool(_arena.warp_to(second_key, _player)).is_true()

	assert_int(_arena.floor_transitions._pending_respawn.size()).is_equal(1)
	assert_int(int(_arena.floor_transitions._pending_respawn[0]["floor"])).is_equal(6)


## D-ASCENT gives stairs up to "every floor past the first". Floor zero is the
## first, and there is nowhere above it to land.
func test_stairs_up_do_not_exist_on_floor_zero() -> void:
	assert_int(_arena.floor_index).is_equal(0)
	(
		assert_object(FloorFixtures.find_stairs_up(_arena))
		. override_failure_message("floor zero was given stairs up to nowhere")
		. is_null()
	)

	_arena.floor_loader.load_floor(1)

	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs_up).is_not_null()
	if stairs_up == null:
		return
	var title := stairs_up.get_node_or_null(FloorTrigger.TITLE_NAME) as Label
	assert_object(title).is_not_null()
	if title == null:
		return
	assert_str(title.text).is_equal("STAIRS UP")
	await get_tree().process_frame


## The way back to neutral ground: stairs up land at the previous floor's stairs
## down, through the same load path `warp_to` uses.
func test_taking_stairs_up_from_floor_two_builds_floor_one_and_places_the_player_at_its_stairs_down(
) -> void:
	_arena.floor_loader.load_floor(2)
	assert_int(_arena.floor_index).is_equal(2)

	assert_bool(FloorFixtures.find_stairs_up(_arena).touch(_player)).is_true()

	assert_int(_arena.floor_index).is_equal(1)
	assert_str(_arena.last_floor_error()).is_empty()
	var stairs := _stairs()
	assert_object(stairs).is_not_null()
	(
		assert_float(_player.global_position.distance_to(stairs.global_position))
		. override_failure_message("an ascent did not land the player at the stairs down")
		. is_less(Arena.TILE_PX * 3.0)
	)
	await get_tree().process_frame


## A descent lands the player at the entry room's centre, which is also the room
## D-ASCENT puts the stairs up in. Landing on top of them would bounce the player
## straight back to the floor they just left, once per descent.
func test_arriving_on_a_new_floor_via_descent_does_not_immediately_trigger_its_own_stairs_up(
) -> void:
	_clear_the_floor()
	assert_bool(_stairs().touch(_player)).is_true()
	assert_int(_arena.floor_index).is_equal(1)

	await _settle_physics()

	(
		assert_int(_arena.floor_index)
		. override_failure_message("arriving on a floor took its own stairs back up")
		. is_equal(1)
	)


## The mirror of the case above, and the reason an ascent lands *beside* the
## stairs down rather than on them: `Stairs` polls its own overlap once a floor
## is clear, so a body put exactly on it would be sent straight back down.
func test_arriving_by_stairs_up_does_not_immediately_take_the_stairs_back_down() -> void:
	_arena.floor_loader.load_floor(2)
	assert_bool(FloorFixtures.find_stairs_up(_arena).touch(_player)).is_true()
	assert_int(_arena.floor_index).is_equal(1)
	_clear_the_floor()
	assert_bool(_arena.is_floor_cleared()).is_true()

	await _settle_physics()

	(
		assert_int(_arena.floor_index)
		. override_failure_message("an ascent landed on the stairs down and fell through them")
		. is_equal(1)
	)


## #772: the stairs up stood on the entry room's west-door axis, so a player
## walking out of that door fell back through them to the floor above. Floor 2's
## entry room gets a third neighbour here, which puts a door on its west side.
func test_walking_out_of_the_entry_rooms_west_door_does_not_take_the_stairs_up() -> void:
	_build_floor_two_with_a_west_door()
	var center := _arena.floor_state.entry_room_center()

	_player.global_position = center + Vector2(-Arena.TILE_PX * 2.0, 0.0)
	await _settle_overlaps()

	(
		assert_int(_arena.floor_index)
		. override_failure_message("standing in the west doorway took the stairs up")
		. is_equal(2)
	)
	(
		assert_bool(FloorFixtures.find_stairs_up(_arena).get_overlapping_bodies().has(_player))
		. is_false()
	)


func test_standing_one_tile_inside_the_west_door_does_not_take_the_stairs_up() -> void:
	_build_floor_two_with_a_west_door()
	var center := _arena.floor_state.entry_room_center()

	_player.global_position = center + Vector2(-Arena.TILE_PX, 0.0)
	await _settle_overlaps()

	assert_int(_arena.floor_index).is_equal(2)
	(
		assert_bool(FloorFixtures.find_stairs_up(_arena).get_overlapping_bodies().has(_player))
		. is_false()
	)


## The node sits where `FloorState.stairs_up_position` says, so the helper
## the geometry suite measures is the one that placed it.
func test_the_built_stairs_up_stand_where_the_placement_helper_puts_them() -> void:
	_build_floor_two_with_a_west_door()
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs_up).is_not_null()
	if stairs_up == null:
		return
	assert_vector(stairs_up.global_position).is_equal_approx(
		FloorState.stairs_up_position(_arena.floor_state.entry_room_center()), Vector2.ONE
	)
	# The floor left behind is retired with `queue_free`; give the frame that runs it.
	await get_tree().process_frame


## A player who does walk into the stairs still ascends at once: the way out is
## ungated (D-ASCENT), and only its position moved.
func test_walking_onto_the_stairs_up_still_ascends() -> void:
	_build_floor_two_with_a_west_door()
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(stairs_up).is_not_null()
	if stairs_up == null:
		return

	_capture = TestSupport.start_log_capture()

	_player.global_position = stairs_up.global_position
	await _settle_overlaps()

	(
		assert_array(
			_capture.matching(
				"floors: ascent stage=%s floor_index=2" % FloorTransitions.ASCENT_STAGE_ASCEND
			)
		)
		. has_size(1)
	)
	await get_tree().process_frame


func test_an_ascent_logs_the_touch_and_then_the_ascend() -> void:
	_arena.floor_loader.load_floor(2)
	_capture = TestSupport.start_log_capture()

	assert_bool(FloorFixtures.find_stairs_up(_arena).touch(_player)).is_true()

	(
		assert_array(
			_capture.matching("floors: ascent stage=%s" % FloorTransitions.ASCENT_STAGE_TOUCH)
		)
		. is_equal(
			[
				(
					"floors: ascent stage=%s floor_index=2 target_floor=1 body=player:test"
					% FloorTransitions.ASCENT_STAGE_TOUCH
				)
			]
		)
	)
	(
		assert_array(
			_capture.matching("floors: ascent stage=%s" % FloorTransitions.ASCENT_STAGE_ASCEND)
		)
		. is_equal(
			[
				(
					"floors: ascent stage=%s floor_index=2 target_floor=1 body=player:test"
					% FloorTransitions.ASCENT_STAGE_ASCEND
				)
			]
		)
	)
	await get_tree().process_frame


func test_an_ascent_refused_on_floor_zero_is_logged() -> void:
	assert_int(_arena.floor_index).is_equal(0)
	_capture = TestSupport.start_log_capture()

	assert_bool(_arena.floor_transitions.ascend(_player)).is_false()

	(
		assert_array(
			_capture.matching("floors: ascent stage=%s" % FloorTransitions.ASCENT_STAGE_REFUSED)
		)
		. is_equal(
			[
				(
					"floors: ascent stage=%s floor_index=0 target_floor=-1 body=player:test"
					% FloorTransitions.ASCENT_STAGE_REFUSED
				)
			]
		)
	)


## Floor 2's own fixture with a chamber joined to the entry room, so its three
## neighbours open the east, south and west doors, and with its spawns emptied so
## nothing draws the player into combat. Asserts the west door exists, so the
## cases above cannot pass for want of a door.
func _build_floor_two_with_a_west_door() -> void:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 2)
	assert_bool(doc.is_empty()).is_false()
	(doc["rooms"] as Array).append({"id": "room:4", "kind": "chamber", "depth": 1, "w": 6, "h": 6})
	(doc["edges"] as Array).append(["room:0", "room:4"])
	doc["spawns"] = []
	doc["personas"] = []
	doc["rumors"] = []
	_arena.build_floor(doc)
	assert_int(_arena.floor_index).is_equal(2)
	var west_pieces := -1
	for group in _arena.floor_state.floor_root.get_node("Walls").get_children():
		var group_name := String(group.name)
		if group_name.contains("room-0") and group_name.ends_with("left"):
			west_pieces = group.get_child_count()
	(
		assert_int(west_pieces)
		. override_failure_message(
			"the entry room has no west door (wall pieces: %d)" % west_pieces
		)
		. is_equal(2)
	)


## Three physics frames: `FloorTrigger` defers its `touch` by one, and the
## deferred call lands on the next frame after that.
func _settle_physics() -> void:
	await get_tree().physics_frame
	await get_tree().physics_frame
	await get_tree().physics_frame


## A body teleported into a trigger that was built moments ago is not reported
## overlapping on the third physics frame, only on the fourth: the touch of the
## positive case below was seen to land one frame after `_settle_physics` had
## returned. The cases that stand a body in or beside a freshly built floor's
## trigger wait twice as long, so an absence of a touch means something.
func _settle_overlaps() -> void:
	for _frame in 6:
		await get_tree().physics_frame


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	_arena.evaluate_floor_clear()


## The same two fields `PlayerLocalSurfaces._attach_warp_menu` sets. Built here
## rather than by attaching a real menu under the body, so the suite drives
## `select()` without a local peer for `is_local_player()` to agree with.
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


## #1080 (A3): a warp button reads its floor, never its checkpoint key. The
## entries stay raw keys, so `select` still takes the key it was given.
func test_the_warp_buttons_read_floors_not_checkpoint_keys() -> void:
	_arena.floor_state.visited_checkpoints[FloorState.checkpoint_key(10, "room:0")] = true
	_arena.floor_state.visited_checkpoints[FloorState.checkpoint_key(2, "room:0")] = true
	var menu := _menu_for(_player)
	var labels: Array[String] = []
	for child: Node in menu._rows.get_children():
		labels.append((child as Button).text)
	assert_array(labels).is_equal(["Floor 2", "Floor 10"])
	for label: String in labels:
		assert_str(label).not_contains("room")
		assert_bool(RegEx.create_from_string("\\d+:").search(label) == null).is_true()
	assert_array(menu.entries()).is_equal(
		[FloorState.checkpoint_key(2, "room:0"), FloorState.checkpoint_key(10, "room:0")]
	)
