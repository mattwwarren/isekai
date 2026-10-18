class_name LocalRecord
extends RefCounted

## The offline mirror's memory of the last wiped run (RFC 0010 D-MEMORY, B3): the game's first
## `user://` file. Online the oracle keeps the run's record and turns the wheel
## (D-SPLIT); offline there is no oracle, so the mirror (D-FLOOR) keeps a small
## copy of its own here and `RecordRumors` reads it into the next launch's
## floors. It never leaves the machine.
##
## The file holds `version`, `rotation` (how many runs have ended in death) and
## `record`, the last such run only: `{deepest, floors: {"<n>": {killed:
## {<persona_id>: {name, killers}}}}, rites: [names]}` -- the oracle's
## `run_record` shape, minus ids and builds. Loading puts the file's `record`
## into `previous`, the run this launch remembers.
##
## Folded the way `oracle/isekai_oracle/domain/run_record.py` folds, under its
## caps: every collection keeps its N smallest keys, so the result does not
## depend on the order deaths arrived in, and the size bound holds by
## construction rather than by a cut at write time.
##
## Unarmed is an empty `path`: nothing is read or written. `GameBootstrap` arms
## one only on a real offline launch, and leaves `FloorLoader.local_record` null
## otherwise. A file that is corrupt, oversize, another version or any other
## shape than the record's reads as rotation zero and is never replaced: a
## death, `save()` and `--fresh-record` all leave it, with one warning. Only a
## missing file, or one that reads as a record, is written.

const DEFAULT_PATH := "user://local_record.json"

## The bounds, named and valued as `run_record.py`'s (`VERSION` is its
## `RECORD_VERSION`; `NAME_MAX_LEN` is both the persona and the skill name cap).
## `test_offline_record_parity.py` holds each one to the oracle's.
const VERSION := 1
const MAX_RITES := 64
const MAX_KILLED_PER_FLOOR := 32
const MAX_KILLED_TOTAL := 128
const MAX_KILLERS := 4
const MAX_RECORD_CHARS := 192_000
const ID_MAX_LEN := 80
const NAME_MAX_LEN := 40
## The deepest floor a record names: the offline cap (D-BOTTOM). The root
## constant rather than `FloorLoader`'s copy of it, which holds one of these.
const DEEPEST_MAX := LocalFloorGenerator.BOSS_FLOOR_INTERVAL

## How the record names a killer: never an actor id (`run_record.killer_label`).
const KILLER_PLAYER := "player"
const KILLER_ENEMY := "enemy"
const KILLER_NPC := "npc"
const KILLER_LABELS: Array[String] = [KILLER_PLAYER, KILLER_ENEMY, KILLER_NPC]

## A run's close reason, as `run_ended` names it. Only a death turns the wheel.
const REASON_DEATH := "death"
const REASON_RETURNED := "returned"

const _PLAYER_PREFIX := "player:"
const _NPC_PREFIX := "npc:"
const _TEMP_SUFFIX := ".tmp"
## The exact key sets of a record file and of its `record`: a record the game
## wrote has these and no others.
const _FILE_KEYS: Array[String] = ["version", "rotation", "record"]
const _RECORD_KEYS: Array[String] = ["deepest", "floors", "rites"]
const _FRESH_GUARD_WARNING := (
	"local_record: --fresh-record left the file alone"
	+ " (not a record of this version, or could not be removed)"
)
const _UNREADABLE_WARNING := (
	"local_record: unreadable or wrong version, starting at rotation zero"
	+ " and will not be replaced"
)
const _FOREIGN_WRITE_WARNING := (
	"local_record: a file that is not a record of this version stands there,"
	+ " so nothing was written"
)

## Where the record lives; empty is unarmed.
var path := ""
## The rotation read at `open`. A close writes this plus one and never moves
## it, so a floor loaded after the run ended still serves this launch's rotation.
var rotation := 0
## The previous wiped run's record, as the file's `record` key held it.
var previous: Dictionary = {}
## A file stood at `path` at `open` and did not read as a record of this
## version. `close_run` and `save` never replace it.
var foreign := false

## This run's fold so far, written over `previous` in the file when it ends.
var _run: Dictionary = {}


func _init(record_path := "") -> void:
	path = record_path
	previous = _empty_record()
	_run = _empty_record()


## The record at `record_path`. A missing file is rotation zero, silently; one
## that does not read as a record of this version is rotation zero, `foreign`
## and never replaced, with one warning. `fresh` (`--fresh-record`) deletes the
## file first, but only one that reads as a record of this version: anything
## else at a user-supplied path is left alone with one warning. The record stays
## armed either way.
static func open(record_path: String, fresh := false) -> LocalRecord:
	var record := LocalRecord.new(record_path)
	if not record.is_armed() or not FileAccess.file_exists(record_path):
		return record
	var parsed := _parse_file(FileAccess.get_file_as_string(record_path))
	record.foreign = parsed.is_empty()
	if fresh:
		if parsed.is_empty() or DirAccess.remove_absolute(record_path) != OK:
			push_warning(_FRESH_GUARD_WARNING)
		return record
	if parsed.is_empty() or not record._adopt(parsed):
		record.foreign = true
		push_warning(_UNREADABLE_WARNING)
	return record


## An in-memory record from `{rotation, record}`, the file's own keys, through
## the same sanitiser a read uses. The one way a suite seeds a record; `save()`
## writes it when the suite needs the file.
static func from_dict(data: Dictionary, record_path := "") -> LocalRecord:
	var record := LocalRecord.new(record_path)
	record._adopt(data)
	return record


## The record's word for whoever landed a killing blow, from the killer's actor
## id: anything unrecognised is an enemy, as the oracle has it.
static func killer_kind(killer_id: String) -> String:
	if killer_id.begins_with(_PLAYER_PREFIX):
		return KILLER_PLAYER
	if killer_id.begins_with(_NPC_PREFIX):
		return KILLER_NPC
	# A hazard (`hazard:<type>`, RFC 0012 B10) is environmental and unblamed: the
	# existing enemy kind, as the oracle's `killer_label` reads it, not a new one.
	if HazardTick.is_source(killer_id):
		return KILLER_ENEMY
	return KILLER_ENEMY


## Writes `rotation` and `previous` as they stand. False when unarmed, the file
## there is foreign, or the write failed.
func save() -> bool:
	if not is_armed():
		return false
	return _write(rotation, previous)


func is_armed() -> bool:
	return not path.is_empty()


## A persona-backed body fell on `floor`. One with no name is not noted: a
## rumor needs a victim to name, and the oracle mints none without one.
func note_death(floor: int, persona_id: String, name: String, killer: String) -> void:
	if floor < 0:
		return
	_fold_death(_run, floor, persona_id, name, [killer])


## The skill names a body kept when it let go: the record's Rites.
func note_kept(names: Array) -> void:
	_fold_rites(_run, names)


## The run ended. Whatever it noted is cleared on every close, so a returned
## run's deaths never fold into a later run's record. Only a death on an armed
## record writes: the rotation read at `open` plus one, and this run's fold in
## place of `previous`. True when it wrote; false when the file there is foreign,
## which is left as it is. Never fatal.
func close_run(deepest_floor: int, reason: String) -> bool:
	var fold := _run
	_run = _empty_record()
	if reason != REASON_DEATH or not is_armed():
		return false
	fold["deepest"] = clampi(deepest_floor, 0, DEEPEST_MAX)
	return _write(rotation + 1, fold)


## Takes `{rotation, record}` when both read clean. On anything else the
## record stays at rotation zero with nothing remembered, and this is false.
func _adopt(data: Dictionary) -> bool:
	var turned: Variant = data.get("rotation")
	var fold: Variant = _sanitised(data.get("record"))
	if not ContractChecks.is_integer(turned) or int(turned) < 0 or fold == null:
		return false
	rotation = int(turned)
	previous = fold
	return true


## Temporary file, then a rename over the record, so a failed write never
## leaves half a record behind. Nothing is touched when the file at `path`, or
## one already at the temporary path, is not a record of ours.
func _write(turned: int, record: Dictionary) -> bool:
	var text := JSON.stringify({"version": VERSION, "rotation": turned, "record": record})
	var temporary := path + _TEMP_SUFFIX
	if not _may_replace(temporary):
		return false
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return _write_failed(FileAccess.get_open_error(), temporary)
	var stored := file.store_string(text)
	file.close()
	if not stored:
		return _write_failed(ERR_FILE_CANT_WRITE, temporary)
	var error := DirAccess.rename_absolute(temporary, path)
	if error != OK:
		return _write_failed(error, temporary)
	return true


func _write_failed(error: Error, temporary: String) -> bool:
	if FileAccess.file_exists(temporary):
		DirAccess.remove_absolute(temporary)
	push_warning("local_record: could not write the record (%d)" % error)
	return false


## Whether a write may go ahead. Not when the file at `path` is `foreign`, and
## not when a file that is not a record of this version already stands at
## `temporary`: opening it for writing would truncate it. One warning, with no
## path and no contents, says so; a leftover temporary that is a record is ours.
func _may_replace(temporary: String) -> bool:
	var blocked := foreign
	if not blocked and FileAccess.file_exists(temporary):
		blocked = _parse_file(FileAccess.get_file_as_string(temporary)).is_empty()
	if blocked:
		push_warning(_FOREIGN_WRITE_WARNING)
	return not blocked


## The file's top-level object when it reads as a record of this version --
## within `MAX_RECORD_CHARS`, a JSON object, `version == VERSION`, and the shape
## `_is_record_shape` names -- else empty. The one test a read, the `fresh` guard
## and the write guard all apply.
static func _parse_file(text: String) -> Dictionary:
	if text.length() > MAX_RECORD_CHARS:
		return {}
	var json := JSON.new()
	if json.parse(text) != OK or not json.data is Dictionary:
		return {}
	var parsed: Dictionary = json.data
	var version: Variant = parsed.get("version")
	if not ContractChecks.is_integer(version) or int(version) != VERSION:
		return {}
	return parsed if _is_record_shape(parsed) else {}


## The keys and types of a file `_write` produced: exactly `version`, `rotation`
## (an integer, not negative) and `record`; and in `record` exactly `deepest` (an
## integer), `floors` (an object) and `rites` (an array). Anything finer, such as
## an entry in `floors`, is `_sanitised`'s to drop or clamp with the file kept.
static func _is_record_shape(parsed: Dictionary) -> bool:
	var record: Variant = parsed.get("record")
	return (
		parsed.size() == _FILE_KEYS.size()
		and parsed.has_all(_FILE_KEYS)
		and ContractChecks.is_integer(parsed["rotation"])
		and int(parsed["rotation"]) >= 0
		and record is Dictionary
		and (record as Dictionary).size() == _RECORD_KEYS.size()
		and (record as Dictionary).has_all(_RECORD_KEYS)
		and ContractChecks.is_integer(record["deepest"])
		and record["floors"] is Dictionary
		and record["rites"] is Array
	)


## `value` refolded under every cap and clip, or null when it is not a record
## at all. Entries that are malformed inside a sound record are dropped.
static func _sanitised(value: Variant) -> Variant:
	if not value is Dictionary:
		return null
	var source: Dictionary = value
	var deepest: Variant = source.get("deepest", 0)
	var floors: Variant = source.get("floors", {})
	var rites: Variant = source.get("rites", [])
	if not ContractChecks.is_integer(deepest) or not floors is Dictionary or not rites is Array:
		return null
	var record := _empty_record()
	record["deepest"] = clampi(int(deepest), 0, DEEPEST_MAX)
	for key: Variant in floors:
		var entry: Variant = floors[key]
		if not key is String or not (key as String).is_valid_int() or not entry is Dictionary:
			continue
		var killed: Variant = (entry as Dictionary).get("killed", {})
		if int(key) < 0 or not killed is Dictionary:
			continue
		for persona_id: Variant in killed:
			var death: Variant = killed[persona_id]
			if not persona_id is String or not death is Dictionary:
				continue
			var name: Variant = (death as Dictionary).get("name")
			var killers: Variant = (death as Dictionary).get("killers")
			if name is String and killers is Array:
				_fold_death(record, int(key), persona_id, name, killers)
	_fold_rites(record, rites)
	return record


static func _empty_record() -> Dictionary:
	return {"deepest": 0, "floors": {}, "rites": []}


## One persona's death into `record`: two notes of one id merge (killers
## unioned, the smaller name kept), then the per-floor and whole-run caps trim
## the largest ids.
static func _fold_death(
	record: Dictionary, floor: int, persona_id: String, name: String, killers: Array
) -> void:
	var id := persona_id.substr(0, ID_MAX_LEN)
	var clipped := _clip_name(name)
	var kinds := _labels(killers)
	if id.is_empty() or clipped.is_empty() or kinds.is_empty():
		return
	var floors: Dictionary = record["floors"]
	var key := str(floor)
	if not floors.has(key):
		floors[key] = {"killed": {}}
	var killed: Dictionary = floors[key]["killed"]
	if killed.has(id):
		var known: Dictionary = killed[id]
		var known_name: String = known["name"]
		clipped = known_name if known_name < clipped else clipped
		kinds.append_array(known["killers"])
		kinds = _labels(kinds)
	killed[id] = {"name": clipped, "killers": kinds.slice(0, MAX_KILLERS)}
	_keep_smallest(killed, MAX_KILLED_PER_FLOOR)
	_keep_smallest_across_floors(floors)


static func _fold_rites(record: Dictionary, names: Array) -> void:
	var rites: Array = record["rites"]
	for name: Variant in names:
		if not name is String:
			continue
		var clipped := _clip_name(name)
		if not clipped.is_empty() and not rites.has(clipped):
			rites.append(clipped)
	rites.sort()
	record["rites"] = rites.slice(0, MAX_RITES)


## The known killer labels in `values`, sorted and unique.
static func _labels(values: Array) -> Array:
	var labels: Array = []
	for value: Variant in values:
		if value is String and KILLER_LABELS.has(value) and not labels.has(value):
			labels.append(value)
	labels.sort()
	return labels


## Whitespace collapsed, then clipped, as the oracle's `_clip_name` does.
static func _clip_name(text: String) -> String:
	var spaced := text.replace("\t", " ").replace("\n", " ").replace("\r", " ")
	return " ".join(spaced.split(" ", false)).substr(0, NAME_MAX_LEN)


static func _keep_smallest(entries: Dictionary, limit: int) -> void:
	if entries.size() <= limit:
		return
	var keys := entries.keys()
	keys.sort()
	for key: Variant in keys.slice(limit):
		entries.erase(key)


## The `MAX_KILLED_TOTAL` smallest `(floor, persona_id)` deaths across every
## floor, shallowest first; a floor left with none is dropped.
static func _keep_smallest_across_floors(floors: Dictionary) -> void:
	var deaths: Array = []
	for key: String in floors:
		for id: String in floors[key]["killed"]:
			deaths.append([int(key), id])
	if deaths.size() <= MAX_KILLED_TOTAL:
		return
	deaths.sort_custom(
		func(a: Array, b: Array) -> bool: return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1])
	)
	for death: Array in deaths.slice(MAX_KILLED_TOTAL):
		var key := str(death[0])
		var killed: Dictionary = floors[key]["killed"]
		killed.erase(death[1])
		if killed.is_empty():
			floors.erase(key)
