class_name FullRunPace
extends RefCounted

## Per-floor fight-pace aggregator for `FullRunBot` (RFC 0016 T1, #1025).
##
## Split out of `FullRunBot` for the same reason as `FullRunTargets`: the bot
## file sits near gdlint's `max-file-lines` ceiling. This class owns no node and
## mutates nothing in the game. It only counts what the battle reports.
##
## A fight opens on `TurnBasedCombat.phase_changed(PLAYER, 1)` and counts a turn
## on each `phase_changed(ENEMY, n)`. Presses, fires and strikes come from the
## Event stream (`note_event`). A fight closes when `turn_index` is back to 0, which
## `poll` detects, since the engine emits no signal at the end. Only completed
## fights are reported, and a fight is attributed to the floor current when it
## opens. Counts are integers. Ratios and pools are rounded to three decimals.
## Nothing here reads a clock or an RNG, so the same battle gives the same report.
##
## The clash report (RFC 0020 T1, #1216). A reaction is the reacting body's own
## `dodge`, `block` or `parry` Event, read from the Events emitted before the
## player's strike Event. The target's reaction puts that strike in `strikes_missed`,
## `strikes_softened` or `strikes_turned`. With no reaction a `success` is
## `strikes_landed`, and a `fail` is in no bucket: it is still a press. A strike with
## no target is in no bucket either. A fight's `hostiles` are the distinct bodies in
## the player's fight reach at any of its PLAYER phases, plus any body it struck.
##
## The ladder (RFC 0020 B2, #1220). `rung_*` counts what each counter of the player's
## strikes cost it, from `TurnBasedCombat.clash_rung_landed`; like the strike buckets,
## another body's are left out. The counts are measured, never gated.
##
## Encounters (RFC 0021 T3, #1288), per fight and per floor. `builds` holds each ranked
## body met, read once a fight as it is sampled, struck or named by a strike Event, and
## `points`, `ranks`, `spends` and `encounters` are read off those. `counters` holds each
## counter of the player's strikes in order, with `points_in_reach` where a contributor
## was ranked, and `peak_pressure` is their highest. Pressure is not rounded, so no value
## seems to cross a ladder threshold. A key with nothing observed is left out, not zeroed.
##
## What a fight cost the player (RFC 0021 T1, #1282), per fight and per floor, read off
## local signals where each cost lands, so a spend and a refund in one turn both show:
## `hp_lost` (never the overkill), `hp_healed` and `heal_wasted` (the defeat heal and what
## ran past the ceiling), `body_spent` and `body_refunded` (what the pool really moved) and
## `downings`. Refills, stand-ups and level-ups go through none of those doors. A cost
## outside a fight is in no count. `dodges`, `blocks` and `openings_spent` are the
## player's own decisions, off its Events; a parry is a reaction and is not one.
## Costs are summed unrounded and rounded in the report. A chosen block is a stance
## drained by the second, not a charge, so on the turn clock it can spend no body at all.
##
## `plain_strikes` lists the damage of each landed strike nothing but attributes and power
## shaped, in order and before the target's HP clamps it: no block, damage type, fired
## skill, timed modifier or power surge. `strike_power` is the run's upgraded figure and
## `power` adds the proficiency layer, so a reader can tell the two apart.

const RATIO_DECIMALS := 0.001
const STRIKES_LANDED := "strikes_landed"
const STRIKE_BUCKET_BY_REACTION := {
	VerbParams.DODGE: "strikes_missed",
	VerbParams.BLOCK: "strikes_softened",
	VerbParams.PARRY: "strikes_turned",
}

const RUNG_FIELD := "rung_%s"
const HP_LOST := "hp_lost"
const HP_HEALED := "hp_healed"
const HEAL_WASTED := "heal_wasted"
const BODY_SPENT := "body_spent"
const BODY_REFUNDED := "body_refunded"
const COST_FIELDS: Array[String] = [HP_LOST, HP_HEALED, HEAL_WASTED, BODY_SPENT, BODY_REFUNDED]
const DOWNINGS := "downings"
const OPENINGS_SPENT := "openings_spent"
const ANSWER_FIELDS := {VerbParams.DODGE: "dodges", VerbParams.BLOCK: "blocks"}
const PLAIN_STRIKES := "plain_strikes"
const BUILDS := "builds"
const COUNTERS := "counters"

## Insertion-ordered: floors appear in the report in first-seen order.
var _floors: Dictionary = {}
var _open := false
var _open_floor := 0
var _open_turns := 0
var _open_presses := 0
var _open_fires := 0
var _open_not_fired: Dictionary = {}
## Bucket name to count, for the open fight.
var _open_strikes: Dictionary = _zero_strikes()
## Rung field to count, for the open fight.
var _open_rungs: Dictionary = _zero_rungs()
## Cost field to unrounded amount, for the open fight.
var _open_costs: Dictionary = _zero_costs()
## `downings`, the answers and `openings_spent`, for the open fight.
var _open_counts: Dictionary = _zero_counts()
var _open_plain_strikes: Array = []
## The sample of the blow just announced, held until its Event says what it was.
var _pending_strike: Dictionary = {}
## Hostile actor ids of the open fight, used as a set.
var _open_hostiles: Dictionary = {}
## Actor id to the build of a ranked body seen in the open fight.
var _open_builds: Dictionary = {}
## One entry per counter of the player's strikes in the open fight, in order.
var _open_counters: Array = []
## Reacting actor id to reaction verb, since the player's last turn action.
var _reactions: Dictionary = {}
var _player: Actor = null
var _snapshot: Array = []
var _last_mana := 0.0
var _last_body := 0.0
var _floor_provider: Callable = Callable()
## Every `[signal, handler]` `attach` connected, for `detach` to undo.
var _links: Array = []


## Connects to a battle controller. `floor_provider` returns the floor index a
## fight belongs to when it opens. `player`, when given, is the body whose reasons and
## rungs are tallied and whose costs are measured; null takes no snapshot, measures no
## cost and counts every striker's rungs. `run` is what announces the defeat heal.
func attach(
	turns: TurnBasedCombat, floor_provider: Callable, player: Actor = null, run: RunState = null
) -> void:
	detach()
	_floor_provider = floor_provider
	_player = player
	_listen(turns.phase_changed, _on_phase_changed)
	_listen(turns.clash_rung_landed, _on_clash_rung_landed)
	if player != null:
		_listen(player.hp_lost, _on_hp_lost)
		_listen(player.strike_dealt, _on_strike_dealt)
		_listen(player.body_component.spent, _add_cost.bind(BODY_SPENT))
		_listen(player.body_component.refunded, _add_cost.bind(BODY_REFUNDED))
	if run != null:
		_listen(run.kill_healed, _on_kill_healed)


func _listen(source: Signal, handler: Callable) -> void:
	source.connect(handler)
	_links.append([source, handler])


## The body, the arena or both may already be freed when the bot lets go.
func detach() -> void:
	for link: Array in _links:
		var source: Signal = link[0]
		if is_instance_valid(source.get_object()):
			source.disconnect(link[1])
	_links = []
	_floor_provider = Callable()
	_player = null
	_snapshot = []


## Opens a fight on `floor`. A fight already open is a restart: it closes first,
## with the last-polled pools, so no fight is dropped.
func begin_fight(floor: int) -> void:
	if _open:
		end_fight(_last_mana, _last_body)
	_open = true
	_open_floor = floor
	_open_turns = 0
	_open_presses = 0
	_open_fires = 0
	_open_not_fired = {}
	_open_strikes = _zero_strikes()
	_open_rungs = _zero_rungs()
	_open_costs = _zero_costs()
	_open_counts = _zero_counts()
	_open_plain_strikes = []
	_pending_strike = {}
	_open_hostiles = {}
	_open_builds = {}
	_open_counters = []
	_reactions = {}
	_snapshot = []


func note_turn() -> void:
	if _open:
		_open_turns += 1


## One Event from the battle. Another body's reaction is held for the strike it
## answers; the player's turn action is a press, and a strike is bucketed. Does
## nothing when no fight is open.
func note_event(player_id: String, event: Dictionary) -> void:
	if not _open:
		return
	var actor := str(event.get(ContractVocabulary.EVENT_ACTOR_FIELD, ""))
	var verb := str(event.get(ContractVocabulary.EVENT_VERB_FIELD, ""))
	if actor != player_id:
		if STRIKE_BUCKET_BY_REACTION.has(verb):
			_reactions[actor] = verb
		return
	if not TurnBasedCombat.TURN_ACTIONS.has(verb):
		return
	var fired: Array = event.get(ContractVocabulary.EVENT_SKILLS_FIRED_FIELD, [])
	note_press(fired.size(), fired)
	if ANSWER_FIELDS.has(verb):
		_open_counts[ANSWER_FIELDS[verb]] += 1
	if verb == VerbParams.STRIKE:
		_note_strike(event)
		_note_plain_strike(event)
	_reactions = {}


## A press by the player. A press outside any fight is not counted. `fired_ids` are the
## skills the press fired: every snapshot row outside it is tallied once under its reason,
## then the snapshot is cleared, so a second press in one phase cannot double count.
func note_press(fired_count: int, fired_ids: Array = []) -> void:
	if not _open:
		return
	_open_presses += 1
	_open_fires += fired_count
	var fired := fired_ids.map(func(id: Variant) -> String: return str(id))
	for row: Dictionary in _snapshot:
		if str(row["id"]) in fired:
			continue
		var by_reason: Dictionary = _open_not_fired.get_or_add(str(row["id"]), {})
		by_reason[row["reason"]] = int(by_reason.get(row["reason"], 0)) + 1
	_snapshot = []


## Closes the open fight with the pools read at its end. Does nothing when no
## fight is open.
func end_fight(mana: float, body: float) -> void:
	if not _open:
		return
	var key := str(_open_floor)
	if not _floors.has(key):
		_floors[key] = {"fights": 0, "turns": 0, "presses": 0, "skills_fired": 0, "ends": []}
		(_floors[key] as Dictionary).merge(_zero_strikes())
		(_floors[key] as Dictionary).merge(_zero_rungs())
		(_floors[key] as Dictionary).merge(_zero_counts())
		(_floors[key] as Dictionary).merge(_zero_costs())
		_floors[key]["hostiles"] = 0
		_floors[key][PLAIN_STRIKES] = []
		_floors[key][BUILDS] = []
		_floors[key][COUNTERS] = []
	var bucket: Dictionary = _floors[key]
	bucket["fights"] = int(bucket["fights"]) + 1
	bucket["turns"] = int(bucket["turns"]) + _open_turns
	bucket["presses"] = int(bucket["presses"]) + _open_presses
	bucket["skills_fired"] = int(bucket["skills_fired"]) + _open_fires
	var clash := _open_strikes.duplicate()
	clash.merge(_open_rungs)
	clash.merge(_open_counts)
	clash["hostiles"] = _open_hostiles.size()
	for field: String in clash:
		bucket[field] = int(bucket[field]) + int(clash[field])
	var end := {
		"turns": _open_turns,
		"presses": _open_presses,
		"skills_fired": _open_fires,
		"not_fired": _open_not_fired.duplicate(true),
		"mana": snappedf(mana, RATIO_DECIMALS),
		"body": snappedf(body, RATIO_DECIMALS),
	}
	end.merge(clash)
	for field: String in COST_FIELDS:
		bucket[field] = float(bucket[field]) + float(_open_costs[field])
		end[field] = snappedf(_open_costs[field], RATIO_DECIMALS)
	(bucket[PLAIN_STRIKES] as Array).append_array(_open_plain_strikes)
	end[PLAIN_STRIKES] = _open_plain_strikes
	var builds: Array = []
	for id: String in _open_hostiles:
		if _open_builds.has(id):
			builds.append(_open_builds[id])
	(bucket[BUILDS] as Array).append_array(builds.duplicate(true))
	(bucket[COUNTERS] as Array).append_array(_open_counters.duplicate(true))
	end.merge(_encounter_figures(builds, _open_counters))
	(bucket["ends"] as Array).append(end)
	_open = false


## Records the pools each tick. When a fight is open and `turn_index` is back to
## 0, the fight has ended, so it closes with these pools.
func poll(turn_index: int, mana: float, body: float) -> void:
	_last_mana = mana
	_last_body = body
	if _open and turn_index == 0:
		end_fight(mana, body)


## Per-floor buckets keyed by `str(floor)`, in first-seen order. Each bucket
## carries the integer counts (so a reader can recompute any ratio), the three
## ratios, the costs, the plain strikes, the encounter figures it observed, and one
## `ends` entry per completed fight.
func report() -> Dictionary:
	var out := {}
	for key: String in _floors:
		var bucket: Dictionary = _floors[key]
		var fights := int(bucket["fights"])
		var turns := int(bucket["turns"])
		var presses := int(bucket["presses"])
		var fired := int(bucket["skills_fired"])
		var hostiles := int(bucket["hostiles"])
		out[key] = {
			"fights": fights,
			"turns": turns,
			"presses": presses,
			"skills_fired": fired,
			"turns_per_fight":
			snappedf(float(turns) / fights, RATIO_DECIMALS) if fights > 0 else 0.0,
			"fires_per_press":
			snappedf(float(fired) / presses, RATIO_DECIMALS) if presses > 0 else 0.0,
			STRIKES_LANDED: int(bucket[STRIKES_LANDED]),
			"hostiles": hostiles,
			"hostiles_per_fight":
			snappedf(float(hostiles) / fights, RATIO_DECIMALS) if fights > 0 else 0.0,
			"ends": (bucket["ends"] as Array).duplicate(true),
		}
		for field: String in STRIKE_BUCKET_BY_REACTION.values():
			out[key][field] = int(bucket[field])
		for field: String in _zero_rungs():
			out[key][field] = int(bucket[field])
		for field: String in _zero_counts():
			out[key][field] = int(bucket[field])
		for field: String in COST_FIELDS:
			out[key][field] = snappedf(bucket[field], RATIO_DECIMALS)
		out[key][PLAIN_STRIKES] = (bucket[PLAIN_STRIKES] as Array).duplicate(true)
		var builds := (bucket[BUILDS] as Array).duplicate(true)
		var counters := (bucket[COUNTERS] as Array).duplicate(true)
		out[key].merge(_encounter_figures(builds, counters))
	return out


func _on_phase_changed(phase: TurnBasedCombat.Phase, turn_number: int) -> void:
	if phase == TurnBasedCombat.Phase.PLAYER:
		if turn_number == 1:
			begin_fight(int(_floor_provider.call()))
		_snapshot = FirePreview.why(_player, false)
		if _open and _player != null:
			for id: String in FullRunTargets.hostile_ids_in_reach(_player):
				_open_hostiles[id] = true
				_meet_id(id)
	elif phase == TurnBasedCombat.Phase.ENEMY:
		note_turn()


func _on_clash_rung_landed(striker_id: String, rung: String, measure: Dictionary) -> void:
	if not _open or (_player != null and striker_id != _player.actor_id):
		return
	_open_rungs[RUNG_FIELD % rung] += 1
	var counter := {
		"rung": rung,
		"pressure": float(measure["pressure"]),
		"contributors": (measure["contributors"] as Array).duplicate(),
	}
	if int(measure["points"]) > 0:
		counter["points_in_reach"] = int(measure["points"])
	_open_counters.append(counter)


func _on_hp_lost(amount: float, emptied: bool) -> void:
	_add_cost(amount, HP_LOST)
	if _open and emptied:
		_open_counts[DOWNINGS] += 1


func _on_kill_healed(victor: Actor, healed: float, wasted: float) -> void:
	if victor == _player:
		_add_cost(healed, HP_HEALED)
		_add_cost(wasted, HEAL_WASTED)


func _add_cost(amount: float, field: String) -> void:
	if _open:
		_open_costs[field] += amount


## Holds the sample of a blow about to land, read off both bodies before it changes
## them. Its Event, which says whether a skill fired, comes after (`_note_plain_strike`).
func _on_strike_dealt(
	target: Actor, damage: float, power: float, blocked: bool, damage_type: String
) -> void:
	# Before the plain-strike filter: a lethal or blocked blow's target is met too.
	# Outside a fight this needs no guard, since `begin_fight` drops what it kept.
	_meet(target)
	var spec_power := _player.verb_controller.modified_spec(VerbParams.STRIKE).power
	if (
		not _open
		or blocked
		or not damage_type.is_empty()
		or power != spec_power
		or not _player.stat_modifiers.is_empty()
		or not target.stat_modifiers.is_empty()
	):
		return
	_pending_strike = {
		"floor": _open_floor,
		"target": target.actor_id,
		"archetype": (target as EnemySquare).archetype if target is EnemySquare else "",
		"special": _is_special(target),
		"damage": damage,
		"str": ActorAttributes.effective(_player, ActorAttributes.STR),
		"str_base": ActorAttributes.value(_player.attributes, ActorAttributes.STR),
		"target_con": ActorAttributes.effective(target, ActorAttributes.CON),
		"target_con_base": ActorAttributes.value(target.attributes, ActorAttributes.CON),
		"strike_power": _player.verb_controller.verb_params.strike.power,
		"power": power,
	}


## The player's strike Event settles the blow announced before it: sampled if it landed
## with no skill fired, and dropped either way.
func _note_plain_strike(event: Dictionary) -> void:
	var ctx: Dictionary = event.get(ContractVocabulary.EVENT_CTX_FIELD, {})
	var opening: bool = ctx.get(ContractConditionChecks.EVENT_CTX_OPENING_FIELD, false)
	if opening:
		_open_counts[OPENINGS_SPENT] += 1
	var sample := _pending_strike
	_pending_strike = {}
	var fired: Array = event.get(ContractVocabulary.EVENT_SKILLS_FIRED_FIELD, [])
	var landed := str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")) == "success"
	if sample.is_empty() or not landed or not fired.is_empty():
		return
	sample["opening"] = opening
	_open_plain_strikes.append(sample)


## A body whose numbers are its own rather than its floor's: a boss, a bravest, a named
## persona, or anything that is not a hostile square. Sampled and flagged, not dropped.
static func _is_special(target: Actor) -> bool:
	return (
		not target is EnemySquare
		or target.actor_id == FloorSpawner.BOSS_ACTOR_ID
		or (target as EnemySquare).archetype == ContractVocabulary.BRAVEST_ARCHETYPE
		or not target.persona_id.is_empty()
	)


## Buckets one strike by the player: the target's reaction decides, else a
## `success` landed. A `fail` with no reaction is in no bucket.
func _note_strike(event: Dictionary) -> void:
	var target: Variant = event.get(ContractVocabulary.EVENT_TARGET_FIELD)
	if target == null:
		return
	_open_hostiles[str(target)] = true
	_meet_id(str(target))
	var reaction := str(_reactions.get(str(target), ""))
	if not reaction.is_empty():
		_open_strikes[STRIKE_BUCKET_BY_REACTION[reaction]] += 1
	elif str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")) == "success":
		_open_strikes[STRIKES_LANDED] += 1


## The body `actor_id` names beside the player, if there is one to read.
func _meet_id(actor_id: String) -> void:
	if _player == null:
		return
	var arena := Arena.containing(_player)
	if arena != null:
		_meet(arena.actor_for_id(actor_id))


## Keeps what a ranked body was the first time the open fight sees it.
func _meet(body: Actor) -> void:
	var enemy := body as EnemySquare
	if enemy == null or enemy.points == 0 or _open_builds.has(enemy.actor_id):
		return
	_open_builds[enemy.actor_id] = {
		"actor": enemy.actor_id,
		"encounter": enemy.encounter,
		"archetype": enemy.archetype,
		"rank": enemy.rank,
		"points": enemy.points,
		"spends": enemy.spends.duplicate(),
	}


## The encounter keys of one fight or floor. A half with nothing observed adds no key.
static func _encounter_figures(builds: Array, counters: Array) -> Dictionary:
	var figures := {}
	if not builds.is_empty():
		var points := 0
		var ranks := {}
		var spends := {}
		var encounters: Array[String] = []
		for build: Dictionary in builds:
			points += int(build["points"])
			ranks[build["rank"]] = int(ranks.get(build["rank"], 0)) + 1
			for spend: String in build["spends"]:
				spends[spend] = int(spends.get(spend, 0)) + 1
			if not encounters.has(build["encounter"]):
				encounters.append(build["encounter"])
		figures = {
			"points": points,
			"ranks": ranks,
			"spends": spends,
			"encounters": encounters,
			BUILDS: builds,
		}
	if not counters.is_empty():
		var pressures := counters.map(
			func(counter: Dictionary) -> float: return counter["pressure"]
		)
		figures[COUNTERS] = counters
		figures["peak_pressure"] = pressures.max()
	return figures


static func _zero_strikes() -> Dictionary:
	var zeros := {STRIKES_LANDED: 0}
	for bucket: String in STRIKE_BUCKET_BY_REACTION.values():
		zeros[bucket] = 0
	return zeros


static func _zero_rungs() -> Dictionary:
	var zeros := {}
	for rung: String in Clash.RUNGS:
		zeros[RUNG_FIELD % rung] = 0
	return zeros


static func _zero_costs() -> Dictionary:
	var zeros := {}
	for field: String in COST_FIELDS:
		zeros[field] = 0.0
	return zeros


static func _zero_counts() -> Dictionary:
	var zeros := {DOWNINGS: 0, OPENINGS_SPENT: 0}
	for field: String in ANSWER_FIELDS.values():
		zeros[field] = 0
	return zeros
