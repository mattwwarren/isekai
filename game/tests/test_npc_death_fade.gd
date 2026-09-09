extends GdUnitTestSuite

## Non-player deaths leave the body long enough for feedback, then remove it;
## persona-backed bodies also get one last line through the replicated stamp.

const _KILLING_BLOW := 999.0
const _PERSONA_ID := "persona:test:death"
const _AWAY_FROM_ENEMIES := Vector2(2000.0, 0.0)

var _arena: Arena
var _enemy: EnemySquare
var _npc: NPCSquare


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:doomed", Vector2.ZERO))
	_enemy.set_physics_process(false)
	_enemy.movement_component.set_physics_process(false)
	_npc = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:%s" % _PERSONA_ID,
			_AWAY_FROM_ENEMIES,
			TestSupport.make_persona(_PERSONA_ID, "Oreni")
		)
	)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()


func test_a_dead_non_player_leaves_the_target_set_immediately() -> void:
	assert_bool(_npc.is_targetable()).is_true()
	_npc.take_damage(_KILLING_BLOW, "player:test")

	assert_bool(_npc.is_targetable()).is_false()
	assert_array(_enemy.peers()).not_contains([_npc])


func test_a_dead_non_player_fades_before_the_arena_frees_it() -> void:
	_npc.take_damage(_KILLING_BLOW, "player:test")
	await get_tree().create_timer(0.03).timeout
	var first_alpha := _npc.modulate.a
	await get_tree().create_timer(0.03).timeout
	var second_alpha := _npc.modulate.a

	assert_float(second_alpha).is_less(first_alpha)
	assert_bool(is_instance_valid(_npc)).is_true()

	await get_tree().create_timer(Arena.NPC_DEATH_FADE_MS / 1000.0).timeout
	await get_tree().physics_frame
	await get_tree().process_frame
	assert_bool(is_instance_valid(_npc)).is_false()


func test_a_persona_backed_death_shows_last_words() -> void:
	_npc.take_damage(_KILLING_BLOW, "player:test")
	for _frame in 3:
		await get_tree().process_frame

	var found := false
	for label in DamageNumbers.live_labels():
		if label.text == _npc.persona_text:
			found = true
	(
		assert_bool(found)
		. override_failure_message("a persona death should show its own line")
		. is_true()
	)


func test_last_words_use_a_separate_span_from_hit_numbers() -> void:
	var old_number_fade := DamageNumbers.feedback_params.number_fade_ms
	DamageNumbers.feedback_params.number_fade_ms = 1
	_npc.take_damage(_KILLING_BLOW, "player:test")
	for _frame in 3:
		await get_tree().process_frame
	await get_tree().create_timer(0.05).timeout

	var found := false
	for label in DamageNumbers.live_labels():
		if label.text == _npc.persona_text:
			found = true
	DamageNumbers.feedback_params.number_fade_ms = old_number_fade
	(
		assert_bool(found)
		. override_failure_message("last words should outlive the hit number")
		. is_true()
	)


func test_player_death_does_not_use_the_non_player_fade() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	assert_float(player.death_fade_ms()).is_equal(0.0)
