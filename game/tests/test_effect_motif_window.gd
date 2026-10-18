extends GdUnitTestSuite

## The motif window (#442): `EffectInterpreter._window_for` trims the one global
## `EventSink` ring to the acting body's own recent turns, counted from its
## newest stamped turn and never the clock (D-WALL). Moved out of
## `test_effect_interpreter.gd`, which hit gdlint's `max-file-lines`; the shipped
## motifs through the same window are `test_motif_matcher_shipped_sequences.gd`.

var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player("player:interp"))
	add_child(_player)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _submit(events: Array) -> void:
	for event: Dictionary in events:
		assert_bool(EventSink.submit(event)).is_true()


func _turns_of(window: Array) -> Array:
	var turns: Array = []
	for event: Dictionary in window:
		turns.append(int(event[ContractVocabulary.EVENT_ACTOR_TURN_FIELD]))
	return turns


## An event written before `actor_turn` existed: unknown history (D-WALL).
func _unstamped(actor_id: String, verb: String) -> Dictionary:
	var event := PacedEvent.make(1.0, 0, verb, actor_id)
	event[ContractVocabulary.EVENT_ID_FIELD] = "%s-%s-unstamped" % [actor_id, verb]
	event.erase(ContractVocabulary.EVENT_ACTOR_TURN_FIELD)
	return event


## #442: the motif window counts the acting body's own turns back from its
## newest one, never the clock (D-WALL), so it keeps an event exactly N turns
## back and drops the one before it.
func test_the_motif_window_keeps_n_own_turns_and_drops_the_next() -> void:
	var events: Array = []
	for turn in 5:
		events.append(PacedEvent.make(1.0, turn, "dodge", _player.actor_id))
	_submit(events)

	var window := EffectInterpreter._window_for(_player.actor_id, 2)

	assert_array(_turns_of(window)).is_equal([2, 3, 4])


func test_a_zero_turn_motif_window_keeps_only_the_newest_turn() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 0, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 1, "dodge", _player.actor_id),
		]
	)

	assert_array(_turns_of(EffectInterpreter._window_for(_player.actor_id, 0))).is_equal([1])


## `EventSink` is one global ring, so another body's events sit between this
## one's. They are left out and do not end the walk: a turn count means
## something only within one body.
func test_the_motif_window_leaves_out_other_actors_events() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 0, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 40, "strike", "enemy:interp"),
			PacedEvent.make(1.0, 1, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 41, "strike", "enemy:interp"),
			PacedEvent.make(1.0, 2, "dodge", _player.actor_id),
		]
	)

	var window := EffectInterpreter._window_for(_player.actor_id, 3)

	assert_array(_turns_of(window)).is_equal([0, 1, 2])
	for event: Dictionary in window:
		assert_str(str(event[ContractVocabulary.EVENT_ACTOR_FIELD])).is_equal(_player.actor_id)


func test_the_motif_window_anchors_on_the_maximum_actor_turn() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 5, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 9, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 7, "dodge", _player.actor_id),
		]
	)

	assert_array(_turns_of(EffectInterpreter._window_for(_player.actor_id, 3))).is_equal([9, 7])


## A body's event with no `actor_turn` has no place in a turn count, and nothing
## older than it can be placed either, so it ends the walk.
func test_a_middle_unstamped_event_ends_the_motif_window() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 4, "dodge", _player.actor_id),
			_unstamped(_player.actor_id, "dodge"),
			PacedEvent.make(1.0, 5, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 6, "dodge", _player.actor_id),
		]
	)

	var window := EffectInterpreter._window_for(_player.actor_id, 9)

	assert_array(window).has_size(3)
	assert_bool(window[0].has(ContractVocabulary.EVENT_ACTOR_TURN_FIELD)).is_false()
	assert_array(_turns_of([window[1], window[2]])).is_equal([5, 6])


## The #442 defect on the authority: a body at speed 0.5 takes 1400 ticks a
## turn, so its three dodges span 2800 ticks, which the old 2000-tick window
## trimmed to two. Counted in turns, all three are in `dodge_burst`'s window
## and the trigger fires.
func test_a_slow_bodys_three_dodges_all_land_in_the_motif_window() -> void:
	var events: Array = []
	for turn in 3:
		events.append(PacedEvent.make(0.5, turn, "dodge", _player.actor_id))
	_submit(events)
	var motif := MotifCatalog.document_for("dodge_burst")

	var window := EffectInterpreter._window_for(_player.actor_id, MotifMatcher.window_turns(motif))

	assert_array(window).has_size(3)
	assert_int(int(window[-1][ContractVocabulary.EVENT_TICKS_FIELD])).is_equal(2800)
	assert_array(MotifMatcher.evaluate(motif, window)).has_size(3)
