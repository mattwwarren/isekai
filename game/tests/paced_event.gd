class_name PacedEvent
extends RefCounted

## Event construction for the turn-counted motif suites. Not a test suite itself —
## gdUnit4 only collects `GdUnitTestSuite` subclasses, and `scripts/game-tests.sh`
## leaves this file out of its suite list like `test_support.gd`. It lives apart
## from `TestSupport` so that file stays under gdlint's `max-file-lines`.


## An event on a body's own `turn`, `t_ticks` from `TimelineClock.interval` at `speed` (slower
## bodies space turns further apart). Twin of oracle `tests/helpers/events.py::make_turn_event`.
static func make(
	speed: float, turn: int, verb: String, actor_id: String = "player:test"
) -> Dictionary:
	var interval := roundi(float(TimelineClock.BASE_INTERVAL_TICKS) / speed)
	var fields := {
		ContractVocabulary.EVENT_ID_FIELD: "%s-%s-%d" % [actor_id, verb, turn],
		ContractVocabulary.EVENT_VERB_FIELD: verb,
		ContractVocabulary.EVENT_TICKS_FIELD: turn * interval,
		ContractVocabulary.EVENT_ACTOR_TURN_FIELD: turn,
		ContractVocabulary.EVENT_ACTOR_FIELD: actor_id,
		ContractVocabulary.EVENT_TARGET_FIELD: "enemy:one",
	}
	return TestSupport.make_event(fields)
