extends GdUnitTestSuite

# Which bodies a granted skill may change (#922). The oracle invents skills for
# a player and the boss only (#859, #869), but its `skills` table still holds
# `npc:` and `enemy:` rows from before that gate, and the oracle delivers a
# row the first time its actor's event arrives. Floor spawn ids are
# deterministic, so a row granted in an earlier run attaches to the same-id body
# in this one. `EffectInterpreter.effective_spec` is the point of application,
# so it is where the gate sits: a body outside `may_apply_skills` folds nothing,
# fires nothing, stamps nothing and floats nothing.

const PLAYER := "player:interp"
const BOSS := FloorSpawner.BOSS_ACTOR_ID
const NPC := "npc:persona:r1:0:0"
const LEGACY_ENEMY := "enemy:room:2:0:0"
## What the widening skill adds to dodge's range: large enough that a folded
## range cannot be mistaken for the base one.
const WIDENING := 240.0
## One id per kind that is neither a player nor the boss, the legacy rows'
## shapes first. The gate keys on the id string, not the body's class.
const NON_BEARER_IDS := [
	"enemy:room:2:0:0",
	"enemy:room:5:3:0",
	"enemy:miniboss:ev1",
	"npc:persona:r1:0:0",
	"actor:12345",
]


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_boss_and_a_player_still_fire_their_own_skills() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player(PLAYER))
	add_child(player)
	var boss: EnemySquare = auto_free(TestSupport.make_enemy(BOSS))
	add_child(boss)
	boss.set_physics_process(false)
	(
		assert_bool(TestSupport.grant_to(player, [TestSupport.make_shape_effect()], "skill:player"))
		. is_true()
	)
	(
		assert_bool(TestSupport.grant_to(boss, [TestSupport.make_shape_effect()], "skill:boss"))
		. is_true()
	)
	TestSupport.prime_dodge_burst(player)
	TestSupport.prime_dodge_burst(boss)
	DamageNumbers.clear()

	# The boss alone first, so the line this reads is the boss's own: the
	# positive control for the float assertion in the non-bearer case.
	var boss_event := TestSupport.resolve_dodge(boss)
	await TestSupport.advance_one_physics_frame(self)
	assert_array(boss_event["skills_fired"]).is_equal(["skill:boss"])
	assert_int(boss.skill_fire_seq).is_equal(1)
	assert_array(LedgerSupport.floating_texts()).is_not_empty()

	var player_event := TestSupport.resolve_dodge(player)
	assert_array(player_event["skills_fired"]).is_equal(["skill:player"])
	assert_int(player.skill_fire_seq).is_equal(1)


func test_a_non_player_non_boss_body_applies_no_skill() -> void:
	for actor_id: String in NON_BEARER_IDS:
		SkillLedger.clear()
		EventSink.clear()
		DamageNumbers.clear()
		var body: Actor = auto_free(_make_body(actor_id))
		add_child(body)
		body.set_physics_process(false)
		(
			assert_bool(
				(
					TestSupport
					. grant_to(
						body,
						[
							{
								"target": "verb.dodge.range",
								"op": "add",
								"value": WIDENING,
								"when": null,
								"duration": "instant",
							}
						],
						"skill:legacy"
					)
				)
			)
			. is_true()
		)
		TestSupport.prime_dodge_burst(body)
		DamageNumbers.clear()

		var base_spec: VerbSpec = body.verb_controller.verb_params.get_spec("dodge")
		var folded: Dictionary = EffectInterpreter.effective_spec(
			body, "dodge", base_spec, TestSupport.make_ctx()
		)
		(
			assert_float((folded["spec"] as VerbSpec).range)
			. override_failure_message("%s folded a skill into dodge's range" % actor_id)
			. is_equal(TestSupport.BASE_DODGE_RANGE)
		)

		var event := TestSupport.resolve_dodge(body)
		await TestSupport.advance_one_physics_frame(self)

		(
			assert_array(event["skills_fired"])
			. override_failure_message("%s listed a fired skill" % actor_id)
			. is_empty()
		)
		(
			assert_int(body.skill_fire_seq)
			. override_failure_message("%s stamped a skill fire" % actor_id)
			. is_equal(0)
		)
		(
			assert_bool(body.recent_skill_fires.is_empty())
			. override_failure_message("%s kept a skill fire in its ring" % actor_id)
			. is_true()
		)
		(
			assert_array(LedgerSupport.floating_texts())
			. override_failure_message("%s floated a skill line" % actor_id)
			. is_empty()
		)


## The oracle drops a fire whose row owner is not the event's actor, and the game
## never lists one: `SkillLedger.skills_for` scopes by actor. A pin, not a fix.
func test_no_event_lists_a_skill_its_actor_does_not_own() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player(PLAYER))
	add_child(player)
	var boss: EnemySquare = auto_free(TestSupport.make_enemy(BOSS))
	add_child(boss)
	boss.set_physics_process(false)
	var legacy: EnemySquare = auto_free(TestSupport.make_enemy(LEGACY_ENEMY))
	add_child(legacy)
	legacy.set_physics_process(false)
	var npc: NPCSquare = auto_free(TestSupport.make_npc(NPC))
	add_child(npc)
	npc.set_physics_process(false)
	(
		assert_bool(TestSupport.grant_to(player, [TestSupport.make_shape_effect()], "skill:a"))
		. is_true()
	)
	assert_bool(TestSupport.grant_to(boss, [TestSupport.make_shape_effect()], "skill:b")).is_true()
	(
		assert_bool(TestSupport.grant_to(legacy, [TestSupport.make_shape_effect()], "skill:c"))
		. is_true()
	)

	for body: Actor in [player, boss, legacy, npc]:
		for _index in 4:
			TestSupport.resolve_dodge(body)

	var events := EventSink.events()
	assert_int(events.size()).is_equal(16)
	for event: Dictionary in events:
		for skill_id: String in event["skills_fired"]:
			(
				assert_bool(SkillLedger.has_skill_for(event["actor"], skill_id))
				. override_failure_message(
					"%s listed %s, which it does not own" % [event["actor"], skill_id]
				)
				. is_true()
			)
		if event["actor"] == NPC:
			assert_array(event["skills_fired"]).is_empty()


func test_may_apply_skills_table() -> void:
	for actor_id: String in ["player:1", "player:interp", "enemy:boss"]:
		(
			assert_bool(EffectInterpreter.may_apply_skills(actor_id))
			. override_failure_message("%s should apply skills" % actor_id)
			. is_true()
		)
	for actor_id: String in [
		"player:",
		"enemy:boss:2",
		"enemy:miniboss:x",
		"enemy:room:2:0:0",
		"npc:persona:r1:0:0",
		"actor:7",
		"",
	]:
		(
			assert_bool(EffectInterpreter.may_apply_skills(actor_id))
			. override_failure_message("'%s' should not apply skills" % actor_id)
			. is_false()
		)


## An `enemy:` or `npc:` prefix picks the scene; the gate keys on the id alone.
func _make_body(actor_id: String) -> Actor:
	if actor_id.begins_with("npc:"):
		return TestSupport.make_npc(actor_id)
	return TestSupport.make_enemy(actor_id)
