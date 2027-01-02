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
var _active := false
var _pools := {}
var _spent := {}
var _defense: PreparedDefense
var _drift := {}
var _visible := {}
var _fallen := {}
var _outcome := 0
var _group := -1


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
	_active = _state.incoming
	if _active:
		_defense = PreparedDefense.new(_state)
		_obstacles = _state.obstacles
		_visible = PracticeAim.perceived(_state)
		for id: String in _state.hp.keys() + [_state.actor]:
			var pool := _body if id == _state.actor else PoolArithmetic.new()
			pool.maximum = Practice.BODY.max_body
			pool.regen_per_second = Practice.BODY.in_combat_regen_per_second
			pool.current = _state.body if id == _state.actor else pool.maximum
			_pools[id] = pool
			_charts[id] = []
	_open()
	_skip_locked(advance_trace)


func snapshot() -> Dictionary:
	var view := _state.duplicate(true)
	if not _active:
		return view
	for field in [
		"seed", "status", "obstacles", "speed", "notice", "grunt_notice", "aggro", "sight"
	]:
		view.erase(field)
	for id: String in view.hp.keys():
		if not _visible.has(id) and not _fallen.has(id):
			view.hp.erase(id)
			view.positions.erase(id)
	# One display beat per fastest perceived interval. No clock rescaling.
	var fastest := _duration(view.dex)
	if not _visible.is_empty():
		fastest = mini(fastest, WavePolicy.interval(_state))
	view.pace = float(fastest) / _duration(ActorAttributes.NEUTRAL + DEX_PER_DOUBLING)
	view.openings = _defense.held()
	view.ready = _defense.ready(view.actor, view.carry)
	view.carry = _defense.carry(view.carry)
	view.locked = []
	if view.ready > view.carry.get("end", view.tick):
		var delay := {
			"kind": "stagger",
			"start": view.carry.get("end", view.tick),
			"end": view.ready,
			"from": view.player,
			"to": view.player,
			"locked": true
		}
		if view.carry.is_empty():
			view.carry = delay
		else:
			view.locked.append(delay)
	var origin: Vector2 = view.carry.get("to", view.player)
	var drift: int = _drift.get(view.actor, 0)
	for action: Dictionary in _charts[view.actor]:
		if action.kind == "reserve" and action.end <= view.ready:
			continue
		var mark := _schedule(action, origin, view.ready, view.dex, true)
		if mark.kind == "strike":
			mark.reach = ImpactBatch.reach(drift > 0)
			PracticeAim.begin(mark)
		if action.kind != "reserve":
			drift -= 1
		mark.locked = true
		view.locked.append(mark)
		view.ready = mark.end
		origin = mark.to
	return view


func _open() -> void:
	if _active:
		if not _state.terminal.is_empty():
			return
		for id: String in _state.hp:
			if _state.hp[id] <= 0:
				continue
			var pending: Dictionary = _pending.get(id, {})
			var ready := _defense.ready(id, pending)
			var origin: Vector2 = pending.get("to", _state.positions[id])
			for locked: Dictionary in _charts[id]:
				if locked.kind == "reserve":
					ready = maxi(ready, locked.end)
				else:
					ready += locked.get("ticks", WavePolicy.interval(_state))
				origin = _destination(origin, locked)
			_charts[id].append_array(WavePolicy.active(_state, id, ready, origin))
		return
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
		_active
		and _state.terminal.is_empty()
		and (snapshot().ready >= _state.tick + Practice.WINDOW or Practice.enemies(_state) == 0)
	):
		_run([], trace)
	while (
		not _active
		and _state.has("ready")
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
	var drift: int = _drift.get(state.actor, 0)
	for locked: Dictionary in state.get("locked", []):
		if locked.kind not in ["reserve", "stagger"]:
			drift -= 1
		origin = locked.to
		exposure += _exposure(state, locked)
	if reason.is_empty():
		var actions: Array = chart.get("actions", [])
		if chart.has("targets"):
			actions = chart.targets.map(func(id): return {"kind": "strike", "target": id})
		for action: Dictionary in actions:
			if action.kind == "reserve" and action.span > state.tick + Practice.WINDOW - start:
				reason = "Reservation exceeds remaining window."
				marks.clear()
				break
			var mark := _schedule(action, origin, start, state.dex, _active)
			if _active:
				mark.window = state.window
				if marks.is_empty() or mark.kind == "reserve":
					mark.section = "always"
				if mark.kind == "strike":
					mark.last = mark.get("point", state.positions.get(mark.get("target", "")))
					mark.reach = ImpactBatch.reach(drift > 0)
					PracticeAim.begin(mark)
				if mark.kind != "reserve":
					drift -= 1
				if mark.get("section") == "reached":
					mark.required = origin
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


static func _schedule(
	action: Dictionary, origin: Vector2, start: int, dex: float, active := false
) -> Dictionary:
	var mark := action.duplicate()
	mark.start = start
	mark.from = origin
	mark.to = _destination(origin, action)
	match action.kind:
		"strike":
			var duration := _duration(dex)
			mark.end = start + duration
			mark.impact = start + roundi(duration * WINDUP)
			if active:
				mark.release = mark.impact - 1
		"step":
			var fast := dex > ActorAttributes.NEUTRAL
			mark.end = start + (Practice.FAST_STEP_TICKS if fast else Practice.STEP_TICKS)
			if active:
				var progress := clampf((dex - ActorAttributes.NEUTRAL) / 20.0, 0, 1)
				mark.end = (
					start + roundi(lerpf(Practice.STEP_TICKS, Practice.FAST_STEP_TICKS, progress))
				)
				if action.has("pass"):
					mark.end += mark.end - start
		"reserve":
			mark.start = action.get("start", start)
			mark.end = mark.start + action.span
		"wait":
			mark.end = start + Practice.WAIT_TICKS
	assert(mark.end > start)
	return mark


static func _destination(origin: Vector2, action: Dictionary) -> Vector2:
	var pitches := 2 if action.has("pass") else 1
	return origin + Vector2(action.get("direction", Vector2i.ZERO)) * Practice.PITCH * pitches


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
		if state.hp[id] > 0 and Practice.enemy(state, id) and _in_reach(state, mark.from, id):
			return maxi(
				0, mini(mark.end, state.tick + Practice.WINDOW) - maxi(mark.start, state.tick)
			)
	return 0


func _current(state: Dictionary) -> bool:
	return state.fixture == Practice.REVISION if _state.is_empty() else state == snapshot()


static func _validate(state: Dictionary, chart: Dictionary) -> String:
	if not state.get("terminal", "").is_empty():
		return "Attempt finished."
	var wave: bool = state.fixture != Practice.REVISION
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
	var after_step := false
	for item in chart[list]:
		var action = item if wave else {"kind": "strike", "target": item}
		if not action is Dictionary or not action.get("kind") is String:
			return "Expected an action."
		if action.has("section"):
			if (
				not state.incoming
				or not action.section is String
				or action.section not in ["always", "reached"]
			):
				return "Unknown section."
			if action.section == "reached" and (not after_step or action.kind == "reserve"):
				return "If reached needs a step first."
			action = action.duplicate()
			action.erase("section")
		after_step = action.kind == "step"
		if not _legal(action, state):
			return "Correct missing target or action."
	return ""


static func _legal(action: Dictionary, state: Dictionary) -> bool:
	if action.has("pass"):
		if not (
			state.fixture in Practice.PASSAGES
			and action.kind == "step"
			and action["pass"] is bool
			and action["pass"]
			and action.get("direction") is Vector2i
			and action.direction == Vector2i.RIGHT
		):
			return false
		action = action.duplicate()
		action.erase("pass")
	if action.has("pull"):
		if not (
			state.fixture in Practice.CROSSINGS
			and action.kind == "strike"
			and action.pull is bool
			and action.pull
		):
			return false
		action = action.duplicate()
		action.erase("pull")
	match action.kind:
		"strike":
			if state.incoming and action.has("point"):
				return action.size() == 2 and action.point is Vector2 and action.point.is_finite()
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
		"reserve":
			return state.incoming and PreparedDefense.legal(action)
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


## At close only previously committed successors can start, after the
## closing batch. Fresh input always sees the consequences of that batch.
func _run(marks: Array, trace: Array) -> void:
	var close: int = _state.tick + Practice.WINDOW
	_body.current = _state.body
	if _active:
		_charts[_state.actor].append_array(marks.duplicate(true))
	else:
		_damage = _strike_damage(_state)
		_charts[_state.actor] = marks.duplicate(true)
	_start_due(trace)
	while _state.tick < close:
		var tick := _defense.next_tick(close) if _active else close
		for action: Dictionary in _pending.values():
			for field in ["end", "release", "impact", "effective"]:
				if action.get(field, -1) > _state.tick:
					tick = mini(tick, action[field])
		assert(tick > _state.tick)
		if _active:
			for id: String in _pools:
				if PracticeAim.alive(_state, id):
					_pools[id].recharge(tick - _state.tick)
					# Subdivision by an unseen motion must not change witnessed fractions.
					_pools[id].current = snappedf(_pools[id].current, 0.000000001)
		else:
			_body.recharge(tick - _state.tick)
		_state.tick = tick
		_settle(trace)
		if _active:
			_observe(trace)
			_defense.advance()
			_evidence(trace)
			_exchange(trace)
			if _state.player_hp <= 0:
				_state.terminal = "defeat"
				_state.ready = tick
				break
		else:
			var swing: Dictionary = _pending.get(_state.actor, {})
			if swing.get("impact", -1) == tick:
				_impact(swing, trace)
		if tick < close or _active:
			_start_due(trace)
		if (
			_active
			and Practice.enemies(_state) == 0
			and not _pending.has(_state.actor)
			and not _defense.bookings.has(_state.actor)
			and not _defense.stagger.has(_state.actor)
			and _charts[_state.actor].is_empty()
		):
			_state.terminal = "clear"
			break
	_state.body = _body.current
	_state.window += 1
	_state.revision += 1
	if _state.fixture != Practice.REVISION:
		_state.carry = _pending.get(_state.actor, {}).duplicate(true)
	_open()


func _start_due(trace: Array) -> void:
	var ids := _charts.keys()
	ids.sort()
	for id: String in ids:
		if _pending.has(id) or _charts[id].is_empty():
			continue
		var own: bool = id == _state.actor
		var origin: Vector2 = _state.get("player", Vector2.ZERO) if own else _state.positions[id]
		if _active:
			if _defense.stagger.has(id):
				continue
			while not _charts[id].is_empty() and not _pending.has(id):
				if _defense.bookings.has(id) and not _charts[id].front().has("returning"):
					break
				_begin(id, origin, trace)
			continue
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

	if _active:
		var chosen := _defense.claims(_pending)
		_evidence(trace)
		for id: String in chosen:
			_launch(id, chosen[id], trace)
			_defense.triggered(id, chosen[id])
		_evidence(trace)


func _evidence(trace: Array) -> void:
	for event: Dictionary in _defense.events:
		var id: String = event.id
		var row := _witness(id, event.action, event.phase, PracticeAim.position(_state, id))
		row.merge(event.data, true)
		if id != _state.actor and row.ordinal == 0:
			row.start = _state.tick
			row.end = _state.tick
		for key in ["opponent", "striker"]:
			if row.has(key) and row[key] != _state.actor and not _visible.has(row[key]):
				row[key] = "unseen"
		_publish(trace, row, event.action)
	_defense.events.clear()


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
	var runner: Dictionary = paths.get(_state.actor, {})
	if runner.has("pass"):
		var guard: Dictionary = paths.get("A", {})
		if runner.end == _state.tick or guard.get("end") == _state.tick:
			var stop := Passage.decide(_state, paths, positions, extents, _blocked)
			if not stop.is_empty():
				runner.stop = stop
		if runner.has("stop"):
			# Only test the traversed prefix. Keep the intended endpoint for If reached.
			paths[_state.actor] = runner.merged({"to": runner.stop.at}, true)
	return StepBatch.blocks(_state.tick, paths, positions, extents)


func _settle(trace: Array) -> void:
	var paths := {}
	var arrivals := []
	for id: String in _pending.keys():
		var action: Dictionary = _pending[id]
		if action.kind == "step":
			paths[id] = action
		if action.kind == "dodge" and action.cost > 0 and action.effective >= _state.tick:
			paths[id] = action.merged({"end": action.effective}, true)
			if action.effective == _state.tick:
				arrivals.append(id)
		if action.end == _state.tick:
			if action.kind == "strike" and not _active:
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
		if action.has("stop") and reason.is_empty():
			position = action.stop.at
			_blocked[id] = action.stop.reason
		if action.kind == "dodge":
			if action.end == _state.tick:
				position = PracticeAim.position(_state, id)
			action.to = position
		if id == _state.actor:
			_state.player = position
		else:
			_state.positions[id] = position
	# Visibility must also see *all* arrivals, including the observer's.
	for id: String in arrivals:
		var action: Dictionary = _pending[id]
		var reason: String = _blocked.get(id, "")
		var position: Vector2 = PracticeAim.position(_state, id)
		var phase := "arrival"
		var outcome := "moved" if reason.is_empty() else "blocked"
		var landing: bool = action.kind == "dodge" and action.effective == _state.tick
		var response: bool = action.has("response") or action.has("integrated")
		if _active:
			if not response:
				_spent.erase(id)
			if action.has("stumbled"):
				_state.status.erase(id)
			if not landing:
				_defense.recovered(id, action)
		if response and not landing:
			phase = "recovery"
			outcome = "recovered"
		elif action.kind == "wait":
			phase = "wait"
			outcome = "wait"
		elif action.kind == "strike":
			phase = "complete"
			outcome = "recovered"
			if id == _state.actor:
				_state.cycles += 1
		var row := _witness(id, action, phase, position)
		row.reason = reason
		if action.has("pass"):
			row["pass"] = true
		if reason == "Contested":
			row.intercept = action.stop.intercept
		row.outcome = outcome
		if _active:
			if id == _state.actor or PracticeAim.sees(_state, _state.actor, id):
				_publish(trace, row, action)
		else:
			trace.append(row)
		if not landing:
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


func _publish(trace: Array, row: Dictionary, action: Dictionary) -> void:
	if _group != _state.tick:
		_group = _state.tick
		_outcome = 0
	_outcome += 1
	row.group = _group
	row.index = _outcome
	row.kind = action.kind
	row.player_hp = _state.player_hp
	row.ready = _state.ready
	trace.append(row)


func _begin(id: String, origin: Vector2, trace: Array) -> void:
	var own: bool = id == _state.actor
	var queue: Array = _charts[id]
	var intent: Dictionary = queue.pop_front()
	while intent.get("section") == "reached" and origin != intent.required:
		var skipped := {
			"start": _state.tick,
			"end": _state.tick,
			"ordinal": _ordinals.get(id, 0),
			"kind": intent.kind
		}
		var skip := _witness(id, skipped, "skip", origin)
		skip.outcome = "skipped section"
		skip.reason = "Position not reached"
		_publish(trace, skip, skipped)
		while not queue.is_empty() and not queue.front().has("section"):
			queue.pop_front()
		if queue.is_empty():
			return
		intent = queue.pop_front()
	if intent.kind == "reserve":
		_defense.book(id, intent)
		if own:
			_state.ready = _defense.ready(id, {})
		_evidence(trace)
		return
	var action := _schedule(intent, origin, _state.tick, _state.dex, true)
	if not own:
		var duration: int = intent.get("ticks", WavePolicy.interval(_state))
		if intent.has("until"):
			duration = intent.until - action.start
			if duration <= 0:
				return
		action.end = action.start + duration
		action.window = intent.get("window", _state.window)
		if action.kind == "strike":
			action.impact = action.start + roundi(duration * WINDUP)
			action.release = action.impact - 1
	_launch(id, action, trace)


func _launch(id: String, action: Dictionary, trace: Array) -> void:
	var own: bool = id == _state.actor
	var integrated: bool = action.has("integrated")
	if not integrated:
		action.ordinal = int(_ordinals.get(id, 0)) + 1
		_ordinals[id] = action.ordinal
		action.cost = 0.0
		if action.kind in ["strike", "parry", "dodge"]:
			var pool: PoolArithmetic = _pools[id]
			var price := Practice.PARAMS.get_spec(action.kind).cost
			if pool.can_spend(price):
				pool.spend(price)
				action.cost = price
	if action.kind == "dodge" and action.cost == 0:
		action.to = action.from
	_pending[id] = action
	if own:
		_state.ordinal = action.ordinal
		_state.ready = _defense.ready(id, action)
	if action.kind == "strike":
		action.reach = ImpactBatch.reach(_drift.get(id, 0) > 0)
		action.recognized = {}
		if own and not integrated:
			_state.strikes += 1
		PracticeAim.begin(action)
		PracticeAim.recognize(_state, id, action)
	if not integrated and _drift.get(id, 0) > 0:
		_drift[id] -= 1
	if own or (_visible.has(id) and action.kind != "wait"):
		if action.has("returning"):
			var follow := _witness(id, action, "return", action.from)
			follow.outcome = "mastery return" if integrated else "return strike"
			follow.intended = action.target
			follow.aim = action.aim
			follow.reach = action.reach
			_publish(trace, follow, action)
		if not integrated:
			var row := _witness(id, action, "start", action.from)
			row.cost = action.cost
			row.outcome = "pass" if action.has("pass") else action.kind
			_publish(trace, row, action)
	if action.has("pull"):
		_check_pull(action, trace)


func _check_pull(action: Dictionary, trace: Array) -> void:
	if action.has("pulled") or action.cost <= 0 or not PracticeAim.ally_in_line(_state, action):
		return
	action.pulled = _state.tick < action.release
	var row := _witness(_state.actor, action, "pull", _state.positions.B)
	row.outcome = "pulled" if action.pulled else "too late"
	row.ally = "B"
	_publish(trace, row, action)


func _observe(trace: Array) -> void:
	var now := PracticeAim.perceived(_state)
	var ids: Array = _state.hp.keys()
	ids.sort()
	for id: String in ids:
		if _visible.has(id) == now.has(id):
			continue
		var event := {"start": _state.tick, "end": _state.tick, "ordinal": 0, "kind": "sight"}
		var row := _witness(id, event, "sight", now.get(id, _visible.get(id)))
		row.outcome = "seen" if now.has(id) else "lost"
		row.hp = _state.hp[id] if now.has(id) else 0.0
		_publish(trace, row, event)
	_visible = now
	# Retain only witnessed points, even for an accepted swing still waiting.
	for id: String in _charts:
		for intent: Dictionary in _charts[id]:
			if (
				intent.has("target")
				and PracticeAim.alive(_state, intent.target)
				and PracticeAim.sees(_state, id, intent.target)
			):
				intent.last = PracticeAim.position(_state, intent.target)


func _exchange(trace: Array) -> void:
	var swings := {}
	var ids := _pending.keys()
	ids.sort()
	for id: String in ids:
		var action: Dictionary = _pending[id]
		if action.kind != "strike" or _state.tick > action.impact:
			continue
		if action.get("pulled", false):
			continue
		PracticeAim.recognize(_state, id, action)
		PracticeAim.track(_state, id, action, _state.tick)
		if action.has("pull"):
			_check_pull(action, trace)
			if action.get("pulled", false):
				continue
		if action.release == _state.tick and (id == _state.actor or _visible.has(id)):
			var row := _witness(id, action, "release", action.from)
			row.aim = action.aim
			row.reach = action.reach
			row.outcome = "released"
			row.intended = action.get("target", "Place")
			_publish(trace, row, action)
		if action.impact == _state.tick:
			swings[id] = action
	var responses := _defense.effective(_pending)
	if swings.is_empty() and responses.is_empty():
		return
	var batch := ImpactBatch.decide(
		_state, swings, _pools, _spent, responses, _defense.openings, _defense.stagger
	)
	var defeated := []
	for id: String in batch.damage:
		if id == _state.actor:
			_state.player_hp = maxf(0, _state.player_hp - batch.damage[id])
		else:
			_state.hp[id] = maxf(0, _state.hp[id] - batch.damage[id])
		if not PracticeAim.alive(_state, id):
			defeated.append(id)
	for id: String in batch.answers:
		var answer: Dictionary = batch.answers[id]
		_pools[id].spend(answer.cost)
		_spent[id] = true
		if _visible.has(id):
			var action: Dictionary = swings[answer.striker]
			var row := _witness(id, action, "reaction", _state.positions[id])
			row.ordinal = _ordinals.get(id, 0)
			row.start = _state.tick
			row.end = _state.tick
			row.cost = answer.cost
			row.outcome = answer.outcome
			_publish(trace, row, action)
	for id: String in batch.rungs:
		_counter(id, swings[id], batch.rungs[id], trace)
	for id: String in swings:
		var action: Dictionary = swings[id]
		if id == _state.actor and not action.has("integrated"):
			_state.impacts += 1
		var hit: Dictionary = batch.hits[id]
		if id != _state.actor and not _visible.has(id) and hit.target != _state.actor:
			continue
		_contact_row(trace, id, action, hit)
	_defense.settle(batch, responses, swings)
	if _defense.stagger.has(_state.actor):
		_state.ready = maxi(_state.ready, _defense.stagger[_state.actor])
	_evidence(trace)
	defeated.sort()
	for id: String in defeated:
		if id == _state.actor or _visible.has(id):
			_fallen[id] = true
			var action: Dictionary = _pending.get(
				id, {"start": _state.tick, "end": _state.tick, "ordinal": 0, "kind": "defeat"}
			)
			var row := _witness(id, action, "defeat", PracticeAim.position(_state, id))
			row.outcome = "down"
			_publish(trace, row, action)
		_defense.cancel(id)
		_evidence(trace)
		_visible.erase(id)
		_pending.erase(id)
		_charts[id] = []
		_blocked.erase(id)

	if _state.player_hp <= 0:
		return
	for id: String in batch.grants:
		if not PracticeAim.alive(_state, id) or responses[id].kind != "parry":
			continue
		var follow := _defense.follow(id, responses[id])
		if follow.has("integrated"):
			_launch(id, follow, trace)
		else:
			_charts[id].push_front(follow)


func _contact_row(trace: Array, id: String, action: Dictionary, hit: Dictionary) -> void:
	var row := _witness(id, action, "impact", action.from)
	row.merge(hit, true)
	if id == _state.actor:
		row.origin = action.from
		row.release = action.release
		row.last = action.last
	row.aim = action.aim
	row.reach = action.reach
	row.intended = action.get("target", "Place")
	if id != _state.actor and not _visible.has(id):
		# The player feels a blow without learning a hidden attacker's plan.
		row.actor = "unseen"
		row.ordinal = 0
		row.start = _state.tick
		row.end = _state.tick
		row.erase("aim")
	if hit.target == _state.actor or _visible.has(hit.target):
		row.position = PracticeAim.position(_state, hit.target)
		row.hp = _state.player_hp if hit.target == _state.actor else _state.hp[hit.target]
	elif not hit.target.is_empty():
		row.target = ""
		row.reason = "Beyond sight"
		row.outcome = "unseen"
		row.damage = 0.0
	if _visible.has(row.intended):
		row.observed = _visible[row.intended]
	elif (
		row.intended != "Place"
		and id == _state.actor
		and row.target == ""
		and not _fallen.has(row.intended)
		and action.cost > 0
	):
		row.reason = "Sight lost"
	_publish(trace, row, action)


func _counter(id: String, action: Dictionary, rung: String, trace: Array) -> void:
	var delay := 0
	if rung == Clash.BACKLASH:
		_drift[id] = int(ImpactBatch.drift().duration_turns)
	elif rung in [Clash.STUMBLE, Clash.CHIP] and PracticeAim.alive(_state, id):
		delay = _duration(_state.dex) if id == _state.actor else WavePolicy.interval(_state)
		action.end += delay
		action.stumbled = true
		_state.status[id] = "stumbled"
		if id == _state.actor:
			_state.ready = action.end
	if id == _state.actor or _visible.has(id):
		var row := _witness(id, action, "rung", action.from)
		row.outcome = rung
		row.delay = delay
		row.damage = Clash.CHIP_DAMAGE if rung == Clash.CHIP else 0.0
		_publish(trace, row, action)
