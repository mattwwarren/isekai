extends GdUnitTestSuite

# The skill-fired signal (#782 R2): one floating line per skill whose effects
# applied, over the body that fired it, on every peer. "Applied" is the
# resolution reaching `_apply`, the gate the skill's mana charge and its timed
# modifiers already use, so a refused verb floats nothing and stamps nothing,
# while its Event still lists the matched skills for the oracle (D-PREDICT).
#
# The breadcrumb is a counter plus a ring, replicated (D-AUTH): a counter so two
# fires in one millisecond are two fires, and a ring so several skills on one
# verb, or several resolutions between two sync ticks, all reach the screen.

const ACTOR := "player:interp"
const WIDENING := 240.0

var _player: PlayerActor
var _opponent: EnemySquare
var _net: NetLoopback = null


## The opponent puts the caster in combat, as in `test_effect_interpreter.gd`,
## and is kept quiet (`test_hit_feedback.gd`'s `_spawn_quiet_enemy`): a strike
## of its own would float a damage number into the pool these cases read.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player(ACTOR))
	add_child(_player)
	_opponent = auto_free(TestSupport.make_enemy("enemy:interp"))
	add_child(_opponent)
	_opponent.set_physics_process(false)
	_player.global_position = Vector2.ZERO
	_opponent.global_position = Vector2(40.0, 0.0)


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_fire_floats_the_skill_name_and_effects() -> void:
	_grant(TestSupport.make_skill({"proficiency": 100.0}))
	TestSupport.prime_dodge_burst(_player)
	await _settle()
	DamageNumbers.clear()

	var event := TestSupport.resolve_dodge(_player)
	await _settle()

	assert_array(event["skills_fired"]).is_equal(["skill:test"])
	assert_int(_player.skill_fire_seq).is_equal(1)
	assert_array(LedgerSupport.floating_texts()).is_equal(
		["Tide Step: Increases dodge cooldown by 1 turn"]
	)


func test_two_skills_on_one_verb_float_one_line_each_in_ledger_order() -> void:
	_grant(_widening({"id": "skill:a", "name": "Alpha Step"}))
	_grant(_widening({"id": "skill:b", "name": "Beta Step"}))
	TestSupport.prime_dodge_burst(_player)
	await _settle()
	DamageNumbers.clear()

	var event := TestSupport.resolve_dodge(_player)
	await _settle()

	assert_array(event["skills_fired"]).is_equal(["skill:a", "skill:b"])
	assert_int(_player.skill_fire_seq).is_equal(2)
	assert_bool(_player.recent_skill_fires == PackedStringArray(["skill:a", "skill:b"])).is_true()
	assert_array(LedgerSupport.floating_texts()).is_equal(
		["Alpha Step: Increases dodge reach by 240", "Beta Step: Increases dodge reach by 240"]
	)
	var labels := DamageNumbers.live_labels()
	assert_float(labels[0].position.y - labels[1].position.y).is_equal_approx(
		DamageNumbers.feedback_params.text_row_step_px, 1.0
	)


func test_a_refused_verb_floats_nothing_and_stamps_nothing_but_the_event_still_matches() -> void:
	_grant(TestSupport.make_skill({"proficiency": 100.0}))
	TestSupport.prime_dodge_burst(_player)
	var fired := TestSupport.resolve_dodge(_player)
	assert_int(_player.skill_fire_seq).is_equal(1)
	await _settle()
	DamageNumbers.clear()

	_player.mana_component.reset()
	var next := _player.verb_controller.resolve("dodge", {})
	await _settle()

	assert_array(fired["skills_fired"]).is_equal(["skill:test"])
	assert_str(next["outcome"]).is_equal("fail")
	assert_int(_player.skill_fire_seq).is_equal(1)
	assert_int(_player.recent_skill_fires.size()).is_equal(1)
	assert_array(LedgerSupport.floating_texts()).is_empty()
	# The Event keeps the oracle's "matched" semantic: pre-gate, unchanged.
	assert_array(next["skills_fired"]).is_equal(["skill:test"])


func test_effective_spec_alone_stamps_no_breadcrumb() -> void:
	_grant(TestSupport.make_skill({"proficiency": 100.0}))
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	assert_array(interpreted["fired_skill_ids"]).is_equal(["skill:test"])
	assert_int(_player.skill_fire_seq).is_equal(0)
	assert_bool(_player.recent_skill_fires.is_empty()).is_true()


func test_no_fire_floats_nothing() -> void:
	_grant(TestSupport.make_skill({"proficiency": 100.0}))

	var event := TestSupport.resolve_dodge(_player)
	await _settle()

	assert_array(event["skills_fired"]).is_empty()
	assert_int(_player.skill_fire_seq).is_equal(0)
	assert_array(LedgerSupport.floating_texts()).is_empty()


## The old breadcrumb was a millisecond stamp, so a second fire inside the same
## millisecond changed nothing a diff could see.
func test_two_fires_in_one_frame_are_both_drawn() -> void:
	_grant(_widening({}))
	TestSupport.prime_dodge_burst(_player)
	await _settle()
	DamageNumbers.clear()

	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	await _settle()

	assert_int(_player.skill_fire_seq).is_equal(2)
	assert_array(LedgerSupport.floating_texts()).is_equal(
		["Tide Step: Increases dodge reach by 240", "Tide Step: Increases dodge reach by 240"]
	)


func test_a_late_joiner_does_not_replay_an_old_fire() -> void:
	_grant(TestSupport.make_skill({"id": "skill:held", "proficiency": 100.0}), "player:late")
	var late: PlayerActor = auto_free(TestSupport.make_player("player:late"))
	late.skill_fire_seq = 3
	late.recent_skill_fires = PackedStringArray(["skill:held", "skill:held", "skill:held"])
	add_child(late)
	await _settle()

	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_a_ring_entry_naming_an_unheld_skill_floats_nothing() -> void:
	await _settle()

	EffectInterpreter.stamp_applied(_player, ["skill:gone"])
	await _settle()

	assert_int(_player.skill_fire_seq).is_equal(1)
	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_stamp_applied_trims_the_ring_to_its_size() -> void:
	var ids: Array = []
	for index: int in 10:
		ids.append("skill:%d" % index)

	EffectInterpreter.stamp_applied(_player, ids)

	assert_int(EffectInterpreter.FIRE_RING_SIZE).is_equal(8)
	assert_int(_player.skill_fire_seq).is_equal(10)
	assert_int(_player.recent_skill_fires.size()).is_equal(EffectInterpreter.FIRE_RING_SIZE)
	assert_array(Array(_player.recent_skill_fires)).is_equal(ids.slice(2))


## D-AUTH: the stamp is written on the authority, and both fields reach a remote
## peer, whose own feedback component sees the new count. Stamped directly
## rather than through a resolve: the server arena's turn clock may refuse one.
func test_a_remote_peer_sees_the_fire() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	if client_actor == null:
		return
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)

	EffectInterpreter.stamp_applied(server_actor, ["skill:test"])
	var expected := server_actor.skill_fire_seq
	await _net.pump_until(func() -> bool: return client_actor.skill_fire_seq == expected)
	await _settle()

	assert_int(client_actor.skill_fire_seq).is_equal(1)
	assert_array(Array(client_actor.recent_skill_fires)).is_equal(["skill:test"])
	assert_int(client_actor.hit_feedback_component._prev_skill_fire_seq).is_equal(expected)


func _grant(skill: Dictionary, actor_id := ACTOR) -> void:
	assert_bool(SkillLedger.apply_grant(actor_id, skill)).is_true()


func _widening(overrides: Dictionary) -> Dictionary:
	return (
		TestSupport
		. make_effect_skill(
			[
				{
					"target": "verb.dodge.range",
					"op": "add",
					"value": WIDENING,
					"when": null,
					"duration": "instant",
				}
			],
			overrides
		)
	)


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
