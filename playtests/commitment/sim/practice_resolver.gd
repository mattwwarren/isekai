class_name PracticeResolver
extends RefCounted

## One offline Practice attempt. Only resolve can advance its accepted snapshot.
const CHART_KEYS := ["actor", "window", "revision", "targets"]
const DEX_PER_DOUBLING := 20.0
const WINDUP := 0.4

var _before := {}
var _accepted := {}
var _receipt := {}


func preview(state: Dictionary, chart: Dictionary) -> Dictionary:
	var reason := _validate(state, chart)
	var marks := []
	if reason.is_empty():
		var duration := _duration(state.dex)
		var start: int = state.tick
		for target: String in chart.targets:
			var outside := start >= int(state.tick) + Practice.WINDOW
			(
				marks
				. append(
					{
						"target": target,
						"start": start,
						"impact": start + roundi(duration * WINDUP),
						"end": start + duration,
						"outside": outside,
					}
				)
			)
			if outside and reason.is_empty():
				reason = "Strike %d starts outside this window." % marks.size()
			start += duration
	return {"valid": reason.is_empty(), "reason": reason, "marks": marks}


func resolve(state: Dictionary, chart: Dictionary) -> Dictionary:
	if not _receipt.is_empty() and state == _before and chart == _accepted:
		return _receipt.duplicate(true)
	var plan := preview(state, chart)
	if not plan.valid:
		return {"valid": false, "reason": plan.reason, "state": state.duplicate(true), "trace": []}

	var after := state.duplicate(true)
	var body := PoolArithmetic.new()
	body.maximum = Practice.BODY.max_body
	body.regen_per_second = Practice.BODY.in_combat_regen_per_second
	body.current = after.body
	var trace := []
	var damage := _strike_damage(after)
	# The player is alive and in the queue for this entire Practice span.
	for mark: Dictionary in plan.marks:
		body.recharge(mark.start - after.tick)
		after.tick = mark.start
		after.ordinal = int(after.get("ordinal", 0)) + 1
		trace.append(_swing(after, mark, body, damage))
	after.tick = state.tick + Practice.WINDOW
	body.recharge(after.tick - trace.back().start)
	after.body = body.current
	after.window += 1
	after.revision += 1
	_before = state.duplicate(true)
	_accepted = chart.duplicate(true)
	_receipt = {"valid": true, "reason": "", "state": after, "trace": trace}
	return _receipt.duplicate(true)


func _validate(state: Dictionary, chart: Dictionary) -> String:
	if not _receipt.is_empty() and state != _receipt.state:
		return "This window was already committed."
	if chart.size() != CHART_KEYS.size() or not chart.has_all(CHART_KEYS):
		return "Unexpected or missing chart fields."
	for key: String in ["actor", "window", "revision"]:
		if typeof(chart[key]) != typeof(state[key]) or chart[key] != state[key]:
			return "Wrong %s for this window." % key
	if not chart.targets is Array or chart.targets.is_empty():
		return "Choose a target."
	for target in chart.targets:
		if (
			not target is String
			or not state.positions.has(target)
			or state.hp.get(target, 0.0) <= 0.0
		):
			return "Choose a living target."
	return ""


static func _duration(dex: float) -> int:
	var scale := pow(2.0, (ActorAttributes.NEUTRAL - dex) / DEX_PER_DOUBLING)
	return maxi(1, roundi(TimelineClock.BASE_INTERVAL_TICKS * scale))


static func _strike_damage(state: Dictionary) -> float:
	# All four grunts have neutral attributes. Read opposition without triggering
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


static func _swing(
	state: Dictionary, mark: Dictionary, body: PoolArithmetic, damage: float
) -> Dictionary:
	var spec := Practice.PARAMS.strike
	var target: String = mark.target
	var position: Vector2 = state.positions[target]
	var gap := maxf(0.0, position.length() - state.player_extent - state.grunt_extent)
	var row := mark.duplicate()
	(
		row
		. merge(
			{
				"window": state.window,
				"actor": state.actor,
				"ordinal": state.ordinal,
				"position": position,
				"outcome": Practice.SHORTFALL,
				"reason": "Not enough Body.",
				"cost": 0.0,
				"damage": 0.0,
			}
		)
	)
	if body.can_spend(spec.cost):
		body.spend(spec.cost)
		row.cost = spec.cost
		if state.hp[target] <= 0.0 or gap > spec.range:
			row.outcome = Practice.EMPTY
			row.reason = "Already down." if state.hp[target] <= 0.0 else "Out of reach."
		else:
			row.outcome = Practice.HIT
			row.reason = ""
			row.damage = damage
			state.hp[target] = maxf(0.0, state.hp[target] - damage)
	row.body = body.current
	row.hp = state.hp[target]
	return row
