class_name PracticeEvidence
extends RefCounted

## The resolver pushes detached facts here. No callbacks into a live fight.
var path: String
var header := {}
var windows := []
var measures := PracticeMeasures.new()
var failed := false
var origin := "hand"
var allocation := {}
var count := 0
var stream := false
var _chart := {}
var _events := []
var _window := {}


func _init(directory := "") -> void:
	path = directory


static func settings() -> Dictionary:
	var costs := {}
	for kind in ["strike", "parry", "dodge", "block"]:
		costs[kind] = Practice.PARAMS.get_spec(kind).cost
	return {
		"format": 1,
		"policy": "wave-5.2",
		"window": Practice.WINDOW,
		"pilot": "nearest-intercept-1",
		"placement": Practice.FLOOR_FIVE,
		"timing":
		[
			Practice.GRUNT_TICKS,
			Practice.FAST_STEP_TICKS,
			Practice.STEP_TICKS,
			Practice.WAIT_TICKS,
			PracticeChart.WINDUP,
			PracticeChart.DEX_PER_DOUBLING,
			PracticeAim.TURN
		],
		"geometry":
		[Practice.PITCH, Practice.PARAMS.strike.range, Practice.GUARD_READY, Practice.CROSS_TICKS],
		"body": [Practice.BODY.max_body, Practice.BODY.in_combat_regen_per_second],
		"costs": costs,
		"power": Practice.PARAMS.strike.power,
		"effort":
		[
			Practice.EFFORT_REVISION,
			Practice.DURATION_SCALE,
			Practice.EXTRA_BODY,
			Practice.DEBT,
			Practice.STRAIN,
			Practice.BASE_RISK,
			Practice.RISK_INTERVAL,
			Practice.RISK_CAP
		],
		"defense":
		[
			PreparedDefense.PREP,
			PreparedDefense.MOTION,
			PreparedDefense.RECOVERY,
			PreparedDefense.FOLLOW
		]
	}


func begin(state: Dictionary, phases: Dictionary) -> void:
	header = {
		"settings": settings(),
		"initial": state.duplicate(true),
		"phases": phases.duplicate(true),
		"allocation": allocation.duplicate(true),
		"engine": Engine.get_version_info().string,
		"room": "Build 5 D2",
		"build": ProjectSettings.get_setting("application/config/version", "Build 5 D2")
	}
	header.check = RecordCodec.digest([header.initial, header.phases, header.allocation])
	if path:
		failed = not RecordCodec.write(path + "/start.json", header)
		_checkpoint()


func accept(chart: Dictionary) -> void:
	_chart = chart.duplicate(true)


func open(state: Dictionary, queues: Dictionary, view: Dictionary) -> void:
	_window = {
		"window": state.window,
		"chart": _chart,
		"orders": queues.duplicate(true),
		"origin": "automatic" if _chart.is_empty() else origin,
		"view": view.duplicate(true),
		"instants": []
	}
	_chart = {}
	origin = "hand"
	measures.open(state, view)


func note(id: String, phase: String, action: Dictionary, details: Dictionary) -> void:
	var event := {
		"id": id,
		"phase": phase,
		"action": action.duplicate(true),
		"details": details.duplicate(true)
	}
	if phase == "launch" and action.has("push") and action.cost > 0:
		var aim: Variant = action.get("target", action.get("point", action.get("direction")))
		event.effort_key = [
			action.window, "effort", "%s:%d:%s:%s" % [id, action.ordinal, action.kind, aim]
		]
	if phase == "reaction":
		event.reaction_key = [
			action.window, "reaction", "%s:%d:%s" % [details.striker, action.ordinal, id]
		]
	_events.append(event)


func instant(batch: String, private: Dictionary, view: Dictionary, rows: Array) -> void:
	var frame := private.duplicate(true)
	frame.events = _events
	_events = []
	var state: Dictionary = frame.state
	var witnesses := {state.actor: _witness(view.duplicate(true), rows.duplicate(true))}
	for id: String in state.hp:
		var facts := {"position": state.positions[id], "hp": state.hp[id]}
		var cues := []
		if state.incoming and state.hp[id] > 0:
			facts.merge(PracticeWitness.opponent(state, id))
			var ids: Array = frame.pending.keys()
			ids.sort()
			for striker: String in ids:
				var cue: Dictionary = frame.pending[striker].get("cues", {}).get(id, {})
				if cue.get("tick", -1) == state.tick and batch != "boundary":
					cues.append([striker, cue.side])
			facts.body = frame.pools[id]
		witnesses[id] = _witness(facts, cues)
	_window.instants.append(
		{
			"batch": batch,
			"tick": state.tick,
			"ordinal": _window.instants.size(),
			"private": frame,
			"authority": RecordCodec.digest(frame),
			"witnesses": witnesses
		}
	)
	measures.observe(frame)
	if batch == "boundary":
		measures.close(view)
		_window.measures = measures.window
		if stream:
			windows.clear()
		windows.append(_window)
		if path and not failed:
			failed = not RecordCodec.write(path + "/window-%d.json" % count, _window)
		count += 1
		_checkpoint()


static func _witness(facts: Dictionary, rows: Array) -> Dictionary:
	return {"facts": facts, "rows": rows, "digest": RecordCodec.digest([facts, rows])}


func _checkpoint() -> void:
	if path and not failed:
		var index := {"count": count, "actors": measures.actors}
		failed = not RecordCodec.write(path + "/manifest.json", index, true)


static func incompatible(saved: Dictionary) -> String:
	if not saved.get("settings") is Dictionary:
		return "Missing or unsupported evidence format"
	var current := settings()
	for field in current:
		if RecordCodec.digest(saved.settings.get(field)) != RecordCodec.digest(current[field]):
			return (
				"Incompatible %s expected %s actual %s"
				% [field, current[field], saved.settings.get(field)]
			)
	if saved.settings.size() != current.size():
		return "Incompatible extra setting"
	if not (
		saved.get("initial") is Dictionary
		and saved.get("phases") is Dictionary
		and saved.get("allocation") is Dictionary
		and saved.get("engine") is String
		and saved.get("build") is String
	):
		return "Incomplete start record"
	if saved.get("check") != RecordCodec.digest([saved.initial, saved.phases, saved.allocation]):
		return "Corrupt initial state, allocation or phases"
	return _validate_start(saved.initial, saved.phases)


static func _validate_start(initial: Dictionary, phases: Dictionary) -> String:
	if initial.get("fixture") not in PracticeTrial.ROOMS.values():
		return "Incompatible fixture"
	var sample: Dictionary = Practice.comparison(initial.fixture, Practice.STARTER).state
	for field in sample:
		if not initial.has(field) or typeof(initial[field]) != typeof(sample[field]):
			return "Missing or invalid initial " + str(field)
	if (
		initial.actor != sample.actor
		or initial.incoming != sample.incoming
		or not initial.get("seed") is int
		or initial.hp.is_empty()
	):
		return "Invalid actor, mode, seed or roster"
	for id: Variant in initial.hp:
		if not (
			id is String
			and id.length() == 1
			and id in Practice.RANK
			and initial.positions.get(id) is Vector2
			and initial.positions[id].is_finite()
			and typeof(initial.hp[id]) in [TYPE_INT, TYPE_FLOAT]
		):
			return "Invalid starting geometry or HP"
	var work := phases.duplicate()
	if not initial.get("carry", {}) is Dictionary:
		return "Invalid carry"
	if not initial.get("carry", {}).is_empty():
		work[initial.actor] = initial.carry
	for id in work:
		if (
			(id != initial.actor and not initial.hp.has(id))
			or not _valid_phase(work[id], initial.tick)
		):
			return "Invalid initial phase"
	return ""


static func _valid_phase(action: Variant, tick: int) -> bool:
	if not (
		action is Dictionary
		and action.get("start") is int
		and action.get("end") is int
		and action.end > tick
		and action.get("ordinal") is int
		and action.get("from") is Vector2
		and action.get("to") is Vector2
	):
		return false
	match action.get("kind"):
		"wait", "step", "debt":
			return true
		"strike":
			return (
				action.get("impact") is int
				and action.has("cost")
				and (action.get("target") is String or action.get("point") is Vector2)
			)
		"parry", "dodge":
			return action.get("effective") is int and action.has("cost")
	return false


static func compare(expected: Dictionary, actual: Dictionary) -> String:
	var prefix := "window %s " % str(expected.get("window", "?"))
	for field in ["window", "view", "orders", "chart", "origin"]:
		var diff := _difference(field, expected, actual)
		if diff:
			return prefix + "opening " + diff
	if not expected.get("instants") is Array or expected.instants.is_empty():
		return prefix + "missing instants"
	for i in maxi(expected.instants.size(), actual.instants.size()):
		var left: Variant = expected.instants[i] if i < expected.instants.size() else null
		var right: Variant = actual.instants[i] if i < actual.instants.size() else null
		var point: Dictionary = (
			left if left is Dictionary else (right if right is Dictionary else {})
		)
		var at := (
			prefix
			+ "tick %s batch %s ordinal %d " % [point.get("tick", "?"), point.get("batch", "?"), i]
		)
		if not left is Dictionary or not right is Dictionary:
			return (
				at
				+ (
					"missing recorded instant"
					if left == null
					else "extra or invalid recorded instant"
				)
			)
		if (
			left.get("ordinal") is int
			and right.get("ordinal") is int
			and left.ordinal != right.ordinal
		):
			var which := "missing" if left.ordinal > right.ordinal else "extra"
			return (
				at
				+ which
				+ " recorded instant, expected ordinal %d actual %d" % [left.ordinal, right.ordinal]
			)
		var diff := _instant_difference(left, right)
		if diff:
			return at + diff
	if expected.size() != actual.size():
		return prefix + "unexpected window fields"
	var totals := _difference("measures", expected, actual)
	return prefix + totals if totals else ""


static func _instant_difference(left: Dictionary, right: Dictionary) -> String:
	for field in ["tick", "batch", "ordinal", "authority", "private"]:
		var diff := _difference(field, left, right)
		if diff:
			return diff
	if not left.get("witnesses") is Dictionary:
		return "missing witnesses"
	for id in right.witnesses:
		var diff := _difference(id, left.witnesses, right.witnesses)
		if diff:
			return "witness " + diff
	if left.size() != right.size():
		return "invalid instant fields"
	if left.witnesses.size() != right.witnesses.size():
		return "extra witness"
	return ""


static func _difference(key: String, left: Dictionary, right: Dictionary) -> String:
	var a := RecordCodec.digest(left[key]) if left.has(key) else "missing"
	var b := RecordCodec.digest(right[key]) if right.has(key) else "missing"
	if a == b:
		return ""
	if key == "authority" and left.get(key) is String and right.get(key) is String:
		return "%s expected %s actual %s" % [key, left[key], right[key]]
	return "%s expected %s actual %s" % [key, a, b]


static func replay(directory: String, report := {}) -> String:
	var saved := RecordCodec.read(directory + "/start.json")
	var issue := incompatible(saved)
	if issue:
		return issue
	var index := RecordCodec.read(directory + "/manifest.json")
	if not index.get("count") is int or index.count <= 0:
		return "Missing or empty window manifest"
	var fresh := PracticeEvidence.new()
	var sim := PracticeResolver.new(saved.initial, saved.phases, fresh, true)
	var history := []
	report.checked = 0
	for i in index.count:
		var expected := RecordCodec.read(directory + "/window-%d.json" % i)
		if (
			not expected.get("chart") is Dictionary
			or not expected.get("origin") is String
			or expected.origin.is_empty()
		):
			return "Missing or malformed window %d" % i
		if fresh.windows.is_empty():
			fresh.origin = expected.origin
			var view := sim.snapshot()
			if fresh.origin in ["nearest", "intercept"]:
				var regenerated := PracticePilot.choose(
					PracticeWitness.pilot(view), history, fresh.origin
				)
				if Practice.chart(view, regenerated) != expected.chart:
					return "Pilot chart differs at window %d" % i
			var result := sim.resolve(view, expected.chart)
			history = result.trace
			if not result.valid:
				return "Rejected input window %d: %s" % [i, result.reason]
		var actual: Dictionary = fresh.windows.pop_front()
		issue = compare(expected, actual)
		if issue:
			return issue
		report.checked += actual.instants.size()
	return _check_tail(directory, index, fresh)


static func _check_tail(directory: String, index: Dictionary, fresh: PracticeEvidence) -> String:
	if not fresh.windows.is_empty():
		return "Missing recorded automatic window %d" % index.count
	for file in DirAccess.get_files_at(directory):
		if (
			file.begins_with("window-")
			and (
				file.trim_prefix("window-").trim_suffix(".json").to_int() >= index.count
				or not file.ends_with(".json")
			)
		):
			return "Extra window " + file
	if RecordCodec.digest(index.get("actors")) != RecordCodec.digest(fresh.measures.actors):
		return "Totals differ after window %d" % (index.count - 1)
	return ""
