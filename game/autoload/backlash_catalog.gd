extends Node

## The contract's canned backlash set, read once off
## `contract/fixtures/backlash/valid/`.
##
## D-BACKLASH says a backfire draws from a canned set until the model is
## inventing them (A6/B7); those fixtures *are* that set, so this side never
## authors a backlash of its own — the same reason `MotifCatalog` never
## re-authors a motif. One file per entry rather than one file of many, which is
## why this enumerates a directory (the idiom `contract_matrix_dump.gd` already
## establishes) where `MotifCatalog` reads a single document.
##
## Loaded lazily off `ContractLoader.contract_dir()` rather than deriving the
## repo-root path a second way, and validated on the way in: a fixture that no
## longer matches `contract/schema/backlash.json` is a drift the game should
## refuse to apply rather than stamp onto an actor.

var _canned: Array[Dictionary] = []
var _loaded := false


## Every canned backlash document, in a stable (filename) order — the order a
## seeded pick indexes into, so two processes drawing from the same seed draw
## the same entry.
func canned() -> Array[Dictionary]:
	_ensure_loaded()
	return _canned


## One canned backlash, drawn from `rng`. Empty when the set could not be read —
## the caller's cue to grant nothing, the same way an unresolvable motif trigger
## is a skill that never fires.
func pick(rng: RandomNumberGenerator) -> Dictionary:
	_ensure_loaded()
	if _canned.is_empty():
		return {}
	return _canned[rng.randi_range(0, _canned.size() - 1)]


func _ready() -> void:
	_ensure_loaded()


func _ensure_loaded() -> void:
	if _loaded:
		return
	# Set before the read, not after: a set that cannot be read is a permanent
	# condition, and retrying it on every backfire would put file I/O on the
	# resolution path this catalog exists to keep it off.
	_loaded = true
	var dir_path := "%s/fixtures/backlash/valid" % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	if dir == null:
		push_error("backlash_catalog: cannot open %s" % dir_path)
		return
	var names := dir.get_files()
	names.sort()
	for file_name in names:
		if not file_name.ends_with(".json"):
			continue
		var path := "%s/%s" % [dir_path, file_name]
		var parsed: Variant = ContractLoader.read_json(path)
		if typeof(parsed) != TYPE_DICTIONARY:
			push_error("backlash_catalog: %s is not a JSON object" % path)
			continue
		var errors: Array = ContractLoader.validate("backlash", parsed)
		if not errors.is_empty():
			push_error("backlash_catalog: %s is not a valid backlash: %s" % [path, errors])
			continue
		_canned.append(parsed as Dictionary)
