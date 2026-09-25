extends GdUnitTestSuite

# D-DOWNED as B1 builds it (#257): HP reaching zero downs a body instead of
# killing it, and the death that follows is the untouched D-DEATH path, fired
# one turn-consuming decision later. The arena's own `turn_index` is the clock:
# a verb in `TurnBasedCombat.TURN_ACTIONS`, a committed board step, or one
# `PlayerActor.TURN_MOVE_STEP_PX` of out-of-combat walking advances it, and
# every non-player body downed before the latest advance falls through. A
# downed player is never swept: it answers from the downed panel (B2, #258),
# which `test_downed_panel.gd` covers option by option.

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
## downed hostile is the player's only opponent in reach, so combat ends with
## the very blow that downed it. That blow still spends the turn — the decision
## is judged by the state it was taken in — and the body falls through on the
## next turn-consuming decision, never on the one that downed it. With no
## opponent left, that next decision is a board's worth of walking.
func test_a_hostile_downed_at_decision_n_falls_through_after_n_plus_one() -> void:
	_arena.turn_controller.enabled = true
	var enemy := _add_enemy("enemy:only", _IN_STRIKE_REACH)
	enemy.hp = 1.0
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()
	var before := _arena.turn_index

	_player.verb_controller.resolve("strike", {"target": enemy})

	(
		assert_bool(enemy.is_downed)
		. override_failure_message("the emptying strike did not down the hostile")
		. is_true()
	)
	(
		assert_int(_arena.turn_index)
		. override_failure_message("the blow that downed the last hostile did not spend the turn")
		. is_equal(before + 1)
	)
	(
		assert_bool(_is_dying(enemy))
		. override_failure_message("the hostile fell through on the decision that downed it")
		. is_false()
	)
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()

	_walk(_player, PlayerActor.TURN_MOVE_STEP_PX - _WALK_STRIDE_PX)
	assert_bool(enemy.is_downed).is_true()

	_walk(_player, _WALK_STRIDE_PX)

	assert_int(_arena.turn_index).is_equal(before + 2)
	assert_bool(enemy.is_downed).is_false()
	(
		assert_bool(_is_dying(enemy))
		. override_failure_message(
			"the decision after the downing did not fall the hostile through"
		)
		. is_true()
	)


## `crouch` and `sneak` are free, cooldown-less stances outside `TURN_ACTIONS`;
## a counter they could drive would be one a player can spin at RPC frequency.
func test_crouch_and_sneak_spam_never_advances_turn_index() -> void:
	var before := _arena.turn_index

	for _press: int in 10:
		_player.verb_controller.resolve("crouch", {})
		_player.verb_controller.resolve("sneak", {})

	assert_int(_arena.turn_index).is_equal(before)


## `block` is a `TURN_ACTIONS` member with no cooldown whose mana cost D-MANA
## waives out of combat. Out of combat under the turn clock it must advance
## nothing; in combat, each resolution is its own turn — the per-battle clock
## moves once for it and so does the arena's.
func test_block_spam_advances_turn_index_only_as_battle_turns() -> void:
	_arena.turn_controller.enabled = true
	var enemy := _add_enemy("enemy:far", _OUT_OF_REACH)
	var before := _arena.turn_index

	for _press: int in 10:
		_player.verb_controller.resolve("block", {})

	(
		assert_int(_arena.turn_index)
		. override_failure_message("out-of-combat block advanced the arena's turn clock")
		. is_equal(before)
	)

	enemy.global_position = _IN_OBSERVE_REACH
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()
	_player.verb_controller.resolve("block", {})
	var battle_turn := _arena.turn_controller.turn_index
	_player.verb_controller.resolve("block", {})

	assert_int(_arena.turn_index).is_equal(before + 2)
	(
		assert_int(_arena.turn_controller.turn_index)
		. override_failure_message("the arena clock ran ahead of the battle's own turns")
		. is_equal(battle_turn + 1)
	)


## The sweep is for non-player bodies. A downed player waits on their own press,
## however many decisions somebody else takes.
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
	await _advance_one_physics_frame()
	await _advance_one_physics_frame()

	_player.take_damage(_KILLING_BLOW, "enemy:x")
	var ceiling := _player.hp_max
	await _advance_one_physics_frame()
	Input.action_release("strike")
	await _advance_one_physics_frame()
	Input.action_press("observe")
	await _advance_one_physics_frame()
	await _advance_one_physics_frame()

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


## A hostile downed while a board step resolves and one downed while a verb
## resolves are stamped the same way and fall through after exactly one more
## decision of either kind. Two hostiles keep the fight open so both paths stay
## on the battle clock.
func test_a_board_step_downing_and_a_verb_downing_behave_identically() -> void:
	_arena.turn_controller.enabled = true
	var by_step := _add_enemy("enemy:step", _IN_OBSERVE_REACH)
	var by_verb := _add_enemy("enemy:verb", Vector2(0.0, 120.0))
	var keeper := _add_enemy("enemy:keeper", Vector2(-120.0, 0.0))

	_down_during(
		by_step,
		func() -> void:
			(
				assert_bool(_arena.turn_controller.request_player_move_step(_player, Vector2.UP))
				. is_true()
			)
	)
	(
		assert_bool(by_step.is_downed and not _is_dying(by_step))
		. override_failure_message("the step-downed hostile fell on its own decision")
		. is_true()
	)
	_down_during(
		by_verb, func() -> void: _player.verb_controller.resolve("observe", {"target": keeper})
	)

	assert_bool(by_verb.is_downed).is_true()
	assert_int(by_step.downed_at_turn).is_equal(by_verb.downed_at_turn - 1)
	(
		assert_bool(_is_dying(by_step))
		. override_failure_message("the step-downed hostile skipped its one decision")
		. is_true()
	)
	(
		assert_bool(_is_dying(by_verb))
		. override_failure_message("the verb-downed hostile fell on its own decision")
		. is_false()
	)

	assert_bool(_arena.turn_controller.request_player_move_step(_player, Vector2.DOWN)).is_true()

	(
		assert_bool(_is_dying(by_verb))
		. override_failure_message("a board step did not count as the verb-downed hostile's turn")
		. is_true()
	)


## Outside a fight the clock is distance: one `TURN_MOVE_STEP_PX` walked after the
## decision that downed a hostile is the next decision, and anything short of it
## is not.
func test_out_of_combat_movement_falls_through_a_downed_hostile_after_one_step() -> void:
	var enemy := _add_enemy("enemy:walked-off", _IN_STRIKE_REACH)
	enemy.hp = 1.0
	_player.verb_controller.resolve("strike", {"target": enemy})
	assert_bool(enemy.is_downed).is_true()

	_walk(_player, PlayerActor.TURN_MOVE_STEP_PX - _WALK_STRIDE_PX)

	(
		assert_bool(enemy.is_downed)
		. override_failure_message("less than one step of walking fell the hostile through")
		. is_true()
	)

	_walk(_player, _WALK_STRIDE_PX)

	assert_bool(enemy.is_downed).is_false()
	assert_bool(_is_dying(enemy)).is_true()


## The two frames a persona body now reports, in order: `downed` on the emptying
## blow and the ordinary `death` a decision later, whose `killer` is the downed
## frame's `downed_by`.
func test_downed_and_death_link_frames_round_trip() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:persona:4:0",
			_IN_OBSERVE_REACH,
			TestSupport.make_persona("persona:4:0", "Oreni")
		)
	)

	npc.take_damage(_KILLING_BLOW, "player:test")

	assert_int(_downed.size()).is_equal(1)
	assert_array(_deaths).is_empty()
	var downed: Dictionary = _downed[0]
	assert_str(str(downed["downed_by"])).is_equal("player:test")
	assert_float(float(downed["hp_max"])).is_equal_approx(npc.hp_max, 0.001)
	assert_array(ContractLoader.validate("downed", downed)).is_empty()
	var downed_frame := {"type": "downed", "seq": 1, "payload": downed}
	assert_array(ContractLoader.validate("link_message", downed_frame)).is_empty()

	TestSupport.resolve_turn_consuming_decisions(_arena, npc, 2)

	assert_int(_deaths.size()).is_equal(1)
	var death: Dictionary = _deaths[0]
	assert_str(str(death["killer"])).is_equal(str(downed["downed_by"]))
	assert_str(str(death["actor"])).is_equal(str(downed["actor"]))
	var death_frame := {"type": "death", "seq": 2, "payload": death}
	assert_array(ContractLoader.validate("link_message", death_frame)).is_empty()


## `should_pause_enemy()` stops pausing a hostile the moment its hp is gone, so
## the downed body's own `tick()` is what has to hold it: no step, no tell, no
## blow, for as long as it lies there.
func test_a_downed_hostile_does_not_move_telegraph_or_attack() -> void:
	var enemy := _add_enemy("enemy:mid-swing", _IN_STRIKE_REACH)
	enemy.begin_telegraph(0, _player)
	var progress_at_downing := enemy.telegraph_progress()
	var state_at_downing := enemy.state
	enemy.take_damage(_KILLING_BLOW, "player:test")
	var position_at_downing := enemy.global_position
	var player_hp := _player.hp
	EventSink.clear()

	var span_s := enemy.telegraph_params.ms_for_tier(0) / 1000.0
	for _frame: int in 10:
		enemy.tick(span_s)

	assert_vector(enemy.global_position).is_equal(position_at_downing)
	assert_int(enemy.state).is_equal(state_at_downing)
	assert_float(enemy.telegraph_progress()).is_equal_approx(progress_at_downing, 0.001)
	assert_float(_player.hp).is_equal_approx(player_hp, 0.001)
	(
		assert_array(EventSink.events())
		. override_failure_message("a downed hostile submitted an Event")
		. is_empty()
	)
	assert_bool(enemy.is_downed).is_true()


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


## The gate that admits a player must still exclude an anonymous hostile:
## widening it to `not is PlayerActor` rather than dropping it outright keeps
## C4's silence for a body with no persona to replace and no player to report.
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


## Both awaits, the same pair `test_level_up_offers.gd` uses to let a back-dated
## deadline actually fire: `physics_frame` resumes a caller *before* the tree
## propagates `_process`, so awaiting it alone can return ahead of the downed
## panel's own idle pass (#351, see #307/#311).
func _advance_one_physics_frame() -> void:
	await get_tree().physics_frame
	await get_tree().process_frame


## Runs one `decision`, downing `enemy` at the moment the battle turns to the
## enemy phase — inside the decision, after the player's action and before its
## pending attacks land.
func _down_during(enemy: EnemySquare, decision: Callable) -> void:
	var down := func(phase: TurnBasedCombat.Phase, _turn: int) -> void:
		if phase == TurnBasedCombat.Phase.ENEMY and not enemy.is_downed:
			enemy.take_damage(_KILLING_BLOW, "player:test")
	_arena.turn_controller.phase_changed.connect(down)
	decision.call()
	_arena.turn_controller.phase_changed.disconnect(down)


func _record_downed(payload: Dictionary) -> void:
	_downed.append(payload)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
