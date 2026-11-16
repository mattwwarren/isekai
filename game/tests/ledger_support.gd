class_name LedgerSupport
extends RefCounted

## Ledger, downed-panel and floating-text setup a suite shares:
## - `grant_skill` puts one skill at a stated proficiency on an actor's ledger,
##   and `grant_many` puts a numbered batch of distinct skills there.
## - `proficiency_of` and `skill_of` read a held skill back.
## - `PanelRecorder` collects every `panel_resolved` frame the game submits.
## - `floating_texts` reads the `DamageNumbers` pool: the text of every live
##   floating label, damage numbers, rested lines, skill fire lines and skill
##   notices alike.
## Not a test suite itself; `scripts/game-tests.sh` excludes it. Lives apart
## from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`.

## The proficiencies `grant_many` cycles through: each one pins a displayed
## percent that rounding could get wrong (0.4 to 0%, 24.6 to 25%, 74.5 to 75%,
## 90.5 to 91%) or a step boundary (50, 100).
const MANY_PROFICIENCIES := [0.4, 24.6, 50.0, 74.5, 90.5, 100.0]
const FUSE_ELDER_ID := "skill:tide-step"
const FUSE_YOUNGER_ID := "skill:answering-cut"


## An export-shaped ledger document (the recorded-export shape `FullRunLedger`
## reads, RFC 0016 T1) built from `skills` and `motifs`. Each entry takes its
## `id` and `motif_id` from the skill's own `id` and `trigger`, and its entry
## proficiency from `proficiencies[id]` (default 0.0), so a test can make the
## entry and the embedded proficiency differ. Every motif is `active`.
static func ledger_doc(
	skills: Array, motifs: Array = [], proficiencies: Dictionary = {}
) -> Dictionary:
	var entries: Array = []
	for skill: Dictionary in skills:
		(
			entries
			. append(
				{
					"id": str(skill["id"]),
					"motif_id": str(skill["trigger"]),
					"granted_at": "test",
					"proficiency": float(proficiencies.get(str(skill["id"]), 0.0)),
					"skill": skill,
				}
			)
		)
	var mined: Array = []
	for motif: Dictionary in motifs:
		mined.append({"motif_id": str(motif["id"]), "status": "active", "document": motif})
	return {
		"actor": "player:test",
		"exported_at": "test",
		"source": "synthetic",
		"skills": entries,
		"mined_motifs": mined,
	}


## Grants `skill_id` to `actor_id` at `proficiency` and asserts the grant landed.
## Takes the calling suite for the reason `TestSupport.down_player` does: the
## assertion methods are instance methods on `GdUnitTestSuite`.
## `skill_name`, when given, is the display name the ledger shows for the skill
## (the downed result names a skill payment by it, #988); empty keeps the grant
## exactly as it was.
static func grant_skill(
	suite: GdUnitTestSuite, actor_id: String, skill_id: String, proficiency: float, skill_name := ""
) -> void:
	var overrides := {"id": skill_id, "proficiency": proficiency}
	if not skill_name.is_empty():
		overrides["name"] = skill_name
	var skill := TestSupport.make_skill(overrides)
	suite.assert_bool(SkillLedger.apply_grant(actor_id, skill)).is_true()


## The Build screen opened for `player`, with two frames flushed so its rows exist (hoisted from
## `test_build_screen_skills.gd` for RFC 0018 B2). Callers `await` it.
static func open_build_screen(suite: GdUnitTestSuite, player: PlayerActor) -> BuildScreen:
	var screen := player.screens.build_screen()
	screen.open()
	await suite.get_tree().process_frame
	await suite.get_tree().process_frame
	return screen


## The set-up three placement suites repeat (RFC 0017 B2): `level_ups` awards on
## `arena`'s ledger for `actor_id`, then `layer` stored as the body's reported layer
## (`{}` stores the zero baseline). Connecting the link is the caller's own
## `LinkSupport.connect_oracle_link()`.
static func award_and_store_baseline(
	arena: Arena, actor_id: String, level_ups := 1, layer := {}
) -> void:
	for _i in level_ups:
		AttributePoints.award(arena.run_state.attribute_points, actor_id)
	PlacedLayer.store(arena.run_state.placed_layers, actor_id, layer)


## The text of the label at `path` under a build row, or a marker when it is missing.
static func row_text(row: Control, path: String) -> String:
	var label := row.get_node_or_null(path) as Label
	return "<missing %s>" % path if label == null else label.text


## A fused child of `elder_id` then `younger_id` (RFC 0015 B6). Its lineage is
## the elder's own lineage (`elder_lineage`, empty for a root elder) followed by
## both parents, elder second-to-last, which is the contract rule
## `[...elder.lineage, elder.id, younger.id]`, so the fuse reading holds.
## Defaults to `skill:undertow` / `Undertow`; `overrides` replaces any field.
static func fused_child(
	elder_id: String, younger_id: String, elder_lineage: Array = [], overrides := {}
) -> Dictionary:
	var lineage := elder_lineage.duplicate()
	lineage.append_array([elder_id, younger_id])
	var fields := {
		"id": "skill:undertow",
		"name": "Undertow",
		"lineage": lineage,
	}
	for key in overrides:
		fields[key] = overrides[key]
	return TestSupport.make_skill(fields)


## Puts `player` downed under a roomy ceiling and opens its downed panel at the
## 1152x648 floor size, laid out once (#988). The shared form of the private
## `_downed_panel` the let-go and keep-touch suites keep their own copies of.
static func open_downed_panel(
	suite: GdUnitTestSuite, player: PlayerActor, ceiling := TestSupport.ROOMY_CEILING
) -> DownedPanel:
	TestSupport.down_player(suite, player, ceiling)
	var panel := player.screens.downed_panel()
	panel.size = Vector2(1152.0, 648.0)
	panel._process(0.0)
	return panel


## Seeds `actor_id`'s keep slots: `held` kept, `unlocked` or not, the next buy at
## `price` (#988). The shared form of the let-go suite's private `_store_slots`.
static func seed_slots(
	arena: Arena, actor_id: String, held: int, unlocked: bool, price: float
) -> void:
	RunSlots.store(
		arena.run_state.body_slots,
		actor_id,
		{RunSlots.HELD_KEY: held, RunSlots.UNLOCKED_KEY: unlocked, RunSlots.NEXT_PRICE_KEY: price}
	)


## Grants `count` distinct skills to `actor_id`: `skill:s00` named `Skill 00`,
## and so on, each adding `index + 1` to dodge's range so every effects line
## differs, at the proficiencies `MANY_PROFICIENCIES` cycles through. Asserts
## every grant landed and returns the granted ledger entries in ledger order.
static func grant_many(suite: GdUnitTestSuite, actor_id: String, count: int) -> Array:
	var ids: Array[String] = []
	for index: int in count:
		var skill_id := "skill:s%02d" % index
		var skill := (
			TestSupport
			. make_effect_skill(
				[
					{
						"target": "verb.dodge.range",
						"op": "add",
						"value": float(index + 1),
						"when": null,
						"duration": "instant",
					}
				],
				{
					"id": skill_id,
					"name": "Skill %02d" % index,
					"proficiency": MANY_PROFICIENCIES[index % MANY_PROFICIENCIES.size()],
				}
			)
		)
		suite.assert_bool(SkillLedger.apply_grant(actor_id, skill)).is_true()
		ids.append(skill_id)
	var granted: Array = []
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		if ids.has(str(skill["id"])):
			granted.append(skill)
	return granted


## `actor_id`'s proficiency in `skill_id` as the ledger holds it, or -1.0 when
## the actor does not hold the skill.
static func proficiency_of(actor_id: String, skill_id: String) -> float:
	var skill := skill_of(actor_id, skill_id)
	return -1.0 if skill.is_empty() else float(skill["proficiency"])


## `actor_id`'s ledger entry for `skill_id`, or `{}` when the actor does not
## hold the skill.
static func skill_of(actor_id: String, skill_id: String) -> Dictionary:
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		if str(skill["id"]) == skill_id:
			return skill
	return {}


## The text of every live `DamageNumbers` label, in pool order (oldest first).
static func floating_texts() -> Array:
	var texts: Array = []
	for label in DamageNumbers.live_labels():
		texts.append(label.text)
	return texts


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
