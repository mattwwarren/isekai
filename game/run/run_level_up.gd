class_name RunLevelUp
extends Node

## The level curve and the level-up moment: how much XP a level costs, what
## three upgrades a crossing offers, and the four RPCs that carry the player's
## pick between the authority and the peer making it.
##
## A flat sibling of `RunState` under `arena.tscn`, reached as
## `arena.run_level_up`, matching every other extracted component's placement.
## The counters it reads and spends — `level`, `experience`, `pending_level_ups`,
## `upgrade_levels` — stay on `RunState`, which owns the run snapshot they
## travel in. `add_experience` also stays there: it is the accumulator the
## defeat and floor-clear ledgers pay into, and it calls back through here only
## for the curve.
##
## The oracle's offers are tracked here too (#142), on the authority and nowhere
## else: one live offer per actor, the deadlines that bound every leg of it, and
## the canned `UPGRADE_DEFS` as the fallback whenever an answer does not come.
## The menu is the only path a player has to spend a pending level-up, so every
## wait here has a stated maximum and something to fall back to.

const XP_PER_LEVEL := 100
const XP_LEVEL_STEP := 50
## How full the current level has to be before an offer is worth asking for
## ahead of time, so a slow answer costs the player nothing.
const PREFETCH_PERCENT := 75.0
## How long an open menu shows the listening panel before giving up on this
## level-up and showing the canned upgrades instead. Live model calls currently
## average about 19 seconds, so 20 seconds made a healthy Oracle look like the
## offline fallback. Prefetching still hides this wait in most level-ups. The
## answer does not arrive on its own: the menu polls for it every
## `OFFER_POLL_INTERVAL_MS` below, because a paused game sends the oracle nothing.
## Wall time on purpose, like the two below (D-AUTH): each bounds a round trip to
## the oracle rather than deciding anything in play, and on a clock that moves
## only on decisions a player waiting at the menu would wait forever.
const LISTENING_DEADLINE_MS := 60_000
## How often a listening menu asks the oracle for a finished offer (#609). The
## oracle only replies to a frame it is sent, and a paused menu sends none, so
## without this the answer waits for `LISTENING_DEADLINE_MS`. A ready offer
## reaches the menu within this plus one round trip.
const OFFER_POLL_INTERVAL_MS := 2_000
## How long an unanswered request holds an actor's one offer slot. This must
## outlive the Oracle's five-minute default model timeout so a slow valid answer
## can still be cached for the actor's next level-up.
const OFFER_TTL_MS := 360_000
## How long a sent `offer_choice` waits for its grant before the menu falls back
## to canned. Without it a dropped socket or a skill that fails validation would
## leave the only path to levelling up disabled forever.
const GRANT_TIMEOUT_MS := 20_000

# `actor_id -> {offer_id, requested_at_ms, listening_until_ms, late_offer,
# presented_offer_id, late_grant_skill_id}`. `offer_id` empty means no live
# request; `late_offer` is `{offer_id, candidates}` for an answer that arrived
# too late to show and is being kept for this actor's next level-up (A3);
# `presented_offer_id` is the offer whose candidates are on screen right now,
# which is what a pick is checked against. `late_grant_skill_id` is the skill a
# grant-timeout abandoned (see `_poll_grant_deadline`), kept so a grant that
# still lands after the timeout is reconciled instead of silently absorbed.
var _offer_state: Dictionary = {}
# `actor_id -> {skill_id, requested_at_ms}` between sending an `offer_choice`
# and the grant landing.
var _awaiting_oracle_grant: Dictionary = {}
# Wall-clock stamp (D-AUTH) the next listening poll is due at. 0 is due now.
var _next_offer_poll_ms := 0


func _ready() -> void:
	OracleLink.offer_received.connect(_on_offer_received)
	SkillLedger.skill_granted.connect(_on_skill_granted)
	# The sibling by path rather than through `_run_state()`: a parent's
	# `@onready` vars — `Arena.run_state` among them — are assigned only after
	# every child's `_ready()` has already run, so `arena.run_state` is still
	# null at this point.
	var arena := _arena()
	if arena == null:
		return
	var run_state := arena.get_node_or_null("RunState") as RunState
	if run_state != null:
		run_state.experience_changed.connect(_on_experience_changed)


## Every deadline this node owns, polled against absolute times rather than
## awaited on Timers — the same shape `Arena._physics_process` polls
## `game_over.death_deadline_ms` with. A per-frame comparison is already exact,
## and it is the only version a suite can test by back-dating the deadline.
func _physics_process(_delta: float) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var now := Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	for actor_id: String in _offer_state.keys():
		_poll_offer_deadlines(actor_id, now)
	for actor_id: String in _awaiting_oracle_grant.keys():
		_poll_grant_deadline(actor_id, now)
	_poll_oracle_for_offers(now)


## While any menu is listening, nudges the oracle on `OFFER_POLL_INTERVAL_MS` so
## an offer that finished while the game was paused is delivered (#609). Runs
## after the deadline loop, so a menu that just gave up listening is not polled
## for. One nudge covers every listening actor: the oracle hands over whatever
## is ready, and `_on_offer_received` routes each by its `offer_id`.
func _poll_oracle_for_offers(now: int) -> void:
	if now < _next_offer_poll_ms or not _any_listening():
		return
	OracleLink.request_ready_offers()
	_next_offer_poll_ms = now + OFFER_POLL_INTERVAL_MS


func _any_listening() -> bool:
	for state: Dictionary in _offer_state.values():
		if (
			int(state.get("listening_until_ms", 0)) > 0
			and not String(state.get("offer_id", "")).is_empty()
		):
			return true
	return false


func _poll_offer_deadlines(actor_id: String, now: int) -> void:
	var state: Dictionary = _offer_state[actor_id]
	var listening_until := int(state.get("listening_until_ms", 0))
	if listening_until > 0 and now >= listening_until:
		# The slot stays live on purpose (A4): the answer may still be coming, and
		# a late one is kept for this actor's next level-up rather than thrown
		# away. Only an arrival, a stated choice, or the TTL below releases it.
		state["listening_until_ms"] = 0
		_fallback_to_canned(actor_id)
	var offer_id := String(state.get("offer_id", ""))
	if offer_id.is_empty() or now - int(state.get("requested_at_ms", now)) < OFFER_TTL_MS:
		return
	print("oracle: offer %s abandoned, no answer within %dms" % [offer_id, OFFER_TTL_MS])
	OracleLink.release_offer(offer_id)
	state["offer_id"] = ""


func _poll_grant_deadline(actor_id: String, now: int) -> void:
	var pending: Dictionary = _awaiting_oracle_grant[actor_id]
	if now - int(pending.get("requested_at_ms", now)) < GRANT_TIMEOUT_MS:
		return
	print(
		(
			"oracle: grant for %s timed out after %dms, falling back to canned"
			% [actor_id, GRANT_TIMEOUT_MS]
		)
	)
	_mark_grant_abandoned(actor_id, String(pending.get("skill_id", "")))
	_awaiting_oracle_grant.erase(actor_id)
	_clear_presented_offer(actor_id)
	_fallback_to_canned(actor_id)


func _clear_presented_offer(actor_id: String) -> void:
	var state: Dictionary = _offer_state.get(actor_id, {})
	if not state.is_empty():
		state["presented_offer_id"] = ""


## Keeps the skill a grant-timeout is about to give up on, so a grant that
## still lands afterwards is recognized as late rather than absorbed with no
## trace (see `_on_skill_granted`).
func _mark_grant_abandoned(actor_id: String, skill_id: String) -> void:
	var state: Dictionary = _offer_state.get(actor_id, {})
	if state.is_empty() or skill_id.is_empty():
		return
	state["late_grant_skill_id"] = skill_id


func _arena() -> Arena:
	return get_parent() as Arena


func _run_state() -> RunState:
	return _arena().run_state


## Returns the amount of XP needed to move from `target_level` to the next
## level. Keeping the curve here makes combat tuning table-driven and easy to
## change without touching the UI or the floor generator.
##
## Static deliberately: `RunState.add_experience` is the accumulator every XP
## award pays into and it must stay callable on a `RunState` with no arena above
## it — `test_first_loan.gd` builds exactly that to read a snapshot back. A
## static curve keeps the tuning in one place without making the accumulator
## depend on a sibling node being in the tree.
static func xp_required_for_level(target_level: int) -> int:
	return XP_PER_LEVEL + maxi(0, target_level - RunState.START_LEVEL) * XP_LEVEL_STEP


func xp_to_next_level() -> int:
	return xp_required_for_level(_run_state().level)


func experience_percent() -> float:
	var required := xp_to_next_level()
	if required <= 0:
		return 0.0
	return float(_run_state().experience) / float(required) * 100.0


## A level-up is a moment to choose how the run is taking shape. The same
## upgrade definitions used by rooms are sampled from a seed, so the choices
## are reproducible without becoming a fixed class tree.
func level_up_choices() -> Array:
	var run_state := _run_state()
	var rng := run_state.rng_for("level-up:%d" % run_state.level)
	var pool: Array = RunState.UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	for definition: Dictionary in pool:
		var id := String(definition["id"])
		var current_level := int(run_state.upgrade_levels.get(id, 0))
		if current_level >= RunState.MAX_UPGRADE_LEVEL:
			continue
		(
			choices
			. append(
				{
					"id": id,
					"name": definition["name"],
					"category": definition["category"],
					"description": definition["description"],
					"level": current_level,
					"next_level": current_level + 1,
				}
			)
		)
		if choices.size() >= 3:
			break
	if choices.is_empty():
		(
			choices
			. append(
				{
					"id": "rest",
					"name": "Rest",
					"category": "survival",
					"description": "Every run upgrade is already at its ceiling.",
					"level": RunState.MAX_UPGRADE_LEVEL,
					"next_level": RunState.MAX_UPGRADE_LEVEL,
				}
			)
		)
	return choices


func choose_level_up(choice_id: String, player: PlayerActor) -> bool:
	var run_state := _run_state()
	if (
		not run_state.active
		or run_state.pending_level_ups <= 0
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in level_up_choices():
		if String(choice.get("id", "")) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	if choice_id != "rest":
		run_state._apply_upgrade(choice_id, player)
	run_state.pending_level_ups -= 1
	run_state._restore(player)
	run_state.changed.emit()
	run_state.build_changed.emit()
	return true


func _complete_level_up(player: PlayerActor, choice_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	if not choose_level_up(choice_id, player):
		return false
	arena._sync_run_state_to_all_players()
	return true


func _present_level_up_screens() -> void:
	var arena := _arena()
	if arena == null:
		return
	var run_state := arena.run_state
	if not run_state.active or run_state.pending_level_ups <= 0:
		return
	for player in _live_players(arena):
		_present_one_level_up_screen(player)


## One player's menu, in whichever mode that player's own offer is in. Per
## player rather than once for the arena (A5): progression is a shared run
## counter, but two players crossing the same threshold can be in different
## modes — one holding a cached answer, one still listening.
func _present_one_level_up_screen(player: PlayerActor) -> void:
	var run_state := _run_state()
	var screen := player._level_up_screen()
	# A menu already open is one the player is already reading; re-rendering it
	# would reset a listening wait or a pick already sent. A remote player has no
	# screen in reach here, and the RPC inside `_render_level_up` is what asks
	# its own copy.
	if screen == null or not screen.is_open():
		var presentation := _offer_presentation(player.actor_id, run_state.level)
		_render_level_up(
			player,
			presentation["choices"],
			int(presentation["mode"]),
			String(presentation["offer_id"]),
		)
	# A second queued level-up gets its request in now, while this menu is still
	# being read. A no-op whenever the menu just opened against a live offer of
	# its own, which is how A4's one-offer-per-actor rule holds without a queue.
	if run_state.pending_level_ups > 1:
		_maybe_prefetch_offer(player.actor_id, run_state.level + 1)


## What this actor's menu should show right now, as `{mode, choices, offer_id}`.
## Has the side effect of spending the cached late answer, or of sending the
## request that the listening panel is going to wait on — deciding what to show
## and arranging for it are the same act.
func _offer_presentation(actor_id: String, level: int) -> Dictionary:
	if not OracleLink.is_active():
		return _canned_presentation()
	var state: Dictionary = _offer_state.get(actor_id, {})
	var late_offer: Dictionary = state.get("late_offer", {})
	if not late_offer.is_empty():
		var late_id := String(late_offer["offer_id"])
		OracleLink.release_offer(late_id)
		state["late_offer"] = {}
		state["presented_offer_id"] = late_id
		_offer_state[actor_id] = state
		return {
			"mode": LevelUpScreen.Mode.ORACLE,
			"choices": late_offer["candidates"],
			"offer_id": late_id,
		}
	var offer_id := String(state.get("offer_id", ""))
	if offer_id.is_empty():
		# A1: nothing outstanding when the menu opens, so ask now and wait.
		offer_id = OracleLink.request_offer(actor_id, level, false)
		if offer_id.is_empty():
			return _canned_presentation()
		state["offer_id"] = offer_id
		state["requested_at_ms"] = Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
		state["late_offer"] = {}
		state["presented_offer_id"] = ""
	# wall-clock: round-trip (D-AUTH)
	state["listening_until_ms"] = Time.get_ticks_msec() + LISTENING_DEADLINE_MS
	_offer_state[actor_id] = state
	return {"mode": LevelUpScreen.Mode.LISTENING, "choices": [], "offer_id": offer_id}


func _canned_presentation() -> Dictionary:
	return {"mode": LevelUpScreen.Mode.CANNED, "choices": level_up_choices(), "offer_id": ""}


## Pushes one rendered menu to whichever peer owns `player`: directly when that
## is this peer, over the existing per-peer RPC otherwise. Every mode the menu
## can be in — first open, the oracle's answer, the canned fallback — travels
## through here, so there is one place that knows how a menu reaches a player.
func _render_level_up(player: PlayerActor, choices: Array, mode: int, offer_id: String) -> void:
	var arena := _arena()
	if arena == null:
		return
	var peer_id := player.owner_peer_id
	if peer_id == multiplayer.get_unique_id():
		var screen := player._level_up_screen()
		if screen != null:
			screen.open(player, choices, mode, offer_id)
		return
	if arena.run_state._peer_is_connected(peer_id):
		_present_level_up.rpc_id(
			peer_id, peer_id, choices, arena.run_state.snapshot(), mode, offer_id
		)


## Re-renders a menu that is already open in a new mode. Both the oracle's
## answer and every fallback arrive after the player is already reading
## something, so neither may open a menu that is not there.
func _rerender_open_menu(actor_id: String, choices: Array, mode: int, offer_id: String) -> void:
	var arena := _arena()
	if arena == null:
		return
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null:
		return
	var screen := player._level_up_screen()
	# A remote player's screen is not in reach here; the RPC inside
	# `_render_level_up` is what asks it to re-render.
	if screen != null and not screen.is_open():
		return
	_render_level_up(player, choices, mode, offer_id)


## Every leg that can time out ends here, so a player still levels up when the
## oracle does not answer.
func _fallback_to_canned(actor_id: String) -> void:
	_rerender_open_menu(actor_id, level_up_choices(), LevelUpScreen.Mode.CANNED, "")


@rpc("authority", "call_remote", "reliable")
func _present_level_up(
	target_peer_id: int, choices: Array, run_snapshot: Dictionary, mode: int, offer_id: String
) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen == null:
		return
	screen.open(player, choices, mode, offer_id)


@rpc("any_peer", "call_remote", "reliable")
func _request_level_up_choice(actor_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_level_up_choice"):
		_send_level_up_result(
			sender_id, actor_id, false, "That level-up choice is no longer available."
		)
		return
	var accepted := _complete_level_up(player, choice_id)
	_send_level_up_result(
		sender_id,
		actor_id,
		accepted,
		"That level-up choice is no longer valid." if not accepted else "",
	)


func _send_level_up_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	var run_state := _run_state()
	if peer_id == multiplayer.get_unique_id() or not run_state._peer_is_connected(peer_id):
		return
	_receive_level_up_result.rpc_id(
		peer_id, peer_id, actor_id, accepted, message, run_state.snapshot()
	)


@rpc("authority", "call_remote", "reliable")
func _receive_level_up_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


## A crossing announced by `RunState.experience_changed` rather than acted on
## inside `add_experience` (see this file's header): the accumulator has no actor
## list and no arena, while the dead/game-over filter a prefetch needs already
## lives here, in the same shape `_present_level_up_screens` applies it.
func _on_experience_changed(level: int, percent: float) -> void:
	if percent < PREFETCH_PERCENT:
		return
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	for player in _live_players(arena):
		_maybe_prefetch_offer(player.actor_id, level)


## The players a level-up concerns: connected bodies that are neither dead nor
## past their game over. Presentation and prefetch walk the same list so the two
## cannot disagree about who is in the run.
func _live_players(arena: Arena) -> Array[PlayerActor]:
	var players: Array[PlayerActor] = []
	for child in arena.actors.get_children():
		if not child is PlayerActor:
			continue
		var player := child as PlayerActor
		if player.is_dead or player.is_game_over:
			continue
		players.append(player)
	return players


## One live offer per actor (A4). A slot already holding an `offer_id`, or a
## cached answer waiting to be spent, is a request that has already been paid
## for, so repeated firings above the threshold are harmless.
func _maybe_prefetch_offer(actor_id: String, level: int) -> void:
	if not OracleLink.is_active() or actor_id.is_empty():
		return
	var state: Dictionary = _offer_state.get(actor_id, {})
	if not String(state.get("offer_id", "")).is_empty():
		return
	if not (state.get("late_offer", {}) as Dictionary).is_empty():
		return
	var offer_id := OracleLink.request_offer(actor_id, level, true)
	if offer_id.is_empty():
		return
	state["offer_id"] = offer_id
	state["requested_at_ms"] = Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	state["listening_until_ms"] = 0
	state["late_offer"] = state.get("late_offer", {})
	state["presented_offer_id"] = state.get("presented_offer_id", "")
	_offer_state[actor_id] = state


func _on_offer_received(
	offer_id: String, actor_id: String, candidates: Array, exhausted: bool
) -> void:
	var state: Dictionary = _offer_state.get(actor_id, {})
	if String(state.get("offer_id", "")) != offer_id:
		# Not this peer's offer, or one already abandoned. `OracleLink`'s own
		# unknown-id guard has already logged anything genuinely unattributable.
		return
	state["offer_id"] = ""
	var was_listening := int(state.get("listening_until_ms", 0)) > 0
	state["listening_until_ms"] = 0
	if exhausted:
		# A real answer with nothing in it, so there is nothing to cache for later
		# either: the canned upgrades own this case outright.
		OracleLink.release_offer(offer_id)
		if was_listening:
			_fallback_to_canned(actor_id)
		return
	if was_listening:
		# The candidates are on screen now; the pick is checked against
		# `presented_offer_id`, not the wire correlation, so the slot frees here.
		state["presented_offer_id"] = offer_id
		OracleLink.release_offer(offer_id)
		_rerender_open_menu(actor_id, candidates, LevelUpScreen.Mode.ORACLE, offer_id)
		return
	print("oracle: offer %s cached late for next level-up" % offer_id)
	state["late_offer"] = {"offer_id": offer_id, "candidates": candidates}


## The oracle pick. `call_local` and invoked the same way from every peer: there
## is no synchronous result to short-circuit, because the menu closes on the
## grant rather than on the click. The authority guard is the first statement
## rather than a consequence of a client's own bookkeeping being empty.
@rpc("any_peer", "call_local", "reliable")
func _request_oracle_offer_choice(actor_id: String, offer_id: String, skill_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	var player: PlayerActor = (
		arena.actor_for_peer(sender_id) if sender_id > 0 else arena.actor_for_id(actor_id)
		as PlayerActor
	)
	if (
		SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_oracle_offer_choice")
		or player.is_dead
		or player.is_game_over
	):
		return
	# Defends a stale click: the menu the player clicked must be the one whose
	# candidates are currently on screen for that actor.
	if (
		String((_offer_state.get(actor_id, {}) as Dictionary).get("presented_offer_id", ""))
		!= offer_id
	):
		return
	OracleLink.send_offer_choice(offer_id, skill_id)
	_awaiting_oracle_grant[actor_id] = {
		"skill_id": skill_id,
		"requested_at_ms": Time.get_ticks_msec(),  # wall-clock: round-trip (D-AUTH)
	}


## `skill_granted` fires only on the peer that called `apply_grant`, which is
## the authority (D-AUTH) — exactly where this bookkeeping has to live.
##
## A grant can also arrive after its own `GRANT_TIMEOUT_MS` gave up on it (the
## oracle round trip is not bounded the way the wait for it is). That grant
## still lands in `SkillLedger` unconditionally, so it is reconciled here
## through the same completion path a timely grant takes rather than left to
## silently outrun `RunState`'s view of the run (A3's late-offer precedent,
## applied to the grant leg): `_finish_level_up`'s `maxi(0, ...)` spends a
## second pending level-up if one is queued, or — if none is — still emits the
## state sync so the extra skill is visibly accounted for.
func _on_skill_granted(actor_id: String, skill: Dictionary) -> void:
	var skill_id := String(skill.get("id", ""))
	var pending: Dictionary = _awaiting_oracle_grant.get(actor_id, {})
	var is_current_grant := String(pending.get("skill_id", "")) == skill_id
	var state: Dictionary = _offer_state.get(actor_id, {})
	var is_late_grant := (
		not is_current_grant
		and not skill_id.is_empty()
		and String(state.get("late_grant_skill_id", "")) == skill_id
	)
	if not is_current_grant and not is_late_grant:
		return
	if is_late_grant:
		state["late_grant_skill_id"] = ""
	var arena := _arena()
	if arena == null:
		return
	_finish_level_up(arena.actor_for_id(actor_id) as PlayerActor)


## The oracle leg's completion. The canned path spends its pending level-up
## inside `choose_level_up`; an oracle pick spends it here instead, when the
## grant actually lands, which is what the ticket means by the menu closing on
## the grant rather than on the click.
func _finish_level_up(player: PlayerActor) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return
	var run_state := arena.run_state
	_awaiting_oracle_grant.erase(player.actor_id)
	_clear_presented_offer(player.actor_id)
	run_state.pending_level_ups = maxi(0, run_state.pending_level_ups - 1)
	run_state._restore(player)
	run_state.changed.emit()
	run_state.build_changed.emit()
	# Closes every peer's menu through the existing run-state sync, including a
	# remote one, which never sees `skill_granted` of its own.
	arena._sync_run_state_to_all_players()
	if run_state.pending_level_ups <= 0:
		return
	# A second queued level-up needs a menu of its own; the spent one's panel is
	# still on screen because `_reconcile_level_up_screen` only closes it when
	# nothing is pending.
	var presentation := _offer_presentation(player.actor_id, run_state.level)
	_rerender_open_menu(
		player.actor_id,
		presentation["choices"],
		int(presentation["mode"]),
		String(presentation["offer_id"]),
	)


func _reconcile_level_up_screen(player: PlayerActor) -> void:
	if player == null or _run_state().pending_level_ups > 0:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.close()
