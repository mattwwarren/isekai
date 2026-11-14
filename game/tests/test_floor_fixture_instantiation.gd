extends GdUnitTestSuite

# Every document the contract calls legal has to instantiate. The fixtures are
# the cross-repo record of what the oracle actually emits, so a floor that
# builds here is a floor both processes agree on — including
# `02_deeper_floor.json`, whose loop edge is the one shape a tree-only embedder
# would have crashed on.

var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_every_valid_fixture_instantiates_without_error() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := TestSupport.make_floor_doc(path)
		assert_bool(doc.is_empty()).override_failure_message("cannot read %s" % path).is_false()
		_arena.build_floor(doc)
		# Retiring the previous floor is a `queue_free`, which needs a frame to
		# actually run — without one, every floor but the last would still be
		# hanging off this suite as an orphan.
		await get_tree().process_frame
		(
			assert_str(_arena.last_floor_error())
			. override_failure_message("%s failed to build" % path)
			. is_empty()
		)
		(
			assert_int(_arena.floor_index)
			. override_failure_message("%s did not set the floor index" % path)
			. is_equal(int(doc["floor"]))
		)


## `spawn.count` is schema-required and grows with depth (`1 + max(0, floor - 1) // 5`), so
## an implementation that spawns one actor per entry silently under-populates
## every floor past the fourth — `02_deeper_floor.json` ships three `count: 2`
## entries and must produce six hostiles, not three.
func test_spawn_counts_are_honoured_per_entry() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := TestSupport.make_floor_doc(path)
		_arena.build_floor(doc)
		await get_tree().process_frame
		var expected := 0
		var wanderers: Dictionary = {}
		for persona: Dictionary in doc["personas"]:
			if WandererRoster.is_wanderer(persona):
				wanderers[persona["id"]] = true
		for spawn: Dictionary in doc["spawns"]:
			# A wanderer is stood by `WandererRoster`, and only on a floor the party
			# has cleansed (RFC 0019 B2, D-WANDER); this floor is freshly built.
			if wanderers.has(spawn["persona_id"]):
				continue
			expected += int(spawn["count"])
		# The boss is not a `spawns` entry and carries no `count`: it is
		# dispatched exactly once, and only a boss floor has one (D-CADENCE).
		if doc.has("boss"):
			expected += 1
		# A miniboss event is the same kind of single body: `Arena._place_events`
		# spawns exactly one per miniboss event (D-CADENCE, D-BRAVEST).
		for event: Dictionary in doc.get("events", []):
			if String(event.get("kind", "")) == ContractVocabulary.MINIBOSS_EVENT_KIND:
				expected += 1
		(
			assert_int(_actor_count())
			. override_failure_message("%s: spawn.count was not honoured" % path)
			. is_equal(expected)
		)


## Offline loads are synchronous, so three of them back to back are one burst
## inside one iteration of a test loop, the way a physics catch-up can deliver
## them. A sample of `floor_index` taken after the burst sees the last floor
## only; the recorder hears each one.
func test_the_floor_recorder_hears_every_load_of_a_burst_that_a_sample_would_miss() -> void:
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", 1)
	var loaded := FloorFixtures.record_floor_loads(_arena)

	_arena.floor_loader.load_floor(1)
	_arena.floor_loader.load_floor(0)
	_arena.floor_loader.load_floor(1)
	await get_tree().process_frame

	assert_array(loaded).is_equal([1, 0, 1])
	assert_array([_arena.floor_index]).is_equal([1])


func test_the_floor_recorder_ignores_a_load_that_was_refused() -> void:
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", 1)
	var loaded := FloorFixtures.record_floor_loads(_arena)

	_arena.floor_loader.load_floor(1)
	_arena.floor_loader.load_floor(-1)
	await get_tree().process_frame

	assert_array(loaded).is_equal([1])


func _actor_count() -> int:
	var total := 0
	for child in _arena.actors.get_children():
		if child is Actor and not child is PlayerActor:
			total += 1
	return total
