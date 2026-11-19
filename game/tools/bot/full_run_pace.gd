class_name FullRunPace
extends RefCounted

## Per-floor fight-pace aggregator for `FullRunBot` (RFC 0016 T1, #1025).
##
## Split out of `FullRunBot` for the same reason as `FullRunTargets`: the bot
## file sits near gdlint's `max-file-lines` ceiling. This class is scene-free
## and mutates nothing in the game. It only counts what the battle reports.
##
## A fight opens on `TurnBasedCombat.phase_changed(PLAYER, 1)` and counts a turn
## on each `phase_changed(ENEMY, n)`. Presses and fires come from the player's
## own events (`note_press`). A fight closes when `turn_index` is back to 0, which
## `poll` detects, since the engine emits no signal at the end. Only completed
## fights are reported, and a fight is attributed to the floor current when it
## opens. Counts are integers. Ratios and pools are rounded to three decimals.
## Nothing here reads a clock or an RNG, so the same battle gives the same report.

const RATIO_DECIMALS := 0.001

## Insertion-ordered: floors appear in the report in first-seen order.
var _floors: Dictionary = {}
var _open := false
var _open_floor := 0
var _open_turns := 0
var _open_presses := 0
var _open_fires := 0
var _open_not_fired: Dictionary = {}
var _player: Actor = null
var _snapshot: Array = []
var _last_mana := 0.0
var _last_body := 0.0
var _turns: TurnBasedCombat = null
var _floor_provider: Callable = Callable()


## Connects to a battle controller. `floor_provider` returns the floor index a
## fight belongs to when it opens. `player`, when given, is the body whose reasons are
## tallied; null takes no snapshot.
func attach(turns: TurnBasedCombat, floor_provider: Callable, player: Actor = null) -> void:
	detach()
	_turns = turns
	_floor_provider = floor_provider
	_player = player
	turns.phase_changed.connect(_on_phase_changed)


func detach() -> void:
	if _turns != null and _turns.phase_changed.is_connected(_on_phase_changed):
		_turns.phase_changed.disconnect(_on_phase_changed)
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
	_snapshot = []


func note_turn() -> void:
	if _open:
		_open_turns += 1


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
	var bucket: Dictionary = _floors[key]
	bucket["fights"] = int(bucket["fights"]) + 1
	bucket["turns"] = int(bucket["turns"]) + _open_turns
	bucket["presses"] = int(bucket["presses"]) + _open_presses
	bucket["skills_fired"] = int(bucket["skills_fired"]) + _open_fires
	(
		(bucket["ends"] as Array)
		. append(
			{
				"turns": _open_turns,
				"presses": _open_presses,
				"skills_fired": _open_fires,
				"not_fired": _open_not_fired.duplicate(true),
				"mana": snappedf(mana, RATIO_DECIMALS),
				"body": snappedf(body, RATIO_DECIMALS),
			}
		)
	)
	_open = false


## Records the pools each tick. When a fight is open and `turn_index` is back to
## 0, the fight has ended, so it closes with these pools.
func poll(turn_index: int, mana: float, body: float) -> void:
	_last_mana = mana
	_last_body = body
	if _open and turn_index == 0:
		end_fight(mana, body)


## Per-floor buckets keyed by `str(floor)`, in first-seen order. Each bucket
## carries the integer counts (so a reader can recompute any ratio), the two
## ratios, and one `ends` entry per completed fight.
func report() -> Dictionary:
	var out := {}
	for key: String in _floors:
		var bucket: Dictionary = _floors[key]
		var fights := int(bucket["fights"])
		var turns := int(bucket["turns"])
		var presses := int(bucket["presses"])
		var fired := int(bucket["skills_fired"])
		out[key] = {
			"fights": fights,
			"turns": turns,
			"presses": presses,
			"skills_fired": fired,
			"turns_per_fight":
			snappedf(float(turns) / fights, RATIO_DECIMALS) if fights > 0 else 0.0,
			"fires_per_press":
			snappedf(float(fired) / presses, RATIO_DECIMALS) if presses > 0 else 0.0,
			"ends": (bucket["ends"] as Array).duplicate(true),
		}
	return out


func _on_phase_changed(phase: TurnBasedCombat.Phase, turn_number: int) -> void:
	if phase == TurnBasedCombat.Phase.PLAYER:
		if turn_number == 1:
			begin_fight(int(_floor_provider.call()))
		if _open and _player != null:
			_snapshot = FirePreview.why(_player, false)
	elif phase == TurnBasedCombat.Phase.ENEMY:
		note_turn()
