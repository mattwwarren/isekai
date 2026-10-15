class_name TurnBasedCombat
extends Node

## Authority-owned pause-at-decision clock for the mechanics playground. The
## existing verb controller still resolves every effect and emits every Event;
## this node only decides when a player gets a choice and when a telegraphed
## enemy response lands.

signal phase_changed(phase: Phase, turn_number: int)
## Presentation-only beat playback. Resolution remains synchronous and seeded;
## local screen surfaces use this duration to pace their beat presentation. The
## authority broadcasts it through `_broadcast_beat_playback` below.
signal beat_playback_started(duration_ms: int, turn_number: int)

enum Phase { PLAYER, ENEMY }

const STRIP_ARCHETYPE_KEY := "archetype"
const STRIP_COUNT_KEY := "count"
const REMOTE_STEP_RELEASED_OFF_TURN := "released_off_turn"

const TURN_ACTIONS := [
	"dodge",
	"strike",
	"observe",
	"persuade",
	"intimidate",
	"deceive",
	"soothe",
	"block",
	"jump",
]
const TURN_MOVE_DIRECTIONS := {
	"move_up": Vector2.UP,
	"move_down": Vector2.DOWN,
	"move_left": Vector2.LEFT,
	"move_right": Vector2.RIGHT,
}

## The launch bootstrap enables this for every real launch; there is no launch
## that runs without the turn clock. The scene default stays disabled because
## gdUnit4 suites build bare arena fixtures without `GameBootstrap` and switch
## the clock on only when the behaviour under test needs it.
@export var enabled := false

var phase := Phase.PLAYER
var turn_index := 0
## D-CLOCK: the tick of the last action anyone took, run-scoped and owned by the
## authority. Never reset at a fight or floor boundary and never decreases.
var current_tick := 0

var _arena: Arena = null
## D-ORDER: every player in the fight, in turn order; the front is whose turn it
## is. One player is a queue of one that rotates back to itself every turn.
var _turn_queue: Array[PlayerActor] = []
## Always `_turn_queue`'s front, or null — kept in step at every queue mutation
## (`_sync_turn_player`) so the reads that only ask "whose turn is it" stay one
## field wide.
var _turn_player: PlayerActor = null
var _battle_started := false
## Clock-ordered, and a hostile due twice before the next decision is in it twice.
var _pending_attacks: Array[EnemySquare] = []
## The same beat folded into horde entries (D-GROUP) for the turn strip. Never
## read by resolution: a member's group can neither gate nor fan out its strike.
var _pending_groups: Array[HordeGroupAction] = []
var _clock := TimelineClock.new()
var _tracked_hostiles: Dictionary = {}
## The turn player's own due tick when its tells were prepared: the beat's floor,
## before which no hostile is due (`TimelineClock.due_action_plan`).
var _beat_floor := 0
## The server's accepted position for every remote body (D-AUTH, #497).
var _step_audit := RemoteStepAudit.new()
## The undecided-front bound (D-ORDER, #635) and its pick holds (#672); its doors
## are `_release_idle` and `_release_pick_hold`.
var _idle_bound := TurnIdleBound.new()

@onready var _remote_player_protocol: RemotePlayerProtocol = $RemotePlayerProtocol


func _ready() -> void:
	_arena = get_parent() as Arena


func _physics_process(_delta: float) -> void:
	if not is_multiplayer_authority():
		return
	# Ahead of the sweep below, so no queued body is judged at a step the audit
	# is about to revert, and with no battle started, since a walk is judged too.
	_audit_remote_players()
	if not _battle_started:
		_tick_idle_bound()
		return
	# Any queued player who is gone or out of a fight drops out alone; the fight
	# ends only when nobody is left in it. A peer disconnect can queue_free a
	# queued body before this node gets its next physics tick, so validity is
	# checked on the untyped entry before it reaches is_combat_for()'s typed
	# parameter, which GDScript would reject an already-freed object at. Back to
	# front, so every later entry is settled before the front is, and a promoted
	# front is never a freed one.
	for index: int in range(_turn_queue.size() - 1, -1, -1):
		if index >= _turn_queue.size():
			continue
		var entry: Variant = _turn_queue[index]
		if not is_instance_valid(entry) or not is_combat_for(entry as PlayerActor):
			_remove_queue_slot(index)
	_remote_player_protocol.sync_turn_permissions()
	_tick_idle_bound()


## D-ORDER's bound on an undecided front: an expired front is protected, so it
## leaves the queue unspent. A released body that could not join yet joins on
## the first frame it may act; one already queued needs nothing more.
func _tick_idle_bound() -> void:
	var front: PlayerActor = null
	if _battle_started and phase == Phase.PLAYER and is_combat_for(_turn_player):
		front = _turn_player
	var expired := _idle_bound.tick(front, turn_index, front != null and _pick_owed(front))
	if expired != null and _idle_bound.protect(expired):
		_remove_from_queue(expired)
	for body: PlayerActor in _idle_bound.unjoined():
		if _turn_queue.has(body):
			_idle_bound.joined(body)
		elif _body_may_act(body):
			_begin_or_join_battle(body)
			_idle_bound.joined(body)


## The door an input releases through (R9h); `_release_pick_hold` is the other.
## Only the authority releases, and never a body held for a pick it still owes.
func _release_idle(player: PlayerActor, reason: String) -> bool:
	if _is_held_for_pick(player) and _pick_owed(player):
		return false
	return is_multiplayer_authority() and _idle_bound.release(player, reason)


## Holds a body whose level-up menu is open (#672): protected and out of the
## queue. The authority and `enabled` guards are its one caller's.
func _hold_for_pick(player: PlayerActor) -> void:
	if _idle_bound.hold_for_pick(player):
		_remove_from_queue(player)


## The door for a pick hold that ends with no input (#672). It alone passes the
## `_pick_owed` refusal, and it never ends an undecided protection.
func _release_pick_hold(player: PlayerActor, reason: String) -> bool:
	return _idle_bound.release_pick_hold(player, reason)


## Whether `player` is a recorded pick hold; never a solo or undecided body.
func _is_held_for_pick(player: PlayerActor) -> bool:
	return _idle_bound.is_pick_held(player)


## A release at a site with no join of its own: the released body joins the back
## of the queue at that moment (D-ORDER).
func _release_and_join(player: PlayerActor, reason: String) -> void:
	if _release_idle(player, reason):
		_begin_or_join_battle(player)


## An actor's readable battle radius is the widest targeted verb available to
## that build. Observe can start a decision at 260px and a social upgrade that
## changes reach remains a future single-point change.
##
## Takes any `Actor`, not just a `PlayerActor` (B4): D-MANA gates a hostile's own
## mana spend on the same "in combat" question, and the body only ever reads
## `Actor`-level members.
static func reach_px(actor: Actor) -> float:
	if actor == null or actor.verb_controller == null:
		return 0.0
	var reach := 0.0
	for verb: String in VerbController.TARGETED_VERBS:
		var spec := actor.verb_controller.modified_spec(verb)
		if spec != null:
			reach = maxf(reach, spec.range)
	return reach


## A fight begins when an *opponent* is inside one of the asking actor's targeted
## verb ranges. The radius is still what makes the action surface appear; the
## turn-based build freezes hostile realtime AI before that point as well, so an
## enemy never advances or oscillates in response to a player's wall-clock move.
##
## `Actor.is_opponent_of`, not `_is_standing_hostile`: the question here is
## relative to whoever is asking. The absolute check happened to read correctly
## while this was `PlayerActor`-scoped, but for a hostile caller it would ask
## "is another hostile nearby" instead of "is the player nearby", and a hostile's
## own mana would never gate (D-MANA: every actor, hostile or not).
func is_combat_for(actor: Actor) -> bool:
	if not enabled or _arena == null or actor == null or not is_instance_valid(actor):
		return false
	if not actor.is_targetable():
		return false
	return _opponent_within_reach(actor, actor.global_position)


## `is_combat_for`'s reach test as if `actor` stood at `at`: the gap is
## `Actor.edge_distance_to`'s, with `at` in place of the body's own position.
func _opponent_within_reach(actor: Actor, at: Vector2) -> bool:
	if _arena == null or actor == null:
		return false
	var reach := reach_px(actor)
	for child in _arena.actors.get_children():
		if child is Actor and actor.is_opponent_of(child as Actor):
			var other := child as Actor
			var gap := at.distance_to(other.global_position) - actor.half_extent()
			if maxf(0.0, gap - other.half_extent()) <= reach:
				return true
	return false


## The enemy's movement child continues to tick after its parent returns, so
## `EnemySquare` asks this method before every real-time step and hard-stops both
## the FSM and stale velocity while turn-based combat is enabled. This applies
## outside the readable combat radius too: until the combat rules are settled,
## hostile movement is never a realtime side effect of player movement.
func should_pause_enemy(enemy: EnemySquare) -> bool:
	if not enabled or _arena == null or enemy == null or not _is_standing_hostile(enemy):
		return false
	# The First Loan prompt deliberately makes the player's body non-targetable
	# until its choice is accepted. That must not reopen the realtime enemy FSM:
	# otherwise a listen server with no remote clients lets hostiles spend turns
	# against neutral NPCs while the local player is still choosing a skill.
	# Turn-based mode owns hostile movement/attacks regardless of whether a
	# targetable player currently exists; a player action is what advances it.
	return true


## A pure read with no side effects: it never starts a fight or joins the turn
## queue. `_begin_or_join_battle` is the one explicit place a fight begins or a
## player joins one already in progress.
func is_player_turn(player: PlayerActor) -> bool:
	if not _body_may_act(player):
		return false
	if not enabled:
		return true
	# The server owns the phase. Its per-player permission is replicated with the
	# body so a queued client stops predicting before the audit has to revert it.
	if not is_multiplayer_authority():
		return not player.turn_queue_member or player.turn_input_allowed
	if not is_combat_for(player):
		return true
	if _turn_player != player:
		return false
	return phase == Phase.PLAYER


## The local panel uses the replicated per-player permission as a hint; the
## authority still validates every request against its exact phase and queue.
## Like `is_player_turn`, this is a pure read with no side effects.
func can_player_act(player: PlayerActor) -> bool:
	if not _body_may_act(player):
		return false
	if not enabled:
		return true
	# Replicated permission limits queued clients; every request is still checked
	# against the authority's own queue and phase.
	if not is_multiplayer_authority():
		return is_player_turn(player)
	if not is_combat_for(player):
		return true
	return is_player_turn(player)


## This body owes a level-up pick, which only its own decision waits on (#610);
## a pick has no clock (#672).
func _pick_owed(player: PlayerActor) -> bool:
	return _arena != null and _arena.run_level_up.has_pending(player)


func pending_attack_count(player: PlayerActor) -> int:
	if player != _turn_player or not _battle_started:
		return 0
	return _pending_attacks.size()


## The turn strip's rows (D-GROUP): each horde entry due in the prepared beat, in
## clock order, as its archetype and member count — nothing else, so no HP, will,
## speed or tick can reach the screen through here. A group's count is only the
## members that will strike this beat — the ones that also prepared a tell into
## `_pending_attacks`, i.e. in strike range. A member out of range still acts as
## it does today but is not counted as incoming, and a group with no member in
## range is not shown at all.
func pending_strip_entries(player: PlayerActor) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if player != _turn_player or not _battle_started:
		return entries
	var striking: Dictionary = {}
	for enemy: EnemySquare in _pending_attacks:
		striking[enemy] = true
	for group: HordeGroupAction in _pending_groups:
		var in_range_count := 0
		for member: EnemySquare in group.members:
			if striking.has(member):
				in_range_count += 1
		if in_range_count > 0:
			entries.append({STRIP_ARCHETYPE_KEY: group.archetype, STRIP_COUNT_KEY: in_range_count})
	return entries


## D-PACE: the fastest speed among `player` and every standing hostile, which a
## beat's playback is paced by. Read beside resolution, never by it.
func fastest_speed_present(player: PlayerActor) -> float:
	var fastest_body := _fastest_body_present(player)
	return 0.0 if fastest_body == null else fastest_body.speed


## The actual presentation interval for one beat. It uses the clock's fixed unit
## and the fastest body only to pace the playback, never to reschedule actions.
func beat_playback_duration_ms(player: PlayerActor) -> int:
	var fastest_body := _fastest_body_present(player)
	return 0 if fastest_body == null else TimelineClock.interval(fastest_body)


func _fastest_body_present(player: PlayerActor) -> Actor:
	if player == null:
		return null
	var fastest: Actor = player
	for child in _arena.actors.get_children():
		if child is EnemySquare and _is_standing_hostile(child as EnemySquare):
			if (child as EnemySquare).speed > fastest.speed:
				fastest = child as EnemySquare
	return fastest


## Forces a fresh battle with exactly this player at the front of a queue of one,
## unless it already holds the turn.
func begin_battle(player: PlayerActor) -> void:
	_begin_battle(player)


## The one explicit place a fight begins or a player joins one already in
## progress (D-TURN, D-ORDER). Called only where a player's own body is
## actually attempting a decision while within combat range — a verb request,
## a movement step, an input that ends an idle protection, or the per-frame
## combat gate for the local player's own body. `is_player_turn` and
## `can_player_act` are pure reads and never call this themselves.
##
## A remote body's displacement is judged first, ahead of the frozen-body return,
## so the fight is never joined at a step the server has not accepted. A
## `decided` caller is a decision request, which ends an idle protection first.
func _begin_or_join_battle(player: PlayerActor, decided := false) -> void:
	if decided:
		_release_idle(player, TurnIdleBound.REASON_DECISION)
	_audit_remote_step(player)
	if not _body_may_act(player):
		return
	if not is_multiplayer_authority() or not enabled or not is_combat_for(player):
		return
	_ensure_enqueued(player)


func _begin_battle(player: PlayerActor) -> void:
	if not is_multiplayer_authority() or not enabled or player == null or player.is_game_over:
		return
	if _battle_started and _turn_player == player:
		return
	_end_battle()
	_start_queue_with(player)


## The clock's bootstrap, shared by `begin_battle` and the first player to join
## an empty queue: turn one, that player's tells prepared.
func _start_queue_with(player: PlayerActor) -> void:
	_enter_clock(player)
	_turn_queue.clear()
	_turn_queue.append(player)
	_sync_turn_player()
	_battle_started = true
	phase = Phase.PLAYER
	turn_index = 1
	_prepare_attacks(player)
	_remote_player_protocol.sync_turn_permissions()
	phase_changed.emit(phase, turn_index)


## Joins `player` to the back of the queue if it is not already in it. Only a
## player joining an empty queue starts the clock; anyone else waits their turn.
func _ensure_enqueued(player: PlayerActor) -> void:
	if _turn_queue.has(player):
		return
	if _turn_queue.is_empty():
		_begin_battle(player)
		return
	_enter_clock(player)
	_turn_queue.append(player)
	_remote_player_protocol.sync_turn_permissions()


## A body entering a fight is due no earlier than now, and keeps its place if it
## is legitimately ahead (D-CLOCK; settled A1).
func _enter_clock(player: PlayerActor) -> void:
	player.next_at = maxi(player.next_at, current_tick)


func _commit_action(body: Actor, not_before: int = 0) -> void:
	current_tick = maxi(current_tick, _clock.advance(body, not_before))


## Out-of-fight steps and verbs spend run-clock time and restore mana at its
## configured rate; only the authority calls this via `Arena.on_turn_consumed`.
func advance_out_of_fight(body: Actor) -> void:
	if body == null or (body.verb_controller != null and body.verb_controller.is_in_combat()):
		return
	var previous_tick := current_tick
	var acted_at := _clock.advance(body, current_tick + TimelineClock.interval(body))
	current_tick = maxi(current_tick, acted_at)
	body.mana_component.recharge_out_of_combat(current_tick - previous_tick)


## Drops `player` from wherever it stands in the queue (D-ORDER). See
## `_remove_queue_slot` for what happens to the fight.
func _remove_from_queue(player: PlayerActor) -> void:
	var index := _turn_queue.find(player)
	if index >= 0:
		_remove_queue_slot(index)


## The one place a queued player leaves mid-fight without spending a turn. An
## empty queue ends the battle; otherwise, if the leaver held the turn, the next
## player's turn opens at once on the same `turn_index` — leaving is not a
## decision, so nobody's clock advances for it. Takes an index rather than the
## body so `_physics_process` can drop an entry that has already been freed.
func _remove_queue_slot(index: int) -> void:
	var was_front := index == 0
	_turn_queue.remove_at(index)
	_sync_turn_player()
	if _turn_queue.is_empty():
		_end_battle()
		return
	if not was_front:
		_remote_player_protocol.sync_turn_permissions()
		return
	# The leaver's tells were aimed at a body that is no longer taking a turn.
	_cancel_pending_attacks()
	_prepare_attacks(_turn_player)
	phase = Phase.PLAYER
	_remote_player_protocol.sync_turn_permissions()
	phase_changed.emit(phase, turn_index)


func _sync_turn_player() -> void:
	if _turn_queue.is_empty() or not is_instance_valid(_turn_queue[0]):
		_turn_player = null
	else:
		_turn_player = _turn_queue[0]


## The steps every turn-spending decision shares once it has resolved: the
## waiting tells land, the queue rotates, and the clock advances. Returns the
## player whose turn opens next, or null when nobody is left in the fight and
## the battle has ended. Stops short of preparing that player's tells so
## `_finish_player_move` can run `Arena.on_turn_consumed` at its existing point
## in the sequence; each caller finishes with the same three-line tail.
func _consume_turn(player: PlayerActor) -> PlayerActor:
	var duration_ms := beat_playback_duration_ms(player)
	if multiplayer.has_multiplayer_peer():
		_broadcast_beat_playback.rpc(duration_ms, turn_index)
	else:
		_broadcast_beat_playback(duration_ms, turn_index)
	phase = Phase.ENEMY
	phase_changed.emit(phase, turn_index)
	# The decision resolves first; the hostiles it answers land after it (D-CLOCK).
	_commit_action(player)
	_resolve_pending_attacks(player)
	_rotate_queue_after_turn(player)
	if _turn_queue.is_empty():
		_end_battle()
		return null
	turn_index += 1
	return _turn_queue[0]


## D-PACE is presentation state, but it is still authority-owned: every local
## turn strip must start the same beat interval as the authority computed.
@rpc("authority", "call_local", "reliable")
func _broadcast_beat_playback(duration_ms: int, beat_turn: int) -> void:
	beat_playback_started.emit(duration_ms, beat_turn)


## Pops the player who just decided off the front and re-appends it at the back
## if it is still in the fight, sweeping any other queued player who has left it
## in the same pass — the same eligibility `_physics_process` applies.
func _rotate_queue_after_turn(player: PlayerActor) -> void:
	var kept: Array[PlayerActor] = []
	for entry: Variant in _turn_queue:
		if _stays_queued(entry) and entry != player:
			kept.append(entry as PlayerActor)
	if _stays_queued(player):
		kept.append(player)
	_turn_queue = kept
	_sync_turn_player()


func _stays_queued(entry: Variant) -> bool:
	if not is_instance_valid(entry):
		return false
	var player := entry as PlayerActor
	return not player.is_dead and not player.is_game_over and is_combat_for(player)


## Called by `VerbController` after a player action has been recorded. The
## action applies first, then already-telegraphed enemy responses land, which
## makes Dodge/Block a readable answer instead of a race against wall time.
func player_action_resolved(player: PlayerActor, verb: String) -> void:
	if (
		not is_multiplayer_authority()
		or not enabled
		or not _battle_started
		or player != _turn_player
		or player.is_game_over
		or phase != Phase.PLAYER
		or not TURN_ACTIONS.has(verb)
	):
		return
	var next_player := _consume_turn(player)
	if next_player == null:
		return
	_prepare_attacks(next_player)
	phase = Phase.PLAYER
	_remote_player_protocol.sync_turn_permissions()
	phase_changed.emit(phase, turn_index)


## Remote players predict the step locally; the server measures and pairs it.
func player_move_resolved(player: PlayerActor) -> void:
	if not is_multiplayer_authority():
		_remote_player_protocol.send_move_request(player)
		return
	_finish_player_move(player)


## The touch D-pad and keyboard share the same predicted one-step movement.
func request_player_move_step(player: PlayerActor, direction: Vector2) -> bool:
	var remote_owner := (
		player != null
		and not is_multiplayer_authority()
		and player._has_active_multiplayer_peer()
		and player.is_local_player()
	)
	if remote_owner and (player._remote_move_pending or player._remote_move_waiting_for_turn):
		return false
	_begin_or_join_battle(player, player != null and not direction.is_zero_approx())
	if (
		player == null
		or direction.is_zero_approx()
		or not can_player_act(player)
		or player.movement_component == null
	):
		return false
	player.facing_direction = direction.normalized()
	var moved := player.movement_component.turn_step(direction, PlayerActor.TURN_MOVE_STEP_PX)
	# A combat move is a decision even when a wall rejects the step. Outside
	# combat, MovementComponent.post_move_step owns the normal turn-distance
	# accounting and a blocked step costs nothing; for a remote body the server
	# measures that walk itself (`_audit_remote_step`).
	if remote_owner or is_combat_for(player):
		player_move_resolved(player)
	return moved


@rpc("any_peer", "call_local", "reliable")
func request_player_move(actor_id: String) -> void:
	if not is_multiplayer_authority():
		return
	_remote_player_protocol.receive_legacy_move_request(
		actor_id, multiplayer.get_remote_sender_id()
	)


func _pair_remote_move(player: PlayerActor) -> bool:
	# A move RPC is a decision request: it releases before the audit reads combat.
	var released := _release_idle(player, TurnIdleBound.REASON_DECISION)
	var audit_result := _audit_remote_step(player, false)
	if str(audit_result.get(RemoteStepAudit.KEY_KIND, "")) == RemoteStepAudit.KIND_REVERT:
		if released:
			_begin_or_join_battle(player)
		return false
	var join := _may_join_now(player)
	if not _may_decide_now(player) and not join:
		return false
	var anchor := _step_audit.anchor_of(player.actor_id, player.global_position)
	var fighting_at_anchor := player.is_targetable() and _opponent_within_reach(player, anchor)
	# Refused off its turn like the host's releasing step (R6), and before
	# `settle_decision` moves the anchor past anything left to revert.
	if released and fighting_at_anchor and not _may_decide_now(player):
		var result := _step_audit.settle_non_move(player.actor_id, player.global_position)
		_revert_remote_step(player, result, REMOTE_STEP_RELEASED_OFF_TURN)
		_begin_or_join_battle(player)
		return false
	var credit_ok := fighting_at_anchor or join
	_step_audit.settle_decision(player.actor_id, player.global_position, credit_ok)
	return true


## A broken player's turn with nowhere for the break to take it (D-SOCIAL): the
## authority passes it rather than holding it open, since a held turn would stall
## the one shared queue for every other player in the fight (D-ORDER). The tail is
## `_finish_player_move`'s, which never touches the body. Same authority split as
## `player_move_resolved`: the break is driven on the owning peer, which for a
## remote player is not the server.
func pass_player_turn(player: PlayerActor) -> void:
	if not is_multiplayer_authority():
		if player != null and player._has_active_multiplayer_peer():
			request_pass_player_turn.rpc_id(1, player.actor_id)
		return
	_finish_player_move(player)


@rpc("any_peer", "call_local", "reliable")
func request_pass_player_turn(actor_id: String) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var player := _arena.actor_for_peer(sender_id) as PlayerActor
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "request_pass_player_turn"):
		return
	if not _admit_non_move_decision(player):
		return
	_begin_or_join_battle(player)
	_finish_player_move(player)


func _finish_player_move(player: PlayerActor) -> void:
	if (
		_pick_owed(player)
		or not _battle_started
		or player == null
		or player != _turn_player
		or player.is_game_over
		or phase != Phase.PLAYER
	):
		return
	var next_player := _consume_turn(player)
	if next_player == null:
		return
	_arena.on_turn_consumed()
	_prepare_attacks(next_player)
	phase = Phase.PLAYER
	_remote_player_protocol.sync_turn_permissions()
	phase_changed.emit(phase, turn_index)


## One downed panel option (D-DOWNED): the single resolver the keyboard, the
## downed panel, the touch buttons and the bot all ask (D-INPUT). Honoured for
## the caller's own body only, only while it is downed, and only for an option in
## the contract's closed set that the payer it names can cover (D-SACRIFICE) — so
## a repeat after the body stood up or died, or an unpayable ask, is a no-op
## without a latch. A skill pays only when the request names one the body holds
## with proficiency left: the authority never picks a skill for the body.
##
## The spend lands first, then what the option did, then the frame reporting it,
## then the affordability check that may fall the body through: a spend that
## leaves nothing payable is followed by the death with nothing kept, not by a
## panel offering only let go. Let go itself is paid by nothing and branches off
## before any of that (`GameOverFlow._let_go`): it reads only `kept_skill_ids` and
## `bought_slot`, never `paid_with` or `skill_id`.
##
## Only a ceiling payment is recorded for meditation to restore (D-DOWNED); a
## scar and a skill's proficiency are not given back. A skill payment is applied
## to the local ledger only offline: connected, the oracle owns proficiency and
## applies the sacrifice from the `panel_resolved` frame itself (RFC 0007 A1).
@rpc("any_peer", "call_local", "reliable")
func request_downed_action(
	actor_id: String,
	option: String,
	paid_with := ContractLinkChecks.PAID_WITH_DEFAULT,
	skill_id := "",
	kept_skill_ids := PackedStringArray(),
	bought_slot := false,
) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var player := _arena.actor_for_peer(sender_id) as PlayerActor
	if (
		SenderGuard.refuses_claim(player, actor_id, sender_id, "request_downed_action")
		or not player.is_downed
	):
		return
	if option == DownedResolver.LET_GO:
		_arena.game_over._let_go(player, kept_skill_ids, bought_slot)
		return
	var params := player.downed_panel_params
	var skill_available := player.can_sacrifice_skill(skill_id)
	var scar_available := player.can_sacrifice_scar()
	var payable := DownedResolver.can_afford_source(
		option, paid_with, player.hp_max, params, skill_available, scar_available
	)
	if not payable:
		return
	if paid_with == ContractLinkChecks.PAID_WITH_SCAR:
		_arena.run_state.scars += 1
		_arena.run_state.apply_to_player(player)
		_arena._sync_run_state_to_all_players()
	var ember_paid := option == DownedResolver.CALL_OUT and _arena.run_state.embers > 0
	var downing_ordinal := _arena.run_state.downing_count(player.actor_id)
	var rng := _arena.game_over._downed_rng(player)
	var result := DownedResolver.resolve(
		option, player.hp_max, params, rng, ember_paid, paid_with, downing_ordinal
	)
	player._downed_panel_attempts += 1
	player.hp_max = float(result["hp_max"])
	if paid_with == ContractLinkChecks.PAID_WITH_DEFAULT:
		player._downed_ceiling_spent += float(result["cost"])
	elif paid_with == ContractLinkChecks.PAID_WITH_SKILL and not OracleLink.is_active():
		SkillLedger.sacrifice_skill(player.actor_id, skill_id, float(result["cost"]))
	_arena.game_over._apply_downed_outcome(player, option, result)
	# D-ORDER: a call-out no ember paid for stays open for a living ally to
	# answer on their turn; one that landed closes it. Here rather than in
	# `GameOverFlow._apply_downed_outcome`, which returns before CALL_OUT on a fail.
	if option == DownedResolver.CALL_OUT:
		player.awaiting_call_out = str(result["outcome"]) == DownedResolver.FAIL
	_arena.game_over._report_persona_panel_resolved(
		player, option, str(result["outcome"]), float(result["cost"]), paid_with, skill_id
	)
	_arena.game_over._check_downed_afford_or_die(player)


## A living player spends their own turn standing up a downed ally whose
## call-out went unpaid (D-ORDER, D-EMBER): the answer the dead give for an
## ember, given by the living for a turn instead. Honoured for the caller's own
## body only, only on its own open turn, and only for a downed player whose
## call-out is still open — anything else is a no-op without a latch, the same
## shape as `request_downed_action`. The body already paid when it called, so the
## `panel_resolved` frame reports a success that cost nothing, and no ember is
## spent.
@rpc("any_peer", "call_local", "reliable")
func request_answer_call_out(responder_id: String, target_id: String) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var responder := _arena.actor_for_peer(sender_id) as PlayerActor
	if SenderGuard.refuses_claim(responder, responder_id, sender_id, "request_answer_call_out"):
		return
	if not _admit_non_move_decision(responder):
		return
	_begin_or_join_battle(responder)
	if (
		not _battle_started
		or phase != Phase.PLAYER
		or not can_player_act(responder)
		or responder != _turn_player
	):
		return
	var target := _arena.actor_for_id(target_id) as PlayerActor
	if (
		target == null
		or target == responder
		or not target.is_downed
		or not target.awaiting_call_out
	):
		return
	target.is_downed = false
	target.downed_by = ""
	target.hp = minf(target.downed_panel_params.call_out_stand_hp, target.hp_max)
	target.awaiting_call_out = false
	_arena.game_over._report_persona_panel_resolved(
		target, DownedResolver.CALL_OUT, DownedResolver.SUCCESS, 0.0
	)
	var next_player := _consume_turn(responder)
	if next_player == null:
		return
	_prepare_attacks(next_player)
	phase = Phase.PLAYER
	_remote_player_protocol.sync_turn_permissions()
	phase_changed.emit(phase, turn_index)


## The first other player, in tree order, whose call-out is still open — what
## the action panel and the touch surface offer to answer (D-INPUT). Display
## only: `request_answer_call_out` re-checks everything on the authority.
func call_out_awaiting_answer(responder: PlayerActor) -> PlayerActor:
	if _arena == null or responder == null:
		return null
	for child in _arena.actors.get_children():
		if child is PlayerActor and child != responder:
			var body := child as PlayerActor
			if body.is_downed and body.awaiting_call_out:
				return body
	return null


## The beat's tells (D-CLOCK): every hostile action due before `player`'s next
## decision, in clock order. That decision's tick is known before the player
## picks a verb, since a body's interval depends only on its speed.
func _prepare_attacks(player: PlayerActor) -> void:
	_pending_attacks.clear()
	_pending_groups.clear()
	if player == null or player.is_dead or player.is_game_over:
		return
	var hostiles: Array[EnemySquare] = []
	for child in _arena.actors.get_children():
		if child is EnemySquare and _is_standing_hostile(child as EnemySquare):
			var enemy := child as EnemySquare
			if not _tracked_hostiles.has(enemy):
				enemy.next_at = maxi(enemy.next_at, current_tick)
				_tracked_hostiles[enemy] = true
			hostiles.append(enemy)
	_beat_floor = player.next_at
	var next_decision := player.next_at + TimelineClock.interval(player)
	_pending_groups = _clock.due_action_grouped(
		hostiles, _beat_floor, next_decision, _arena.run_state
	)
	for enemy: EnemySquare in _clock.due_action_plan(
		hostiles, _beat_floor, next_decision, _arena.run_state
	):
		if enemy.prepare_turn_attack(player):
			_pending_attacks.append(enemy)


## Lands the beat's tells in the order they were prepared, committing each
## hostile's clock as it lands rather than when it was telegraphed.
func _resolve_pending_attacks(player: PlayerActor) -> void:
	var attacks := _pending_attacks.duplicate()
	_pending_attacks.clear()
	for enemy: EnemySquare in attacks:
		if is_instance_valid(enemy) and enemy.is_targetable():
			# A hostile due again in the same beat telegraphs again before it lands.
			if not enemy.has_pending_turn_attack():
				enemy.prepare_turn_attack(player)
			if not enemy.resolve_turn_attack().is_empty():
				_commit_action(enemy, _beat_floor)
	# Block is a decision in this mode, not a held real-time stance. Its one
	# response has happened; release it before the next panel choice.
	if player != null and player.blocking:
		player.blocking = false
		player.block_press_is_fresh = false
	# The beat a dodge answered has landed. A board step is a decision too but
	# never reaches `VerbController._resolve`, so the dodge is spent here rather
	# than protecting through a movement-only turn (D-WINDOW).
	if player != null:
		player.close_iframes()


func _body_may_act(player: PlayerActor) -> bool:
	if player == null or player.is_dead or player.is_downed or player.is_game_over:
		return false
	return not _pick_owed(player)


## Decision and join gates without reading combat at an unaccepted position.
func _may_decide_now(player: PlayerActor) -> bool:
	if not _body_may_act(player):
		return false
	return not _battle_running() or (player == _turn_player and phase == Phase.PLAYER)


func _may_join_now(player: PlayerActor) -> bool:
	return _body_may_act(player) and _battle_running() and not _turn_queue.has(player)


func _battle_running() -> bool:
	return _battle_started and not _turn_queue.is_empty()


func _is_audited(player: PlayerActor) -> bool:
	if player == null or _arena == null or not enabled or not is_multiplayer_authority():
		return false
	return multiplayer.has_multiplayer_peer() and not player.is_multiplayer_authority()


func _audit_remote_players() -> void:
	if not enabled or _arena == null or not multiplayer.has_multiplayer_peer():
		return
	_step_audit.tick()
	var present: Array[String] = []
	for child in _arena.actors.get_children():
		if child is PlayerActor and _is_audited(child as PlayerActor):
			var player := child as PlayerActor
			present.append(player.actor_id)
			_audit_remote_step(player)
	_step_audit.forget_missing(present)


func _audit_remote_step(player: PlayerActor, pair_opener := true) -> Dictionary:
	if not _is_audited(player):
		return {}
	var id := player.actor_id
	var at := player.global_position
	var ctx := _audit_context(player)
	var from := _step_audit.anchor_of(id, at)
	var result := _step_audit.judge(id, at, ctx)
	match str(result[RemoteStepAudit.KEY_KIND]):
		RemoteStepAudit.KIND_WALK:
			var steps := int(result[RemoteStepAudit.KEY_STEPS])
			# Released first, so the walk is billed in the released state (R9c).
			var released := steps > 0 and _release_idle(player, TurnIdleBound.REASON_STEP)
			for _step: int in steps:
				_arena.on_turn_consumed(player)
			if released:
				_begin_or_join_battle(player)
		RemoteStepAudit.KIND_REVERT:
			var reason := "off_turn"
			if bool(ctx[RemoteStepAudit.CTX_FROZEN]):
				reason = "frozen"
			elif at.distance_to(from) > RemoteStepAudit.LEASH_PX:
				reason = "over_leash"
			_revert_remote_step(player, result, reason)
		_:
			if (
				pair_opener
				and _step_audit.is_held(id)
				and not _battle_running()
				and not bool(ctx[RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR])
				and bool(ctx[RemoteStepAudit.CTX_ENDS_IN_COMBAT])
			):
				_step_audit.settle_decision(id, at, false)
				_begin_or_join_battle(player)
				_finish_player_move(player)
	return result


func _audit_context(player: PlayerActor) -> Dictionary:
	var free_rebase := player.is_dead or player.is_game_over or not _arena.is_floor_loaded()
	var anchor := _step_audit.anchor_of(player.actor_id, player.global_position)
	# A protected body is judged as the same body unprotected (#635).
	var present := player.is_targetable() or player.turn_idle_protected
	return {
		RemoteStepAudit.CTX_FREE_REBASE: free_rebase,
		RemoteStepAudit.CTX_FROZEN: not free_rebase and (player.is_downed or _pick_owed(player)),
		RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR: present and _opponent_within_reach(player, anchor),
		RemoteStepAudit.CTX_ENDS_IN_COMBAT:
		present and _opponent_within_reach(player, player.global_position),
		RemoteStepAudit.CTX_MAY_DECIDE: _may_decide_now(player),
		RemoteStepAudit.CTX_MAY_JOIN: _may_join_now(player),
	}


func _revert_remote_step(player: PlayerActor, result: Dictionary, reason: String) -> void:
	var to: Vector2 = result[RemoteStepAudit.KEY_TO]
	player.global_position = to
	player.velocity = Vector2.ZERO
	if not bool(result[RemoteStepAudit.KEY_NOTIFY]):
		return
	push_warning("step audit: reverted %s (%s)" % [player.actor_id, reason])
	if _arena.run_state._peer_is_connected(player.owner_peer_id):
		_correct_remote_position.rpc_id(player.owner_peer_id, player.actor_id, to)


@rpc("authority", "call_remote", "reliable")
func _correct_remote_position(actor_id: String, to: Vector2) -> void:
	if is_multiplayer_authority() or _arena == null:
		return
	var player := _arena.actor_for_id(actor_id) as PlayerActor
	if player != null and player.is_multiplayer_authority():
		player._apply_position_correction(to)


func _admit_non_move_decision(player: PlayerActor) -> bool:
	var released := _release_idle(player, TurnIdleBound.REASON_DECISION)
	if not _is_audited(player):
		return true
	_audit_remote_step(player)
	var result := _step_audit.settle_non_move(player.actor_id, player.global_position)
	if str(result[RemoteStepAudit.KEY_KIND]) != RemoteStepAudit.KIND_REVERT:
		return true
	_revert_remote_step(player, result, "held_before_decision")
	if released:
		_begin_or_join_battle(player)
	return false


func _rebase_remote_bodies() -> void:
	if _arena == null:
		return
	for child in _arena.actors.get_children():
		if child is PlayerActor and _is_audited(child as PlayerActor):
			var player := child as PlayerActor
			_step_audit.rebase(player.actor_id, player.global_position, true)


func _end_battle() -> void:
	_cancel_pending_attacks()
	_clock.reset()
	_tracked_hostiles.clear()
	_turn_queue.clear()
	_turn_player = null
	_battle_started = false
	turn_index = 0
	phase = Phase.PLAYER
	_remote_player_protocol.sync_turn_permissions()


func _cancel_pending_attacks() -> void:
	for enemy: EnemySquare in _pending_attacks:
		if is_instance_valid(enemy):
			enemy.cancel_turn_attack()
	_pending_attacks.clear()
	_pending_groups.clear()


func _is_standing_hostile(actor: Actor) -> bool:
	return actor.hp > 0.0 and actor.disposition_kind() == Actor.DISPOSITION_HOSTILE
