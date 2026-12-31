class_name GameOverFlow
extends Node

## What a death costs and what it opens (D-DEATH, RFC 0007 B3): the beat before
## the body is reborn, what that body keeps into its next life, and the end of
## the run once no living player remains.
##
## A plain child of `arena.tscn` reached as `arena.game_over`, the same shape
## `FloorState` and `CorpseLedger` use. `Arena` keeps the per-frame branch that
## drives this, so the coordinator still decides *when*; this decides *what*.

## How long a death is held before the warp home (D-DEATH). Long enough to read
## as an ending rather than a stumble. Wall time on purpose: a cinematic beat,
## not a decision, and a clock that only moves on decisions would hold a dead
## party here forever (`Arena._physics_process` reads it, marked).
const DEATH_DELAY_MS := 1500
## How long a fallen enemy or NPC remains in the room while fading.
const NPC_DEATH_FADE_MS := 400
## The same, for a body that dissolves to mist (RFC 0013 B3): a little longer, so
## the motes have room to drift. Presentation only; the corpse is off the target
## set from the killing blow either way.
const MIST_DISSOLVE_MS := 600
const GAME_OVER_NO_SACRIFICE := "There is nothing left to sacrifice."
const GAME_OVER_LET_GO := "The last one standing let go."
## A run every body ended alive, by going back up (D-RETURN, RFC 0008 B3).
const GAME_OVER_RETURNED := "Everyone who went down has come back up."

## Wall-clock deadline for the warp home, the same convention `HitStop.until_ms`
## uses and public for the same reason: a suite back-dates it rather than waiting
## out a real 1.5s, since what is under test is `now >= deadline`.
var death_deadline_ms := 0
## Whether the ended run's `run_ended` reached the link's buffer. False when there
## was no run to name or the contract refused the frame, and then no ack can ever
## cover it (`RunRestart`). Meaningful only while the run is over.
var close_enqueued := false

var _death_armed := false
## Everyone waiting out the delay. A list rather than one body: two players can
## fall in the same fight, and the second one arriving must not leave the first
## lying there forever. They share one deadline, which a later death pushes out —
## the same "extend, never shorten" rule `HitStop.trigger` applies.
var _dying_players: Array[PlayerActor] = []
var _dying_non_players: Array[Actor] = []
## The ids of bodies that left inside the death beat now running, so a run that
## ends in it still names them. Emptied when the beat resolves, however it does.
var _departed_dead: Array[String] = []


func _arena() -> Arena:
	return get_parent() as Arena


## Emptied HP downs a player rather than killing it (D-DOWNED). Players only:
## every other body dies at the blow (`Actor.take_damage`, D-BRAVEST), so the
## type is the guard. The downed player is offered the downed panel — unless its
## ceiling already covers no option, in which case no panel opens and the death
## comes at once.
func handle_downed(player: PlayerActor, killer_id: String) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or player == null or player.is_downed:
		return
	if player.is_dead or player.is_game_over:
		return
	player.is_downed = true
	player.downed_by = killer_id
	# Every downing starts with no open call-out (D-ORDER): an ask left open by
	# an earlier downing that ended some other way is not this one's.
	player.awaiting_call_out = false
	# The last action's result belongs to the previous downing (#988).
	DownedResultComponent.clear(player)
	var downing_ordinal := arena.run_state.record_downing(player.actor_id)
	player.downing_ordinal = downing_ordinal
	_report_persona_downed(player, downing_ordinal)
	_apply_downing_will_cost(player, downing_ordinal)
	if player.will <= 0.0 and _resolve_broken_will_while_downed(player):
		return
	_check_downed_afford_or_die(player)


## D-DOWNED's stated default: a downed player that nothing it could give up —
## ceiling, a skill's proficiency or a scar (D-SACRIFICE) — pays for any panel
## option is never shown a panel with no available answer (D-DEATH) — it dies,
## down the ordinary path, with no `panel_resolved` frame before the death.
## Checked at the downing and again after every spend. True if it fell through.
## Aggress counts as an answer only while a living downer remains to be hit
## (RFC 0015 D2), so a body whose only payable option was aggress falls through
## once its downer is gone.
func _check_downed_afford_or_die(player: PlayerActor) -> bool:
	if not player.is_downed:
		return false
	var skill_available := not player.sacrificeable_skill_ids().is_empty()
	var payable := DownedResolver.can_afford_any(
		player.hp_max,
		player.downed_panel_params,
		skill_available,
		player.can_sacrifice_scar(),
		living_downer(player) != null
	)
	if payable:
		return false
	_die_with_nothing_kept(player)
	return true


## The body that downed `player`, if aggress still has something to hit: null for
## a hazard or self-bleed (no `downed_by`, or its own id), an id no longer in the
## arena, and a body that is not targetable — dead, or for a player downed,
## idle-protected or not yet begun. One definition for every peer: the authority's
## gate, the downed panel and the touch surface all ask it, and `downed_by`
## replicates on the player body so a client reads the same answer.
static func living_downer(player: PlayerActor) -> Actor:
	var arena := Arena.containing(player)
	if arena == null or player.downed_by.is_empty() or player.downed_by == player.actor_id:
		return null
	var downer := arena.actor_for_id(player.downed_by)
	if downer == null or not downer.is_targetable():
		return null
	return downer


## D-DEATH for a downer that dies after its victim is already down: the downing
## and every spend re-check the fall-through, but the downer's death is neither,
## so the authority asks again each frame. A downer counts as gone only when it
## is permanently so — absent from the arena, a dead player, or a non-player at
## zero HP. A downed player also sits at zero HP and may stand again, and an
## idle-protected or not-yet-begun one is only out of reach for now, so none of
## those ends the victim; aggress is merely refused while they hold
## (`living_downer`). Idempotent: a body with another payable answer is left as
## it is.
func _sweep_downed_without_downer() -> void:
	var arena := _arena()
	if arena == null:
		return
	for child: Node in arena.actors.get_children():
		var player := child as PlayerActor
		if player == null or not player.is_downed:
			continue
		if _downer_is_gone(arena, player):
			_check_downed_afford_or_die(player)


func _downer_is_gone(arena: Arena, player: PlayerActor) -> bool:
	if player.downed_by.is_empty() or player.downed_by == player.actor_id:
		return true
	var downer := arena.actor_for_id(player.downed_by)
	if downer == null:
		return true
	if downer is PlayerActor:
		return (downer as PlayerActor).is_dead
	return downer.hp <= 0.0


## D-DOWNED's nothing-left door, shared by the panel's own unpayable
## fallthrough above and the will-broken death branch below (D-RATCHET,
## #376): keeps nothing and dies, down the ordinary path. Set rather than
## trusted to the defaults, so a stamp from some earlier request can never
## leak into it.
func _die_with_nothing_kept(player: PlayerActor) -> void:
	player._pending_death_kept_skill_ids = PackedStringArray()
	player._pending_death_bought_slot = false
	player._pending_death_was_let_go = false
	player.is_downed = false
	player._on_death()


## Every downing costs will on its own, rising with the downing count
## (D-RATCHET, RFC 0007 settle-on-review 6, #376) -- no verb involved, so this
## runs whether or not a social verb ever touches this body too. A downed body
## is never targetable (`PlayerActor.is_targetable()`), so no social verb can
## reach this body to lower its will a second way while it is down -- the
## ticket's "applies whether the downing cost did or a social verb did while
## downed" clause needs no branch here.
func _apply_downing_will_cost(player: PlayerActor, downing_ordinal: int) -> void:
	var cost := DownedResolver.downing_will_cost_for(downing_ordinal, player.downed_panel_params)
	player.will = maxf(0.0, player.will - cost)


## The roll once a downing's own will cost empties the bar (D-RATCHET):
## death or hijack, seeded off the run seed and this body's downing ordinal
## the same way `_downed_rng` seeds the panel's own rolls, so
## a replay draws the same outcome. True when it resolved the will-broken state
## (a hijack or a death). False for a hijack roll with no other downer (#871):
## the body's own mana self-bleed, or an ownerless blow, leaves nothing to
## follow, so the roll is still drawn (replays stay deterministic) but the body
## falls through to the ordinary downed panel (mirrors
## `_check_downed_afford_or_die`'s own documented return contract).
func _resolve_broken_will_while_downed(player: PlayerActor) -> bool:
	var arena := _arena()
	var params := player.downed_panel_params
	var key := "%s|downing_break|%d" % [player.actor_id, player.downing_ordinal]
	var rng := arena.run_state.rng_for(key)
	if DownedResolver.rolls_hijack(rng, params):
		if player.downed_by.is_empty() or player.downed_by == player.actor_id:
			return false
		_hijack(player, params)
	else:
		_die_with_nothing_kept(player)
	return true


## A downing-cost hijack (D-RATCHET): the body stands back up driven by the
## break state the tunable names, rather than dying. `is_downed` ends the same
## way struggle/call-out stand the body back up
## (`_apply_downed_outcome`); `downed_by` is left alone on
## purpose -- the hijack's whole point is that the body keeps walking with
## whoever downed it, which `_hijack_attention_target` reads straight off this
## same field. Only reached with a downer other than the body itself
## (`_resolve_broken_will_while_downed` refuses a self-bleed, #871).
func _hijack(player: PlayerActor, params: DownedPanelParams) -> void:
	player.is_downed = false
	player.hp = minf(params.hijack_stand_hp, player.hp_max)
	var state := params.downing_break_hijack_state
	_hijack_attention_target(player, state)
	var social_params := player.verb_controller.social_params
	player.enter_break_state(
		state, SocialParams.duration_ms_for(state, social_params), SocialParams.CAUSE_HIJACK
	)


## Where a downing-cost hijack's attention points (D-SOCIAL, settled P5,
## #376): follow, flee and extract walk with whoever downed the body, the
## same convention `SocialResolution._soothe` aims at the caster with; betray
## has no caster here, so it falls back to `SocialResolution._nearest_ally_of`'s
## own disposition-band peer search; yield leaves attention unset, matching
## `SocialResolution._break_will`'s own persuade/yield branch.
func _hijack_attention_target(player: PlayerActor, state: String) -> void:
	match state:
		SocialParams.FOLLOW_STATE, SocialParams.FLEE_STATE, SocialParams.EXTRACT_STATE:
			player.attention_id = player.downed_by
		SocialParams.BETRAY_STATE:
			var side := player.disposition_kind()
			var peer := player.nearest_peer_in_range(
				INF, func(other: Actor) -> bool: return other.disposition_kind() != side
			)
			player.set_attention(peer)
		_:
			player.set_attention(null)


## A landed aggress killed its downer (D-STAND, RFC 0015). A player downer is
## downed by `take_damage`, not killed, so it pays no XP and is not a kill.
static func _aggress_killed(downer: Actor) -> bool:
	return not downer is PlayerActor and downer.hp <= 0.0


## The death-stand roll after a landed aggress kill (D-STAND, RFC 0015). Keyed
## apart from `_downed_rng`: `_downed_panel_attempts` has already advanced by
## the time this runs, so `aggress_stand|N` is read after the `downed|N` key
## that `request_downed_action` reads before the increment (`turn_based_combat.gd`),
## and the two streams stay distinct. A miss, or a stand that would leave no HP
## (zero share or a spent ceiling), draws nothing and leaves the body downed.
## The stand overrides the kill's full heal (D-HEAL) with the share of the
## ceiling (D-STAND). Records no downing and reads no clock (D-RATCHET, D-WALL).
func _stand_after_aggress_kill(player: PlayerActor) -> void:
	var stand_hp := DownedResolver.aggress_stand_hp_for(player.hp_max, player.downed_panel_params)
	if stand_hp <= 0.0:
		return
	var key := DownedResolver.aggress_stand_rng_key(player.actor_id, player._downed_panel_attempts)
	var rng := _arena().run_state.rng_for(key)
	if not DownedResolver.rolls_aggress_stand(rng, player.downed_panel_params):
		return
	player.is_downed = false
	player.downed_by = ""
	player.hp = stand_hp


## What a landed downed panel option does to the world, for
## `TurnBasedCombat.request_downed_action`. A failure spends and does nothing
## else; a landed call out stands the body up the same way struggle does,
## paid for by an ember (D-EMBER) rather than a roll.
func _apply_downed_outcome(player: PlayerActor, option: String, result: Dictionary) -> void:
	if str(result["outcome"]) != DownedResolver.SUCCESS:
		return
	var arena := _arena()
	var params := player.downed_panel_params
	match option:
		DownedResolver.STRUGGLE:
			if bool(result["ends_downed"]):
				player.is_downed = false
				player.downed_by = ""
				player.hp = minf(params.struggle_stand_hp, player.hp_max)
		DownedResolver.AGGRESS:
			var downer := living_downer(player)
			if downer != null:
				# Aggress is a panel option, not one of the thirteen verbs (D-VERBS),
				# so a kill by it reports `strike` (RFC 0013 B2).
				downer.take_damage(params.aggress_damage, player.actor_id, VerbParams.STRIKE)
				if _aggress_killed(downer):
					_stand_after_aggress_kill(player)
		DownedResolver.ESCAPE:
			# Disengages only this body (D-ORDER): the fight ends only if nobody
			# else is still queued in it, and escaping spends nobody else's turn.
			arena.turn_controller._remove_from_queue(player)
		DownedResolver.CALL_OUT:
			arena.run_state.embers -= 1
			arena.run_state.ember_spent.emit(
				player.actor_id, arena.floor_index, RunState.EMBER_PAYER
			)
			arena._sync_run_state_to_all_players()
			if bool(result["ends_downed"]):
				player.is_downed = false
				player.downed_by = ""
				player.hp = minf(params.call_out_stand_hp, player.hp_max)


## Seeded from the run seed and this body's attempt count, the same shape
## `VerbController._red_rng` keys the red on, so a replay draws the same panel
## outcomes in the same order.
func _downed_rng(player: PlayerActor) -> RandomNumberGenerator:
	var key := "%s|downed|%d" % [player.actor_id, player._downed_panel_attempts]
	return _arena().run_state.rng_for(key)


## Let go (D-DEATH, RFC 0007 B3, RFC 0011): the body names the skills
## it keeps — any it holds, whatever their proficiency — or none, and dies. It
## pays nothing, draws no roll, and reports one free `panel_resolved` frame ahead
## of the death, which is the ordinary one and settles what is kept once the
## death beat ends. The list must fit the body's slots (`DownedKeep`, cap first),
## and a buy must be one more than it holds and paid from the skills it does not
## name; then every name must be the body's own. Anything else is a no-op, like
## every other invalid request. The slots entry is never written here: whether a
## buy took is the oracle's answer to the death frame.
func _let_go(player: PlayerActor, kept: PackedStringArray, bought: bool) -> void:
	var slots := _arena().run_state.body_slots
	var held := RunSlots.held_for(slots, player.actor_id)
	var unlocked := RunSlots.unlocked_for(slots, player.actor_id)
	var price := RunSlots.next_price_for(slots, player.actor_id)
	var owned := SkillLedger.skills_for(player.actor_id)
	if not DownedKeep.accepts(kept, owned, held, unlocked, price, bought):
		return
	if not player.can_keep_skills(kept):
		return
	player._pending_death_kept_skill_ids = kept
	player._pending_death_bought_slot = bought
	player._pending_death_was_let_go = true
	player.is_downed = false
	_report_persona_panel_resolved(player, DownedResolver.LET_GO, DownedResolver.SUCCESS, 0.0)
	player._on_death()


## Death, from the killing blow to the body left behind (D-DEATH). Called by
## `Actor._on_death` for every body that falls, player or not: what a death means
## is the arena's, and the two meanings are different enough to branch here
## rather than to spread the arena's own state across two subtypes. A non-player
## arrives here at the killing blow itself, inside `Actor.take_damage`, since it
## has no downed state (D-BRAVEST); a player arrives out of its downed state.
##
## A non-player's mist verdict (RFC 0013 B3) is stamped last, after every
## gameplay consequence above it has fired: the mist is presentation only and
## changes neither the death, the record, the clock nor the turn queue.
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
			actor.death_words_stamp_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
		_mark_mist(actor)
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
	# wall-clock: presentation — the death beat's pacing, not a decision
	death_deadline_ms = maxi(death_deadline_ms, Time.get_ticks_msec() + DEATH_DELAY_MS)
	_death_armed = true
	_dying_players.append(player)
	_report_persona_death(player)


## The run ends once no living player remains (D-DEATH, RFC 0007 B3). The run
## belongs to the arena, so all player copies receive the same end state and no
## peer can keep advancing the shared floor. Reached from `respawn_after_death`,
## never because one body died while another stands, and from
## `RunBottom.check_run_end` once every body has come back up (D-RETURN).
func end_game(player: PlayerActor, reason := GAME_OVER_NO_SACRIFICE) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or player == null:
		return
	if player.is_game_over and not arena.run_state.is_active():
		return
	_death_armed = false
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
	if arena.run_state.end_run():
		# The overlay is the run's (RFC 0012 B11): it ends with it. Reached by
		# path, as `FloorState.enter_floor` does, so an arena without the node
		# still ends.
		var overlay := arena.get_node_or_null("FloorOverlay") as FloorOverlay
		if overlay != null:
			overlay.end_run()
		arena.floor_state.end_run()
		# After `floor_state.end_run`, so the closing snapshot reads an empty
		# cleansed set. By path, as the overlay is, so an arena without the
		# node still ends (RFC 0019 B2).
		var roster := arena.get_node_or_null("WandererRoster") as WandererRoster
		if roster != null:
			roster.end_run()
		_report_run_ended(player, reason)
		_record_run_close(reason)
		arena.run_restart.announce_end()
	forget_departed()
	arena._sync_run_state_to_all_players()


## The run's one `run_ended` frame (D-RUN, RFC 0010 B1), sent when `end_run` has
## just closed it. Offline there is no run id and so nothing to send; a client
## never reaches this, `end_game` being the authority's alone. A run is `returned`
## when the game ended on the return or any body came back up alive, else `death`
## (every body died): the S1 schema's own definition, and only a death turns the
## wheel. The bodies still here are named first, then those that left during the
## last beat, which died with them.
func _report_run_ended(player: PlayerActor, reason: String) -> void:
	var arena := _arena()
	close_enqueued = false
	if arena.run_state.run_id.is_empty():
		return
	var actors: Array[String] = []
	var returned := _run_returned(reason)
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var body := child as PlayerActor
		if actors.size() < ContractLinkChecks.MAX_HELLO_ACTORS:
			actors.append(body.actor_id)
	for departed: String in _departed_dead:
		if actors.size() < ContractLinkChecks.MAX_HELLO_ACTORS and not actors.has(departed):
			actors.append(departed)
	if actors.is_empty():
		actors.append(player.actor_id)
	actors.sort()
	close_enqueued = (
		EventSink
		. submit_run_ended(
			{
				"run": arena.run_state.run_id,
				"reason": "returned" if returned else "death",
				"deepest_floor": arena.run_state.deepest_floor,
				"actors": actors,
			}
		)
	)


## Whether the run that just ended is `returned` rather than `death`: the game
## ended on the return, or any body still in the arena came back up alive. The
## one rule `run_ended` and the offline record both read.
func _run_returned(reason: String) -> bool:
	var arena := _arena()
	var returned := reason == GAME_OVER_RETURNED
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		returned = (
			returned or arena.run_bottom.state_for(child as PlayerActor) == RunBottom.RETURNED
		)
	return returned


## The offline mirror's half of `_report_run_ended` (RFC 0010 D-MEMORY):
## beside it rather than in it,
## because offline there is no run id and that frame returns early. Every close
## clears what the record noted; only a death writes and turns the rotation. A
## failed write is the record's to warn about, and never stops the game ending.
func _record_run_close(reason: String) -> void:
	var arena := _arena()
	var record := arena.floor_loader.local_record
	if record == null or not record.is_armed():
		return
	var close := LocalRecord.REASON_RETURNED if _run_returned(reason) else LocalRecord.REASON_DEATH
	record.close_run(arena.run_state.deepest_floor, close)


## What follows a death, once it has been held its full beat. Public and
## delta-free like `evaluate_floor_clear`, but driven only by
## `Arena._physics_process`: calling it directly is what skipping the delay
## looks like.
##
## Every dying body is settled first — what it keeps into its next life — by the
## one routine both outcomes share. Then, if no living player remains on an
## active run, the run ends (solo, or the whole party gone); otherwise each dying
## body is reborn in place and rejoins the party's current descent (co-op),
## with no scene reload that would drop every connected peer.
func respawn_after_death() -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return
	_death_armed = false
	death_deadline_ms = 0
	var dying := _dying_players
	_dying_players = []
	for player in dying:
		_settle_one_death(player)
	if arena.run_state.is_active() and _no_living_player_remains():
		for player in dying:
			if is_instance_valid(player) and not player.is_game_over:
				end_game(player, _terminal_reason_for(player))
		return
	forget_departed()
	for player in dying:
		_respawn_player_after_death(player)
	arena.run_level_up._present_level_up_screens()
	arena._sync_run_state_to_all_players()


## A body leaving the arena (`Arena.despawn_player`), while it is still in it. Only
## one inside its death beat matters here: leaving does not undo the death, so it
## settles now, as it would have when the beat ran out (D-DEATH). When it was the
## last one dying and nobody is left standing, the run ends here too, since no beat
## is left to end it (D-RUN).
func settle_departed(player: PlayerActor) -> void:
	if not _dying_players.has(player):
		return
	_dying_players.erase(player)
	_departed_dead.append(player.actor_id)
	_settle_one_death(player)
	if not _dying_players.is_empty():
		return
	if _arena().run_state.is_active() and _no_living_player_remains():
		end_game(player, _terminal_reason_for(player))
	forget_departed()


## The death beat resolved, or a new run began: nobody has left during this one.
func forget_departed() -> void:
	_departed_dead.clear()


## Whether the beat now running ends the run unless somebody stands up first.
func is_wipe_pending() -> bool:
	return _death_armed and _arena().run_state.is_active() and _no_living_player_remains()


## The mechanics every death shares, solo or co-op (D-DEATH, D-LOAN, D-RATCHET):
## the body keeps only the skills it named, or nothing; a body left holding
## nothing is owed its origin again; its downing count and its attribute points
## start over (the oracle zeroes the body's life on its death frame); its taunt
## re-arms (D-TAUNT), as the oracle's does on this body's death frame; and its
## answer at the false bottom goes with the run it belonged to (D-BOTTOM). A
## death keeping nothing ends the body, and its slots with it (RFC 0011).
##
## Whether the origin is owed is read off this body's own ledger, the rule
## `RunState._holds_a_skill` states for every arm. Reborn in place, the body is
## armed here. When the run ends instead, that arm dies with the reloaded scene,
## and the ledger — an autoload — carries the same answer across the reload for
## `RunState._arm_origin_for` to read when each body spawns into the next run
## (D-BODY). Nothing run-wide is written, so one body's death never decides
## another's offer.
func _settle_one_death(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var arena := _arena()
	var kept_ids := player._pending_death_kept_skill_ids
	SkillLedger.keep_only(player.actor_id, kept_ids)
	# `keep_only` emits no signal, so the hand drops what the death took here.
	arena.run_state._prune_armed_for(player.actor_id)
	if not arena.run_state._holds_a_skill(player):
		arena.run_state._arm_origin_for_rebirth(player)
	arena.run_state.clear_downing_count(player.actor_id)
	arena.run_state._clear_taunt_shown(player.actor_id)
	arena.run_state.bottom_answers.erase(player.actor_id)
	arena.run_state.clear_attribute_points(player.actor_id, AttributePoints.REASON_DEATH)
	if kept_ids.is_empty():
		RunSlots.clear(arena.run_state.body_slots, player.actor_id)
	player.downing_ordinal = 0
	DownedResultComponent.clear(player)
	player._pending_death_kept_skill_ids = PackedStringArray()
	player._pending_death_bought_slot = false


## True when no player body is left standing — every one is dead, already at
## game over, or returned (D-RETURN): a body whose run ended alive in the hub is
## not one the party's run goes on for. A downed body is still living: it may
## yet stand up.
func _no_living_player_remains() -> bool:
	var arena := _arena()
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var player := child as PlayerActor
		if (
			not player.is_dead
			and not player.is_game_over
			and arena.run_bottom.state_for(player) != RunBottom.RETURNED
		):
			return false
	return true


func _terminal_reason_for(player: PlayerActor) -> String:
	return GAME_OVER_LET_GO if player._pending_death_was_let_go else GAME_OVER_NO_SACRIFICE


func _respawn_player_after_death(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var arena := _arena()
	# A successful respawn means this body is playable again. If a terminal flag
	# arrived ahead of the respawn result, clear it with the dead latch so the
	# local game-over panel cannot remain over a living body.
	player.is_game_over = false
	player.game_over_reason = ""
	player._pending_death_was_let_go = false
	# Nothing but the kept skill survives a death (D-DEATH), so a spent-ceiling
	# reduction (D-DOWNED, RFC 0007 B1) must not outlive one either. Restored
	# before `respawn_after_death` syncs run state, whose scar clamp
	# (`RunState.apply_to_player`) must read the whole ceiling, not the spent one.
	player._restore_downed_ceiling()
	# D-DEATH again: a timed modifier (RFC 0012 B6) does not outlive the death, and
	# its maxima come back before the pools refill. After the ceiling restore; the
	# deltas are additive, so the order matters only at the 1.0 floor.
	StatModifiers.clear(player)
	player.hp = player.hp_max
	# The blow that downed the life just ended (RFC 0013 B2) does not describe the
	# next one; its death frame has already reported it.
	player.killing_blow = null
	# A reborn body has no previous Event (RFC 0012 B10's `last_damage_type`).
	player.verb_controller.clear_last_damage_type()
	# Nor does it hold an opening the last life earned (RFC 0020 B3).
	player.opening_component.reset()
	player.will = player.will_max
	player.mana_component.reset()
	player.body_component.reset()
	# Death is one of the two things that clear exhaustion (D-EXHAUST); the other
	# is meditation, which is B5's. A body that came back still carrying the
	# spiral that killed it would respawn already losing.
	player.exhaustion_component.reset()
	var home := arena.floor_state.last_checkpoint_key
	var queued_for_another_floor := false
	if not home.is_empty() and arena.warp_to(home, player):
		queued_for_another_floor = Arena.floor_from_checkpoint_key(home) != arena.floor_index
	else:
		# The entry placement writes the server's copy only; no floor build follows to
		# tell the owning client (#1203).
		if arena.floor_state.place_at_entry(player):
			var placed: Array[PlayerActor] = [player]
			arena.turn_controller._remote_player_protocol.send_landings(placed)
	if not queued_for_another_floor:
		# Keep `is_dead` true until the body has its final position. This also
		# lets the local death overlay finish when respawn returns to the exact
		# point where the player died.
		player.is_dead = false
	arena.corpse_ledger.mark_respawned(player)
	arena._cancel_run_event_for_peer(player.owner_peer_id)


## Stamps the authority's mist verdict (RFC 0013 B3, D-OVERKILL) on a body that
## has just died, for its replication config to carry to every peer. One bool:
## the overkill it was decided from stays here (D-AUTH).
func _mark_mist(actor: Actor) -> void:
	actor.dissolves_to_mist = _may_mist(actor)


## An ordinary hostile `EnemySquare` (floor five's bravest is one) whose killing
## blow was its first hit, from full HP, at or above the threshold
## (`KillingBlow.dissolves_to_mist`). Never a boss, a persona-backed body or a
## hazard kill: the mist shows the player's power, not the floor's. Only an
## `EnemySquare` can mist, so only `enemy_square.tscn` replicates the verdict.
func _may_mist(actor: Actor) -> bool:
	return (
		actor is EnemySquare
		and actor.disposition_kind() == Actor.DISPOSITION_HOSTILE
		and actor.persona_id.is_empty()
		and actor.actor_id != FloorSpawner.BOSS_ACTOR_ID
		and not HazardTick.is_source(actor.last_killer_id)
		and actor.killing_blow != null
		and actor.killing_blow.dissolves_to_mist()
	)


func _sweep_finished_fades() -> void:
	var actors := _arena().actors
	# A client can receive a replicated hp drop without running the authority's
	# `handle_death`, so discover remote corpses from the tree before measuring
	# their local fade clock.
	for child in actors.get_children():
		if child is not Actor or child is PlayerActor:
			continue
		var actor := child as Actor
		if actor.hp <= 0.0 and not _dying_non_players.has(actor):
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


## The one `death` emitter. Reported from here rather than from `Actor` because
## the floor index is the arena's. Three kinds of body report:
##
## - a persona-backed body, which owes the floor a replacement (C4);
## - a player, who never carries a persona: its death is where the oracle learns
##   what that body keeps (D-DEATH, RFC 0007 B3);
## - any body hostile at its death (RFC 0013 B2, the clause
##   `RunState._record_hostile_defeat` credits), floor five's bravest included,
##   so the kill reaches the oracle's record. An anonymous neutral or friendly
##   body stays silent: no persona to replace and no defeat to record.
##
## A non-player's frame leaves at the killing blow itself (D-BRAVEST).
## `kept_skills` rides only when a let go named any, in the order named (RFC 0011),
## and `bought_slot` only when that let go bought a slot — the
## contract refuses an empty string or null, so nothing kept is the key's
## absence. The list goes as a plain `Array`: the contract check refuses a
## `PackedStringArray`. A player's killer is the blow that downed it. A body
## with no killer on record names itself, the convention a bleed-out already
## reports under, since `EventSink.submit_death` refuses an empty killer.
##
## Every frame carries the killing blow's `overkill` and `verb`, and its
## `damage_type` when typed (RFC 0013 B2, D-OVERKILL), as `Actor.take_damage`
## measured them on the authority; a death with no blow on record reports
## `KillingBlow.unmeasured()`.
func _report_persona_death(actor: Actor) -> void:
	var is_player := actor is PlayerActor
	if (
		not is_player
		and actor.persona_id.is_empty()
		and actor.disposition_kind() != Actor.DISPOSITION_HOSTILE
	):
		return
	var killer := _attribution_id(actor)
	_note_for_record(actor)
	var payload := {
		"actor": actor.actor_id,
		"floor": _arena().floor_index,
		"killer": killer,
		"t_ms": _arena().now_tick(),
	}
	var blow := actor.killing_blow if actor.killing_blow != null else KillingBlow.unmeasured()
	payload.merge(blow.report_fields())
	var player := actor as PlayerActor
	if is_player and not player._pending_death_kept_skill_ids.is_empty():
		payload[ContractLinkChecks.KEPT_SKILLS_FIELD] = Array(player._pending_death_kept_skill_ids)
		if player._pending_death_bought_slot:
			payload[ContractLinkChecks.BOUGHT_SLOT_FIELD] = true
	EventSink.submit_death(payload)


## What the offline record keeps of a death (RFC 0010 D-MEMORY),
## filed under the same floor the death
## frame names: a persona's name and its killer's kind, or the names of the
## skills a player kept. Names are read from the ledger now, before the death
## settles and prunes it. Nothing when no record is armed.
func _note_for_record(actor: Actor) -> void:
	var record := _arena().floor_loader.local_record
	if record == null or not record.is_armed():
		return
	if not actor is PlayerActor:
		# A hostile with no persona reports its death too (RFC 0013 B2), but the
		# record keeps persona names only.
		if actor.persona_id.is_empty():
			return
		var kind := LocalRecord.killer_kind(actor.last_killer_id)
		record.note_death(_arena().floor_index, actor.persona_id, actor.persona_name, kind)
		return
	var kept_ids := (actor as PlayerActor)._pending_death_kept_skill_ids
	if kept_ids.is_empty():
		return
	var names: Array[String] = []
	for entry: Dictionary in SkillLedger.skills_for(actor.actor_id):
		if kept_ids.has(String(entry.get("id", ""))):
			names.append(String(entry.get("name", "")))
	record.note_kept(names)


func _attribution_id(actor: Actor) -> String:
	var attribution := actor.last_killer_id
	if attribution.is_empty():
		attribution = (
			actor.downed_by
			if actor is PlayerActor and not actor.downed_by.is_empty()
			else actor.actor_id
		)
	return attribution


## A downed frame is a player's alone: only a player is ever downed (D-BRAVEST),
## and its downed frame has no other path to the oracle — the state RFC 0006
## built the whole bleed around. Not gated on `persona_id`, which is always
## empty on a player body. A hostile or NPC sends only its `death` frame.
func _report_persona_downed(player: PlayerActor, downing_ordinal: int) -> void:
	var downed_by := _attribution_id(player)
	(
		EventSink
		. submit_downed(
			{
				"actor": player.actor_id,
				"floor": _arena().floor_index,
				"downed_by": downed_by,
				"hp_max": player.hp_max,
				"downing_ordinal": downing_ordinal,
				"t_ms": _arena().now_tick(),
			}
		)
	)


## One downed panel option, reported where the downing it follows would be.
## Deliberately *not* gated on `persona_id` the way `_report_persona_death`'s
## non-player branch is: that gate is C4's backfill bookkeeping plus the hostile
## defeats RFC 0013 B2 reports — an anonymous neutral body stays silent — while
## every body that resolves a panel option is a player, and a player never
## carries a persona. Gating here would drop every frame this reporter exists to
## send.
##
## Names its payer on every paid frame (D-SACRIFICE), and the paying skill
## exactly when a skill paid, the pairing the contract requires. `cost` is in
## that payer's own units. A let go pays nothing, so its frame names no payer at
## all — the captured `36_panel_let_go` shape — and what it keeps rides the death
## frame instead.
func _report_persona_panel_resolved(
	actor: Actor,
	option: String,
	outcome: String,
	cost: float,
	paid_with := ContractLinkChecks.PAID_WITH_DEFAULT,
	skill_id := "",
) -> void:
	var payload := {
		"actor": actor.actor_id,
		"floor": _arena().floor_index,
		"option": option,
		"outcome": outcome,
		"cost": cost,
		"hp_max": actor.hp_max,
		"t_ms": _arena().now_tick(),
	}
	if option != DownedResolver.LET_GO:
		payload["paid_with"] = paid_with
		if paid_with == ContractLinkChecks.PAID_WITH_SKILL:
			payload["skill_id"] = skill_id
	EventSink.submit_panel_resolved(payload)
