class_name SkillOfferGate
extends RefCounted

## When a body's skill offer is due and when it is presented (RFC 0017 / 0019 B1,
## #1066; D-SKILLXP, D-ONEDOOR and D-OFFERGEN are proposals, not yet in
## ARCHITECTURE.md). A level-up awards attribute points and nothing else
## (`AttributePoints`); the skill offer is driven only by the oracle's refresh,
## `skill_xp {earned, required}`. The game computes no threshold (D-PREDICT).
##
## A body is due when `earned >= required` and it is not latched. Latching stops
## the repeated refreshes of one owed offer raising a second. A refresh that shows
## the offer consumed unlatches the body: `earned < required`, a `required` higher
## than the one stored when the body became due (the offer ordinal advanced), or an
## `earned` below the highest seen since the latch (a consume with carry-over). Until
## the oracle consumes skill XP (#1140) a delivered offer is never re-requested.
##
## A due offer waits, out of `level_ups_pending` so it freezes nothing, until its
## body is live, up, owes no pick and is out of combat, then raises the existing
## pick and menu through `RunLevelUp`. R16: a canned fallback does not end an owed
## offer, because a canned pick consumes no skill XP. The gate retries it silently,
## one request per body at each later combat end, and presents the answer only once
## it has arrived; the canned menu shows at most once per owed offer.
##
## An instance, not static like its neighbours `LevelUpPickHolds` and
## `LevelUpEntries`: the state outlives a frame. It lives apart from `RunLevelUp`,
## which sits near gdlint's `max-file-lines`, and shares its lifecycle: `reset` with
## the run, `forget` with the body. Authority-only, never replicated.

# `actor_id -> {earned, required}`: the latest refresh the guard let through.
var _skill_xp: Dictionary = {}
# Bodies whose offer is due and not yet presented.
var _due: Dictionary = {}
# `actor_id -> earned`: the highest `earned` seen since the body latched.
var _latched: Dictionary = {}
# Bodies whose stale-refresh guard has lifted since the last `reset`.
var _lifted: Dictionary = {}
# `actor_id -> reason` already logged as dropped, once per transition.
var _logged_drops: Dictionary = {}
# `actor_id -> reason` already logged as deferred, once per transition.
var _logged_deferrals: Dictionary = {}
# The link's buffer identity and last written seq when the run was reset (R13).
var _reset_epoch := ""
var _reset_mark := 0
# `actor_id -> {required, canned}`: the owed offer, from when the body became due
# until it unlatches. `canned` says whether its one canned menu has shown (R16).
var _owed: Dictionary = {}
# `actor_id -> {seen_combat, window}`: an owed offer's silent retry. `window` opens
# at a combat end, and lets a cached answer be presented. Dies with the latch.
var _retry: Dictionary = {}


static func due_log_line(actor_id: String, earned: int, required: int) -> String:
	return "skill-offer: %s due earned=%d required=%d" % [actor_id, earned, required]


static func deferred_log_line(actor_id: String, reason: String) -> String:
	return "skill-offer: %s deferred reason=%s" % [actor_id, reason]


static func promoted_log_line(actor_id: String, earned: int, required: int) -> String:
	return "skill-offer: %s presented earned=%d required=%d" % [actor_id, earned, required]


static func dropped_log_line(actor_id: String, reason: String) -> String:
	return "skill-offer: %s refresh dropped reason=%s" % [actor_id, reason]


static func retry_log_line(actor_id: String, earned: int, required: int) -> String:
	return "skill-offer: %s retry requested earned=%d required=%d" % [actor_id, earned, required]


static func retry_waiting_log_line(actor_id: String, offer_id: String) -> String:
	return "skill-offer: %s retry waiting on live offer %s" % [actor_id, offer_id]


## Deliberately has no `canned fallback` in it, so a suite counting those lines
## counts only the canned menus that really showed.
static func suppressed_log_line(actor_id: String, reason: String) -> String:
	return "skill-offer: %s second canned menu suppressed reason=%s" % [actor_id, reason]


## Whether `player` has no opponent within reach. A disabled turn clock is clear.
## `is_combat_for` is false for an idle-protected body (it is not targetable), so
## this asks `_opponent_within_reach` itself: an AFK body beside a hostile is in
## combat (R8).
static func combat_clear(arena: Arena, player: PlayerActor) -> bool:
	var turns := arena.turn_controller
	if turns == null or not turns.enabled:
		return true
	return not turns._opponent_within_reach(player, player.global_position)


## One refresh's `skill_xp` for `actor_id`: the guard, the consume check, then due
## and prefetch.
func note(level_up: RunLevelUp, actor_id: String, skill_xp: Dictionary) -> void:
	var arena := level_up._arena()
	if arena == null or not _accepts(arena, actor_id):
		return
	var earned := int(skill_xp[ContractSkillXpChecks.EARNED_FIELD])
	var required := int(skill_xp[ContractSkillXpChecks.REQUIRED_FIELD])
	_skill_xp[actor_id] = {"earned": earned, "required": required}
	if _latched.has(actor_id):
		_note_while_latched(actor_id, earned, required)
	if not _latched.has(actor_id) and earned >= required:
		_due[actor_id] = true
		_latched[actor_id] = earned
		_owed[actor_id] = {"required": required, "canned": false}
		print(due_log_line(actor_id, earned, required))
	if _due.has(actor_id) or not _latched.has(actor_id):
		if float(earned) * 100.0 >= RunLevelUp.PREFETCH_PERCENT * float(required):
			level_up._maybe_prefetch_offer(actor_id, arena.run_state.level)


## Presents what is due and steps each retry, once per authority frame.
func promote_ready(level_up: RunLevelUp) -> void:
	if _due.is_empty() and _retry.is_empty():
		return
	var arena := level_up._arena()
	if arena == null or not arena.run_state.active:
		return
	for player in level_up._live_players(arena):
		if not LevelUpPickHolds._is_up(level_up, player):
			continue
		if _due.has(player.actor_id):
			_step_due(level_up, arena, player)
		elif _retry.has(player.actor_id):
			_step_retry(level_up, arena, player)


## The hook in `RunLevelUp._fallback_to_canned` (R16). True when a canned menu
## already showed for this owed offer: the menu is abandoned silently and the
## caller shows nothing. False for the first fallback of an owed offer, and at once,
## touching nothing, for a body with no owed record.
func on_fallback(level_up: RunLevelUp, actor_id: String, reason: String) -> bool:
	if not _owed.has(actor_id):
		return false
	_retry[actor_id] = {"seen_combat": false, "window": false}
	var owed: Dictionary = _owed[actor_id]
	if not bool(owed["canned"]):
		owed["canned"] = true
		return false
	print(suppressed_log_line(actor_id, reason))
	_abandon_menu(level_up, actor_id)
	return true


func forget(actor_id: String) -> void:
	for table: Dictionary in _tables():
		table.erase(actor_id)


## A new run: nothing carries over, and every body is awaiting the oracle's first
## refresh that is not older than this reset (R13).
func reset() -> void:
	for table: Dictionary in _tables():
		table.clear()
	var buffer := OracleLink.buffer()
	_reset_epoch = buffer.epoch() if buffer != null else ""
	_reset_mark = buffer.last_seq() if buffer != null else 0


func _tables() -> Array:
	return [
		_skill_xp,
		_due,
		_latched,
		_lifted,
		_logged_drops,
		_logged_deferrals,
		_owed,
		_retry,
	]


## Whether `actor_id`'s refresh may be read: the body is in the arena and the guard
## has lifted. The frame carries no run id, so "older than the reset" is the link's
## own order: the oracle's watermark must cover the reset's mark (the precedent is
## `OracleLink._settle_bought_keeps`).
func _accepts(arena: Arena, actor_id: String) -> bool:
	if not arena.actor_for_id(actor_id) is PlayerActor:
		_log_drop_once(actor_id, "unknown_actor")
		return false
	if not _lifted.has(actor_id):
		var buffer := OracleLink.buffer()
		if (
			buffer != null
			and buffer.epoch() == _reset_epoch
			and buffer.acked_through() < _reset_mark
		):
			_log_drop_once(actor_id, "stale")
			return false
		_lifted[actor_id] = true
	_logged_drops.erase(actor_id)
	return true


func _log_drop_once(actor_id: String, reason: String) -> void:
	if _logged_drops.get(actor_id, "") != reason:
		_logged_drops[actor_id] = reason
		print(dropped_log_line(actor_id, reason))


## The latched body's refresh: a consume re-arms it and ends any retry, anything
## else raises the baseline the next consume is read against.
func _note_while_latched(actor_id: String, earned: int, required: int) -> void:
	var owed: Dictionary = _owed.get(actor_id, {})
	var consumed := (
		earned < required
		or required > int(owed.get("required", required))
		or earned < int(_latched[actor_id])
	)
	if consumed:
		for table: Dictionary in [_latched, _due, _owed, _retry, _logged_deferrals]:
			table.erase(actor_id)
	else:
		_latched[actor_id] = maxi(int(_latched[actor_id]), earned)


func _step_due(level_up: RunLevelUp, arena: Arena, player: PlayerActor) -> void:
	var reason := ""
	if level_up.has_pending(player):
		reason = "pick_owed"
	elif not combat_clear(arena, player):
		reason = "combat"
	if not reason.is_empty():
		if _logged_deferrals.get(player.actor_id, "") != reason:
			_logged_deferrals[player.actor_id] = reason
			print(deferred_log_line(player.actor_id, reason))
		return
	_due.erase(player.actor_id)
	_logged_deferrals.erase(player.actor_id)
	if not OracleLink.is_active():
		# The menu that opens is the canned one: it is this owed offer's one canned.
		_mark_canned(player.actor_id)
	_present(level_up, player)


func _present(level_up: RunLevelUp, player: PlayerActor) -> void:
	var xp: Dictionary = _skill_xp.get(player.actor_id, {"earned": 0, "required": 0})
	print(promoted_log_line(player.actor_id, int(xp["earned"]), int(xp["required"])))
	level_up._grant_pending(player.actor_id)
	level_up._present_one_level_up_screen(player)


func _mark_canned(actor_id: String) -> void:
	if _owed.has(actor_id):
		_owed[actor_id]["canned"] = true
		_retry[actor_id] = {"seen_combat": false, "window": false}


## One body's retry for one frame: a combat end (the first clear frame after an
## in-combat one) opens the window and makes the one request; while the window is
## open, a cached answer is presented as soon as the body is out of combat.
func _step_retry(level_up: RunLevelUp, arena: Arena, player: PlayerActor) -> void:
	var retry: Dictionary = _retry[player.actor_id]
	if level_up.has_pending(player):
		return
	if not combat_clear(arena, player):
		retry["seen_combat"] = true
		return
	if bool(retry["seen_combat"]):
		retry["seen_combat"] = false
		retry["window"] = true
		if OracleLink.is_active():
			_request_retry(level_up, player.actor_id)
	var state: Dictionary = level_up._offer_state.get(player.actor_id, {})
	if bool(retry["window"]) and OracleLink.is_active() and not _cached(state).is_empty():
		_retry.erase(player.actor_id)
		_present(level_up, player)


## The retry's one request: `_maybe_prefetch_offer` returns void and silently no-ops
## on a live offer or a cached answer, so the slot is read before and after to log
## what happened, not what was attempted.
func _request_retry(level_up: RunLevelUp, actor_id: String) -> void:
	var before: Dictionary = level_up._offer_state.get(actor_id, {})
	var live_before := String(before.get("offer_id", ""))
	var had_answer := not _cached(before).is_empty()
	level_up._maybe_prefetch_offer(actor_id, level_up._run_state().level)
	if had_answer:
		return
	if not live_before.is_empty():
		print(retry_waiting_log_line(actor_id, live_before))
		return
	var live_after := String(
		(level_up._offer_state.get(actor_id, {}) as Dictionary).get("offer_id", "")
	)
	if not live_after.is_empty():
		var xp: Dictionary = _skill_xp.get(actor_id, {"earned": 0, "required": 0})
		print(retry_log_line(actor_id, int(xp["earned"]), int(xp["required"])))


func _cached(state: Dictionary) -> Dictionary:
	return state.get("late_offer", {})


## Ends a menu that must show no canned menu and raise no pick: the pick is spent
## and the pick hold released as `RunLevelUp._finish_level_up` does, with no heal and
## no grant. The offer stays owed.
func _abandon_menu(level_up: RunLevelUp, actor_id: String) -> void:
	var arena := level_up._arena()
	var player := arena.actor_for_id(actor_id) as PlayerActor if arena != null else null
	if player == null:
		return
	if level_up._spend_pending(actor_id):
		arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_OFFER)
	arena._sync_run_state_to_all_players()
	level_up._reconcile_level_up_screen(player)
