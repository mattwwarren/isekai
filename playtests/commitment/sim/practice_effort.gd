class_name PracticeEffort
extends RefCounted

## A burst belongs to its accepted chart. Once transferred into a recovery
## span the same ticks can never be charged again, even across a window.
var strain := 0
var balance := 0
var window := -1
var interrupted := false


static func risk(before: int) -> int:
	return mini(
		Practice.RISK_CAP, Practice.BASE_RISK + floori(float(before) / Practice.RISK_INTERVAL)
	)


static func price(action: Dictionary) -> float:
	var amount := 0.0
	if action.kind in ["strike", "parry", "dodge"]:
		amount = Practice.PARAMS.get_spec(action.kind).cost
	if action.has("push"):
		amount += Practice.EXTRA_BODY[action.kind]
	return amount


func pay(state: Dictionary, action: Dictionary, pool: PoolArithmetic) -> void:
	var amount := price(action)
	var funded := pool.can_spend(amount)
	action.cost = amount if funded else 0.0
	if funded:
		pool.spend(amount)
	if not action.has("push"):
		return
	window = action.window
	balance += Practice.DEBT[action.kind]
	var chance := risk(strain)
	strain += Practice.STRAIN
	if not funded:
		interrupted = true
		action.shortfall = true
		action.to = action.from
		return
	var aim: Variant = action.get("target", action.get("point", action.get("direction")))
	var key := "%s:%d:%s:%s" % [state.actor, action.ordinal, action.kind, aim]
	var rng := LocalFloorGenerator.keyed_rng(state.seed, window, "effort", key)
	if rng.randi_range(0, 99) < chance:
		action["misstep" if action.kind == "step" else "deflect"] = true


## Intersect a single authority interval with recovery. The same calculation
## also covers the unsplit nominal spans used for a chart estimate.
static func rest(action: Dictionary, start: int, end: int) -> int:
	if (
		action.is_empty()
		or action.kind in ["wait", "debt", "stagger", "reserve"]
		or action.get("pulled", false)
	):
		return end - start
	var recovery: int = action.get("impact", action.get("effective", action.end))
	return maxi(0, end - maxi(start, recovery))


func elapse(action: Dictionary, tick: int, end: int) -> void:
	strain = maxi(0, strain - rest(action, tick, end))


static func continues(next: Dictionary, chart: int) -> bool:
	return next.has("push") and next.window == chart


func due(queue: Array) -> bool:
	return balance > 0 and (interrupted or queue.is_empty() or not continues(queue.front(), window))


static func recovery(at: Vector2, start: int, ticks: int) -> Dictionary:
	return {
		"kind": "debt", "start": start, "end": start + ticks, "from": at, "to": at, "locked": true
	}


func settle(state: Dictionary) -> Dictionary:
	var span := recovery(state.player, state.tick, balance)
	span.ordinal = state.ordinal
	balance = 0
	interrupted = false
	return span


func owed(pending: Dictionary, tick: int) -> int:
	return pending.end - tick if pending.get("kind") == "debt" else balance


func witness(row: Dictionary, action: Dictionary) -> void:
	row.strain = strain
	if action.kind == "strike":
		row.ordinary = action.end - action.impact
	if action.has("push"):
		row.push = true
		row.saved = action.saved
		row.extra = Practice.EXTRA_BODY[action.kind] if action.cost > 0 else 0.0
		row.debt = balance
		if action.has("shortfall"):
			row.reason = "Not enough Body"
