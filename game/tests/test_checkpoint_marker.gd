extends GdUnitTestSuite

# The checkpoint is a landmark as well as a trigger: a player who cannot see it
# cannot walk back to it. These cases pin that every floor builds one marker on
# its checkpoint, that it reads as a different thing from either stairs, and
# that it is torn down with the floor rather than accumulating per descent.

const GLYPH_NAMES: Array[String] = [
	Checkpoint.GLYPH_VERTICAL, Checkpoint.GLYPH_HORIZONTAL, Checkpoint.GLYPH_BASE
]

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
	TestSupport.assert_input_flag_clear(self)


func test_the_checkpoint_has_a_marker_after_the_floor_loads() -> void:
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(checkpoint).is_not_null()
	if checkpoint == null:
		return
	_assert_has_marker(checkpoint)
	var title := checkpoint.get_node_or_null(FloorTrigger.TITLE_NAME) as Label
	var subtitle := checkpoint.get_node_or_null(FloorTrigger.SUBTITLE_NAME) as Label
	assert_object(title).is_not_null()
	assert_object(subtitle).is_not_null()
	if title == null or subtitle == null:
		return
	assert_str(title.text).is_equal(Checkpoint.TITLE_TEXT)
	assert_str(title.text).is_equal("CHECKPOINT")
	assert_str(subtitle.text).is_equal(Checkpoint.SUBTITLE_TEXT)
	assert_str(subtitle.text).is_equal("MEDITATE HERE")
	(
		assert_object(checkpoint.get_node_or_null(FloorTrigger.STAIR_MARKER_NAME))
		. override_failure_message("the checkpoint was drawn as stairs")
		. is_null()
	)
	assert_object(checkpoint.get_node_or_null("Step0")).is_null()


func test_the_checkpoint_accent_differs_from_both_stairs_accents() -> void:
	_arena.floor_loader.load_floor(1)

	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	var stairs := _arena.find_child("Stairs", true, false) as Stairs
	var stairs_up := FloorFixtures.find_stairs_up(_arena)
	assert_object(checkpoint).is_not_null()
	assert_object(stairs).is_not_null()
	assert_object(stairs_up).is_not_null()
	if checkpoint == null or stairs == null or stairs_up == null:
		return
	var frame := checkpoint.get_node_or_null(Checkpoint.MARKER_NAME) as ColorRect
	assert_object(frame).is_not_null()
	if frame == null:
		return
	var down_color := (stairs.get_node(FloorTrigger.STAIR_MARKER_NAME) as ColorRect).color
	var up_color := (stairs_up.get_node(FloorTrigger.STAIR_MARKER_NAME) as ColorRect).color
	(
		assert_bool(frame.color.is_equal_approx(down_color))
		. override_failure_message("the checkpoint shares the stairs-down accent")
		. is_false()
	)
	(
		assert_bool(frame.color.is_equal_approx(up_color))
		. override_failure_message("the checkpoint shares the stairs-up accent")
		. is_false()
	)
	assert_object(stairs.get_node_or_null(Checkpoint.GLYPH_VERTICAL)).is_null()
	assert_object(stairs_up.get_node_or_null(Checkpoint.GLYPH_VERTICAL)).is_null()
	await get_tree().process_frame


func test_the_marker_is_on_every_floor_built() -> void:
	for floor_index in [1, 2]:
		_arena.floor_loader.load_floor(floor_index)
		await get_tree().process_frame
		assert_int(_arena.floor_index).is_equal(floor_index)
		var checkpoint := FloorFixtures.find_checkpoint(_arena)
		(
			assert_object(checkpoint)
			. override_failure_message("floor %d has no checkpoint" % floor_index)
			. is_not_null()
		)
		if checkpoint == null:
			return
		_assert_has_marker(checkpoint)


func test_the_marker_is_freed_with_the_floor() -> void:
	var old_checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(old_checkpoint).is_not_null()
	if old_checkpoint == null:
		return
	var old_marker := old_checkpoint.get_node_or_null(Checkpoint.MARKER_NAME)
	assert_object(old_marker).is_not_null()

	_arena.floor_loader.load_floor(1)
	await get_tree().process_frame

	assert_bool(is_instance_valid(old_checkpoint)).is_false()
	assert_bool(is_instance_valid(old_marker)).is_false()
	var new_checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(new_checkpoint).is_not_null()
	if new_checkpoint == null:
		return
	assert_bool(new_checkpoint == old_checkpoint).is_false()
	_assert_has_marker(new_checkpoint)
	var frames := new_checkpoint.get_children().filter(
		func(child: Node) -> bool: return child.name == Checkpoint.MARKER_NAME
	)
	assert_int(frames.size()).is_equal(1)


## The marker is presentation only: the touch still records the checkpoint
## (D-DEATH's return point) and still reports the first touch as landing.
func test_touch_behaviour_is_unchanged_by_the_marker() -> void:
	var checkpoint := FloorFixtures.find_checkpoint(_arena)
	assert_object(checkpoint).is_not_null()
	if checkpoint == null:
		return
	assert_bool(_arena.floor_state.is_checkpoint_visited(0, checkpoint.room_id)).is_false()
	assert_bool(checkpoint.touch(_player)).is_true()
	assert_bool(_arena.floor_state.is_checkpoint_visited(0, checkpoint.room_id)).is_true()


## `Checkpoint` reuses the stairs' plate and labels through `FloorTrigger`; the
## split must leave the stairs' own nodes, copy and draw order exactly as they
## were.
func test_the_stairs_marker_is_unchanged_by_the_scaffold_split() -> void:
	var stairs := _arena.find_child("Stairs", true, false) as Stairs
	assert_object(stairs).is_not_null()
	if stairs == null:
		return
	var expected: Array[String] = [
		FloorTrigger.STAIR_MARKER_NAME,
		FloorTrigger.PLATE_NAME,
		"Step0",
		"Step1",
		"Step2",
		"Step3",
		"Step4",
		FloorTrigger.TITLE_NAME,
		FloorTrigger.SUBTITLE_NAME
	]
	var drawn: Array[String] = []
	for child in stairs.get_children():
		if child is Control:
			drawn.append(String(child.name))
	assert_array(drawn).is_equal(expected)
	assert_str((stairs.get_node(FloorTrigger.TITLE_NAME) as Label).text).is_equal("STAIRS DOWN")


func _assert_has_marker(checkpoint: Checkpoint) -> void:
	var names: Array[String] = [
		Checkpoint.MARKER_NAME,
		FloorTrigger.PLATE_NAME,
		FloorTrigger.TITLE_NAME,
		FloorTrigger.SUBTITLE_NAME
	]
	names.append_array(GLYPH_NAMES)
	for node_name in names:
		(
			assert_object(checkpoint.get_node_or_null(node_name))
			. override_failure_message("the checkpoint marker has no %s" % node_name)
			. is_not_null()
		)
