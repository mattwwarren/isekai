class_name FullRunPace
extends RefCounted

## Per-floor fight-pace aggregator for `FullRunBot` (RFC 0016 T1, #1025).
##
## Split out of `FullRunBot` for the same reason as `FullRunTargets`: the bot
## file sits near gdlint's `max-file-lines` ceiling. This class is scene-free
## and mutates nothing in the game. It only counts what the battle reports.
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

const RATIO_DECIMALS := 0.001
const STRIKES_LANDED := "strikes_landed"
const STRIKE_BUCKET_BY_REACTION := {
	VerbParams.DODGE: "strikes_missed",
	VerbParams.BLOCK: "strikes_softened",
	VerbParams.PARRY: "strikes_turned",
}

const RUNG_FIELD := "rung_%s"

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
## Hostile actor ids of the open fight, used as a set.
var _open_hostiles: Dictionary = {}
## Reacting actor id to reaction verb, since the player's last turn action.
var _reactions: Dictionary = {}
var _player: Actor = null
var _snapshot: Array = []
var _last_mana := 0.0
var _last_body := 0.0
var _turns: TurnBasedCombat = null
var _floor_provider: Callable = Callable()


## Connects to a battle controller. `floor_provider` returns the floor index a
## fight belongs to when it opens. `player`, when given, is the body whose reasons and
## rungs are tallied; null takes no snapshot and counts every striker's rungs.
func attach(turns: TurnBasedCombat, floor_provider: Callable, player: Actor = null) -> void:
	detach()
	_turns = turns
	_floor_provider = floor_provider
	_player = player
	turns.phase_changed.connect(_on_phase_changed)
	turns.clash_rung_landed.connect(_on_clash_rung_landed)


func detach() -> void:
	if _turns != null and _turns.phase_changed.is_connected(_on_phase_changed):
		_turns.phase_changed.disconnect(_on_phase_changed)
		_turns.clash_rung_landed.disconnect(_on_clash_rung_landed)
	_turns = null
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
	_open_hostiles = {}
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
	if verb == VerbParams.STRIKE:
		_note_strike(event)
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
		_floors[key]["hostiles"] = 0
	var bucket: Dictionary = _floors[key]
	bucket["fights"] = int(bucket["fights"]) + 1
	bucket["turns"] = int(bucket["turns"]) + _open_turns
	bucket["presses"] = int(bucket["presses"]) + _open_presses
	bucket["skills_fired"] = int(bucket["skills_fired"]) + _open_fires
	var clash := _open_strikes.duplicate()
	clash.merge(_open_rungs)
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
## ratios, and one `ends` entry per completed fight.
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
	return out


func _on_phase_changed(phase: TurnBasedCombat.Phase, turn_number: int) -> void:
	if phase == TurnBasedCombat.Phase.PLAYER:
		if turn_number == 1:
			begin_fight(int(_floor_provider.call()))
		_snapshot = FirePreview.why(_player, false)
		if _open and _player != null:
			for id: String in FullRunTargets.hostile_ids_in_reach(_player):
				_open_hostiles[id] = true
	elif phase == TurnBasedCombat.Phase.ENEMY:
		note_turn()


func _on_clash_rung_landed(striker_id: String, rung: String) -> void:
	if _open and (_player == null or striker_id == _player.actor_id):
		_open_rungs[RUNG_FIELD % rung] += 1


## Buckets one strike by the player: the target's reaction decides, else a
## `success` landed. A `fail` with no reaction is in no bucket.
func _note_strike(event: Dictionary) -> void:
	var target: Variant = event.get(ContractVocabulary.EVENT_TARGET_FIELD)
	if target == null:
		return
	_open_hostiles[str(target)] = true
	var reaction := str(_reactions.get(str(target), ""))
	if not reaction.is_empty():
		_open_strikes[STRIKE_BUCKET_BY_REACTION[reaction]] += 1
	elif str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")) == "success":
		_open_strikes[STRIKES_LANDED] += 1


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
