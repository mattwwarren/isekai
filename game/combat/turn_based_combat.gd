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
## A move ask that arrived before its owning peer's position sample. It is
## settled on the next audit tick, so an over-leash sample cannot spend it.
var _pending_remote_moves: Dictionary = {}


func _ready() -> void:
	_arena = get_parent() as Arena


func _physics_process(_delta: float) -> void:
	if not is_multiplayer_authority():
		return
	# Ahead of the sweep below, so no queued body is judged at a step the audit
	# is about to revert, and with no battle started, since a walk is judged too.
	_audit_remote_players()
	if not _battle_started:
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
	if (
		player == null
		or player.is_dead
		or player.is_downed
		or player.is_game_over
		or _level_up_paused()
	):
		return false
	if not enabled or not is_combat_for(player):
		return true
	# The server owns the phase, which a client does not replicate, so this is a
	# UI hint there: the client may ask, and the server re-judges both the ask and
	# the step its body predicted (`_audit_remote_step`), rubber-banding an
	# off-turn one.
	if not is_multiplayer_authority():
		return true
	if _turn_player != player:
		return false
	return phase == Phase.PLAYER


## The authoritative request path uses the same phase read as the local panel.
## A non-authority copy cannot know the server's exact phase, so it may submit a
## request; the server accepts it only while this player's turn is open. Like
## `is_player_turn`, this is a pure read with no side effects.
func can_player_act(player: PlayerActor) -> bool:
	if (
		player == null
		or player.is_dead
		or player.is_downed
		or player.is_game_over
		or _level_up_paused()
	):
		return false
	if not enabled or not is_combat_for(player):
		return true
	# A UI hint on a client, never trusted: see `is_player_turn`.
	if not is_multiplayer_authority():
		return true
	return is_player_turn(player)


func _level_up_paused() -> bool:
	return _arena != null and _arena.run_state.pending_level_ups > 0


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
## actually attempting a turn-spending decision while within combat range —
## a verb request, a movement step, or the per-frame combat gate for the
## local player's own body. `is_player_turn` and `can_player_act` are pure
## reads and never call this themselves.
##
## A remote body's displacement is judged first, ahead of the frozen-body return,
## so the fight is never joined at a step the server has not accepted.
func _begin_or_join_battle(player: PlayerActor) -> void:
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


## A body entering a fight is due no earlier than now, and keeps its place if it
## is legitimately ahead (D-CLOCK; settled A1).
func _enter_clock(player: PlayerActor) -> void:
	player.next_at = maxi(player.next_at, current_tick)


func _commit_action(body: Actor, not_before: int = 0) -> void:
	current_tick = maxi(current_tick, _clock.advance(body, not_before))


## An out-of-fight decision spends the deciding body's interval on the same
## run clock a fight does (D-CLOCK), so a floor's refill and every break keep
## counting between fights — a step or a verb decision alike. Due no earlier
## than now, the same floor a body entering a fight gets (`_enter_clock`).
## Called on the authority only, by `Arena.on_turn_consumed` for a step or a
## verb decision (#443).
func advance_out_of_fight(body: Actor) -> void:
	var acted_at := _clock.advance(body, current_tick + TimelineClock.interval(body))
	current_tick = maxi(current_tick, acted_at)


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
		return
	# The leaver's tells were aimed at a body that is no longer taking a turn.
	_cancel_pending_attacks()
	_prepare_attacks(_turn_player)
	phase = Phase.PLAYER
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
	phase_changed.emit(phase, turn_index)


## Movement has no contract Event today, but it is still a decision in this
## experiment and therefore gives nearby enemies their response. Remote players
## predict the step locally and ask for the turn advance; the server pairs the
## ask with the displacement it measured itself (`request_player_move`).
func player_move_resolved(player: PlayerActor) -> void:
	if not is_multiplayer_authority():
		if player != null and player._has_active_multiplayer_peer():
			request_player_move.rpc_id(1, player.actor_id)
		return
	_finish_player_move(player)


## A touch D-pad and the keyboard both spend the same one-step movement
## decision. Keeping the step here means the touch surface does not need to
## fake an InputMap edge, which a phone can press and release between physics
## ticks. The body move remains predicted for remote players just like the old
## keyboard path.
func request_player_move_step(player: PlayerActor, direction: Vector2) -> bool:
	_begin_or_join_battle(player)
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
	if is_combat_for(player):
		player_move_resolved(player)
	return moved


@rpc("any_peer", "call_local", "reliable")
func request_player_move(actor_id: String) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var player := _arena.actor_for_peer(sender_id) as PlayerActor
	if player == null or player.actor_id != actor_id:
		return
	if _is_audited(player):
		if not _pair_remote_move(player):
			return
		if _pending_remote_moves.has(player.actor_id):
			return
	_begin_or_join_battle(player)
	_finish_player_move(player)


## A remote body's move RPC is paired with the displacement the server measured,
## whichever arrived first. The legality and credit reads come before anything
## enqueues the body. False refuses the ask; an illegal step is already reverted.
func _pair_remote_move(player: PlayerActor, defer_unseen := true) -> bool:
	# The RPC is itself the pairing decision, so the audit must not also pair a
	# no-battle opener here and charge it twice (R15).
	var id := player.actor_id
	var anchor_before := _step_audit.anchor_of(id, player.global_position)
	var had_sample := player.global_position.distance_to(anchor_before) > RemoteStepAudit.EPSILON_PX
	var audit_result := _audit_remote_step(player, false)
	if str(audit_result.get(RemoteStepAudit.KEY_KIND, "")) == RemoteStepAudit.KIND_REVERT:
		return false
	var join := _may_join_now(player)
	if not _may_decide_now(player) and not join:
		return false
	if defer_unseen and not had_sample:
		_pending_remote_moves[id] = 0
		return true
	var anchor := _step_audit.anchor_of(player.actor_id, player.global_position)
	var fighting_at_anchor := player.is_targetable() and _opponent_within_reach(player, anchor)
	var credit_ok := fighting_at_anchor or (join and had_sample)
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
	if player == null or player.actor_id != actor_id:
		return
	if not _admit_non_move_decision(player):
		return
	_begin_or_join_battle(player)
	_finish_player_move(player)


func _finish_player_move(player: PlayerActor) -> void:
	if (
		_level_up_paused()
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
## before any of that (`_let_go`).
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
) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var player := _arena.actor_for_peer(sender_id) as PlayerActor
	if player == null or player.actor_id != actor_id or not player.is_downed:
		return
	if option == DownedResolver.LET_GO:
		_let_go(player, skill_id)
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
	var result := DownedResolver.resolve(
		option, player.hp_max, params, _downed_rng(player), ember_paid, paid_with, downing_ordinal
	)
	player._downed_panel_attempts += 1
	player.hp_max = float(result["hp_max"])
	if paid_with == ContractLinkChecks.PAID_WITH_DEFAULT:
		player._downed_ceiling_spent += float(result["cost"])
	elif paid_with == ContractLinkChecks.PAID_WITH_SKILL and not OracleLink.is_active():
		SkillLedger.sacrifice_skill(player.actor_id, skill_id, float(result["cost"]))
	_apply_downed_outcome(player, option, result)
	# D-ORDER: a call-out no ember paid for stays open for a living ally to
	# answer on their turn; one that landed closes it. Here rather than in
	# `_apply_downed_outcome`, which returns before its CALL_OUT branch on a fail.
	if option == DownedResolver.CALL_OUT:
		player.awaiting_call_out = str(result["outcome"]) == DownedResolver.FAIL
	_arena.game_over._report_persona_panel_resolved(
		player, option, str(result["outcome"]), float(result["cost"]), paid_with, skill_id
	)
	_arena.game_over._check_downed_afford_or_die(player)


## Let go (D-DEATH, RFC 0007 B3): the body names the one skill it keeps — any it
## holds, whatever its proficiency — or none, and dies. It pays nothing, draws no
## roll, and reports one free `panel_resolved` frame ahead of the death, which is
## the ordinary one and settles what is kept once the death beat ends. A named
## skill the body does not hold is a no-op, like every other invalid request.
func _let_go(player: PlayerActor, skill_id: String) -> void:
	if not skill_id.is_empty() and not player.can_keep_skill(skill_id):
		return
	player._pending_death_kept_skill_id = skill_id
	player._pending_death_was_let_go = true
	player.is_downed = false
	_arena.game_over._report_persona_panel_resolved(
		player, DownedResolver.LET_GO, DownedResolver.SUCCESS, 0.0
	)
	player._on_death()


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
	if responder == null or responder.actor_id != responder_id:
		return
	if not _admit_non_move_decision(responder):
		return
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
	target.downed_at_turn = -1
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


## What a landed option does to the world. A failure spends and does nothing
## else; a landed call out stands the body up the same way struggle does,
## paid for by an ember (D-EMBER) rather than a roll.
func _apply_downed_outcome(player: PlayerActor, option: String, result: Dictionary) -> void:
	if str(result["outcome"]) != DownedResolver.SUCCESS:
		return
	var params := player.downed_panel_params
	match option:
		DownedResolver.STRUGGLE:
			if bool(result["ends_downed"]):
				player.is_downed = false
				player.downed_by = ""
				player.downed_at_turn = -1
				player.hp = minf(params.struggle_stand_hp, player.hp_max)
		DownedResolver.AGGRESS:
			var downer := _arena.actor_for_id(player.downed_by)
			if downer != null and downer != player and downer.is_targetable():
				downer.take_damage(params.aggress_damage, player.actor_id)
		DownedResolver.ESCAPE:
			# Disengages only this body (D-ORDER): the fight ends only if nobody
			# else is still queued in it, and escaping spends nobody else's turn.
			if _turn_queue.has(player):
				_remove_from_queue(player)
		DownedResolver.CALL_OUT:
			_arena.run_state.embers -= 1
			_arena.run_state.ember_spent.emit(
				player.actor_id, _arena.floor_index, RunState.EMBER_PAYER
			)
			_arena._sync_run_state_to_all_players()
			if bool(result["ends_downed"]):
				player.is_downed = false
				player.downed_by = ""
				player.downed_at_turn = -1
				player.hp = minf(params.call_out_stand_hp, player.hp_max)


## Seeded from the run seed and this body's attempt count, the same shape
## `VerbController._red_rng` keys the red on, so a replay draws the same panel
## outcomes in the same order.
func _downed_rng(player: PlayerActor) -> RandomNumberGenerator:
	var key := "%s|downed|%d" % [player.actor_id, player._downed_panel_attempts]
	return _arena.run_state.rng_for(key)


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


## A body that may spend a decision at all: alive, standing, in the run, and no
## level-up holding every body still.
func _body_may_act(player: PlayerActor) -> bool:
	if player == null or player.is_dead or player.is_downed or player.is_game_over:
		return false
	return not _level_up_paused()


## Whether `player` may decide now, read without `is_combat_for` at a position the
## server has not accepted: `_finish_player_move`'s gate, plus opening a fight
## when none is running. `_may_join_now` is the step by which a body not yet in a
## running fight joins it (D-ORDER); a join spends no turn.
func _may_decide_now(player: PlayerActor) -> bool:
	if not _body_may_act(player):
		return false
	return not _battle_running() or (player == _turn_player and phase == Phase.PLAYER)


func _may_join_now(player: PlayerActor) -> bool:
	return _body_may_act(player) and _battle_running() and not _turn_queue.has(player)


func _battle_running() -> bool:
	return _battle_started and not _turn_queue.is_empty()


## Every audit entry point's gate (#497): only the authority judges, only with
## the clock on and a peer connected, and only a body owned by another peer.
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
			var result := _audit_remote_step(player)
			if _pending_remote_moves.has(player.actor_id):
				if str(result.get(RemoteStepAudit.KEY_KIND, "")) == RemoteStepAudit.KIND_REVERT:
					_pending_remote_moves.erase(player.actor_id)
				elif (
					(
						player.global_position.distance_to(
							_step_audit.anchor_of(player.actor_id, player.global_position)
						)
						> RemoteStepAudit.EPSILON_PX
					)
					or (
						int(_pending_remote_moves[player.actor_id])
						>= RemoteStepAudit.WITNESS_WINDOW_TICKS
					)
				):
					_pending_remote_moves[player.actor_id] = 0
					if not _pair_remote_move(player, false):
						_pending_remote_moves.erase(player.actor_id)
						continue
					_pending_remote_moves.erase(player.actor_id)
					_begin_or_join_battle(player)
					_finish_player_move(player)
				else:
					_pending_remote_moves[player.actor_id] += 1
	_step_audit.forget_missing(present)
	for actor_id: String in _pending_remote_moves.keys():
		if not present.has(actor_id):
			_pending_remote_moves.erase(actor_id)


## Judges a remote body's displacement from its anchor: a walk is charged, an
## illegal step reverted, and a step into reach with no battle running paired as
## the opener's decision by `request_player_move`'s own calls (R15).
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
			for _step: int in int(result[RemoteStepAudit.KEY_STEPS]):
				_arena.on_turn_consumed(player)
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
				_pending_remote_moves.erase(id)
				_step_audit.settle_decision(id, at, false)
				_begin_or_join_battle(player)
				_finish_player_move(player)
	return result


func _audit_context(player: PlayerActor) -> Dictionary:
	var free_rebase := player.is_dead or player.is_game_over or not _arena.is_floor_loaded()
	var anchor := _step_audit.anchor_of(player.actor_id, player.global_position)
	return {
		RemoteStepAudit.CTX_FREE_REBASE: free_rebase,
		RemoteStepAudit.CTX_FROZEN: not free_rebase and (player.is_downed or _level_up_paused()),
		RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR:
		player.is_targetable() and _opponent_within_reach(player, anchor),
		RemoteStepAudit.CTX_ENDS_IN_COMBAT: is_combat_for(player),
		RemoteStepAudit.CTX_MAY_DECIDE: _may_decide_now(player),
		RemoteStepAudit.CTX_MAY_JOIN: _may_join_now(player),
	}


## The server copy goes back at once, and every tick the owner still sends the
## step; the owner itself is corrected at most once per cooldown.
func _revert_remote_step(player: PlayerActor, result: Dictionary, reason: String) -> void:
	var to: Vector2 = result[RemoteStepAudit.KEY_TO]
	player.global_position = to
	player.velocity = Vector2.ZERO
	if not bool(result[RemoteStepAudit.KEY_NOTIFY]):
		return
	push_warning("step audit: reverted %s (%s)" % [player.actor_id, reason])
	if _arena.run_state._peer_is_connected(player.owner_peer_id):
		_correct_remote_position.rpc_id(player.owner_peer_id, player.actor_id, to)


## The owning peer's own body, put back where the authority accepted it (the
## `VerbController._dodge_request_result` shape).
@rpc("authority", "call_remote", "reliable")
func _correct_remote_position(actor_id: String, to: Vector2) -> void:
	if is_multiplayer_authority() or _arena == null:
		return
	var player := _arena.actor_for_id(actor_id) as PlayerActor
	if player != null and player.is_multiplayer_authority():
		player._apply_position_correction(to)


## R6: any decision that spends a remote body's turn other than its move RPC
## first settles a held step, which it reverts, refusing the decision. A legal
## client's step is paired by its move RPC before any later ask arrives.
func _admit_non_move_decision(player: PlayerActor) -> bool:
	if not _is_audited(player):
		return true
	if _pending_remote_moves.has(player.actor_id):
		var pending_result := _audit_remote_step(player, false)
		if _pending_remote_moves.has(player.actor_id):
			if str(pending_result.get(RemoteStepAudit.KEY_KIND, "")) == RemoteStepAudit.KIND_REVERT:
				_pending_remote_moves.erase(player.actor_id)
				return false
			if not _pair_remote_move(player, false):
				_pending_remote_moves.erase(player.actor_id)
				return false
			_pending_remote_moves.erase(player.actor_id)
			var turn_before := turn_index
			_begin_or_join_battle(player)
			_finish_player_move(player)
			if turn_index != turn_before:
				return false
	_audit_remote_step(player)
	var result := _step_audit.settle_non_move(player.actor_id, player.global_position)
	if str(result[RemoteStepAudit.KEY_KIND]) != RemoteStepAudit.KIND_REVERT:
		return true
	_revert_remote_step(player, result, "held_before_decision")
	return false


## `Arena.build_floor` placed every body; each remote one is rebased to where the
## server put it, so a frozen body's stale sample reverts to the new placement.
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


func _cancel_pending_attacks() -> void:
	for enemy: EnemySquare in _pending_attacks:
		if is_instance_valid(enemy):
			enemy.cancel_turn_attack()
	_pending_attacks.clear()
	_pending_groups.clear()


func _is_standing_hostile(actor: Actor) -> bool:
	return actor.hp > 0.0 and actor.disposition_kind() == Actor.DISPOSITION_HOSTILE
