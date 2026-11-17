extends GdUnitTestSuite

## #1176: shop, firepit and social rooms are retired. The offline generator
## draws their slots but emits only a miniboss, and a stored floor may still
## name a retired kind, so the game presents only `RunEventTrigger.is_presented`
## events: no marker, no card and no grant for the rest. Helpers are private
## copies of the per-suite idioms (see `test_floor_trigger_collision_mask.gd`).

const _SETTLE_PHYSICS_TICKS := 5
const _WORLD := "world-1"
const _FIREPIT_EVENT_KIND := LocalFloorGenerator.RETIRED_EVENT_KINDS[1]
const _SOCIAL_EVENT_KIND := LocalFloorGenerator.RETIRED_EVENT_KINDS[2]

## Miniboss `(id, room)` pairs the offline generator emitted before #1176,
## keyed "floor:seed" over `FloorFixtures.SWEEP_SEEDS` and floors 1 to 30.
## Captured from the unmodified generator, never hand-typed. Miniboss slots keep
## their room, kind draw and slot-index id, so these pairs must not move.
const PRE_1176_MINIBOSS_EVENTS := {
	"5:5": [["event:world-1:5:0", "room:4"]],
	"5:6": [["event:world-1:5:0", "room:8"]],
	"5:11": [["event:world-1:5:0", "room:4"]],
	"5:991": [["event:world-1:5:0", "room:2"]],
	"15:1": [["event:world-1:15:0", "room:6"]],
	"15:2": [["event:world-1:15:0", "room:5"]],
	"15:3": [["event:world-1:15:0", "room:7"]],
	"15:5": [["event:world-1:15:0", "room:2"]],
	"15:10": [["event:world-1:15:0", "room:5"], ["event:world-1:15:1", "room:9"]],
	"15:12": [["event:world-1:15:0", "room:7"]],
	"15:12345": [["event:world-1:15:0", "room:6"]],
	"25:1": [["event:world-1:25:0", "room:4"], ["event:world-1:25:1", "room:6"]],
	"25:2": [["event:world-1:25:0", "room:3"]],
	"25:3": [["event:world-1:25:0", "room:7"]],
	"25:6": [["event:world-1:25:1", "room:17"]],
	"25:7": [["event:world-1:25:0", "room:8"]],
	"25:10": [["event:world-1:25:0", "room:4"]],
	"25:12": [["event:world-1:25:0", "room:14"], ["event:world-1:25:1", "room:1"]],
	"25:991": [["event:world-1:25:1", "room:5"]],
	"25:4242": [["event:world-1:25:0", "room:7"]],
	"25:12345": [["event:world-1:25:0", "room:6"], ["event:world-1:25:1", "room:11"]],
}

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_player = TestSupport.add_player_to_arena(self, _arena, "player:event-room")


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _settle_physics() -> void:
	for _tick in _SETTLE_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)


## Zero the hostiles standing in one room (the room-filtered loop of
## `test_solo_run.gd`), so a standing pack does not refuse the event.
func _clear_hostiles_in(room: String) -> void:
	var rect: Rect2 = _arena.floor_state.room_rects[room]
	for child in _arena.actors.get_children():
		if child is EnemySquare and rect.has_point((child as EnemySquare).global_position):
			(child as EnemySquare).hp = 0.0


func _triggers() -> Array:
	var found: Array = []
	for child in _arena.floor_state.floor_root.get_children():
		if child is RunEventTrigger:
			found.append(child)
	return found


func _walk_into(room: String) -> void:
	_player.global_position = _arena.floor_state.room_centers[room]
	await _settle_physics()


func _event_screen() -> RunEventScreen:
	return _player.screens.run_event_screen()


func _stored_floor_with(event: Dictionary) -> Dictionary:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["events"] = [event]
	return doc


func test_the_predicate_admits_only_a_miniboss() -> void:
	(
		assert_bool(RunEventTrigger.is_presented({"kind": ContractVocabulary.MINIBOSS_EVENT_KIND}))
		. is_true()
	)
	assert_bool(RunEventTrigger.is_presented({"kind": RunUpgrades.SHOP_EVENT_KIND})).is_false()
	assert_bool(RunEventTrigger.is_presented({"kind": _FIREPIT_EVENT_KIND})).is_false()
	assert_bool(RunEventTrigger.is_presented({"kind": _SOCIAL_EVENT_KIND})).is_false()
	assert_bool(RunEventTrigger.is_presented({})).is_false()


func test_the_generator_emits_only_miniboss_events() -> void:
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
		for floor: int in range(1, 31):
			var doc := LocalFloorGenerator.build(_WORLD, floor, run_seed)
			for event: Dictionary in doc.get("events", []):
				(
					assert_str(String(event["kind"]))
					. override_failure_message("floor %d seed %d" % [floor, run_seed])
					. is_equal(ContractVocabulary.MINIBOSS_EVENT_KIND)
				)
				assert_bool(LocalFloorGenerator.is_miniboss_floor(floor)).is_true()


func test_the_generator_has_no_firepit_guide_spawn() -> void:
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
		for floor: int in range(1, 31):
			for spawn: Dictionary in LocalFloorGenerator.build(_WORLD, floor, run_seed).get(
				"spawns", []
			):
				assert_str(String(spawn.get("archetype", ""))).is_not_equal("firepit-guide")


func test_the_miniboss_pairs_equal_the_pre_change_capture() -> void:
	var actual := {}
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
		for floor: int in range(1, 31):
			var pairs: Array = []
			for event: Dictionary in LocalFloorGenerator.build(_WORLD, floor, run_seed).get(
				"events", []
			):
				pairs.append([String(event["id"]), String(event["room"])])
			if not pairs.is_empty():
				actual["%d:%d" % [floor, run_seed]] = pairs
	assert_dict(actual).is_equal(PRE_1176_MINIBOSS_EVENTS)


func test_the_generated_floor_is_valid_contract() -> void:
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
		for floor: int in [5, 10, 15]:
			var doc := LocalFloorGenerator.build(_WORLD, floor, run_seed)
			assert_array(ContractLoader.validate("floor", doc)).is_empty()


func test_a_stored_shop_event_gets_no_trigger_and_no_card() -> void:
	var room := "room:1"
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:0",
				"room": room,
				"kind": RunUpgrades.SHOP_EVENT_KIND,
				"title": "The Quiet Counter",
				"text": "x"
			}
		)
	)
	_clear_hostiles_in(room)
	await _settle_physics()
	var embers_before := _arena.run_state.embers
	var upgrade_points_before := _arena.run_state.upgrade_points
	assert_bool(_arena._event_room_has_hostile(room)).is_false()
	assert_array(_triggers()).is_empty()
	await _walk_into(room)
	assert_bool(_arena._pending_run_events.is_empty()).is_true()
	assert_bool(_arena.run_state.claimed_events.is_empty()).is_true()
	assert_bool(_event_screen().is_open()).is_false()
	assert_int(_arena.run_state.embers).is_equal(embers_before)
	assert_int(_arena.run_state.upgrade_points).is_equal(upgrade_points_before)


func test_a_stored_firepit_event_gets_no_trigger_and_no_grant() -> void:
	var room := "room:1"
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:0",
				"room": room,
				"kind": _FIREPIT_EVENT_KIND,
				"title": "The Blue Fire",
				"text": "x"
			}
		)
	)
	_clear_hostiles_in(room)
	# Killing the room's last hostile pays the floor-clear embers bonus; let it land
	# before the snapshot, so only an event's own grant could move embers after it.
	await _settle_physics()
	var embers_before := _arena.run_state.embers
	var upgrade_points_before := _arena.run_state.upgrade_points
	assert_array(_triggers()).is_empty()
	await _walk_into(room)
	assert_bool(_event_screen().is_open()).is_false()
	assert_int(_arena.run_state.embers).is_equal(embers_before)
	assert_int(_arena.run_state.upgrade_points).is_equal(upgrade_points_before)


func test_a_stored_social_event_gets_no_trigger_and_no_card() -> void:
	var room := "room:1"
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:0",
				"room": room,
				"kind": _SOCIAL_EVENT_KIND,
				"title": "The Listening Room",
				"text": "x"
			}
		)
	)
	_clear_hostiles_in(room)
	await _settle_physics()
	var embers_before := _arena.run_state.embers
	var upgrade_points_before := _arena.run_state.upgrade_points
	assert_array(_triggers()).is_empty()
	await _walk_into(room)
	assert_bool(_event_screen().is_open()).is_false()
	assert_int(_arena.run_state.embers).is_equal(embers_before)
	assert_int(_arena.run_state.upgrade_points).is_equal(upgrade_points_before)


func test_the_shipped_fixture_shop_floor_gets_no_trigger() -> void:
	var doc := FloorFixtures.read_doc(FloorFixtures.floor_fixture_path("01_basic.json"))
	_arena.build_floor(doc)
	_clear_hostiles_in("room:1")
	assert_array(_triggers()).is_empty()
	await _walk_into("room:1")
	assert_bool(_event_screen().is_open()).is_false()


func test_positive_control_a_presented_miniboss_opens_its_card() -> void:
	"""The zero-grant cases above prove nothing unless a presented event opens under the same walk."""
	var room := "room:1"
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:0",
				"room": room,
				"kind": ContractVocabulary.MINIBOSS_EVENT_KIND,
				"title": "A Name in the Dark",
				"text": "x"
			}
		)
	)
	assert_int(_triggers().size()).is_equal(1)
	_clear_hostiles_in(room)
	await _walk_into(room)
	assert_bool(_event_screen().is_open()).is_true()
	assert_bool(_arena._pending_run_events.is_empty()).is_false()


## The bot's two event loops must skip a stored retired event as the game does.
## Before the `presented_events` change, `_active_event` returned the stored shop
## (it has priced choices), so this test is red on the old loops.
func test_the_bot_loops_skip_a_stored_shop() -> void:
	var room := "room:1"
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot._arena = _arena
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:0",
				"room": room,
				"kind": RunUpgrades.SHOP_EVENT_KIND,
				"title": "The Quiet Counter",
				"text": "x"
			}
		)
	)
	assert_dict(bot._unclaimed_event_in_room(room)).is_empty()
	assert_dict(bot._active_event()).is_empty()


func test_the_bot_loops_find_a_presented_miniboss() -> void:
	var room := "room:1"
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot._arena = _arena
	_arena.build_floor(
		_stored_floor_with(
			{
				"id": "event:world-1:0:1",
				"room": room,
				"kind": ContractVocabulary.MINIBOSS_EVENT_KIND,
				"title": "A Name in the Dark",
				"text": "x"
			}
		)
	)
	assert_str(String(bot._unclaimed_event_in_room(room).get("id", ""))).is_equal(
		"event:world-1:0:1"
	)
