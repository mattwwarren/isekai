class_name RemoteStepAudit
extends RefCounted

## The authority's judge of a remote body's steps (D-AUTH, D-TURN, #497). A
## remote player's position is its owning peer's prediction; this holds the one
## position the server has accepted for each body (its anchor) and judges every
## displacement from it. `TurnBasedCombat` owns one and builds the context each
## call reads; this class is pure, keyed by `actor_id`, and emits nothing.
##
## Out of a fight a displacement is a measured walk; in or into one it is held
## until the body's move RPC pairs it, and an illegal one is reverted. HOLD is
## not a verdict kind: it is `KIND_NONE` with `is_held` true.

const EPSILON_PX := 0.5
## One board step plus a pixel: the most a legitimate step can move a body.
const LEASH_PX := PlayerActor.TURN_MOVE_STEP_PX + 1.0
const MAX_WALK_STEPS_PER_AUDIT := 2
## Past this a displacement out of a fight is a warp, not a walk.
const WARP_PX := MAX_WALK_STEPS_PER_AUDIT * PlayerActor.TURN_MOVE_STEP_PX + 1.0
## The two waits below are counted in the body's own arena's physics ticks, like
## D-BOTTOM's 300-tick network wait, and are tuning, not contract: a credit and a
## warp window last this long, and a correction is re-sent no more often.
const WITNESS_WINDOW_TICKS := 30
const CORRECTION_COOLDOWN_TICKS := 10

const KIND_NONE := "none"
const KIND_WALK := "walk"
const KIND_REVERT := "revert"

const KEY_KIND := "kind"
const KEY_STEPS := "steps"
const KEY_TO := "to"
const KEY_NOTIFY := "notify"

const CTX_FREE_REBASE := "free_rebase"
const CTX_FROZEN := "frozen"
const CTX_FIGHTING_AT_ANCHOR := "fighting_at_anchor"
const CTX_ENDS_IN_COMBAT := "ends_in_combat"
const CTX_MAY_DECIDE := "may_decide"
const CTX_MAY_JOIN := "may_join"

## actor_id -> the accepted position.
var _anchors: Dictionary = {}
## actor_id -> walked distance short of the next charged step.
var _walked_px: Dictionary = {}
## actor_id -> true while a displacement waits for its move RPC.
var _held: Dictionary = {}
## actor_id -> ticks left on the one step a decision already paid for.
var _credit_ticks: Dictionary = {}
## actor_id -> ticks left in which any displacement is rebased unjudged.
var _warp_window: Dictionary = {}
## actor_id -> ticks until a revert may notify the owner again.
var _since_correction: Dictionary = {}
## actor_id -> true when the last audit was a free rebase, so the next one opens
## the warp window.
var _was_free: Dictionary = {}
## actor_id -> audit ticks while a no-battle move RPC waits for its sample.
var _pending_moves: Dictionary = {}


func anchor_of(id: String, fallback: Vector2) -> Vector2:
	return _anchors.get(id, fallback)


func is_held(id: String) -> bool:
	return _held.has(id)


func defer_move(id: String) -> void:
	_pending_moves[id] = 0


func has_pending_move(id: String) -> bool:
	return _pending_moves.has(id)


func clear_pending_move(id: String) -> void:
	_pending_moves.erase(id)


func pending_move_ready(id: String, at: Vector2) -> bool:
	return at.distance_to(anchor_of(id, at)) > EPSILON_PX or int(_pending_moves[id]) >= 1


func age_pending_move(id: String) -> void:
	_pending_moves[id] += 1


func take_pending_move(id: String, at: Vector2, result: Dictionary) -> bool:
	if not _pending_moves.has(id):
		return false
	if str(result.get(KEY_KIND, "")) == KIND_REVERT:
		clear_pending_move(id)
		return false
	if not pending_move_ready(id, at):
		age_pending_move(id)
		return false
	clear_pending_move(id)
	return true


## One authority physics tick: credit, warp windows and correction cooldowns
## run down.
func tick() -> void:
	for counters: Dictionary in [_credit_ticks, _warp_window, _since_correction]:
		for id: String in counters.keys():
			counters[id] = int(counters[id]) - 1
			if int(counters[id]) <= 0:
				counters.erase(id)


## Accepts `at` with no charge, clearing any hold, credit and walked remainder.
## The `build_floor` hook opens the warp window; a frozen body never reads it.
func rebase(id: String, at: Vector2, open_window := false) -> void:
	_anchors[id] = at
	_walked_px.erase(id)
	_held.erase(id)
	_credit_ticks.erase(id)
	_was_free.erase(id)
	_pending_moves.erase(id)
	if open_window:
		_warp_window[id] = WITNESS_WINDOW_TICKS


## The verdict on the body standing at `at`, by the rules in order: free
## rebase, no displacement, frozen, warp window, then a walk out of a fight or a
## step in or into one.
func judge(id: String, at: Vector2, ctx: Dictionary) -> Dictionary:
	if bool(ctx[CTX_FREE_REBASE]):
		return _judge_free(id, at)
	# First sight: the anchor, with no window (a joining body is out of a fight).
	if not _anchors.has(id):
		_anchors[id] = at
	if _was_free.has(id):
		_was_free.erase(id)
		_warp_window[id] = WITNESS_WINDOW_TICKS
	var anchor: Vector2 = _anchors[id]
	if at.distance_to(anchor) <= EPSILON_PX:
		_held.erase(id)
		return _result(KIND_NONE, anchor)
	if bool(ctx[CTX_FROZEN]):
		return _judge_frozen(id)
	if _warp_window.has(id):
		rebase(id, at)
		return _result(KIND_NONE, at)
	if not bool(ctx[CTX_FIGHTING_AT_ANCHOR]):
		return _judge_walk(id, at, ctx)
	return _judge_step(id, at, ctx)


## The move RPC paired with whatever displacement it finds. Returns true when
## the body was displaced (the anchor moves to `at`, the hold is cleared and no
## credit is left); false when it was not, leaving credit for the step still on
## its way only when `credit_ok`.
func settle_decision(id: String, at: Vector2, credit_ok: bool) -> bool:
	if not _anchors.has(id):
		_anchors[id] = at
	_held.erase(id)
	if at.distance_to(_anchors[id]) > EPSILON_PX:
		_anchors[id] = at
		_credit_ticks.erase(id)
		return true
	if credit_ok:
		_credit_ticks[id] = WITNESS_WINDOW_TICKS
	return false


## Any turn-spending decision other than the move RPC: a held or displaced body
## is reverted to its anchor before the decision may resolve.
func settle_non_move(id: String, at: Vector2) -> Dictionary:
	if not _anchors.has(id):
		return _result(KIND_NONE, at)
	var anchor: Vector2 = _anchors[id]
	if at.distance_to(anchor) <= EPSILON_PX:
		_held.erase(id)
		return _result(KIND_NONE, anchor)
	return _revert(id)


## Drops every body not in `ids`, so a re-sighted body starts clean.
func forget_missing(ids: Array) -> void:
	for state: Dictionary in [
		_anchors,
		_walked_px,
		_held,
		_credit_ticks,
		_warp_window,
		_since_correction,
		_was_free,
		_pending_moves,
	]:
		for id: String in state.keys():
			if not ids.has(id):
				state.erase(id)


## Dead, game over or no floor: nothing the body does can act, so its position
## is taken as it is, and the next audit that is not free opens a warp window.
func _judge_free(id: String, at: Vector2) -> Dictionary:
	rebase(id, at)
	_was_free[id] = true
	return _result(KIND_NONE, at)


## Downed or level-up paused: its own client holds the body still, so any
## displacement is reverted, never walked, and opens no window.
func _judge_frozen(id: String) -> Dictionary:
	_credit_ticks.erase(id)
	return _revert(id)


## No fight at the anchor. A warp is rebased free (R4, even into reach); a step
## into reach is judged as a step in a fight; anything else is walked, at most
## `MAX_WALK_STEPS_PER_AUDIT` charged steps with the excess dropped.
func _judge_walk(id: String, at: Vector2, ctx: Dictionary) -> Dictionary:
	var distance := at.distance_to(_anchors[id])
	if distance > WARP_PX:
		rebase(id, at)
		return _result(KIND_NONE, at)
	if bool(ctx[CTX_ENDS_IN_COMBAT]):
		return _judge_step(id, at, ctx)
	return _walk(id, at, distance)


## A step in a fight, or into one. Past the leash or not legal: reverted. Paid
## for by a credit: accepted. Leaving the fight on the body's own turn: walked.
## Otherwise held for the move RPC that pairs it.
func _judge_step(id: String, at: Vector2, ctx: Dictionary) -> Dictionary:
	var distance := at.distance_to(_anchors[id])
	var legal := _credit_ticks.has(id) or bool(ctx[CTX_MAY_DECIDE]) or bool(ctx[CTX_MAY_JOIN])
	if distance > LEASH_PX or not legal:
		return _revert(id)
	if _credit_ticks.has(id):
		_credit_ticks.erase(id)
		_anchors[id] = at
		_held.erase(id)
		return _result(KIND_NONE, at)
	if (
		bool(ctx[CTX_FIGHTING_AT_ANCHOR])
		and not bool(ctx[CTX_ENDS_IN_COMBAT])
		and bool(ctx[CTX_MAY_DECIDE])
	):
		return _walk(id, at, distance)
	_held[id] = true
	return _result(KIND_NONE, _anchors[id])


func _walk(id: String, at: Vector2, distance: float) -> Dictionary:
	var walked := float(_walked_px.get(id, 0.0)) + distance
	var steps := 0
	while walked >= PlayerActor.TURN_MOVE_STEP_PX - 0.001:
		walked = maxf(0.0, walked - PlayerActor.TURN_MOVE_STEP_PX)
		steps += 1
	_walked_px[id] = walked
	_anchors[id] = at
	_held.erase(id)
	var result := _result(KIND_WALK, at)
	result[KEY_STEPS] = mini(steps, MAX_WALK_STEPS_PER_AUDIT)
	return result


## Back to the anchor. Notifies only once the correction cooldown has run out.
func _revert(id: String) -> Dictionary:
	_held.erase(id)
	var result := _result(KIND_REVERT, _anchors[id])
	if not _since_correction.has(id):
		_since_correction[id] = CORRECTION_COOLDOWN_TICKS
		result[KEY_NOTIFY] = true
	return result


func _result(kind: String, to: Vector2) -> Dictionary:
	return {KEY_KIND: kind, KEY_STEPS: 0, KEY_TO: to, KEY_NOTIFY: false}
