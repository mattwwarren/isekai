class_name PracticeResolver
extends RefCounted

## One offline attempt. Enemy charts, occupancy and unsettled work never
## travel through the editor. The quartet still accepts its original snapshot.
const DEX_PER_DOUBLING := 20.0
const WINDUP := 0.4

var advance_trace := []
var _state := {}
var _charts := {}
var _pending := {}
var _ordinals := {}
var _obstacles := {}
var _blocked := {}
var _receipts := {}
var _body := PoolArithmetic.new()
var _damage := 0.0


func _init(initial := {}, phases := {}) -> void:
	_body.maximum = Practice.BODY.max_body
	_body.regen_per_second = Practice.BODY.in_combat_regen_per_second
	if initial.is_empty():
		return
	_state = initial.duplicate(true)
	_pending = phases.duplicate(true)
	if not _state.get("carry", {}).is_empty():
		_pending[_state.actor] = _state.carry.duplicate(true)
	for id: String in _pending:
		_ordinals[id] = _pending[id].ordinal
	_open()
	_skip_locked(advance_trace)


func snapshot() -> Dictionary:
	return _state.duplicate(true)


func _open() -> void:
	_charts.clear()
	if _state.fixture != Practice.WAVE_REVISION:
		return
	for id: String in _state.hp:
		if _state.hp[id] > 0:
			var ready: int = _pending.get(id, {}).get("end", _state.tick)
			_charts[id] = WavePolicy.chart(
				_state.positions[id],
				_state.player,
				_state.grunt_extent + _state.player_extent,
				ready,
				_state.tick + Practice.WINDOW
			)


func _skip_locked(trace: Array) -> void:
	while (
		_state.has("ready")
		and (
			_state.ready >= _state.tick + Practice.WINDOW
			or (_state.hp.values().max() <= 0 and _pending.has(_state.actor))
		)
	):
		_run([], trace)


func preview(state: Dictionary, chart: Dictionary) -> Dictionary:
	var reason := _validate(state, chart)
	if reason.is_empty() and not _current(state):
		reason = "This window was already committed."
	var carry: Dictionary = state.get("carry", {}).duplicate(true)
	var marks := []
	var start := maxi(state.tick, state.get("ready", 0))
	var origin: Vector2 = carry.get("to", state.get("player", Vector2.ZERO))
	var ready := start
	var exposure := 0 if carry.is_empty() else _exposure(state, carry)
	if reason.is_empty():
		var actions: Array = chart.get("actions", [])
		if chart.has("targets"):
			actions = chart.targets.map(func(id): return {"kind": "strike", "target": id})
		for action: Dictionary in actions:
			var mark := _schedule(action, origin, start, state.dex)
			mark.outside = start >= state.tick + Practice.WINDOW
			marks.append(mark)
			if mark.outside:
				if reason.is_empty():
					reason = "Action %d starts outside this window." % marks.size()
			else:
				exposure += _exposure(state, mark)
				ready = mark.end
			start = mark.end
			origin = mark.to
	return {
		"valid": reason.is_empty(),
		"reason": reason,
		"marks": marks,
		"carry": carry,
		"ready": ready,
		"exposure": exposure
	}


static func _schedule(action: Dictionary, origin: Vector2, start: int, dex: float) -> Dictionary:
	var mark := action.duplicate()
	mark.start = start
	mark.from = origin
	mark.to = _destination(origin, action)
	match action.kind:
		"strike":
			var duration := _duration(dex)
			mark.end = start + duration
			mark.impact = start + roundi(duration * WINDUP)
		"step":
			var fast := dex > ActorAttributes.NEUTRAL
			mark.end = start + (Practice.FAST_STEP_TICKS if fast else Practice.STEP_TICKS)
		"wait":
			mark.end = start + Practice.WAIT_TICKS
	assert(mark.end > start)
	return mark


static func _destination(origin: Vector2, action: Dictionary) -> Vector2:
	return origin + Vector2(action.get("direction", Vector2i.ZERO)) * Practice.PITCH


static func _in_reach(state: Dictionary, origin: Vector2, target: String) -> bool:
	var gap := (
		origin.distance_to(state.positions[target])
		- float(state.player_extent)
		- float(state.grunt_extent)
	)
	return gap <= Practice.PARAMS.strike.range


## Count each committed tick once, including the locked prefix, clipped to
## this window. A stepping body holds its origin until the arrival tick.
static func _exposure(state: Dictionary, mark: Dictionary) -> int:
	for id: String in state.hp:
		if state.hp[id] > 0 and _in_reach(state, mark.from, id):
			return mini(mark.end, state.tick + Practice.WINDOW) - maxi(mark.start, state.tick)
	return 0


func _current(state: Dictionary) -> bool:
	return state.fixture == Practice.REVISION if _state.is_empty() else state == _state


static func _validate(state: Dictionary, chart: Dictionary) -> String:
	var wave: bool = state.fixture == Practice.WAVE_REVISION
	var list := "actions" if wave else "targets"
	if chart.size() != 4 or not chart.has_all(["actor", "revision", "window", list]):
		return "Unexpected or missing chart fields."
	for key: String in ["actor", "revision", "window"]:
		var expected := TYPE_STRING if key == "actor" else TYPE_INT
		if (
			typeof(chart[key]) != expected
			or typeof(state[key]) != expected
			or chart[key] != state[key]
		):
			return "Wrong %s for this window." % key
	if not chart[list] is Array or chart[list].is_empty():
		return "Choose an action."
	for item in chart[list]:
		var action = item if wave else {"kind": "strike", "target": item}
		if not action is Dictionary or not action.get("kind") is String:
			return "Expected an action."
		if not _legal(action, state):
			return "Choose a living target, a cardinal step or Wait."
	return ""


static func _legal(action: Dictionary, state: Dictionary) -> bool:
	match action.kind:
		"strike":
			return (
				action.size() == 2
				and action.get("target") is String
				and state.positions.has(action.target)
				and state.hp.get(action.target, 0.0) > 0
			)
		"step":
			return (
				action.size() == 2
				and action.get("direction") is Vector2i
				and Practice.DIRECTIONS.has(action.direction)
			)
		"wait":
			return action.size() == 1
	return false


func resolve(state: Dictionary, chart: Dictionary) -> Dictionary:
	# Check variant types before equality: a float can compare equal to an int.
	var key := [state.actor, state.window, state.revision]
	if not _receipts.is_empty() and _validate(state, chart).is_empty() and _receipts.has(key):
		var saved: Dictionary = _receipts[key]
		if saved.before == state and saved.chart == chart:
			return saved.result.duplicate(true)
	var plan := preview(state, chart)
	if not plan.valid:
		return {"valid": false, "reason": plan.reason, "state": state.duplicate(true), "trace": []}
	if _state.is_empty():
		_state = state.duplicate(true)
	var trace := []
	_run(plan.marks, trace)
	_skip_locked(trace)
	var result := {"valid": true, "reason": "", "state": snapshot(), "trace": trace}
	_receipts[key] = {
		"before": state.duplicate(true), "chart": chart.duplicate(true), "result": result
	}
	return result.duplicate(true)


## One integer clock. At the boundary settle consequences, but never start a
## successor until the next opening has been observed and committed.
func _run(marks: Array, trace: Array) -> void:
	var close: int = _state.tick + Practice.WINDOW
	_body.current = _state.body
	_damage = _strike_damage(_state)
	_charts[_state.actor] = marks.duplicate(true)
	_start_due(trace)
	while _state.tick < close:
		var tick := close
		for action: Dictionary in _pending.values():
			tick = mini(tick, action.end)
			if action.get("impact", -1) > _state.tick:
				tick = mini(tick, action.impact)
		assert(tick > _state.tick)
		_body.recharge(tick - _state.tick)
		_state.tick = tick
		_settle(trace)
		# Practice has only one possible attacker and one named contact.
		var swing: Dictionary = _pending.get(_state.actor, {})
		if swing.get("impact", -1) == tick:
			_impact(swing, trace)
		if tick < close:
			_start_due(trace)
	_state.body = _body.current
	_state.window += 1
	_state.revision += 1
	if _state.fixture == Practice.WAVE_REVISION:
		_state.carry = _pending.get(_state.actor, {}).duplicate(true)
	_open()


func _start_due(trace: Array) -> void:
	for id: String in _charts:
		if _pending.has(id) or _charts[id].is_empty():
			continue
		var own: bool = id == _state.actor
		var origin: Vector2 = _state.get("player", Vector2.ZERO) if own else _state.positions[id]
		var action: Dictionary = _charts[id].pop_front()
		if own:
			assert(action.start == _state.tick)
		else:
			action = action.duplicate()
			action.start = _state.tick
			action.end = action.start + Practice.GRUNT_TICKS
		action.from = origin
		action.to = _destination(origin, action)
		action.ordinal = int(_ordinals.get(id, 0)) + 1
		_ordinals[id] = action.ordinal
		_pending[id] = action
		if own:
			_pay(action, trace)


func _pay(action: Dictionary, trace: Array) -> void:
	_state.ordinal = action.ordinal
	action.cost = 0.0
	var cost := Practice.PARAMS.strike.cost
	if action.kind == "strike" and _body.can_spend(cost):
		_body.spend(cost)
		action.cost = cost
	action.body = _body.current
	if _state.fixture == Practice.WAVE_REVISION:
		_state.ready = action.end
		var row := _witness(_state.actor, action, "start", action.from)
		row.cost = action.cost
		row.outcome = action.kind
		trace.append(row)


func _witness(id: String, action: Dictionary, phase: String, position: Vector2) -> Dictionary:
	return {
		"tick": _state.tick,
		"phase": phase,
		"actor": id,
		"ordinal": action.ordinal,
		"position": position,
		"start": action.start,
		"end": action.end,
		"reason": "",
		"body": _body.current,
		"ready": _state.ready
	}


func _occupancy(paths: Dictionary) -> Dictionary:
	var positions := _obstacles.duplicate()
	positions[_state.actor] = _state.player
	for id: String in _state.hp:
		if _state.hp[id] > 0:
			positions[id] = _state.positions[id]
	var extents := {}
	for id: String in positions:
		extents[id] = _state.player_extent if id == _state.actor else _state.grunt_extent
	return StepBatch.blocks(_state.tick, paths, positions, extents)


func _settle(trace: Array) -> void:
	var paths := {}
	var arrivals := []
	for id: String in _pending.keys():
		var action: Dictionary = _pending[id]
		if action.kind == "step":
			paths[id] = action
		if action.end == _state.tick:
			if action.kind == "strike":
				_pending.erase(id)
			else:
				arrivals.append(id)
	if arrivals.is_empty():
		return
	_blocked.merge(_occupancy(paths))
	# Decisions are complete. Sort only the public rows, never award priority.
	arrivals.sort_custom(_witness_order)
	for id: String in arrivals:
		var action: Dictionary = _pending[id]
		var reason: String = _blocked.get(id, "")
		var position: Vector2 = action.to if reason.is_empty() else action.from
		if id == _state.actor:
			_state.player = position
		else:
			_state.positions[id] = position
		var wait: bool = action.kind == "wait"
		var row := _witness(id, action, "wait" if wait else "arrival", position)
		row.reason = reason
		row.outcome = "wait" if wait else ("moved" if reason.is_empty() else "blocked")
		trace.append(row)
		_pending.erase(id)
		_blocked.erase(id)


func _witness_order(a: String, b: String) -> bool:
	if _pending[a].ordinal == _pending[b].ordinal:
		return a < b
	return _pending[a].ordinal < _pending[b].ordinal


func _impact(swing: Dictionary, trace: Array) -> void:
	var id: String = swing.target
	var position: Vector2 = _state.positions[id]
	var row := swing.duplicate()
	row.merge(
		{
			"window": _state.window,
			"actor": _state.actor,
			"position": position,
			"outcome": Practice.SHORTFALL,
			"reason": "Not enough Body.",
			"damage": 0.0
		}
	)
	if _state.fixture == Practice.WAVE_REVISION:
		row.tick = _state.tick
		row.phase = "impact"
		row.ready = swing.end
		row.body = _body.current
		row.erase("cost")  # Payment is witnessed only at start.
	if swing.cost > 0:
		var origin: Vector2 = _state.get("player", Vector2.ZERO)
		if _state.hp[id] <= 0 or not _in_reach(_state, origin, id):
			row.outcome = Practice.EMPTY
			row.reason = "Already down." if _state.hp[id] <= 0 else "Out of reach."
		else:
			row.outcome = Practice.HIT
			row.reason = ""
			row.damage = _damage
			_state.hp[id] = maxf(0, _state.hp[id] - _damage)
			if _state.hp[id] <= 0:
				_pending.erase(id)
				_blocked.erase(id)
				_charts.erase(id)
	row.hp = _state.hp[id]
	trace.append(row)


static func _duration(dex: float) -> int:
	var scale := pow(2.0, (ActorAttributes.NEUTRAL - dex) / DEX_PER_DOUBLING)
	return maxi(1, roundi(TimelineClock.BASE_INTERVAL_TICKS * scale))


static func _strike_damage(state: Dictionary) -> float:
	# All grunts have neutral attributes. Read opposition without triggering
	# StrikeSwing.resolve's reaction draw or its live combat signals.
	var attacker := Actor.new()
	var defender := Actor.new()
	attacker.attributes = {"str": state.str, "dex": state.dex}
	var damage := (
		Practice.PARAMS.strike.power * StrikeSwing.opposition_multiplier(attacker, defender)
	)
	attacker.free()
	defender.free()
	return damage
