class_name GameOverFlow
extends Node

## What a death costs and what it opens: the beat before the warp home, the
## rebirth offer that replaces it once the oracle is out of reach, and the
## terminal end of a run that has nothing left to sacrifice.
##
## A plain child of `arena.tscn` reached as `arena.game_over`, the same shape
## `FloorState` and `CorpseLedger` use. `Arena` keeps the per-frame branch that
## drives this, so the coordinator still decides *when*; this decides *what*.

## How long a death is held before the warp home (D-DEATH). Long enough to read
## as an ending rather than a stumble.
const DEATH_DELAY_MS := 1500
## How long a fallen enemy or NPC remains in the room while fading.
const NPC_DEATH_FADE_MS := 400
const GAME_OVER_NO_SACRIFICE := "There is nothing left to sacrifice."

## Wall-clock deadline for the warp home, the same convention `HitStop.until_ms`
## uses and public for the same reason: a suite back-dates it rather than waiting
## out a real 1.5s, since what is under test is `now >= deadline`.
var death_deadline_ms := 0

var _death_armed := false
var _rebirth_waiting := false
## Everyone waiting out the delay. A list rather than one body: two players can
## fall in the same fight, and the second one arriving must not leave the first
## lying there forever. They share one deadline, which a later death pushes out —
## the same "extend, never shorten" rule `HitStop.trigger` applies.
var _dying_players: Array[PlayerActor] = []
var _dying_non_players: Array[Actor] = []


func _arena() -> Arena:
	return get_parent() as Arena


## Emptied HP downs a body rather than killing it (D-DOWNED). Stamped for the
## turn after the one it fell in: the downing lands inside a decision, before that
## decision advances `Arena.turn_index`, so a non-player body falls through to the
## default death, `downed_by` as its killer, only once the *next* decision has
## resolved (`Arena.on_turn_consumed`). A player is offered the downed panel
## instead — unless its ceiling already covers no option, in which case no panel
## opens and the death comes at once.
func handle_downed(actor: Actor, killer_id: String) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or actor == null or actor.is_downed:
		return
	if (
		actor is PlayerActor
		and ((actor as PlayerActor).is_dead or (actor as PlayerActor).is_game_over)
	):
		return
	actor.is_downed = true
	actor.downed_by = killer_id
	actor.downed_at_turn = arena.turn_index + 1
	# Every downing starts with no open call-out (D-ORDER): an ask left open by
	# an earlier downing that ended some other way is not this one's.
	actor.awaiting_call_out = false
	_report_persona_downed(actor)
	_check_downed_afford_or_die(actor)


## D-DOWNED's stated default: a downed player whose ceiling covers no panel
## option is never shown a panel with no available answer (D-DEATH) — it dies,
## down the ordinary path, with no `panel_resolved` frame before the death.
## Checked at the downing and again after every spend. True if it fell through.
##
## Players only: every other downed body is swept by `Arena.on_turn_consumed`
## exactly as before, panel or no panel.
func _check_downed_afford_or_die(actor: Actor) -> bool:
	if not actor is PlayerActor or not actor.is_downed:
		return false
	if DownedResolver.can_afford_any(actor.hp_max, actor.downed_panel_params):
		return false
	actor.is_downed = false
	actor._on_death()
	return true


## Death, from the killing blow to the body left behind (D-DEATH). Called by
## `Actor._on_death` for every body that falls, player or not: what a death means
## is the arena's, and the two meanings are different enough to branch here
## rather than to spread the arena's own state across two subtypes.
func handle_death(actor: Actor) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or actor == null:
		return
	if not actor is PlayerActor:
		arena.conversation_flow._cancel_conversations_for_npc(actor.actor_id)
		arena.run_state._record_hostile_defeat(
			actor, arena.floor_index, false, arena.actor_for_id(actor.last_killer_id)
		)
		arena.floor_state.record_dead_spawn(arena.floor_index, actor.actor_id)
		_report_persona_death(actor)
		if not actor.persona_text.is_empty():
			actor.death_words_stamp_at_ms = Time.get_ticks_msec()
		_dying_non_players.append(actor)
		return
	var player := actor as PlayerActor
	if player.is_dead or player.is_game_over:
		return
	var level_up_screen := player._level_up_screen()
	if level_up_screen != null:
		level_up_screen.close()
	arena.conversation_flow._cancel_conversations_for_peer(player.owner_peer_id)
	arena._cancel_run_event_for_peer(player.owner_peer_id)
	player.is_dead = true
	arena.corpse_ledger.drop_body(
		player.actor_id,
		player.carried_currency,
		arena.floor_index,
		player.global_position,
		arena.floor_state.floor_root
	)
	player.carried_currency = 0
	death_deadline_ms = maxi(death_deadline_ms, Time.get_ticks_msec() + DEATH_DELAY_MS)
	_death_armed = true
	_dying_players.append(player)
	arena.decay_client.record_death(player.actor_id, arena.floor_index)


## A live death with no legal sacrifice is terminal. The run belongs to the
## arena, so all player copies receive the same end state and no peer can keep
## advancing the shared floor after the debt has become impossible to settle.
func end_game(player: PlayerActor, reason := GAME_OVER_NO_SACRIFICE) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or player == null:
		return
	if player.is_game_over and not arena.run_state.is_active():
		return
	_death_armed = false
	_rebirth_waiting = false
	death_deadline_ms = 0
	arena.turn_controller._end_battle()
	_dying_players.clear()
	arena.conversation_flow._cancel_pending_conversations()
	arena._cancel_pending_run_events()
	for child in arena.actors.get_children():
		if not child is PlayerActor:
			continue
		var target := child as PlayerActor
		target.is_game_over = true
		target.game_over_reason = reason
	arena.run_state.end_run()
	arena._sync_run_state_to_all_players()


## The warp home, once the death has been held its full beat. Public and
## delta-free like `evaluate_floor_clear`, but driven only by
## `Arena._physics_process`: calling it directly is what skipping the delay
## looks like.
func respawn_after_death() -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return
	_death_armed = false
	_rebirth_waiting = false
	death_deadline_ms = 0
	var dying := _dying_players
	_dying_players = []
	for player in dying:
		_respawn_player_after_death(player)
	arena.run_level_up._present_level_up_screens()


func _respawn_player_after_death(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var arena := _arena()
	player.is_dead = false
	# Comment 4's settled answer (option (b); RFC 0007 Settle-on-review #1,
	# D-DEATH): nothing but the kept skill survives a death, so a spent-ceiling
	# reduction (D-DOWNED, RFC 0007 B1) must not outlive one either.
	# `Meditation.try_meditate` restores the same tracked spend the same way
	# (drain, then zero); `complete_rebirth` (below) does the same for the
	# active-run path. Introducing `_downed_ceiling_spent` in B1 means this
	# lifecycle is owned wherever a death can end it. The scar's own permanent
	# cut (`RunState.apply_to_player`) is a different, untouched writer; what
	# death does to scars is B3 #322's job.
	player.hp_max += player._downed_ceiling_spent
	player._downed_ceiling_spent = 0.0
	player.hp = player.hp_max
	player.will = player.will_max
	player.mana_component.reset()
	# Death is one of the two things that clear exhaustion (D-EXHAUST); the other
	# is meditation, which is B5's. A body that came back still carrying the
	# spiral that killed it would respawn already losing.
	player.exhaustion_component.reset()
	var home := arena.floor_state.last_checkpoint_key
	if home.is_empty() or not arena.warp_to(home, player):
		arena.floor_state.place_at_entry(player)
	arena.corpse_ledger.mark_respawned(player)
	arena._cancel_run_event_for_peer(player.owner_peer_id)
	var screen := player.screens.rebirth_screen()
	if screen != null:
		screen.close()


func _open_rebirth_choices() -> void:
	var arena := _arena()
	if _rebirth_waiting:
		return
	if not arena.run_state.is_active():
		respawn_after_death()
		return
	_death_armed = false
	_rebirth_waiting = true
	death_deadline_ms = 0
	for player in _dying_players:
		if player == null or not is_instance_valid(player):
			continue
		var options := arena.run_rebirth.rebirth_options(player)
		if options.is_empty():
			end_game(player)
			return
		var peer_id := player.owner_peer_id
		if peer_id == multiplayer.get_unique_id():
			var screen := player.screens.rebirth_screen()
			if screen != null:
				screen.open(player, options)
		elif arena.run_state._peer_is_connected(peer_id):
			arena.run_rebirth._present_rebirth.rpc_id(
				peer_id, peer_id, options, arena.run_state.snapshot()
			)


func complete_rebirth(player: PlayerActor, option_id: String) -> bool:
	var arena := _arena()
	if (
		not arena.is_multiplayer_authority()
		or not _rebirth_waiting
		or not arena.run_state.is_active()
		or player == null
		or player.is_game_over
	):
		return false
	if not _dying_players.has(player):
		return false
	# Operator-directed fix, RFC 0007 B1 (comment id=IC_kwDOUO2kuc8AAAABWYSevA,
	# 2026-09-23): a still-spent ceiling must be restored before `rebirth()`
	# runs, not after. `RunState.apply_to_player`'s scar clamp
	# (`run_state.gd:631`) reads `player.hp_max` directly and floors it, so an
	# un-restored ceiling here would let the floor silently absorb part of a
	# spend it never should have seen. Draining is idempotent — it zeroes the
	# tracker — so `_respawn_player_after_death`'s own restore a few lines
	# below is a harmless no-op on this path; this one always runs first here.
	player.hp_max += player._downed_ceiling_spent
	player._downed_ceiling_spent = 0.0
	if not arena.run_rebirth.rebirth(player, option_id):
		return false
	_dying_players.erase(player)
	_respawn_player_after_death(player)
	if _dying_players.is_empty():
		_rebirth_waiting = false
		_death_armed = false
		death_deadline_ms = 0
	arena._sync_run_state_to_all_players()
	arena.run_level_up._present_level_up_screens()
	return true


func _sweep_finished_fades() -> void:
	var actors := _arena().actors
	# A client can receive a replicated hp drop without running the authority's
	# `handle_death`, so discover remote corpses from the tree before measuring
	# their local fade clock.
	for child in actors.get_children():
		if child is not Actor or child is PlayerActor:
			continue
		var actor := child as Actor
		if actor.hp <= 0.0 and not actor.is_downed and not _dying_non_players.has(actor):
			_dying_non_players.append(actor)
	var waiting: Array[Actor] = []
	for held: Variant in _dying_non_players:
		if not is_instance_valid(held):
			continue
		var actor := held as Actor
		if actor.get_parent() != actors:
			continue
		if actor.death_fade_elapsed_ms < actor.death_fade_ms():
			waiting.append(actor)
			continue
		actor.queue_free()
		actors.remove_child(actor)
	_dying_non_players = waiting


## A persona-backed body that fell is the oracle's business: it owes the floor a
## replacement (C4). Reported from here rather than from `Actor` because the
## floor index is the arena's, and an anonymous body is deliberately silent —
## there is no persona behind it to replace.
func _report_persona_death(actor: Actor) -> void:
	if actor.persona_id.is_empty():
		return
	(
		EventSink
		. submit_death(
			{
				"actor": actor.actor_id,
				"floor": _arena().floor_index,
				"killer": actor.last_killer_id,
				"t_ms": Time.get_ticks_msec(),
			}
		)
	)


## The same bodies, the same gate and the same floor as `_report_persona_death`,
## widened by one clause: a persona-backed body still owes the floor a
## replacement (C4), an anonymous non-player body is still deliberately silent,
## but a player's own downed frame has no other path to the oracle — the state
## RFC 0006 built the whole bleed around — so a player is reported regardless
## of `persona_id`, which is always empty on a player body.
func _report_persona_downed(actor: Actor) -> void:
	if actor.persona_id.is_empty() and not actor is PlayerActor:
		return
	(
		EventSink
		. submit_downed(
			{
				"actor": actor.actor_id,
				"floor": _arena().floor_index,
				"downed_by": actor.downed_by,
				"hp_max": actor.hp_max,
				"t_ms": Time.get_ticks_msec(),
			}
		)
	)


## One downed panel option, reported where the downing it follows would be.
## Deliberately *not* gated on `persona_id` the way `_report_persona_downed` is:
## that gate is C4's backfill bookkeeping — a persona-backed body that falls owes
## the floor a replacement, an anonymous one is deliberately silent — while every
## body that resolves a panel option is a player, and a player never carries a
## persona. Gating here would drop every frame this reporter exists to send.
func _report_persona_panel_resolved(
	actor: Actor, option: String, outcome: String, cost: float
) -> void:
	(
		EventSink
		. submit_panel_resolved(
			{
				"actor": actor.actor_id,
				"floor": _arena().floor_index,
				"option": option,
				"outcome": outcome,
				"cost": cost,
				"hp_max": actor.hp_max,
				"t_ms": Time.get_ticks_msec(),
			}
		)
	)
