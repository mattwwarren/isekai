class_name PracticeChart
extends RefCounted

## Intent validation and nominal timing use only what the player can see.
const DEX_PER_DOUBLING := 20.0
const WINDUP := 0.4


## The locked prefix can contain older charts. Include the debt of an
## unfinished motion, without consulting its private execution result.
static func lock_tail(view: Dictionary, queue: Array, drift: int, effort: PracticeEffort) -> void:
	var origin: Vector2 = view.carry.get("to", view.player)
	var debt := effort.balance
	var chart := -1 if effort.interrupted else effort.window
	for action: Dictionary in queue:
		if debt and not PracticeEffort.continues(action, chart):
			view.locked.append(PracticeEffort.recovery(origin, view.ready, debt))
			view.ready += debt
			debt = 0
		if action.kind == "reserve" and action.end <= view.ready:
			continue
		var mark := schedule(action, origin, view.ready, view.dex, view.incoming)
		if view.incoming and mark.kind == "strike":
			mark.reach = ImpactBatch.reach(drift > 0)
			PracticeAim.begin(mark)
		if mark.kind != "reserve":
			drift -= 1
		if mark.has("push"):
			debt += Practice.DEBT[mark.kind]
			chart = mark.window
		mark.locked = true
		view.locked.append(mark)
		view.ready = mark.end
		origin = mark.to
	if debt:
		view.locked.append(PracticeEffort.recovery(origin, view.ready, debt))
		view.ready += debt


static func project(state: Dictionary, chart: Dictionary, reason: String) -> Dictionary:
	var drift: int = state.get("drift", 0)
	var active: bool = state.incoming
	var carry: Dictionary = state.get("carry", {}).duplicate(true)
	var marks := []
	var start := maxi(state.tick, state.get("ready", 0))
	var origin: Vector2 = carry.get("to", state.get("player", Vector2.ZERO))
	var ready := start
	var burst := 0
	var exposure := 0 if carry.is_empty() else _exposure(state, carry)
	for locked: Dictionary in state.get("locked", []):
		if locked.kind not in ["reserve", "stagger", "debt"]:
			drift -= 1
		origin = locked.to
		exposure += _exposure(state, locked)
	if reason.is_empty():
		var actions: Array = chart.get("actions", [])
		if chart.has("targets"):
			actions = chart.targets.map(func(id): return {"kind": "strike", "target": id})
		for i in actions.size():
			var action: Dictionary = actions[i]
			if action.kind == "reserve" and action.span > state.tick + Practice.WINDOW - start:
				reason = "Reservation exceeds remaining window."
				marks.clear()
				break
			var mark := schedule(action, origin, start, state.dex, active)
			mark.window = state.window
			if active:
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
			var next_push: bool = i + 1 < actions.size() and actions[i + 1].has("push")
			if mark.has("push"):
				burst += Practice.DEBT[mark.kind]
				if not next_push or mark.end >= state.tick + Practice.WINDOW:
					mark.recovery = burst
					burst = 0
			marks.append(mark)
			if mark.outside:
				if reason.is_empty():
					reason = "Action %d starts outside this window." % marks.size()
			else:
				exposure += _exposure(state, mark)
				ready = mark.end + mark.get("recovery", 0)
				if mark.has("recovery"):
					exposure += _exposure(
						state, PracticeEffort.recovery(mark.to, mark.end, mark.recovery)
					)
			# Display the first inadmissible push at the attempted start,
			# while charging the estimate for the admitted prefix.
			start = mark.end
			if not next_push:
				start += mark.get("recovery", 0)
			origin = mark.to
	var result := {
		"valid": reason.is_empty(),
		"reason": reason,
		"marks": marks,
		"carry": carry,
		"ready": ready,
		"occupancy": clampi(ready - state.tick - Practice.WINDOW, 0, Practice.WINDOW),
		"exposure": exposure
	}
	# Project one more witnessed displacement as an uncertain hint only.
	result.estimates = {}
	for id: String in state.get("motion", {}):
		if state.positions.has(id) and state.motion[id] != Vector2.ZERO:
			result.estimates[id] = state.positions[id] + state.motion[id]
	_estimate(result, state)
	return result


## Include already committed, unstarted work without pricing carry twice.
static func _estimate(view: Dictionary, state: Dictionary) -> void:
	var strain: int = state.get("strain", 0)
	var debt := 0
	var ordinary := 0
	var saved := 0
	var price := 0.0
	var extra := 0.0
	var risk := "Comfortable"
	if not view.carry.is_empty():
		var rest := PracticeEffort.rest(view.carry, state.tick, view.carry.end)
		strain = maxi(0, strain - rest)
		if view.carry.kind == "debt":
			debt += rest
		elif view.carry.kind == "strike":
			ordinary += maxi(0, rest - view.carry.get("stumble_ticks", 0))
	for mark: Dictionary in state.get("locked", []) + view.marks:
		if mark.get("outside", false):
			break
		price += PracticeEffort.price(mark)
		if mark.has("push"):
			if strain > 0:
				risk = "Higher error risk"
			elif extra == 0:
				risk = "Error risk"
			strain += Practice.STRAIN
			extra += Practice.EXTRA_BODY[mark.kind]
			saved += mark.saved
		var rest := PracticeEffort.rest(mark, maxi(state.tick, mark.start), mark.end)
		if mark.kind == "debt":
			debt += rest
		elif mark.kind == "strike":
			ordinary += rest
		debt += mark.get("recovery", 0)
		strain = maxi(0, strain - rest - mark.get("recovery", 0))
	view.price = price
	view.saved = saved
	view.extra = extra
	view.debt = debt
	view.ordinary = ordinary
	view.strain = strain
	view.risk = risk


static func schedule(
	action: Dictionary, origin: Vector2, start: int, dex: float, active := false
) -> Dictionary:
	var mark := action.duplicate()
	mark.start = start
	mark.from = origin
	mark.to = destination(origin, action)
	match action.kind:
		"strike":
			mark.end = start + duration(dex)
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
	if action.has("push"):
		var normal: int = mark.end - start
		var ticks := maxi(
			3 if action.kind == "strike" else 1,
			roundi(normal * Practice.DURATION_SCALE[action.kind])
		)
		mark.saved = normal - ticks
		mark.end = start + ticks
	if action.kind == "strike":
		var ticks: int = mark.end - start
		mark.impact = start + clampi(roundi(ticks * WINDUP), 2, ticks - 1)
		if active or action.has("push"):
			mark.release = mark.impact - 1
	assert(mark.end > start)
	return mark


static func destination(origin: Vector2, action: Dictionary) -> Vector2:
	var pitches := 2 if action.has("pass") else 1
	return origin + Vector2(action.get("direction", Vector2i.ZERO)) * Practice.PITCH * pitches


static func in_reach(state: Dictionary, origin: Vector2, target: String) -> bool:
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
		if state.hp[id] > 0 and Practice.enemy(state, id) and in_reach(state, mark.from, id):
			return maxi(
				0, mini(mark.end, state.tick + Practice.WINDOW) - maxi(mark.start, state.tick)
			)
	return 0


static func validate(state: Dictionary, chart: Dictionary) -> String:
	if not state.get("terminal", "").is_empty() or state.has("kill_tick"):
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
	if action.has("push"):
		if action.kind not in ["step", "strike"] or not action.push is bool or not action.push:
			return false
		action = action.duplicate()
		action.erase("push")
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
	return _shape(action, state)


static func _shape(action: Dictionary, state: Dictionary) -> bool:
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


static func duration(dex: float) -> int:
	var scale := pow(2.0, (ActorAttributes.NEUTRAL - dex) / DEX_PER_DOUBLING)
	return maxi(1, roundi(TimelineClock.BASE_INTERVAL_TICKS * scale))
