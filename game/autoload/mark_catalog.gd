extends Node

## The verb marks, read once off `contract/marks/shipped.json` (RFC 0018 B1, proposal D-MARKS,
## not yet in ARCHITECTURE.md).
##
## Loaded the way `OriginCatalog` and `BacklashCatalog` load theirs: the canonical copy lives
## under `contract/`, the game reads the bundled mirror through `ContractLoader.contract_dir()`,
## and CI diffs the two. The document is validated through `ContractLoader.validate` before it
## is adopted, so a mark that is not drawable never reaches a screen. `VerbMark` is the one
## control that draws what this returns; nothing else here knows what a stroke looks like.
##
## The thirteen verbs are never restated: a caller passes the list it wants checked, and the
## list the game holds is `ContractLoader.verbs()`.
##
## The strokes come back by reference, as `MotifCatalog.document_for` does. They are read-only;
## a caller that wants to change one copies it first.

const RELATIVE_PATH := "marks/shipped.json"

var _verbs: Dictionary = {}
var _modifiers: Dictionary = {}
var _fallback: Array = []
var _loaded := false


## The strokes to draw for `key`: a verb's own mark, else a modifier's, else the fallback. Never
## empty once the document has loaded, so a key with no mark of its own still draws something.
func strokes_for(key: String) -> Array:
	_ensure_loaded()
	if _verbs.has(key):
		return _verbs[key]
	if _modifiers.has(key):
		return _modifiers[key]
	return _fallback


## Whether `key` is a verb or a modifier with a mark of its own. The fallback does not count:
## it is what an unknown key draws, not a mark.
func has_mark(key: String) -> bool:
	_ensure_loaded()
	return _verbs.has(key) or _modifiers.has(key)


## The names of the modifier marks, in the document's order.
func modifier_keys() -> Array:
	_ensure_loaded()
	return _modifiers.keys()


## The fallback mark, drawn for a key this client cannot place.
func fallback_strokes() -> Array:
	_ensure_loaded()
	return _fallback


## The verbs in `verbs` that have no mark of their own, in the caller's order.
func undrawn_verbs(verbs: Array) -> Array:
	_ensure_loaded()
	var missing: Array = []
	for verb: String in verbs:
		if not _verbs.has(verb):
			missing.append(verb)
	return missing


## Takes `document` as the marks, when it validates. Returns false, and keeps nothing, when it
## does not. Public so a suite can hand a catalog a document the loader refuses.
func adopt_document(document: Variant) -> bool:
	_loaded = true
	var errors: Array = ContractLoader.validate("marks", document)
	if not errors.is_empty():
		push_error("mark_catalog: not a valid marks document: %s" % str(errors))
		return false
	var parsed: Dictionary = document
	_verbs = parsed["verbs"]
	_modifiers = parsed["modifiers"]
	_fallback = parsed["fallback"]
	return true


## Reads the marks document at `path` and adopts it when it validates. False, with nothing
## kept, when the file cannot be read or the document is refused.
func adopt_path(path: String) -> bool:
	var parsed: Variant = ContractLoader.read_json(path)
	if parsed == null:
		_loaded = true
		push_error("mark_catalog: cannot read %s" % path)
		return false
	return adopt_document(parsed)


func _ready() -> void:
	_ensure_loaded()


func _ensure_loaded() -> void:
	if _loaded:
		return
	# Set before the read, as the sibling catalogs do: a document that cannot be read is a
	# permanent condition, and retrying it on every draw would put file I/O on a frame path.
	_loaded = true
	adopt_path("%s/%s" % [ContractLoader.contract_dir(), RELATIVE_PATH])
