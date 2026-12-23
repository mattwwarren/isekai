extends GdUnitTestSuite

# Several hostile spawn entries in one room (#611). Each entry centres its own row
# on the room, so the rows pile onto the same points and the short candidate list
# around an origin can run out while the rest of the room is empty.

const CROWD_ROOM_ID := "room:1"
const MINIBOSS_EVENT_ID := "event:7:0"
## Half the widest hostile body these cases stand, as the room's inner margin.
const BODY_MARGIN_PX := 12.0

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_seven_bodies_from_six_entries_never_share_a_spot() -> void:
	var counts := [1, 1, 1, 1, 2, 1]
	var doc := _doc(7, counts, false)
	var pristine := doc.duplicate(true)

	_arena.build_floor(doc)

	_assert_stood(doc, pristine, _ids(counts))
	# The seventh body's candidates are all taken: it gets the nearest clear spot,
	# a tile above the centre.
	var center: Vector2 = _arena.floor_state.room_centers[CROWD_ROOM_ID]
	var seventh: EnemySquare = FloorFixtures.enemies_in_room(_arena, CROWD_ROOM_ID).back()
	assert_str(seventh.actor_id).is_equal("enemy:room:1:5:0")
	assert_vector(seventh.global_position).is_equal(center + Vector2(0.0, -Arena.TILE_PX))


func test_two_encounters_in_the_stairs_chamber_never_share_a_spot() -> void:
	var counts := [4, 4]
	var doc := _doc(3, counts, true)
	var pristine := doc.duplicate(true)

	_arena.build_floor(doc)

	_assert_stood(doc, pristine, _ids(counts))


func test_a_reentered_floor_keeps_identities_and_leaves_the_dead_down() -> void:
	var counts := [1, 1, 1, 1, 2, 1]
	var doc := _doc(7, counts, false)
	var pristine := doc.duplicate(true)
	_arena.build_floor(doc)
	assert_int(_arena.floor_index).is_equal(int(doc["floor"]))
	_arena.floor_state.record_dead_spawn(_arena.floor_index, "enemy:room:1:0:0")

	_arena.build_floor(doc)

	var expected := _ids(counts)
	expected.erase("enemy:room:1:0:0")
	_assert_stood(doc, pristine, expected)
	# The retired floor is queue_freed; let it go before orphans are counted.
	await get_tree().process_frame


## More bodies than the room can hold apart: they overlap, and none is dropped.
func test_a_physically_full_room_still_stands_every_body() -> void:
	var counts: Array = []
	counts.resize(40)
	counts.fill(1)
	var doc := _doc(7, counts, false)

	_arena.build_floor(doc)

	var ids := _ids_standing()
	ids.sort()
	var expected := _ids(counts)
	expected.sort()
	assert_array(ids).is_equal(expected)
	var rect: Rect2 = _arena.floor_state.room_rects[CROWD_ROOM_ID]
	for body: EnemySquare in FloorFixtures.enemies_in_room(_arena, CROWD_ROOM_ID):
		var at := body.global_position
		# `has_point` accepts NaN, so ask for a finite spot first.
		assert_bool(at.is_finite() and rect.has_point(at)).is_true()


## The miniboss shares the placement, so it also finds room when its 52 px stand
## point and every candidate around it are taken.
func test_a_miniboss_finds_room_when_every_candidate_is_taken() -> void:
	_arena.build_floor(_doc(7, [], false))
	var center: Vector2 = _arena.floor_state.room_centers[CROWD_ROOM_ID]
	var origin := center + Vector2(52.0, 0.0)
	var taken: Array = [Vector2.ZERO]
	taken.append_array(FloorSpawner.ENTRY_SPAWN_OFFSETS)
	for index in taken.size():
		TestSupport.add_enemy_to_arena(_arena, "enemy:blocker:%d" % index, origin + taken[index])

	var miniboss := (
		_arena.floor_spawner._spawn_miniboss(
			center, {"id": MINIBOSS_EVENT_ID, "room": CROWD_ROOM_ID}
		)
		as Actor
	)

	assert_object(miniboss).is_not_null()
	var rect: Rect2 = _arena.floor_state.room_rects[CROWD_ROOM_ID]
	assert_bool(rect.grow(-BODY_MARGIN_PX).has_point(miniboss.global_position)).is_true()
	for child in _arena.actors.get_children():
		if child == miniboss or not child is Actor:
			continue
		var other := child as Actor
		(
			assert_float(miniboss.global_position.distance_to(other.global_position))
			. override_failure_message(
				(
					"miniboss at %s stands on %s at %s"
					% [miniboss.global_position, other.actor_id, other.global_position]
				)
			)
			. is_greater_equal(Arena.TILE_PX)
		)


## Placement is the authority's alone (D-AUTH): a replica's build stands nobody.
func test_a_non_authority_build_stands_no_hostile_bodies() -> void:
	var doc := _doc(7, [1, 2], false)
	_arena.set_multiplayer_authority(2)

	_arena.build_floor(doc)
	# Back to the offline authority before any frame runs a peer-only path.
	_arena.set_multiplayer_authority(1)

	assert_array(_ids_standing()).is_empty()


## A 6x6 entry, a 6x5 chamber holding one hostile entry per element of `counts`,
## and a 6x6 chamber that takes the stairs unless `stairs_in_crowd`.
func _doc(floor: int, counts: Array, stairs_in_crowd: bool) -> Dictionary:
	var doc := FloorFixtures.make_two_room_floor_doc(floor)
	doc["rooms"] = [
		{"id": "room:0", "kind": "entry", "depth": 0, "w": 6, "h": 6},
		{"id": CROWD_ROOM_ID, "kind": "chamber", "depth": 1, "w": 6, "h": 5},
		{"id": "room:2", "kind": "chamber", "depth": 2, "w": 6, "h": 6},
	]
	doc["edges"] = [["room:0", CROWD_ROOM_ID], [CROWD_ROOM_ID, "room:2"]]
	doc["stairs_room"] = CROWD_ROOM_ID if stairs_in_crowd else "room:2"
	var spawns: Array = []
	for count: int in counts:
		spawns.append(FloorFixtures.make_hostile_spawn(CROWD_ROOM_ID, 0, count))
	doc["spawns"] = spawns
	assert_array(ContractLoader.validate("floor", doc)).is_empty()
	return doc


func _ids(counts: Array) -> Array[String]:
	var ids: Array[String] = []
	for entry in counts.size():
		for index in int(counts[entry]):
			ids.append("enemy:%s:%d:%d" % [CROWD_ROOM_ID, entry, index])
	return ids


func _ids_standing() -> Array[String]:
	var ids: Array[String] = []
	for body: EnemySquare in FloorFixtures.enemies_in_room(_arena, CROWD_ROOM_ID):
		ids.append(String(body.actor_id))
	return ids


## Exactly `expected_ids` stand in the crowded room, apart from one another and
## from every trigger, inside the walls, with the document left as it was.
func _assert_stood(doc: Dictionary, pristine: Dictionary, expected_ids: Array[String]) -> void:
	var bodies := FloorFixtures.enemies_in_room(_arena, CROWD_ROOM_ID)
	assert_int(bodies.size()).is_equal(expected_ids.size())
	var ids := _ids_standing()
	ids.sort()
	var expected := expected_ids.duplicate()
	expected.sort()
	assert_array(ids).is_equal(expected)
	var crowded := FloorFixtures.bodies_within_a_tile(_arena)
	assert_array(crowded).override_failure_message("\n".join(crowded)).is_empty()
	var rect: Rect2 = _arena.floor_state.room_rects[CROWD_ROOM_ID]
	var inner := rect.grow(-BODY_MARGIN_PX)
	for body: EnemySquare in bodies:
		(
			assert_bool(inner.has_point(body.global_position))
			. override_failure_message(
				"%s stands outside at %s" % [body.actor_id, body.global_position]
			)
			. is_true()
		)
		for point: Vector2 in _arena.floor_state.trigger_points():
			(
				assert_float(body.global_position.distance_to(point))
				. override_failure_message(
					(
						"%s at %s stands on a trigger at %s"
						% [body.actor_id, body.global_position, point]
					)
				)
				. is_greater_equal(Arena.TILE_PX)
			)
	assert_dict(doc).is_equal(pristine)
