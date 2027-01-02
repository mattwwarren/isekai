class_name PracticeWitness
extends RefCounted

## Projection is by inclusion. In particular, adding a resolver field cannot
## silently add a new input to a forecast, a pilot or a review.
const SELF := [
	"revision",
	"window",
	"tick",
	"actor",
	"fixture",
	"incoming",
	"reactions",
	"dex",
	"str",
	"con",
	"body",
	"player_extent",
	"grunt_extent",
	"player",
	"ready",
	"ordinal",
	"cycles",
	"strikes",
	"impacts",
	"first_free",
	"free_body",
	"kill_tick",
	"kill_debt",
	"player_hp",
	"mastery",
	"terminal"
]
const WORK := [
	"kind",
	"start",
	"end",
	"from",
	"to",
	"locked",
	"direction",
	"reach",
	"aim",
	"last",
	"target",
	"point",
	"release",
	"impact",
	"effective",
	"pull",
	"pass",
	"push",
	"saved",
	"span",
	"response",
	"evade",
	"prefer",
	"repeat",
	"section",
	"required",
	"window",
	"returning"
]
const COMMON := [
	"tick",
	"phase",
	"actor",
	"ordinal",
	"position",
	"start",
	"end",
	"reason",
	"body",
	"ready",
	"player_hp",
	"kind",
	"outcome"
]
const DETAILS := {
	"start": ["cost", "strain", "ordinary", "push", "saved", "extra", "debt"],
	"arrival": ["pass", "intercept"],
	"impact":
	[
		"target",
		"damage",
		"hp",
		"origin",
		"release",
		"last",
		"aim",
		"reach",
		"intended",
		"observed",
		"delay",
		"impact",
		"cost",
		"window",
		"push",
		"saved"
	],
	"release": ["aim", "reach", "intended"],
	"return": ["aim", "reach", "intended"],
	"debt": ["delay", "strain"],
	"defense": ["striker"],
	"trigger": ["striker", "side", "effective"],
	"cue": ["striker", "side"],
	"opening": ["opponent", "expiry"],
	"pull": ["ally"],
	"reaction": ["cost"],
	"rung": ["delay", "damage"],
	"sight": ["hp"]
}


static func _select(source: Dictionary, fields: Array) -> Dictionary:
	var result := {}
	for field: String in fields:
		if source.has(field):
			result[field] = source[field]
	return result


static func pilot(view: Dictionary) -> Dictionary:
	var targets := {}
	for id: String in view.hp:
		if view.hp[id] > 0 and Practice.enemy(view, id):
			targets[id] = view.positions[id]
	var origin: Vector2 = view.get("carry", {}).get("to", view.get("player", Vector2.ZERO))
	for mark: Dictionary in view.get("locked", []):
		origin = mark.to
	return {
		"actor": view.actor,
		"window": view.window,
		"revision": view.revision,
		"targets": targets,
		"origin": origin,
		"body": view.body,
		"duration": PracticeChart.duration(view.dex),
		"price": Practice.PARAMS.strike.cost,
		"reach": ImpactBatch.reach(false),
		"short_reach": ImpactBatch.reach(true),
		"remaining": view.tick + Practice.WINDOW - maxi(view.tick, view.get("ready", 0)),
		"actions": view.has("player"),
		"drift": view.get("drift", 0),
		"clearance": view.grunt_extent + view.player_extent,
		"motion": view.get("motion", {}).duplicate()
	}


static func opponent(state: Dictionary, id: String) -> Dictionary:
	var facts := _select(
		state, ["tick", "fixture", "window", "speed", "player_extent", "grunt_extent"]
	)
	if PracticeAim.sees(state, id, state.actor):
		facts.actor = state.actor
		facts.player = state.player
	return facts


static func snapshot(state: Dictionary, visible: Dictionary, fallen: Dictionary) -> Dictionary:
	if state.is_empty():
		return {}
	var view := _select(state, SELF)
	view.positions = {}
	view.hp = {}
	for id: String in state.hp:
		if not state.incoming or visible.has(id) or fallen.has(id):
			view.hp[id] = state.hp[id]
			view.positions[id] = state.positions[id]
	if state.has("carry"):
		view.carry = PreparedDefense.carry(state.carry, state.tick)
		view.locked = []
		_hide_lost(view.carry, view.hp)
	return view


static func _hide_lost(mark: Dictionary, known: Dictionary) -> void:
	if mark.has("target") and not known.has(mark.target):
		mark.erase("target")


static func locked(view: Dictionary) -> void:
	for i in view.locked.size():
		var mark := _select(view.locked[i], WORK)
		_hide_lost(mark, view.hp)
		view.locked[i] = mark


static func row(event: Dictionary, visible: Dictionary, own: String) -> Dictionary:
	var phase: String = event.get("phase", "impact")
	var shown := _select(event, COMMON + DETAILS.get(phase, []))
	shown.phase = phase
	if not shown.has("tick"):
		shown.tick = shown.impact
	if (
		shown.has("intended")
		and shown.intended not in [own, "Place"]
		and not visible.has(shown.intended)
	):
		shown.intended = "unseen"
	if shown.actor == "unseen":
		shown.erase("reach")
		shown.erase("intended")
	elif shown.actor != own:
		# Never backfill an ordinal or a start time after sight acquisition.
		shown.ordinal = 0
		shown.start = shown.tick
		shown.end = shown.tick
		if phase == "defeat":
			shown.kind = "defeat"
	for key in ["striker", "opponent"]:
		if shown.has(key) and shown[key] != own and not visible.has(shown[key]):
			shown[key] = "unseen"
	return shown
