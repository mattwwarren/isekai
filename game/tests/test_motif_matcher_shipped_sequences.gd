extends GdUnitTestSuite

# Every shipped sequence, social and frequency motif fires on the play its name
# describes, read from `MotifCatalog` rather than a hand copy. The game-side
# mirror of `test_shipped_motifs_match_intended_sequences.py`.
#
# Gaps and spans count the acting body's own turns, so each case runs for a body
# at speed 1.0 and at speed 0.5, where one turn is twice as many ticks
# (`TimelineClock.interval`). The window `EffectInterpreter._window_for` trims
# to is derived from those same turn counts (`MotifMatcher.window_turns`) and
# counts the body's own turns too, so a pattern at its full gap or span still
# fits at any speed (#442). The cases below call `MotifMatcher.evaluate` on the
# window as given, and the `_through_the_window` cases submit the same play to
# `EventSink` and read it back through `_window_for`, where the trim happens.

const STEP_MOTIFS := [
	"dodge_then_strike",
	"parry_then_strike",
	"sneak_observe",
	"observe_then_intimidate",
	"observe_then_persuade",
	"deceive_after_soothe",
]
const SPEEDS := [1.0, 0.5]


const ACTOR := "player:test"


func before_test() -> void:
	EventSink.clear()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _act(speed: float, turn: int, verb: String) -> Dictionary:
	return TestSupport.paced_event(speed, turn, verb, ACTOR)


## Submits `events` to the ring and matches the motif against what
## `_window_for` trims back out of it, the path the authority takes.
func _fires_through_the_window(motif_id: String, events: Array) -> bool:
	EventSink.clear()
	for event: Dictionary in events:
		assert_bool(EventSink.submit(event)).is_true()
	var motif := MotifCatalog.document_for(motif_id)
	var window := EffectInterpreter._window_for(ACTOR, MotifMatcher.window_turns(motif))
	return not MotifMatcher.evaluate(motif, window).is_empty()


func _fires(motif_id: String, window: Array) -> bool:
	return not MotifMatcher.evaluate(MotifCatalog.document_for(motif_id), window).is_empty()


func _steps(motif_id: String) -> Array:
	var steps: Array = MotifCatalog.document_for(motif_id)["pattern"]["steps"]
	return [str(steps[0]["verb"]), str(steps[1]["verb"])]


func _gap(motif_id: String) -> int:
	return int(MotifCatalog.document_for(motif_id)["pattern"]["max_gap_turns"])


func test_every_step_motif_fires_on_the_second_step_the_very_next_turn() -> void:
	for motif_id: String in STEP_MOTIFS:
		var verbs := _steps(motif_id)
		for speed: float in SPEEDS:
			(
				assert_bool(_fires(motif_id, [_act(speed, 0, verbs[0]), _act(speed, 1, verbs[1])]))
				. override_failure_message("%s at speed %s, next turn" % [motif_id, speed])
				. is_true()
			)


func test_every_step_motif_fires_with_the_second_step_at_exactly_the_gap() -> void:
	for motif_id: String in STEP_MOTIFS:
		var verbs := _steps(motif_id)
		var gap := _gap(motif_id)
		for speed: float in SPEEDS:
			(
				assert_bool(
					_fires(motif_id, [_act(speed, 0, verbs[0]), _act(speed, gap, verbs[1])])
				)
				. override_failure_message("%s at speed %s, %d turns" % [motif_id, speed, gap])
				. is_true()
			)


func test_no_step_motif_fires_one_turn_past_the_gap() -> void:
	for motif_id: String in STEP_MOTIFS:
		var verbs := _steps(motif_id)
		var past := _gap(motif_id) + 1
		for speed: float in SPEEDS:
			(
				assert_bool(
					_fires(motif_id, [_act(speed, 0, verbs[0]), _act(speed, past, verbs[1])])
				)
				. override_failure_message("%s at speed %s, %d turns" % [motif_id, speed, past])
				. is_false()
			)


func test_dodge_burst_fires_on_consecutive_dodges() -> void:
	for speed: float in SPEEDS:
		var window := [_act(speed, 0, "dodge"), _act(speed, 1, "dodge"), _act(speed, 2, "dodge")]
		(
			assert_bool(_fires("dodge_burst", window))
			. override_failure_message("dodge_burst at speed %s" % speed)
			. is_true()
		)


func test_dodge_burst_fires_with_the_oldest_dodge_at_exactly_the_span() -> void:
	var span := int(MotifCatalog.document_for("dodge_burst")["pattern"]["span_turns"])
	for speed: float in SPEEDS:
		var window := [
			_act(speed, 0, "dodge"), _act(speed, span - 1, "dodge"), _act(speed, span, "dodge")
		]
		(
			assert_bool(_fires("dodge_burst", window))
			. override_failure_message("dodge_burst at speed %s, %d turns" % [speed, span])
			. is_true()
		)


func test_dodge_burst_does_not_fire_with_the_oldest_dodge_one_turn_past_the_span() -> void:
	var span := int(MotifCatalog.document_for("dodge_burst")["pattern"]["span_turns"])
	for speed: float in SPEEDS:
		var window := [
			_act(speed, 0, "dodge"), _act(speed, span, "dodge"), _act(speed, span + 1, "dodge")
		]
		(
			assert_bool(_fires("dodge_burst", window))
			. override_failure_message("dodge_burst at speed %s, %d turns" % [speed, span + 1])
			. is_false()
		)


## The #442 acceptance case on the authority: at speed 0.5 a turn is 1400
## ticks, so a full-span burst spans 4200 ticks (the old authored window was
## 2000) and deceive_after_soothe's nine-turn gap spans 12600 (the old window
## was 12000). Both used to be trimmed away before the matcher saw them.
func test_a_slow_bodys_dodge_burst_at_its_full_span_fires_through_the_window() -> void:
	var span := int(MotifCatalog.document_for("dodge_burst")["pattern"]["span_turns"])
	var events := [_act(0.5, 0, "dodge"), _act(0.5, span - 1, "dodge"), _act(0.5, span, "dodge")]

	assert_bool(_fires_through_the_window("dodge_burst", events)).is_true()


func test_every_step_motif_at_its_full_gap_fires_through_the_window_at_every_speed() -> void:
	for motif_id: String in STEP_MOTIFS:
		var verbs := _steps(motif_id)
		var gap := _gap(motif_id)
		for speed: float in SPEEDS:
			var events := [_act(speed, 0, verbs[0]), _act(speed, gap, verbs[1])]
			(
				assert_bool(_fires_through_the_window(motif_id, events))
				. override_failure_message("%s at speed %s, %d turns" % [motif_id, speed, gap])
				. is_true()
			)


func test_no_step_motif_one_turn_past_its_gap_fires_through_the_window() -> void:
	for motif_id: String in STEP_MOTIFS:
		var verbs := _steps(motif_id)
		var past := _gap(motif_id) + 1
		for speed: float in SPEEDS:
			var events := [_act(speed, 0, verbs[0]), _act(speed, past, verbs[1])]
			(
				assert_bool(_fires_through_the_window(motif_id, events))
				. override_failure_message("%s at speed %s, %d turns" % [motif_id, speed, past])
				. is_false()
			)
