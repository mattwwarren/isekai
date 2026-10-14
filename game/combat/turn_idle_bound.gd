class_name TurnIdleBound
extends RefCounted

## The authority's bound on an undecided front turn (D-ORDER, #635). Counted in
## the authority's own physics frames, the way #610's pick window is, and never
## read off the OS clock: an expiry is a function of the frame count since the
## front last changed and the queue state alone, so a replay reproduces it.
##
## `TurnBasedCombat` owns one and asks it once a frame. An expired front is
## protected: `PlayerActor.turn_idle_protected` makes it untargetable, so it
## leaves the queue without spending a turn. This is the only writer of that
## flag, through `protect` and `release`; `TurnBasedCombat._release_idle` is
## the only door to `release`.

const DEADLINE_MS := 30_000

## Why a protection ended, for the release line.
const REASON_DECISION := "decision"
const REASON_STEP := "step"
const REASON_CONVERSATION := "conversation"
const REASON_RUN_EVENT := "run_event"
const REASON_PICK := "pick"
const REASON_OFFER := "offer"
const REASON_LEFT_PLAY := "left_play"

## The armed front by instance id rather than by reference, so a freed front
## compares safely.
var _armed_id := 0
var _armed_turn := 0
var _frames_left := 0
## Untyped, so a freed body is never read as a `PlayerActor`.
var _protected: Array = []
## Bodies released from protection whose join may not have happened yet: one
## that still owes a pick cannot join at the release (`_body_may_act`).
var _unjoined: Array = []


## `DEADLINE_MS` in physics frames, by `RunLevelUp._pick_window_budget`'s sum.
static func budget() -> int:
	return physics_frames(DEADLINE_MS)


## Converts a duration in milliseconds to authority physics frames.
static func physics_frames(milliseconds: int) -> int:
	return roundi(float(milliseconds) / 1000.0 * float(Engine.physics_ticks_per_second))


## One authority frame. Returns `front` on the frame its undecided turn runs out,
## otherwise null. A new front or a new turn arms a full budget; no front, or one
## that owes a pick (#610 bounds that wait itself), disarms.
func tick(front: PlayerActor, turn: int, held: bool) -> PlayerActor:
	_prune()
	if front == null or held:
		_armed_id = 0
		return null
	var id := front.get_instance_id()
	if id != _armed_id or turn != _armed_turn:
		_armed_id = id
		_armed_turn = turn
		_frames_left = budget()
		return null
	_frames_left -= 1
	if _frames_left > 0:
		return null
	_armed_id = 0
	return front


## Sets the flag. False for a null or freed body, or one already protected.
func protect(body: Variant) -> bool:
	if not is_instance_valid(body) or not body is PlayerActor:
		return false
	var player := body as PlayerActor
	if player.turn_idle_protected:
		return false
	player.turn_idle_protected = true
	_protected.append(player)
	print("turn-idle: %s undecided for %d frame(s); protected" % [player.actor_id, budget()])
	return true


## Clears the flag and lists the body as owed its join. False, with nothing
## listed, for a null or freed body or one that was not protected.
func release(body: Variant, reason: String) -> bool:
	if not _clear(body, reason):
		return false
	_unjoined.append(body)
	return true


## A copy, so the caller may call `joined` while it walks it.
func unjoined() -> Array:
	return _unjoined.duplicate()


func joined(body: Variant) -> void:
	_unjoined.erase(body)


func _clear(body: Variant, reason: String) -> bool:
	if not is_instance_valid(body) or not body is PlayerActor:
		return false
	var player := body as PlayerActor
	if not player.turn_idle_protected:
		return false
	player.turn_idle_protected = false
	_protected.erase(player)
	print("turn-idle: %s protection released (%s)" % [player.actor_id, reason])
	return true


## Freed bodies drop out silently. A protected body that has left play (dead,
## downed, game over, returned or gone from its arena) is cleared as a backstop
## and is owed no join, and nor is a listed body that has left play.
func _prune() -> void:
	for index: int in range(_protected.size() - 1, -1, -1):
		var body: Variant = _protected[index]
		if not is_instance_valid(body):
			_protected.remove_at(index)
		elif _left_play(body as PlayerActor):
			_clear(body, REASON_LEFT_PLAY)
	for index: int in range(_unjoined.size() - 1, -1, -1):
		var body: Variant = _unjoined[index]
		if not is_instance_valid(body) or _left_play(body as PlayerActor):
			_unjoined.remove_at(index)


static func _left_play(player: PlayerActor) -> bool:
	if player.is_dead or player.is_downed or player.is_game_over:
		return true
	var arena := Arena.containing(player)
	return arena == null or arena.run_bottom.state_for(player) == RunBottom.RETURNED
