class_name LedgerSupport
extends RefCounted

## Ledger and downed-panel setup a suite shares: `grant_skill` puts one skill at
## a stated proficiency on an actor's ledger, `proficiency_of` reads it back,
## and `PanelRecorder` collects every `panel_resolved` frame the game submits.
## Not a test suite itself; `scripts/game-tests.sh` excludes it. Lives apart
## from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`.


## Grants `skill_id` to `actor_id` at `proficiency` and asserts the grant landed.
## Takes the calling suite for the reason `TestSupport.down_player` does: the
## assertion methods are instance methods on `GdUnitTestSuite`.
static func grant_skill(
	suite: GdUnitTestSuite, actor_id: String, skill_id: String, proficiency: float
) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	suite.assert_bool(SkillLedger.apply_grant(actor_id, skill)).is_true()


## `actor_id`'s proficiency in `skill_id` as the ledger holds it, or -1.0 when
## the actor does not hold the skill.
static func proficiency_of(actor_id: String, skill_id: String) -> float:
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		if str(skill["id"]) == skill_id:
			return float(skill["proficiency"])
	return -1.0


## Appends every `panel_resolved` payload `EventSink` submits to the array it was
## built over. An object with a stable method rather than a bare
## `connect(frames.append)`, which Godot cannot disconnect: `EventSink` is an
## autoload, so `detach()` in `after_test` is what keeps one suite's recorder
## out of the next.
class PanelRecorder:
	var _frames: Array

	func _init(frames: Array) -> void:
		_frames = frames

	func attach() -> void:
		EventSink.panel_resolved_submitted.connect(_record)

	func detach() -> void:
		if EventSink.panel_resolved_submitted.is_connected(_record):
			EventSink.panel_resolved_submitted.disconnect(_record)

	func _record(payload: Dictionary) -> void:
		_frames.append(payload)
