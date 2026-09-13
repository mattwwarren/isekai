extends Node

## The First Loan's shipped choices, read once off `contract/origins/shipped.json`.
##
## Loaded exactly the way `MotifCatalog` loads shipped motifs, and for the same
## reason: the canonical copy lives under `contract/`, the game reads the
## bundled mirror through `ContractLoader.contract_dir()`, and CI diffs the two.
## A hand-typed copy in GDScript would be a second source of truth.
##
## Every entry of `rites` is a whole Skill document (`contract/schema/skill.json`),
## so the one authored skill list in the game passes through the same
## `SkillLedger.apply_grant` validation an oracle grant does. The loan is the
## only place authored content becomes a player's skill — see
## `docs/lore/0001-the-one-truth.md` for why it is written to be outgrown.

const RELATIVE_PATH := "origins/shipped.json"

var _leanings: Array = []
var _rites: Array = []
var _loaded := false


## The lent body shapes, in the file's order. Duplicated: a screen that reorders
## or annotates its copy must not edit the catalog everyone else reads.
func leanings() -> Array:
	_ensure_loaded()
	return _leanings.duplicate(true)


## The lent skills, as whole Skill documents, in the file's order.
func rites() -> Array:
	_ensure_loaded()
	return _rites.duplicate(true)


## The leaning carrying `leaning_id`, or an empty dictionary. Empty is the
## caller's cue that the choice is not offerable — an unknown id is a refused
## choice, not an error.
func leaning_for(leaning_id: String) -> Dictionary:
	return _entry_for(leanings(), leaning_id)


func rite_for(rite_id: String) -> Dictionary:
	return _entry_for(rites(), rite_id)


## The one line a loan reads as, for the build panel and the screen's status
## row. Lives here rather than on `OriginScreen` so `RunState` can describe its
## own state without reaching into `ui/`, and tolerates an unknown half so a
## caller holding a stale id gets a degraded line rather than a crash.
func summary_line(leaning_id: String, rite_id: String) -> String:
	if leaning_id.is_empty():
		return "No loan taken"
	var leaning := leaning_for(leaning_id)
	var rite := rite_for(rite_id)
	var leaning_name := String(leaning.get("name", leaning_id))
	if rite.is_empty():
		return "Loan: %s" % leaning_name
	return "Loan: %s, carrying %s" % [leaning_name, String(rite.get("name", rite_id))]


## Whether a loan can be offered at all. False when the payload is missing or
## either list is empty, which is the one condition `RunState` treats as "this
## launch has no origin step" rather than as a failure.
func is_offerable() -> bool:
	_ensure_loaded()
	return not _leanings.is_empty() and not _rites.is_empty()


func _ready() -> void:
	_ensure_loaded()


func _entry_for(entries: Array, wanted_id: String) -> Dictionary:
	for entry: Dictionary in entries:
		if String(entry.get("id", "")) == wanted_id:
			return entry
	return {}


func _ensure_loaded() -> void:
	if _loaded:
		return
	# Set before the read, the same way `MotifCatalog` does: a payload that
	# cannot be read is a permanent condition, and retrying it on every screen
	# open would put file I/O on a path that exists to stay off it.
	_loaded = true
	var path := "%s/%s" % [ContractLoader.contract_dir(), RELATIVE_PATH]
	var parsed: Variant = ContractLoader.read_json(path)
	if parsed == null:
		push_error("origin_catalog: cannot read %s" % path)
		return
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("origin_catalog: %s is not a JSON object" % path)
		return
	var document: Dictionary = parsed
	var leaning_list: Variant = document.get("leanings", [])
	var rite_list: Variant = document.get("rites", [])
	if typeof(leaning_list) != TYPE_ARRAY or typeof(rite_list) != TYPE_ARRAY:
		push_error("origin_catalog: %s has no leanings/rites arrays" % path)
		return
	_leanings = leaning_list
	_rites = rite_list
