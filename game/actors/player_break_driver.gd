class_name PlayerBreakDriver
extends RefCounted

## What a broken player's body does with the break (D-SOCIAL): the mirror of
## `EnemySquare._tick_break_state`, driven from `PlayerActor._physics_process`
## while `will_break_state` is set. Each branch moves the body through the same
## requests a movement key or a strike press makes (D-INPUT), so the authority
## still gates every one of them (D-AUTH).
##
## Stateless and static, like `StatModifiers` and `StrikeSwing`. Moved out of
## `PlayerActor` (#757), which sat at gdlint's `max-file-lines` ceiling and is at
## its public-method ceiling, so `tick` is the only entry and adds nothing to the
## body. Both latches, `_turn_move_held` and `_betray_request_latched`, stay on
## the body: `_poll_turn_move` and the break-transition hooks share them there,
## and the suites set them directly.


## What a broken player's body does with the break, dispatched the way
## `EnemySquare._tick_break_state` dispatches a square's. Every state with
## nowhere to go holds still and gives its turn up.
static func tick(player: PlayerActor) -> void:
	match player.will_break_state:
		SocialParams.FLEE_STATE, SocialParams.EXTRACT_STATE:
			_break_step_toward_or_away(player, player._attention_target(), true)
		SocialParams.FOLLOW_STATE:
			_tick_following(player)
		SocialParams.BETRAY_STATE:
			_tick_betrayal(player)
		_:
			_hold_still_and_pass_broken_turn(player)


## The four break branches with nowhere to go all give up the same way — held
## still, turn passed rather than left open (D-ORDER).
static func _hold_still_and_pass_broken_turn(player: PlayerActor) -> void:
	player.movement_component.input_direction = Vector2.ZERO
	player.movement_component.hard_stop()
	_pass_broken_turn(player)


## One move toward (or, fleeing, away from) `target`: one board step through
## the same request a movement key makes (D-INPUT), and only on this body's own
## turn (D-TURN). A body outside an arena has no turn to take and holds still.
##
## The step shares `_turn_move_held` with `_poll_turn_move`'s own edge
## latch: a step fires once, then holds until it stops being this player's
## turn. Out of combat `is_player_turn` never goes false on its own, so a break
## there takes exactly one step and holds for the rest of the break — the
## latch only clears again at `_on_break_entered`/`_leave_break_state` (the
## authority) or `_track_break_transition` (a replicated change). On the
## authority that break no longer lasts: it ends at the next
## `VerbController._tick_break_expiry` once no hostile is in reach (#871); the
## latch note stays accurate for a remote client in the frames before the
## replicated clear arrives. In an active fight the phase change after a real
## step clears it before the player's next turn, so the chase continues turn
## over turn.
static func _break_step_toward_or_away(player: PlayerActor, target: Actor, flee: bool) -> void:
	if target == null:
		_hold_still_and_pass_broken_turn(player)
		return
	var arena := Arena.containing(player)
	if arena == null:
		_hold_still_and_pass_broken_turn(player)
		return
	player.movement_component.input_direction = Vector2.ZERO
	player.movement_component.hard_stop()
	if not arena.turn_controller.is_player_turn(player):
		player._turn_move_held = false
		return
	if player._turn_move_held:
		return
	var toward := (target.global_position - player.global_position).normalized()
	if toward.is_zero_approx():
		_hold_still_and_pass_broken_turn(player)
		return
	player._turn_move_held = true
	arena.turn_controller.request_player_move_step(player, -toward if flee else toward)


static func _tick_following(player: PlayerActor) -> void:
	var target := player._attention_target()
	if (
		target == null
		or (
			player.edge_distance_to(target)
			<= player.verb_controller.social_params.follow_distance_px
		)
	):
		_hold_still_and_pass_broken_turn(player)
		return
	_break_step_toward_or_away(player, target, false)


## Walks at the body it was turned on and swings once in reach, through the same
## request a strike press makes — the authority still gates it (D-AUTH). A
## landed or refused swing is the turn's decision, so it needs no pass.
static func _tick_betrayal(player: PlayerActor) -> void:
	var target := player._attention_target()
	if target == null:
		_hold_still_and_pass_broken_turn(player)
		return
	if (
		player.edge_distance_to(target)
		<= player.verb_controller.modified_spec(VerbParams.STRIKE).range
	):
		if _betray_may_request(player):
			player.request_battle_action(VerbParams.STRIKE, target)
			if _betray_uses_beat_latch(player):
				player._betray_request_latched = true
		return
	player._betray_request_latched = false
	_break_step_toward_or_away(player, target, false)


## Keeps a refused swing from also spending a reliable RPC every physics frame it
## stays in reach. The server is the gate either way (D-AUTH); this only saves
## the network. Where this body reads its own cooldown it is edge-triggered on
## that; a remote client's `cooldowns` and `turn_count` do not replicate, so it
## reads 0 there, and its `is_player_turn` answers true whenever in combat
## (`TurnBasedCombat.is_player_turn`), so neither can throttle. It asks once per
## beat instead. The beat is the turn-native tick (D-TURN) with no wall-clock
## retry; how a cooldown counts in turns is D-TURN's open question, so nothing
## here decides it (D-COOLDOWN).
static func _betray_may_request(player: PlayerActor) -> bool:
	if _betray_uses_beat_latch(player):
		return not player._betray_request_latched
	return player.verb_controller.cooldown_remaining_turns(VerbParams.STRIKE) <= 0


## A disabled controller never emits a beat, so the latch would never re-arm;
## that peer (a bare fixture) keeps the local read, as do the host and offline.
static func _betray_uses_beat_latch(player: PlayerActor) -> bool:
	if not player._has_active_multiplayer_peer() or player.multiplayer.is_server():
		return false
	var arena := Arena.containing(player)
	return arena != null and arena.turn_controller.enabled


## A broken turn with nowhere to go is passed, not held open, or it would stall
## the shared queue (D-ORDER). A no-op outside a turn-based fight.
static func _pass_broken_turn(player: PlayerActor) -> void:
	var arena := Arena.containing(player)
	var turn_based_combat := (
		arena != null
		and arena.turn_controller.enabled
		and arena.turn_controller.is_combat_for(player)
	)
	if turn_based_combat and arena.turn_controller.is_player_turn(player):
		arena.turn_controller.pass_player_turn(player)
