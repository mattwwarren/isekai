class_name PreparedDefense
extends RefCounted

## Comparison timings in room ticks. All milestones are consumed by the
## resolver's single clock. A booking can outlive a motion, or vice versa.
const PREP := 70
const MOTION := 140
const RECOVERY := 140
const FOLLOW := 70

var bookings := {}
var stagger := {}
var openings := {}
var events := []
var _state: Dictionary


func _init(state: Dictionary) -> void:
	_state = state


static func legal(intent: Dictionary) -> bool:
	if not (
		intent.get("span") is int
		and intent.span > 0
		and intent.get("repeat") is bool
		and intent.get("prefer") is Vector2i
		and (intent.prefer == Vector2i.ZERO or intent.prefer in Practice.DIRECTIONS)
		and intent.get("response") is String
	):
		return false
	if intent.response == "parry":
		return intent.size() == 5
	return (
		intent.response == "dodge"
		and intent.size() == 6
		and intent.get("evade") is Vector2i
		and intent.evade in Practice.DIRECTIONS
	)


func _record(id: String, phase: String, outcome: String, action := {}, extra := {}) -> void:
	if id != _state.actor and not PracticeAim.sees(_state, _state.actor, id):
		return
	if action.is_empty():
		action = {"kind": "reserve", "ordinal": 0, "start": _state.tick, "end": _state.tick}
	events.append(
		{"id": id, "phase": phase, "action": action, "data": extra.merged({"outcome": outcome})}
	)


func book(id: String, intent: Dictionary) -> void:
	var bar := intent.duplicate()
	bar.ordinal = 0
	bar.prepare = maxi(_state.tick, bar.start)
	bar.listen = bar.prepare + PREP
	bar.used = false
	bar.missed = bar.listen >= bar.end
	if bar.missed:
		_record(id, "missed", "missed appointment", bar)
	elif bar.prepare == _state.tick:
		_record(id, "prepare", "prepare " + bar.response, bar)
	if bar.end > _state.tick:
		bookings[id] = bar


func next_tick(limit: int) -> int:
	for bar: Dictionary in bookings.values():
		for due: int in [bar.prepare, bar.listen, bar.end]:
			if due > _state.tick:
				limit = mini(limit, due)
	for deadline: int in stagger.values() + openings.values():
		if deadline > _state.tick:
			limit = mini(limit, deadline)
	return limit


func advance() -> void:
	for id: String in stagger.keys():
		if stagger[id] <= _state.tick:
			stagger.erase(id)
			_record(id, "steady", "stagger ended")
	for id: String in bookings.keys():
		var bar: Dictionary = bookings[id]
		if bar.end <= _state.tick:
			if not bar.used and not bar.missed:
				_record(id, "unused", "unused %d ticks" % (bar.end - bar.prepare), bar)
			bookings.erase(id)
		elif not bar.missed:
			if bar.prepare == _state.tick:
				_record(id, "prepare", "prepare " + bar.response, bar)
			if bar.listen == _state.tick:
				_record(id, "ready", bar.response + " ready", bar)
	for pair: Array in openings.keys():
		if openings[pair] <= _state.tick:
			_opening(pair, "expired")


func recovered(id: String, motion: Dictionary) -> void:
	if not motion.has("response") and not motion.has("returning"):
		return
	if motion.get("success", false) and motion.kind == "parry":
		# Separate recovery leads directly into the novice's locked strike.
		return
	if not bookings.has(id):
		return
	var bar: Dictionary = bookings[id]
	var start := maxi(_state.tick, stagger.get(id, 0))
	if bar.repeat and start + PREP < bar.end and _state.status.get(id, "") == "":
		bar.prepare = start
		bar.listen = start + PREP


## The originating swing owns the observer map through carry. Its window
## and ordinal identify it even if this striker starts again later.
func claims(pending: Dictionary) -> Dictionary:
	var chosen := {}
	var ids := pending.keys()
	ids.sort()
	var observers: Array = _state.hp.keys() + [_state.actor]
	observers.sort()
	for observer: String in observers:
		if not PracticeAim.alive(_state, observer):
			continue
		var bar: Dictionary = bookings.get(observer, {})
		var candidates := []
		for id: String in ids:
			var swing: Dictionary = pending[id]
			if (
				id == observer
				or swing.kind != "strike"
				or swing.get("pulled", false)
				or swing.impact <= _state.tick
			):
				continue
			if not swing.has("cues"):
				swing.cues = {}
			if swing.cues.has(observer):
				continue
			var side := PracticeAim.threat(_state, observer, id, swing)
			if side == Vector2i.ZERO:
				continue
			swing.cues[observer] = {"side": side, "tick": _state.tick}
			if bar.is_empty() or bar.prepare > _state.tick:
				continue
			var eligible: bool = (
				bar.listen > 0
				and bar.listen <= _state.tick
				and not pending.has(observer)
				and _state.status.get(observer, "") == ""
				and not stagger.has(observer)
				and swing.impact - _state.tick >= MOTION
			)
			var label := "cue" if eligible else "missed cue"
			_record(observer, "cue", label, bar, {"striker": id, "side": side})
			if eligible:
				candidates.append(id)
		if not candidates.is_empty():
			var winner: String = (
				ImpactBatch.order(_state, observer, candidates, pending, bar.prefer)[0]
			)
			chosen[observer] = _motion(observer, bar, winner, pending[winner])
	return chosen


func _motion(id: String, bar: Dictionary, striker: String, swing: Dictionary) -> Dictionary:
	bar.listen = -1
	bar.used = true
	var origin := PracticeAim.position(_state, id)
	var destination := origin + Vector2(bar.get("evade", Vector2i.ZERO)) * Practice.PITCH
	return {
		"kind": bar.response,
		"response": bar.response,
		"striker": striker,
		"claim": [swing.window, swing.ordinal],
		"side": swing.cues[id].side,
		"from": origin,
		"to": destination,
		"last": swing.from,
		"start": _state.tick,
		"effective": swing.impact,
		"end": swing.impact + RECOVERY,
		"window": _state.window
	}


func triggered(id: String, motion: Dictionary) -> void:
	var extra := {"striker": motion.striker, "side": motion.side, "effective": motion.effective}
	_record(id, "trigger", motion.kind if motion.cost else "tired", motion, extra)


func effective(pending: Dictionary) -> Dictionary:
	var due := {}
	for id: String in pending:
		if pending[id].get("effective", -1) == _state.tick:
			due[id] = pending[id]
	return due


func settle(batch: Dictionary, responses: Dictionary, swings: Dictionary) -> void:
	for pair: Array in batch.used:
		_opening(pair, "spent", swings[pair[0]])
	for id: String in responses:
		var motion: Dictionary = responses[id]
		motion.success = batch.grants.has(id)
		_record(
			id,
			"defense",
			motion.kind + (" succeeded" if motion.success else " failed"),
			motion,
			{"striker": motion.striker}
		)
		if not motion.success:
			continue
		var striker: String = motion.striker
		if motion.kind == "parry":
			stagger[striker] = _state.tick + Practice.PARAMS.parry_stagger_ms
			_record(striker, "stagger", "stagger until %d" % stagger[striker], swings[striker])
		if PracticeAim.alive(_state, id) and PracticeAim.alive(_state, striker):
			var pair := [id, striker]
			_opening(pair, "refreshed" if openings.has(pair) else "opened", motion)


func _opening(pair: Array, outcome: String, motion := {}) -> void:
	var expiry := 0
	if outcome in ["opened", "refreshed"]:
		expiry = _state.tick + 2 * TimelineClock.BASE_INTERVAL_TICKS
		openings[pair] = expiry
	else:
		openings.erase(pair)
	_record(pair[0], "opening", outcome, motion, {"opponent": pair[1], "expiry": expiry})


func held() -> Dictionary:
	var result := {}
	for pair: Array in openings:
		if pair[0] == _state.actor:
			result[pair[1]] = openings[pair]
	return result


func cancel(id: String) -> void:
	bookings.erase(id)
	stagger.erase(id)
	for pair: Array in openings.keys():
		if id in pair:
			_opening(pair, "closed")


func ready(id: String, pending: Dictionary) -> int:
	var tick: int = pending.get("end", _state.tick)
	tick = maxi(tick, stagger.get(id, 0))
	return maxi(tick, bookings.get(id, {}).get("end", 0))


## Expose only the player's projected geometry and witnessed phase. A
## carried wind-up still owns private recognition and claim history.
static func carry(action: Dictionary, tick: int) -> Dictionary:
	if action.is_empty():
		return {}
	var view := {}
	for key in [
		"kind",
		"push",
		"saved",
		"stumble_ticks",
		"window",
		"locked",
		"pass",
		"pull",
		"pulled",
		"ordinal",
		"start",
		"end",
		"from",
		"to",
		"aim",
		"reach",
		"last",
		"target",
		"impact",
		"release",
		"effective",
		"direction"
	]:
		if action.has(key):
			view[key] = action[key]
	view.phase = action.kind
	if action.get("pulled", false):
		view.phase = "recovery"
		view.erase("release")
		view.erase("impact")
		return view
	if action.has("returning"):
		view.phase = "return"
	if action.get("impact", action.get("effective", action.end)) <= tick:
		view.phase = "recovery"
	if action.has("stumble_ticks") and tick >= action.end - action.stumble_ticks:
		view.phase = "stumble"
	return view


func follow(id: String, motion: Dictionary) -> Dictionary:
	var attack := {
		"kind": "strike",
		"target": motion.striker,
		"last": motion.last,
		"window": _state.window,
		"returning": true
	}
	if id == _state.actor and _state.mastery:
		attack.integrated = true
		attack.start = _state.tick
		attack.impact = _state.tick + FOLLOW
		attack.release = attack.impact - 1
		attack.end = attack.impact + RECOVERY
		attack.ordinal = motion.ordinal
		attack.cost = motion.cost
		attack.from = motion.from
		attack.to = motion.from
	return attack
