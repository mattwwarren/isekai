extends RefCounted

## Print-only observer for the #1291 playtest (RFC 0021 E1). `observer-hook.patch` wires it
## into a scratch copy of `full_run_bot.gd`; it is never part of the game.
##
## It connects signals and prints `E1 <json>` lines. It draws no RNG, writes nothing on any
## body and submits no Event, so a run with it must equal its twin without it
## (`aggregate.py --verify`). One file serves both builds: whatever the legacy build lacks is
## read with `Object.get` and left out when null, never written as a zero.

const LOCAL_ENCOUNTERS := "res://floors/local_encounters.gd"
const BIG_BLOW := "big_blow"
## Fields of a body that both builds name the same or that only the merged build has.
const BODY_FIELDS: Array[String] = [
	"archetype", "encounter", "rank", "points", "spends", "attributes", "hp_max", "tier"
]
## The open fight's own state, copied when a run ends inside a fight.
const OPEN_FIELDS: Array[String] = [
	"_open_floor",
	"_open_turns",
	"_open_presses",
	"_open_fires",
	"_open_not_fired",
	"_open_strikes",
	"_open_rungs",
	"_open_costs",
	"_open_counts",
	"_open_plain_strikes",
	"_open_hostiles",
	"_open_builds",
	"_open_counters",
]

var _pace: FullRunPace = null
var _arena: Arena = null
var _player: PlayerActor = null
## Every `[signal, handler]` connected, so a second `attach` undoes the first.
var _links: Array = []
## `floor:actor_id` of each body already described.
var _described: Dictionary = {}


func attach(pace: FullRunPace, arena: Arena, player: PlayerActor) -> void:
	detach()
	_pace = pace
	_arena = arena
	_player = player
	_listen(player.strike_dealt, _on_strike_dealt)
	_listen(player.body_component.refunded, _on_body_refunded)
	_listen(arena.run_state.kill_healed, _on_kill_healed)
	_listen(EventSink.event_submitted, _on_event)


func detach() -> void:
	for link: Array in _links:
		var source: Signal = link[0]
		if is_instance_valid(source.get_object()) and source.is_connected(link[1]):
			source.disconnect(link[1])
	_links = []


func floor_started(arena: Arena) -> void:
	_arena = arena
	var doc: Dictionary = arena.floor_state.floor_doc
	var record := {
		"seed": doc.get("seed"),
		"heal_on_kill": doc.get("heal_on_kill"),
		"pool_on_defeat": doc.get("pool_on_defeat"),
		"spawns": (doc.get("spawns", []) as Array).size(),
		"events": (doc.get("events", []) as Array).size(),
		"hp": _player.hp if _player != null else null,
	}
	if doc.has("point_total"):
		record["point_total"] = doc["point_total"]
	if arena.floor_index >= 3 and ResourceLoader.exists(LOCAL_ENCOUNTERS):
		record["bias"] = load(LOCAL_ENCOUNTERS).call(
			"floor_bias", int(doc["seed"]), arena.floor_index
		)
	_say("floor", record)
	for child: Node in arena.actors.get_children():
		if child is EnemySquare:
			_describe(child as EnemySquare)


func finished() -> void:
	var record := {
		"hp": _player.hp if _player != null else null,
		"open": _pace.get("_open") if _pace != null else null,
	}
	if record["open"]:
		var fight := {}
		for field: String in OPEN_FIELDS:
			var value: Variant = _pace.get(field)
			if value is Dictionary or value is Array:
				value = value.duplicate(true)
			if value != null:
				fight[field.trim_prefix("_open_")] = value
		record["fight"] = fight
	_say("finish", record)


func _listen(source: Signal, handler: Callable) -> void:
	source.connect(handler)
	_links.append([source, handler])


## Every line says its floor and whether a fight was open, as the bot's own report sees it.
func _say(kind: String, record: Dictionary) -> void:
	record["k"] = kind
	record["f"] = _arena.floor_index if _arena != null else null
	record["in"] = _pace.get("_open") if _pace != null else null
	print("E1 %s" % JSON.stringify(record))


## One line per body and floor. A body that arrives after the floor started, such as an
## event's bravest, is described when a strike first names it, marked `late`.
func _describe(enemy: EnemySquare, late := false) -> void:
	var key := "%d:%s" % [_arena.floor_index, enemy.actor_id]
	if _described.has(key):
		return
	_described[key] = true
	var record := {
		"id": enemy.actor_id,
		"late": late,
		"special": FullRunPace._is_special(enemy),
		"disposition": enemy.disposition_kind(),
		"strike_power": enemy.verb_controller.verb_params.strike.power,
	}
	for field: String in BODY_FIELDS:
		var value: Variant = enemy.get(field)
		if value != null:
			record[field] = value
	_say("body", record)


## Before the blow's HP is taken: the target's HP here is what the blow meets.
func _on_strike_dealt(
	target: Actor, damage: float, power: float, blocked: bool, damage_type: String
) -> void:
	if target is EnemySquare:
		_describe(target as EnemySquare, true)
	var spec_power := _player.verb_controller.modified_spec(VerbParams.STRIKE).power
	_say(
		"dealt",
		{
			"id": target.actor_id,
			"damage": damage,
			"power": power,
			"blocked": blocked,
			"type": damage_type,
			"target_hp": target.hp,
			"lethal": damage >= target.hp,
			"modified":
			(
				power != spec_power
				or not _player.stat_modifiers.is_empty()
				or not target.stat_modifiers.is_empty()
			),
			"player_hp": _player.hp,
		}
	)


func _on_event(event: Dictionary) -> void:
	if str(event.get("verb", "")) != VerbParams.STRIKE:
		return
	var actor_id := str(event.get("actor", ""))
	if _player != null and actor_id == _player.actor_id:
		_player_strike(event)
		return
	var enemy := _arena.actor_for_id(actor_id) as EnemySquare
	if enemy == null:
		return
	var blow: Variant = enemy.get(BIG_BLOW)
	if blow == null or not BIG_BLOW in enemy.get("spends"):
		return
	_describe(enemy, true)
	# `open`, `swing`, this Event, `close`: both flags still describe this strike.
	_say(
		"blow",
		{
			"id": actor_id,
			"striking": blow.is_striking(),
			"thrown": blow.get("_thrown"),
			"outcome": event.get("outcome"),
			"target": event.get("target"),
		}
	)


func _player_strike(event: Dictionary) -> void:
	var record := {
		"id": event.get("target"),
		"outcome": event.get("outcome"),
		"skills": (event.get("skills_fired", []) as Array).size(),
	}
	var ctx: Dictionary = event.get("ctx", {})
	for field: String in ["met_by", "pressure", "opening"]:
		if ctx.has(field):
			record[field] = ctx[field]
	_say("strike", record)


## Before `victor.hp` moves, and before the pools are refunded.
func _on_kill_healed(victor: Actor, healed: float, wasted: float) -> void:
	if victor != _player:
		return
	_say(
		"heal",
		{
			"healed": healed,
			"wasted": wasted,
			"hp": _player.hp,
			"hp_max": _player.hp_max,
			"mana": _player.mana_component.current,
			"mana_max": _player.mana_component.mana_params.max_mana,
			"body": _player.body_component.current,
			"body_max": _player.body_component.body_params.max_body,
		}
	)


func _on_body_refunded(amount: float) -> void:
	_say("refund", {"body": amount})
