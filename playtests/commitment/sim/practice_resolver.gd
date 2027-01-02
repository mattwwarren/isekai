class_name PracticeResolver
extends RefCounted

## One offline attempt. Enemy charts, occupancy and unsettled work never
## travel through the editor. The quartet still accepts its original snapshot.
var advance_trace := []
var _state := {}
var _charts := {}
var _pending := {}
var _ordinals := {}
var _obstacles := {}
var _blocked := {}
var _receipts := {}
var _effort := PracticeEffort.new()
var _body := PoolArithmetic.new()
var _damage := 0.0
var _active := false
var _pools := {}
var _spent := {}
var _defense: PreparedDefense
var _drift := {}
var _visible := {}
var _fallen := {}
var _motion := {}
var _outcome := 0
var _group := -1
var _record: PracticeEvidence
var _reverse_batch: bool
var _cursor := 0


func _init(
	initial := {}, phases := {}, record: PracticeEvidence = null, reverse_batch := false
) -> void:
	_record = record
	_reverse_batch = reverse_batch
	_body.maximum = Practice.BODY.max_body
	_body.regen_per_second = Practice.BODY.in_combat_regen_per_second
	if initial.is_empty():
		return
	_state = initial.duplicate(true)
	if not _state.has("seed"):
		_state.seed = Practice.SEED
	if _record:
		_record.begin(_state, phases)
	_pending = phases.duplicate(true)
	if not _state.get("carry", {}).is_empty():
		_pending[_state.actor] = _state.carry.duplicate(true)
	for id: String in _pending:
		_ordinals[id] = _pending[id].ordinal
	_active = _state.incoming
	_charts[_state.actor] = []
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
	var view := PracticeWitness.snapshot(_state, _visible, _fallen)
	if view.is_empty() or view.fixture == Practice.REVISION:
		return view
	view.strain = _effort.strain
	view.debt = _effort.owed(view.carry, view.tick)
	if not _motion.is_empty():
		view.motion = _motion.duplicate()
	if not _active:
		PracticeChart.lock_tail(view, _charts[view.actor], 0, _effort)
		PracticeWitness.locked(view)
		return view
	view.drift = _drift.get(view.actor, 0)
	# One display beat per fastest perceived interval. No clock rescaling.
	var fastest := PracticeChart.duration(view.dex)
	if not _visible.is_empty():
		fastest = mini(fastest, WavePolicy.interval(_state))
	view.pace = (
		float(fastest)
		/ PracticeChart.duration(ActorAttributes.NEUTRAL + PracticeChart.DEX_PER_DOUBLING)
	)
	view.openings = _defense.held()
	for id in view.openings.keys():
		if not _visible.has(id):
			view.openings.erase(id)
	view.ready = _defense.ready(view.actor, view.carry)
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
	if view.terminal.is_empty():
		PracticeChart.lock_tail(view, _charts[view.actor], view.drift, _effort)
		PracticeWitness.locked(view)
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
				origin = PracticeChart.destination(origin, locked)
			_charts[id].append_array(
				WavePolicy.active(PracticeWitness.opponent(_state, id), id, ready, origin)
			)
		return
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
			snapshot().ready >= _state.tick + Practice.WINDOW
			or (_state.hp.values().max() <= 0 and not _free())
		)
	):
		_run([], trace)


func preview(state: Dictionary, chart: Dictionary) -> Dictionary:
	var reason := PracticeChart.validate(state, chart)
	if reason.is_empty() and not _current(state):
		reason = "This window was already committed."
	return PracticeChart.project(state, chart, reason)


func _current(state: Dictionary) -> bool:
	return state.fixture == Practice.REVISION if _state.is_empty() else state == snapshot()


func resolve(state: Dictionary, chart: Dictionary) -> Dictionary:
	# Check variant types before equality: a float can compare equal to an int.
	var key := [state.actor, state.window, state.revision]
	if (
		not _receipts.is_empty()
		and PracticeChart.validate(state, chart).is_empty()
		and _receipts.has(key)
	):
		var saved: Dictionary = _receipts[key]
		if saved.before == state and saved.chart == chart:
			return saved.result.duplicate(true)
	var plan := preview(state, chart)
	if not plan.valid:
		return {"valid": false, "reason": plan.reason, "state": state.duplicate(true), "trace": []}
	if _state.is_empty():
		_state = state.duplicate(true)
		_state.seed = state.get("seed", Practice.SEED)
		if _record:
			_record.begin(_state, {})
	if _record:
		_record.accept(chart)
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
	if not _active:
		_damage = _strike_damage(_state)
	var queues := _charts.duplicate()
	queues[_state.actor] = queues.get(_state.actor, []).duplicate()
	for mark: Dictionary in marks:
		# Only the nominal chart needs projection totals. Recompute burst
		# boundaries from actual outcomes, including skips and interruptions.
		var intent := mark.duplicate(true)
		intent.erase("recovery")
		queues[_state.actor].append(intent)
	var batch := []
	var participants := queues.keys()
	participants.sort()
	if _reverse_batch:
		participants.reverse()
	for id in participants:
		batch.append({"key": [id, _state.window, _state.revision], "orders": queues[id]})
	var admitted := assemble(batch)
	if _record:
		_cursor = trace.size()
		_record.open(_state, admitted, snapshot())
	_motion.clear()
	_charts = admitted
	if not marks.is_empty() and _state.has("first_free"):
		_state.first_free = -1
		_state.erase("free_body")
	_start_due(trace)
	_flush("start", trace)
	while _state.tick < close:
		var tick := _defense.next_tick(close) if _active else close
		for action: Dictionary in _pending.values():
			for field in ["end", "release", "impact", "effective"]:
				if action.get(field, -1) > _state.tick:
					tick = mini(tick, action[field])
		assert(tick > _state.tick)
		_effort.elapse(_pending.get(_state.actor, {}), _state.tick, tick)
		if _active:
			for id: String in _pools:
				if PracticeAim.alive(_state, id):
					_pools[id].recharge(tick - _state.tick)
					# Subdivision by an unseen motion must not change witnessed fractions.
					_pools[id].current = snappedf(_pools[id].current, 0.000000001)
		else:
			_body.recharge(tick - _state.tick)
			_body.current = snappedf(_body.current, 0.000000001)
		_state.tick = tick
		_settle(trace)
		if _active:
			_observe(trace)
			_defense.advance()
			_evidence(trace)
			_exchange(trace)
			_note_clear()
			if _state.player_hp <= 0:
				_state.terminal = "defeat"
				_state.ready = tick
				_flush("settled", trace)
				break
		else:
			var swing: Dictionary = _pending.get(_state.actor, {})
			if swing.get("impact", -1) == tick:
				_impact(swing, trace)
				if _state.fixture != Practice.REVISION:
					_note_clear()
		_start_due(trace)
		if _state.get("first_free", 0) < 0 and _free():
			_state.first_free = tick
			_state.free_body = _body.current
		if _active and Practice.enemies(_state) == 0 and _free():
			_state.terminal = "clear"
			_flush("settled", trace)
			break
		_flush("settled", trace)
	_state.body = _body.current
	_state.window += 1
	_state.revision += 1
	if _state.fixture != Practice.REVISION:
		_state.carry = _pending.get(_state.actor, {}).duplicate(true)
	_open()
	_flush("boundary", trace)


static func assemble(batch: Array) -> Dictionary:
	var accepted := {}
	var span := []
	for entry: Dictionary in batch:
		if span.is_empty():
			span = entry.key.slice(1)
		elif span != entry.key.slice(1):
			return {}
		var id: String = entry.key[0]
		if accepted.has(id) and RecordCodec.digest(accepted[id]) != RecordCodec.digest(entry):
			return {}
		accepted[id] = entry
	var queues := {}
	for id in accepted:
		queues[id] = accepted[id].orders.duplicate(true)
	return queues


func _flush(batch: String, trace: Array) -> void:
	if not _record:
		return
	var pending: Dictionary = _pending.get(_state.actor, {})
	var balances := {_state.actor: _body.current}
	for id in _pools:
		balances[id] = _pools[id].current
	var actual := _state.duplicate()
	actual.body = _body.current
	if actual.has("carry"):
		actual.carry = pending
	var view := (
		snapshot() if batch == "boundary" else PracticeWitness.snapshot(actual, _visible, _fallen)
	)
	var private := {
		"state": actual,
		"pools": balances,
		"pending": _pending,
		"queues": _charts,
		"ordinals": _ordinals,
		"blocked": _blocked,
		"spent": _spent,
		"drift": _drift,
		"motion": _motion,
		"visible": _visible,
		"fallen": _fallen,
		"strain": _effort.strain,
		"balance": _effort.balance,
		"debt": _effort.owed(pending, _state.tick),
		"burst": _effort.window,
		"interrupted": _effort.interrupted
	}
	if _active:
		private.merge(
			{
				"bookings": _defense.bookings,
				"stagger": _defense.stagger,
				"openings": _defense.openings
			}
		)
	_record.instant(batch, private, view, trace.slice(_cursor))
	_cursor = trace.size()


func _note(id: String, phase: String, action: Dictionary, details := {}) -> void:
	if _record:
		_record.note(id, phase, action, details)


func _free() -> bool:
	var id: String = _state.actor
	return (
		not _pending.has(id)
		and _charts[id].is_empty()
		and not _effort.balance
		and (not _active or (not _defense.bookings.has(id) and not _defense.stagger.has(id)))
	)


func _note_clear() -> void:
	if not _state.has("kill_tick") and Practice.enemies(_state) == 0:
		_state.kill_tick = _state.tick
		_state.kill_debt = _effort.owed(_pending.get(_state.actor, {}), _state.tick)


func _start_due(trace: Array) -> void:
	var player: String = _state.actor
	if not _pending.has(player) and _state.fixture != Practice.REVISION:
		_skip_sections(player, _state.player, trace)
		if _effort.due(_charts[player]) and (not _active or not _defense.stagger.has(player)):
			var span := _effort.settle(_state)
			_pending[player] = span
			_state.ready = span.end
			_note(player, "debt", span)
			var row := _witness(player, span, "debt", span.from)
			row.outcome = "Extra recovery"
			row.delay = span.end - span.start
			row.strain = _effort.strain
			_publish(trace, row, span)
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
			action = PracticeChart.schedule(action, origin, _state.tick, _state.dex)
		else:
			action = action.duplicate()
			action.start = _state.tick
			action.end = action.start + Practice.GRUNT_TICKS
		action.from = origin
		action.to = PracticeChart.destination(origin, action)
		action.ordinal = int(_ordinals.get(id, 0)) + 1
		_ordinals[id] = action.ordinal
		_pending[id] = action
		if own:
			_pay(action, trace)
		_note(id, "launch", action)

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
		_note(id, "defense event", event.action, event)
		if id != _state.actor and row.ordinal == 0:
			row.start = _state.tick
			row.end = _state.tick
		_publish(trace, row, event.action)
	_defense.events.clear()


func _pay(action: Dictionary, trace: Array) -> void:
	_state.ordinal = action.ordinal
	_effort.pay(_state, action, _body)
	action.body = _body.current
	if _state.fixture != Practice.REVISION:
		_state.ready = action.end
		var row := _witness(_state.actor, action, "start", action.from)
		row.cost = action.cost
		_effort.witness(row, action)
		row.outcome = action.kind
		_publish(trace, row, action)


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
	if runner.has("misstep"):
		runner = StepBatch.stride(_state.actor, runner, positions, extents)
		paths[_state.actor] = runner
	if runner.has("pass"):
		var guard: Dictionary = paths.get("A", {})
		if runner.end == _state.tick or guard.get("end") == _state.tick:
			var stop := Passage.decide(_state, paths, positions, extents, _blocked)
			if not stop.is_empty():
				runner.stop = stop
				_pending[_state.actor].stop = stop
		if runner.has("stop"):
			# Only test the traversed prefix. Keep the intended endpoint for If reached.
			paths[_state.actor] = runner.merged({"to": runner.stop.at}, true)
	return StepBatch.blocks(_state.tick, paths, positions, extents)


func _settle(trace: Array) -> void:
	var paths := {}
	var arrivals := []
	for id: String in _pending.keys():
		var action: Dictionary = _pending[id]
		if action.kind == "debt":
			if action.end == _state.tick:
				_pending.erase(id)
			continue
		if action.kind == "step" and not action.has("shortfall"):
			paths[id] = action
		if action.kind == "dodge" and action.cost > 0 and action.effective >= _state.tick:
			paths[id] = action.merged({"end": action.effective}, true)
			if action.effective == _state.tick:
				arrivals.append(id)
		if action.end == _state.tick:
			if action.kind == "strike" and not _active:
				_note(id, "complete", action)
				_pending.erase(id)
				if _state.fixture != Practice.REVISION:
					_state.cycles += 1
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
		var position: Vector2 = paths.get(id, action).to if reason.is_empty() else action.from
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
			if not _active and action.kind == "step":
				_motion[id] = position - _state.positions[id]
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
			if action.has("stumble_ticks"):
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
		if action.has("push") and phase == "arrival":
			if action.has("shortfall"):
				outcome = Practice.SHORTFALL
			elif not reason.is_empty():
				_effort.interrupted = true
			elif action.has("misstep"):
				outcome = "Overshoot"
		if action.has("pass") and not action.has("shortfall"):
			row["pass"] = true
		if reason == "Contested":
			row.intercept = action.stop.intercept
		row.outcome = outcome
		# An arrival from outside sight is first witnessed as acquisition,
		# never as a completed action with an unseen origin.
		_note(id, phase, action, row)
		var seen := _active and _visible.has(id) and PracticeAim.sees(_state, _state.actor, id)
		if seen and phase == "arrival":
			_motion[id] = position - _visible[id]
		if not _active or id == _state.actor or (seen and phase != "wait"):
			_publish(trace, row, action)
		if not landing:
			_pending.erase(id)
		_blocked.erase(id)


func _witness_order(a: String, b: String) -> bool:
	if _active or _pending[a].ordinal == _pending[b].ordinal:
		return a < b
	return _pending[a].ordinal < _pending[b].ordinal


func _impact(swing: Dictionary, trace: Array) -> void:
	var id: String = swing.target
	var position: Vector2 = _state.positions[id]
	var row := swing.duplicate()
	row.erase("deflect")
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
	if _state.fixture != Practice.REVISION:
		row.tick = _state.tick
		row.phase = "impact"
		row.ready = swing.end
		row.body = _body.current
		row.erase("cost")  # Payment is witnessed only at start.
	if swing.cost > 0:
		var origin: Vector2 = _state.get("player", Vector2.ZERO)
		if _state.hp[id] <= 0 or not PracticeChart.in_reach(_state, origin, id):
			row.outcome = Practice.EMPTY
			row.reason = "Already down." if _state.hp[id] <= 0 else "Out of reach."
		elif swing.has("deflect"):
			row.outcome = Practice.DEFLECTED
			row.reason = ""
			row.delay = _stumble(_state.actor, swing)
			row.ready = swing.end
		else:
			row.outcome = Practice.HIT
			row.reason = ""
			row.damage = _damage
			_state.hp[id] = maxf(0, _state.hp[id] - _damage)
			if _state.hp[id] <= 0:
				_pending.erase(id)
				_blocked.erase(id)
				_charts.erase(id)
				_motion.erase(id)
	row.hp = _state.hp[id]
	_note(_state.actor, "impact", swing, row)
	_publish(trace, row, swing)


static func _strike_damage(state: Dictionary) -> float:
	# All grunts have neutral attributes. Read opposition without triggering
	# StrikeSwing.resolve's reaction draw or its live combat signals.
	var attacker := Actor.new()
	var defender := Actor.new()
	attacker.attributes = Practice.physical(state)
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
	row.kind = action.kind
	if _active:
		row.player_hp = _state.player_hp
		row.ready = _state.ready
	var shown := PracticeWitness.row(row, _visible, _state.actor)
	shown.group = _group
	shown.index = _outcome
	trace.append(shown)


func _skip_sections(id: String, origin: Vector2, trace: Array) -> void:
	var queue: Array = _charts[id]
	while not queue.is_empty():
		var intent: Dictionary = queue.front()
		if intent.get("section") != "reached" or origin == intent.required:
			break
		queue.pop_front()
		var skipped := {
			"start": _state.tick,
			"end": _state.tick,
			"ordinal": _ordinals.get(id, 0),
			"kind": intent.kind
		}
		var skip := _witness(id, skipped, "skip", origin)
		skip.outcome = "skipped section"
		skip.reason = "Position not reached"
		_note(id, "skip", intent, skip)
		_publish(trace, skip, skipped)
		while not queue.is_empty() and not queue.front().has("section"):
			queue.pop_front()


func _begin(id: String, origin: Vector2, trace: Array) -> void:
	var own: bool = id == _state.actor
	var intent: Dictionary = _charts[id].pop_front()
	if intent.kind == "reserve":
		_note(id, "booking", intent)
		_defense.book(id, intent)
		if own:
			_state.ready = _defense.ready(id, {})
		_evidence(trace)
		return
	var action := PracticeChart.schedule(intent, origin, _state.tick, _state.dex, true)
	if not own:
		var duration: int = intent.get("ticks", WavePolicy.interval(_state))
		if intent.has("until"):
			duration = intent.until - action.start
			if duration <= 0:
				return
		action.end = action.start + duration
		action.window = intent.get("window", _state.window)
		if action.kind == "strike":
			action.impact = action.start + roundi(duration * PracticeChart.WINDUP)
			action.release = action.impact - 1
	_launch(id, action, trace)


func _launch(id: String, action: Dictionary, trace: Array) -> void:
	var own: bool = id == _state.actor
	var integrated: bool = action.has("integrated")
	if not integrated:
		action.ordinal = int(_ordinals.get(id, 0)) + 1
		_ordinals[id] = action.ordinal
		action.cost = 0.0
		if own:
			_effort.pay(_state, action, _body)
		elif action.kind in ["strike", "parry", "dodge"]:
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
	_note(id, "launch", action)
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
			if own:
				_effort.witness(row, action)
			row.outcome = "pass" if action.has("pass") else action.kind
			_publish(trace, row, action)
	if action.has("pull"):
		_check_pull(action, trace)


func _check_pull(action: Dictionary, trace: Array) -> void:
	if action.has("pulled") or action.cost <= 0 or not PracticeAim.ally_in_line(_state, action):
		return
	action.pulled = _state.tick < action.release
	if action.pulled and action.has("push"):
		_effort.interrupted = true
	_note(_state.actor, "pull", action)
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
		_motion.erase(id)
		var event := {"start": _state.tick, "end": _state.tick, "ordinal": 0, "kind": "sight"}
		var row := _witness(id, event, "sight", now.get(id, _visible.get(id)))
		row.outcome = "seen" if now.has(id) else "lost"
		if now.has(id):
			row.hp = _state.hp[id]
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
	_note(_state.actor, "exchange", swings, batch)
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
		_note(id, "reaction", swings[answer.striker], answer)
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
		if hit.reason == Practice.DEFLECTED:
			hit.outcome = Practice.DEFLECTED
			hit.reason = ""
			hit.delay = _stumble(id, action)
		_note(id, "impact", action, hit)
		if id != _state.actor and not _visible.has(id) and hit.target != _state.actor:
			continue
		_contact_row(trace, id, action, hit)
	_defense.settle(batch, responses, swings)
	if _defense.stagger.has(_state.actor):
		_state.ready = maxi(_state.ready, _defense.stagger[_state.actor])
		if _effort.balance:
			_effort.interrupted = true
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
		if id == _state.actor:
			# Defeat cancels pending work. Preserve any partly paid recovery for review.
			_effort.balance = _effort.owed(_pending.get(id, {}), _state.tick)
		_defense.cancel(id)
		_evidence(trace)
		_visible.erase(id)
		_motion.erase(id)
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
		and hit.outcome != Practice.DEFLECTED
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
		delay = _stumble(id, action)
	if id == _state.actor or _visible.has(id):
		var row := _witness(id, action, "rung", action.from)
		row.outcome = rung
		row.delay = delay
		row.damage = Clash.CHIP_DAMAGE if rung == Clash.CHIP else 0.0
		_publish(trace, row, action)


func _stumble(id: String, action: Dictionary) -> int:
	var delay := (
		PracticeChart.duration(_state.dex) if id == _state.actor else WavePolicy.interval(_state)
	)
	action.end += delay
	action.stumble_ticks = delay
	if _active:
		_state.status[id] = "stumbled"
	if id == _state.actor:
		_state.ready = action.end
		if action.has("push"):
			_effort.interrupted = true
	return delay
