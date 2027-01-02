class_name PracticeMeasures
extends RefCounted

## Fold only settled authority observations. Never derive a debit from a net
## balance change or count a skipped section as a launch.
var actors := {}
var window := {}
var _previous := {}


static func _empty() -> Dictionary:
	return {
		"starts": 0,
		"cycles": 0,
		"hits": 0,
		"misses": 0,
		"skips": 0,
		"shortfalls": 0,
		"deflected": 0,
		"prevented": 0,
		"pulled": 0,
		"defenses": 0,
		"defeats": 0,
		"easy": 0,
		"pushed": 0,
		"integrated": 0,
		"follows": 0,
		"debt_ticks": 0,
		"spent": 0.0,
		"distance": 0.0,
		"exposure": 0,
		"locked": 0,
		"contacts": [],
		"impacts": [],
		"launches": [],
		"actions": {}
	}


func open(state: Dictionary, view: Dictionary) -> void:
	window = {}
	_previous = {"state": state.duplicate(true), "pools": {state.actor: state.body}}
	for id in state.hp.keys() + [state.actor]:
		if not actors.has(id):
			actors[id] = _empty()
		window[id] = _empty()
		if state.incoming and id != state.actor:
			_previous.pools[id] = actors[id].get("body", Practice.BODY.max_body)
		var ready: int = actors[id].get("ready", state.tick)
		if id == state.actor:
			ready = view.get("ready", ready)
		window[id].locked = clampi(ready - state.tick, 0, Practice.WINDOW)
		actors[id].locked += window[id].locked


func observe(frame: Dictionary) -> void:
	var state: Dictionary = frame.state
	var before: Dictionary = _previous.state
	var elapsed: int = state.tick - before.tick
	for id: String in window:
		var own: bool = id == state.actor
		var from: Vector2 = before.get("player", Vector2.ZERO) if own else before.positions[id]
		var to: Vector2 = state.get("player", Vector2.ZERO) if own else state.positions[id]
		var exposed := false
		if own:
			for enemy in before.hp:
				if (
					before.hp[enemy] > 0
					and Practice.enemy(before, enemy)
					and PracticeChart.in_reach(before, from, enemy)
				):
					exposed = true
					break
		elif before.hp[id] > 0 and Practice.enemy(before, id):
			exposed = PracticeChart.in_reach(before, before.get("player", Vector2.ZERO), id)
		for totals: Dictionary in [actors[id], window[id]]:
			totals.distance += from.distance_to(to)
			if exposed:
				totals.exposure += elapsed
			var prior: float = totals.spent
			for event: Dictionary in frame.events:
				if event.id == id:
					_event(totals, event, state.tick)
			if frame.pools.has(id):
				var delta: float = frame.pools[id] - _previous.pools[id]
				totals.refill = snappedf(
					totals.get("refill", 0.0) + delta + totals.spent - prior, 0.000000001
				)
				totals.body = frame.pools[id]
			if own:
				totals.hp = state.get("player_hp")
				for victim in state.hp:
					if (
						before.hp[victim] > 0
						and state.hp[victim] <= 0
						and Practice.enemy(state, victim)
					):
						totals.defeats += 1
						if Practice.enemies(state) == 0:
							totals.last_kill = state.tick
			else:
				totals.hp = state.hp[id]
				if before.get("player_hp", 0) > 0 and state.get("player_hp", 1) <= 0:
					for event: Dictionary in frame.events:
						if (
							event.id == id
							and event.phase == "impact"
							and event.details.target == state.actor
							and event.details.damage > 0
						):
							totals.defeats += 1
	_previous = frame


func close(view: Dictionary) -> void:
	for id in window:
		var ready: int = _previous.pending.get(id, {}).get("end", view.tick)
		ready = maxi(ready, _previous.get("stagger", {}).get(id, 0))
		ready = maxi(ready, _previous.get("bookings", {}).get(id, {}).get("end", 0))
		for totals: Dictionary in [actors[id], window[id]]:
			if id == view.actor:
				ready = maxi(view.tick, view.get("ready", ready))
				if view.get("first_free", -1) >= 0:
					totals.first_free = view.first_free
				elif (
					view.fixture == Practice.REVISION
					and ready == view.tick
					and totals.has("completion")
				):
					totals.first_free = totals.completion
				else:
					totals.erase("first_free")
			totals.ready = ready
			totals.outstanding = maxi(0, ready - view.tick)


static func _event(m: Dictionary, event: Dictionary, tick: int) -> void:
	var action: Dictionary = event.action
	var hit: Dictionary = event.details
	if action.has("ordinal") and event.phase not in ["reaction", "skip", "defense event"]:
		var ordinal: int = action.ordinal
		if not m.actions.has(ordinal):
			m.actions[ordinal] = []
		m.actions[ordinal].append([tick, event.phase])
	match event.phase:
		"launch":
			if action.has("integrated"):
				m.integrated += 1
				return
			m.starts += 1
			m.launches.append(tick)
			m.spent += action.get("cost", 0.0)
			if action.kind in ["step", "strike"]:
				m["pushed" if action.has("push") else "easy"] += 1
			if action.get("cost", 0.0) == 0 and PracticeEffort.price(action) > 0:
				m.shortfalls += 1
			if action.kind in ["parry", "dodge"]:
				m.defenses += 1
			if action.has("returning"):
				m.follows += 1
		"debt":
			m.debt_ticks += action.end - tick
		"reaction":
			m.spent += hit.cost
			m.defenses += 1
		"complete":
			m.cycles += 1
			m.completion = tick
		"pull":
			m.pulled += int(action.pulled)
		"skip":
			m.skips += 1
		"impact":
			m.impacts.append(tick)
			if hit.outcome in [Practice.HIT, "prevented"] and not hit.target.is_empty():
				m.contacts.append(hit.target)
			m.hits += int(hit.damage > 0)
			m.misses += int(hit.outcome == Practice.EMPTY)
			m.deflected += int(hit.outcome == Practice.DEFLECTED)
			m.prevented += int(hit.outcome == "prevented")
