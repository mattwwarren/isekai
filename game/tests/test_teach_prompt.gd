extends GdUnitTestSuite

# A yielded or following body is the one moment the run offers a skill without a
# fight, and the only thing that ever said so was the absence of a health bar
# going down. The prompt is that offer, written out.
#
# What it must not do is promise a key that does nothing. Pressing T routes
# through `PlayerActor.open_conversation()`, which reaches only a persona-bearing
# `NPCSquare` inside `ConversationFlow.CONVERSATION_RANGE_PX` — so the prompt
# gates on `nearest_conversation_target()` itself rather than on the break state
# alone. A bare hostile square can yield all it likes; T can never reach it, and
# these cases are what keeps the two answers the same one.

var _arena: Arena
var _player: PlayerActor
var _npc: NPCSquare
var _prompt: TeachPrompt


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_npc = auto_free(
		TestSupport.add_npc_to_arena(
			_arena, "npc:test", Vector2(60.0, 0.0), TestSupport.make_persona("persona:0", "Vaine")
		)
	)
	_prompt = auto_free(TeachPrompt.new()) as TeachPrompt
	_prompt.player = _player
	add_child(_prompt)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_teach_prompt_shows_once_a_persona_npc_yields_in_range() -> void:
	_prompt._process(0.0)
	(
		assert_bool(_prompt.visible)
		. override_failure_message("an unbroken NPC has no skill to offer yet")
		. is_false()
	)

	_break_npc_into("persuade")
	assert_str(_npc.will_break_state).is_equal("yield")

	_prompt._process(0.0)

	assert_bool(_prompt.visible).is_true()
	(
		assert_str(_prompt.prompt_text())
		. override_failure_message("the prompt has to name who it is about")
		. contains("Vaine")
	)
	(
		assert_str(_prompt.prompt_text())
		. override_failure_message("the prompt has to name the key that acts on it")
		. contains("T")
	)


## `_is_standing_broken()` gates identically on `FOLLOW_STATE` and
## `YIELD_STATE` — every other positive-path case above only ever drives to
## `YIELD_STATE` via persuade, so this is the one that actually exercises the
## follow branch.
func test_teach_prompt_shows_once_a_persona_npc_follows_in_range() -> void:
	_prompt._process(0.0)
	(
		assert_bool(_prompt.visible)
		. override_failure_message("an unbroken NPC has no skill to offer yet")
		. is_false()
	)

	_drive_npc_follow()
	assert_str(_npc.will_break_state).is_equal("follow")

	_prompt._process(0.0)

	assert_bool(_prompt.visible).is_true()
	(
		assert_str(_prompt.prompt_text())
		. override_failure_message("the prompt has to name who it is about")
		. contains("Vaine")
	)
	(
		assert_str(_prompt.prompt_text())
		. override_failure_message("the prompt has to name the key that acts on it")
		. contains("T")
	)


func test_teach_prompt_hides_outside_conversation_range() -> void:
	_break_npc_into("persuade")
	_prompt._process(0.0)
	assert_bool(_prompt.visible).is_true()

	_npc.global_position = Vector2(ConversationFlow.CONVERSATION_RANGE_PX + 200.0, 0.0)

	_prompt._process(0.0)

	(
		assert_bool(_prompt.visible)
		. override_failure_message("out of talking range, T opens nothing and neither does this")
		. is_false()
	)


## The gate that break state alone would miss: a plain hostile square breaks
## into yield exactly like an NPC does, and `open_conversation()` can never
## reach it, so the prompt would be advertising a dead key.
func test_teach_prompt_does_not_show_for_a_persona_less_hostile_that_yields() -> void:
	_npc.global_position = Vector2(4000.0, 0.0)
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:test", Vector2(50.0, 0.0))
	)
	enemy.disposition = -0.5
	enemy.will = 1.0
	_reset_caster()

	_player.verb_controller.resolve("persuade", {"target": enemy})
	assert_str(enemy.will_break_state).is_equal("yield")

	_prompt._process(0.0)

	assert_bool(_prompt.visible).is_false()


func test_teach_prompt_does_not_show_on_flee_or_betray() -> void:
	_npc.hp = _npc.hp_max * 0.4
	_break_npc_into("intimidate")
	assert_str(_npc.will_break_state).is_equal("flee")

	_prompt._process(0.0)

	(
		assert_bool(_prompt.visible)
		. override_failure_message("a body on its way out of the room is not teaching anybody")
		. is_false()
	)

	_npc.hp = _npc.hp_max
	_npc.will_break_state = ""
	_npc.will_break_until_ms = 0
	_break_npc_into("deceive")
	assert_str(_npc.will_break_state).is_equal("betray")

	_prompt._process(0.0)

	assert_bool(_prompt.visible).is_false()


## Another gate `nearest_conversation_target()` and the break state alone both
## miss: `PlayerActor.open_conversation()` also refuses while
## `arena.turn_controller.is_combat_for()` is true, so T is a no-op the moment
## a second hostile keeps the fight open — even once this NPC has yielded.
func test_teach_prompt_hides_during_combat_even_once_an_npc_yields() -> void:
	_arena.turn_controller.enabled = true
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:hostile", Vector2(40.0, 0.0)))
	_break_npc_into("persuade")
	assert_str(_npc.will_break_state).is_equal("yield")
	_arena.turn_controller.begin_battle(_player)
	(
		assert_bool(_arena.turn_controller.is_combat_for(_player))
		. override_failure_message(
			"the hostile square has to still be fighting for this case to mean anything"
		)
		. is_true()
	)

	_prompt._process(0.0)

	(
		assert_bool(_prompt.visible)
		. override_failure_message("T is a no-op mid-battle; the prompt must not say otherwise")
		. is_false()
	)


## The prompt names a chance that ends on the run clock, the same deadline the
## authority stamped and every peer now reads against the replicated tick. The
## authority's own sweep would clear the state a frame later; this reads the
## prompt before it can, so only the clock is what hides it.
func test_teach_prompt_hides_once_the_clock_reaches_the_breaks_deadline() -> void:
	_break_npc_into("persuade")
	_prompt._process(0.0)
	assert_bool(_prompt.visible).is_true()

	_arena.turn_controller.current_tick = _npc.will_break_until_ms - 1
	_prompt._process(0.0)
	assert_bool(_prompt.visible).is_true()

	_arena.turn_controller.current_tick = _npc.will_break_until_ms
	_prompt._process(0.0)

	assert_str(_npc.will_break_state).is_equal("yield")
	(
		assert_bool(_prompt.visible)
		. override_failure_message("the lesson is gone once the yield's deadline passes")
		. is_false()
	)


## Only a standing break teaches, and the prompt reads the body's current state
## rather than the moment its deadline rose: the same live deadline offers a
## lesson while the body stands and none while it is leaving.
func test_teach_prompt_shows_only_while_the_break_is_a_standing_one() -> void:
	_npc.will_break_until_ms = _arena.now_tick() + 1000
	_npc.will_break_state = "extract"
	_prompt._process(0.0)
	(
		assert_bool(_prompt.visible)
		. override_failure_message("a body on its way out of the room is not teaching anybody")
		. is_false()
	)

	_npc.will_break_state = "follow"
	_prompt._process(0.0)

	(
		assert_bool(_prompt.visible)
		. override_failure_message("a standing break on a live deadline offers the lesson")
		. is_true()
	)


func _break_npc_into(verb: String) -> void:
	_reset_caster()
	_npc.disposition = -0.5
	_npc.will = 1.0
	_player.verb_controller.resolve(verb, {"target": _npc})


## Soothe never spends will, so following is reached by grinding disposition up
## to the threshold rather than by one tipping resolve — the same pattern
## `test_break_legibility.gd`'s `_drive_follow()` uses.
func _drive_npc_follow() -> void:
	var threshold := _player.verb_controller.social_params.follow_disposition_threshold
	_npc.disposition = 0.0
	var attempts := 0
	while _npc.disposition < threshold and attempts < 40:
		_reset_caster()
		_player.verb_controller.resolve("soothe", {"target": _npc})
		attempts += 1


func _reset_caster() -> void:
	_player.mana_component.reset()
	_player.cooldowns.clear()
