extends GdUnitTestSuite

# Neutral ground (D-MEDITATE): the hub, and any floor whose clear flag is set.
# Two questions rather than one, because the hub (D-HUB) is floor zero's own
# entry room and not the whole of floor zero -- floor zero is an ordinary combat
# floor under D-CADENCE, and the first body a player meets is a husk in its
# second room.

const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:neutral"))
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	EventSink.clear()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_floor_zero_entry_room_is_neutral_ground_before_it_is_cleared() -> void:
	_arena.build_floor(_floor_doc(0))
	_stand_in("room:0")

	assert_bool(_arena.is_floor_cleared()).is_false()
	(
		assert_bool(_arena.is_neutral_ground(_player))
		. override_failure_message("the hub was not neutral ground before the first descent")
		. is_true()
	)


## The husk in floor zero's second room is the whole reason the hub is scoped to
## one room: a player standing next to it is not on neutral ground just because
## the floor number happens to be zero.
func test_floor_zero_outside_its_entry_room_is_not_neutral_ground_before_it_is_cleared() -> void:
	_arena.build_floor(_floor_doc(0))
	_stand_in("room:1")

	assert_bool(_arena.is_floor_cleared()).is_false()
	(
		assert_bool(_arena.is_neutral_ground(_player))
		. override_failure_message("floor zero was neutral ground outside its own entry room")
		. is_false()
	)


## Only floor zero has a hub. Every floor below it has to be earned before it
## stops being somewhere a fight can find you.
func test_floor_one_is_not_neutral_ground_until_it_is_cleared() -> void:
	_arena.build_floor(_floor_doc(1))
	_stand_in("room:0")

	(
		assert_bool(_arena.is_neutral_ground(_player))
		. override_failure_message("floor one's entry room was treated as a second hub")
		. is_false()
	)

	_clear_the_floor()

	assert_bool(_arena.is_neutral_ground(_player)).is_true()


func test_a_cleared_non_hub_floor_is_neutral_ground_anywhere_on_it() -> void:
	_arena.build_floor(_floor_doc(1))
	_clear_the_floor()
	_stand_in("room:1")

	(
		assert_bool(_arena.is_neutral_ground(_player))
		. override_failure_message("a cleared floor was neutral only in its entry room")
		. is_true()
	)


func _stand_in(room_id: String) -> void:
	var rect: Rect2 = _arena.floor_state.room_rects.get(room_id, Rect2())
	assert_bool(rect.has_area()).override_failure_message("no rect for %s" % room_id).is_true()
	_player.global_position = rect.get_center()


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()


func _floor_doc(floor: int) -> Dictionary:
	return {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		"spawns": [TestSupport.make_hostile_spawn("room:1", 0, 1)],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}
