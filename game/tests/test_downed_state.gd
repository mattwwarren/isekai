extends GdUnitTestSuite

# D-DOWNED as B1 builds it (#257), narrowed by D-BRAVEST (#486): HP reaching
# zero downs a *player* instead of killing it, and that player answers from the
# downed panel (B2, #258), which `test_downed_panel.gd` covers option by option.
# Every other body has no downed state: a hostile or NPC emptied of HP dies at
# the blow, down the untouched D-DEATH path, in the same frame. The arena's own
# `turn_index` still counts decisions — a verb in `TurnBasedCombat.TURN_ACTIONS`,
# a committed board step, or one `PlayerActor.TURN_MOVE_STEP_PX` of
# out-of-combat walking advances it — but no death waits on it any more.

## Far past any fixture's `hp_max`, so a single call is always the emptying blow.
const _KILLING_BLOW := 999.0
## Inside strike reach of a player standing at the origin.
const _IN_STRIKE_REACH := Vector2(30.0, 0.0)
## Inside observe reach, outside strike reach.
const _IN_OBSERVE_REACH := Vector2(120.0, 0.0)
## Past every targeted verb's reach, so a battle never starts.
const _OUT_OF_REACH := Vector2(2000.0, 0.0)
## A quarter of `TURN_MOVE_STEP_PX`: walking is several short frames, never one
## jump, so the accumulator is what is being read rather than a single delta.
const _WALK_STRIDE_PX := 8.0
const _PRESS_ACTIONS: Array[String] = ["strike", "observe", "move_left"]

var _arena: Arena
var _player: PlayerActor
var _downed: Array = []
var _deaths: Array = []
var _panel_frames: Array = []


func before_test() -> void:
	EventSink.clear()
	_downed = []
	_deaths = []
	_panel_frames = []
	EventSink.downed_submitted.connect(_record_downed)
	EventSink.death_submitted.connect(_record_death)
	EventSink.panel_resolved_submitted.connect(_record_panel)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	for action: String in _PRESS_ACTIONS:
		Input.action_release(action)
	EventSink.downed_submitted.disconnect(_record_downed)
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## The issue's own worked scenario, in the one shape that can hide a bug: the
## hostile is the player's only opponent in reach, so combat ends with the very
## blow that kills it. That blow still spends the turn — the decision is judged
## by the state it was taken in — and the hostile is dead at the blow itself
## (D-BRAVEST: hostiles have no downed state), with its defeat already credited.
## A board's worth of walking afterwards changes nothing.
func test_a_hostile_killed_at_the_blow_dies_at_once() -> void:
	_arena.turn_controller.enabled = true
	var enemy := _add_enemy("enemy:only", _IN_STRIKE_REACH)
	enemy.hp = 1.0
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()
	var before := _arena.turn_index
	var defeat_key := "%d:%s" % [_arena.floor_index, enemy.actor_id]

	_player.verb_controller.resolve("strike", {"target": enemy})

	(
		assert_bool(enemy.is_downed)
		. override_failure_message("the emptying strike downed a hostile")
		. is_false()
	)
	(
		assert_bool(_is_dying(enemy))
		. override_failure_message("the hostile did not die at the blow")
		. is_true()
	)
	(
		assert_int(_arena.turn_index)
		. override_failure_message("the blow that killed the last hostile did not spend the turn")
		. is_equal(before + 1)
	)
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	(
		assert_bool(_arena.run_state.defeated_actor_ids.has(defeat_key))
		. override_failure_message("the kill was not credited in the frame of the blow")
		. is_true()
	)
	assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, enemy.actor_id)).is_true()

	_walk(_player, PlayerActor.TURN_MOVE_STEP_PX)

	assert_int(_arena.turn_index).is_equal(before + 2)
	assert_bool(enemy.is_downed).is_false()
	assert_bool(_is_dying(enemy)).is_true()
	assert_int(_arena.game_over._dying_non_players.count(enemy)).is_equal(1)


## `crouch` and `sneak` are free, cooldown-less stances outside `TURN_ACTIONS`;
## a counter they could drive would be one a player can spin at RPC frequency.
func test_crouch_and_sneak_spam_never_advances_turn_index() -> void:
	var before := _arena.turn_index

	for _press: int in 10:
		_player.verb_controller.resolve("crouch", {})
		_player.verb_controller.resolve("sneak", {})

	assert_int(_arena.turn_index).is_equal(before)


## `block` is a `TURN_ACTIONS` member with no cooldown whose mana cost D-MANA
## waives out of combat. Under the turn clock, each resolution is its own turn
## both out of combat and in combat — the relevant clock moves once for it.
func test_block_spam_advances_turn_index_outside_and_inside_combat() -> void:
	_arena.turn_controller.enabled = true
	var enemy := _add_enemy("enemy:far", _OUT_OF_REACH)
	var before := _arena.turn_index

	for _press: int in 10:
		_player.verb_controller.resolve("block", {})

	assert_int(_arena.turn_index).is_equal(before + 10)

	enemy.global_position = _IN_OBSERVE_REACH
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()
	_player.verb_controller.resolve("block", {})
	var battle_turn := _arena.turn_controller.turn_index
	_player.verb_controller.resolve("block", {})

	assert_int(_arena.turn_index).is_equal(before + 12)
	(
		assert_int(_arena.turn_controller.turn_index)
		. override_failure_message("the arena clock ran ahead of the battle's own turns")
		. is_equal(battle_turn + 1)
	)


## No decision falls a downed player through. A downed player waits on their own
## press, however many decisions somebody else takes.
func test_player_a_never_falls_through_a_downed_player_b() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:b"))
	other.owner_peer_id = 2
	_arena.actors.add_child(other, true)
	other.global_position = _IN_OBSERVE_REACH

	other.take_damage(_KILLING_BLOW, "enemy:x")
	TestSupport.resolve_turn_consuming_decisions(_arena, other, 3)

	assert_bool(other.is_downed).is_true()
	(
		assert_bool(other.is_dead)
		. override_failure_message("another player's decisions fell a downed player through")
		. is_false()
	)


## B1's "any fresh press is the default death" is gone: a press that names no
## option, held or fresh, is not an answer. Only a key the downed panel maps to
## an option resolves that option, through the real input pipeline.
func test_a_downed_players_unmapped_press_does_nothing_and_a_mapped_one_resolves() -> void:
	Input.action_press("strike")
	await TestSupport.advance_one_physics_frame(self)
	await TestSupport.advance_one_physics_frame(self)

	_player.take_damage(_KILLING_BLOW, "enemy:x")
	var ceiling := _player.hp_max
	await TestSupport.advance_one_physics_frame(self)
	Input.action_release("strike")
	await TestSupport.advance_one_physics_frame(self)
	Input.action_press("observe")
	await TestSupport.advance_one_physics_frame(self)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_player.is_downed).is_true()
	(
		assert_bool(_player.is_dead)
		. override_failure_message("a press that names no option fell the downed player through")
		. is_false()
	)
	assert_float(_player.hp_max).is_equal_approx(ceiling, 0.001)
	assert_array(_panel_frames).is_empty()

	var call_out := InputEventKey.new()
	call_out.pressed = true
	call_out.physical_keycode = KEY_1 + DownedResolver.OPTIONS.find("call_out")
	get_viewport().push_input(call_out)

	(
		assert_int(_panel_frames.size())
		. override_failure_message("the panel's mapped key did not resolve its option")
		. is_equal(1)
	)
	if _panel_frames.is_empty():
		return
	assert_str(str(_panel_frames[0]["option"])).is_equal("call_out")
	var cost := DownedResolver.cost_for("call_out", _player.downed_panel_params)
	assert_float(_player.hp_max).is_equal_approx(ceiling - cost, 0.001)


## No latch: a request naming someone else's body is refused outright, and a
## repeat after the spend that left nothing payable finds a body that is no
## longer downed and does nothing — one death, one panel frame.
func test_a_duplicate_downed_request_is_a_no_op() -> void:
	var params := _player.downed_panel_params
	for option: String in DownedResolver.OPTIONS:
		params.set("%s_cost" % option, 10.0)
	_player.hp_max = 15.0
	_player.take_damage(_KILLING_BLOW, "enemy:x")

	_arena.turn_controller.request_downed_action("player:someone-else", "call_out")
	assert_bool(_player.is_downed).is_true()

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")
	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_bool(_player.is_dead).is_true()
	assert_int(_panel_frames.size()).is_equal(1)
	(
		assert_int(_arena.game_over._dying_players.size())
		. override_failure_message("a duplicate request opened a second death")
		. is_equal(1)
	)


## A hostile killed while a board step resolves and one killed while a verb
## resolves die the same way: at the blow, inside their own decision, and
## neither was ever downed. Three hostiles keep the fight open so both paths
## stay on the battle clock.
func test_a_board_step_kill_and_a_verb_kill_both_die_at_the_blow() -> void:
	_arena.turn_controller.enabled = true
	var by_step := _add_enemy("enemy:step", _IN_OBSERVE_REACH)
	var by_verb := _add_enemy("enemy:verb", Vector2(0.0, 120.0))
	var keeper := _add_enemy("enemy:keeper", Vector2(-120.0, 0.0))

	_kill_during(
		by_step,
		func() -> void:
			(
				assert_bool(_arena.turn_controller.request_player_move_step(_player, Vector2.UP))
				. is_true()
			)
	)
	(
		assert_bool(_is_dying(by_step))
		. override_failure_message("the step-killed hostile did not die inside its own decision")
		. is_true()
	)
	assert_bool(by_step.is_downed).is_false()
	_kill_during(
		by_verb, func() -> void: _player.verb_controller.resolve("observe", {"target": keeper})
	)

	(
		assert_bool(_is_dying(by_verb))
		. override_failure_message("the verb-killed hostile did not die inside its own decision")
		. is_true()
	)
	assert_bool(by_verb.is_downed).is_false()
	assert_bool(_is_dying(keeper)).is_false()


## Outside a fight the clock is distance, but a kill never waits on it: the
## hostile is dead before any walking, and a stride or a full step of it after
## the blow changes nothing.
func test_a_hostile_killed_out_of_combat_is_dead_before_any_walking() -> void:
	var enemy := _add_enemy("enemy:walked-off", _IN_STRIKE_REACH)
	enemy.hp = 1.0
	_player.verb_controller.resolve("strike", {"target": enemy})

	assert_bool(enemy.is_downed).is_false()
	(
		assert_bool(_is_dying(enemy))
		. override_failure_message("an out-of-combat kill waited on walking to die")
		. is_true()
	)

	_walk(_player, _WALK_STRIDE_PX)
	_walk(_player, PlayerActor.TURN_MOVE_STEP_PX)

	assert_bool(enemy.is_downed).is_false()
	assert_bool(_is_dying(enemy)).is_true()
	assert_int(_arena.game_over._dying_non_players.count(enemy)).is_equal(1)


## A persona body reports exactly one frame when it falls: the ordinary `death`,
## at the blow, with no decision in between and no `downed` frame before it. A
## non-player is never counted on the downing ledger either (D-RATCHET counts
## players only).
func test_a_persona_npc_killed_reports_one_death_frame_at_the_blow_and_no_downed_frame() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:persona:4:0",
			_IN_OBSERVE_REACH,
			TestSupport.make_persona("persona:4:0", "Oreni")
		)
	)

	npc.take_damage(_KILLING_BLOW, "player:test")

	(
		assert_array(_downed)
		. override_failure_message("a persona NPC reported a downed frame")
		. is_empty()
	)
	(
		assert_int(_deaths.size())
		. override_failure_message("the persona NPC's death did not leave at the blow")
		. is_equal(1)
	)
	var death: Dictionary = _deaths[0]
	assert_str(str(death["killer"])).is_equal("player:test")
	assert_str(str(death["actor"])).is_equal(npc.actor_id)
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_DEATH, death)).is_empty()
	var death_frame := {"type": ContractLinkChecks.TYPE_DEATH, "seq": 1, "payload": death}
	assert_array(ContractLoader.validate("link_message", death_frame)).is_empty()
	assert_int(_arena.run_state.downing_count(npc.actor_id)).is_equal(0)
	assert_bool(_arena.run_state.downing_counts.is_empty()).is_true()


## `should_pause_enemy()` stops pausing a hostile the moment its hp is gone, and
## `_maybe_intimidate_on_first_aggro` has no hp guard of its own, so the dead
## body's own `tick()` is what has to hold it for the fade: no step, no tell, no
## blow, and no first-aggro intimidate — the player stands inside intimidate
## range and the body has not yet intimidated anyone.
func test_a_dead_hostile_is_inert_for_the_fade() -> void:
	var enemy := _add_enemy("enemy:mid-swing", _IN_STRIKE_REACH)
	enemy.begin_telegraph(0, _player)
	var progress_at_death := enemy.telegraph_progress()
	var state_at_death := enemy.state
	assert_bool(enemy._has_intimidated).is_false()
	enemy.take_damage(_KILLING_BLOW, "player:test")
	var position_at_death := enemy.global_position
	var player_hp := _player.hp
	var player_will := _player.will
	EventSink.clear()

	var span_s := enemy.telegraph_params.ms_for_tier(0) / 1000.0
	for _frame: int in 10:
		enemy.tick(span_s)

	assert_vector(enemy.global_position).is_equal(position_at_death)
	assert_int(enemy.state).is_equal(state_at_death)
	assert_float(enemy.telegraph_progress()).is_equal_approx(progress_at_death, 0.001)
	assert_float(_player.hp).is_equal_approx(player_hp, 0.001)
	assert_float(_player.will).is_equal_approx(player_will, 0.001)
	(
		assert_array(EventSink.events())
		. override_failure_message("a dead hostile submitted an Event")
		. is_empty()
	)
	(
		assert_bool(enemy._has_intimidated)
		. override_failure_message("a dead hostile spent its first-aggro intimidate")
		. is_false()
	)
	assert_bool(enemy.is_downed).is_false()


## `can_open_conversation()` reads `is_combat_for()`, which reads false for a
## downed player — so without its own gate a downed body would unlock the very
## prompt it must not see. `TeachPrompt` reads the same function.
func test_a_downed_player_cannot_open_a_conversation() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena, "npc:test", Vector2(60.0, 0.0), TestSupport.make_persona("persona:0", "Vaine")
		)
	)
	var prompt: TeachPrompt = auto_free(TeachPrompt.new()) as TeachPrompt
	prompt.player = _player
	add_child(prompt)
	npc.disposition = -0.5
	npc.will = 1.0
	_player.mana_component.reset()
	_player.verb_controller.resolve("persuade", {"target": npc})
	prompt._process(0.0)
	assert_bool(_player.can_open_conversation()).is_true()
	assert_bool(prompt.visible).is_true()

	_player.take_damage(_KILLING_BLOW, "enemy:x")
	prompt._process(0.0)

	(
		assert_bool(_player.can_open_conversation())
		. override_failure_message("a downed player could still open a conversation")
		. is_false()
	)
	assert_bool(prompt.visible).is_false()


## The chokepoint every caller reaches, the bot harness included.
func test_a_downed_players_battle_action_is_a_no_op() -> void:
	var enemy := _add_enemy("enemy:untouched", _IN_STRIKE_REACH)
	var enemy_hp := enemy.hp
	_player.take_damage(_KILLING_BLOW, "enemy:x")
	EventSink.clear()

	_player.request_battle_action("strike", enemy)

	assert_float(enemy.hp).is_equal_approx(enemy_hp, 0.001)
	assert_array(EventSink.events()).is_empty()


## The headless harness has no keyboard: its downed branch asks the same resolver
## a key does, for struggle, and lands no verb.
func test_a_downed_bot_player_lands_no_action_and_struggles_on_its_next_tick() -> void:
	var enemy := _add_enemy("enemy:bot-target", _IN_STRIKE_REACH)
	var enemy_hp := enemy.hp
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = _player
	bot._arena = _arena
	_player.take_damage(_KILLING_BLOW, "enemy:x")
	var ceiling := _player.hp_max
	EventSink.clear()

	bot._play_frame()

	assert_float(enemy.hp).is_equal_approx(enemy_hp, 0.001)
	assert_array(EventSink.events()).is_empty()
	(
		assert_int(_panel_frames.size())
		. override_failure_message("the bot never answered its downed player's panel")
		. is_equal(1)
	)
	assert_str(str(_panel_frames[0]["option"])).is_equal("struggle")
	var cost := DownedResolver.cost_for("struggle", _player.downed_panel_params)
	assert_float(_player.hp_max).is_equal_approx(ceiling - cost, 0.001)


## #294: a player never carries a persona (`persona_id` stays empty), so the
## downed frame gated on it never reached the oracle for a player at all —
## the state RFC 0006 built the whole bleed around had no other path there.
func test_a_player_downed_emits_a_downed_frame() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:b"))
	other.owner_peer_id = 2
	_arena.actors.add_child(other, true)
	other.global_position = _IN_OBSERVE_REACH

	other.take_damage(_KILLING_BLOW, "enemy:x")

	assert_int(_downed.size()).is_equal(1)
	var downed: Dictionary = _downed[0]
	assert_str(str(downed["actor"])).is_equal(other.actor_id)
	assert_str(str(downed["downed_by"])).is_equal("enemy:x")
	assert_float(float(downed["hp_max"])).is_equal_approx(other.hp_max, 0.001)
	assert_array(ContractLoader.validate("downed", downed)).is_empty()
	var downed_frame := {"type": "downed", "seq": 1, "payload": downed}
	assert_array(ContractLoader.validate("link_message", downed_frame)).is_empty()


## Only a player reports a downed frame: an anonymous hostile has no downed
## state to report (D-BRAVEST), and C4 keeps it silent besides, with no persona
## to replace.
func test_an_anonymous_hostile_downed_emits_no_downed_frame() -> void:
	var enemy := _add_enemy("enemy:anonymous", _IN_OBSERVE_REACH)

	enemy.take_damage(_KILLING_BLOW, "player:test")

	assert_array(_downed).is_empty()


func _add_enemy(actor_id: String, at: Vector2) -> EnemySquare:
	return auto_free(TestSupport.add_enemy_to_arena(_arena, actor_id, at))


func _is_dying(actor: Actor) -> bool:
	return _arena.game_over._dying_non_players.has(actor)


## Distance walked on the authority, in strides, through the same
## `post_move_step()` the movement component calls after every step.
func _walk(player: PlayerActor, distance_px: float) -> void:
	var walked := 0.0
	while walked < distance_px - 0.001:
		var stride := minf(_WALK_STRIDE_PX, distance_px - walked)
		player.global_position += Vector2(-stride, 0.0)
		player.post_move_step()
		walked += stride


## Runs one `decision`, killing `enemy` at the moment the battle turns to the
## enemy phase — inside the decision, after the player's action and before its
## pending attacks land.
func _kill_during(enemy: EnemySquare, decision: Callable) -> void:
	var kill := func(phase: TurnBasedCombat.Phase, _turn: int) -> void:
		if phase == TurnBasedCombat.Phase.ENEMY and enemy.hp > 0.0:
			enemy.take_damage(_KILLING_BLOW, "player:test")
	_arena.turn_controller.phase_changed.connect(kill)
	decision.call()
	_arena.turn_controller.phase_changed.disconnect(kill)


func _record_downed(payload: Dictionary) -> void:
	_downed.append(payload)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
