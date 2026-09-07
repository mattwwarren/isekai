extends Node

## The shipped motif documents, read once off `contract/motifs/shipped.json`.
##
## The file is generated from the oracle's YAML by
## `oracle/isekai_oracle/motifs/export.py` and drift-tested there, so this side
## never re-authors a motif — D-MOTIF says motifs are data, and a hand-typed
## copy in GDScript would be a second source of truth the CI matrix could not
## see drifting.
##
## Loaded lazily off `ContractLoader.contract_dir()` rather than deriving the
## repo-root path a second way, for the same reason `TestSupport` reads its
## floor fixtures through it: there is one answer to "where is contract/", and
## it lives there.
##
## Model-mined motifs (C3) are not here. Nothing in the oracle mines one yet, so
## no grant a real world could deliver carries a trigger this catalog cannot
## resolve; when C3 lands, syncing them down the link is its own ticket.

var _motifs: Dictionary = {}
var _loaded := false


## The full motif document for `motif_id`, or an empty dictionary when no
## shipped motif carries that id. Empty is the caller's cue to fold nothing —
## an unresolvable trigger is a skill that never fires, not an error.
func document_for(motif_id: String) -> Dictionary:
	_ensure_loaded()
	return _motifs.get(motif_id, {})


func motif_ids() -> Array:
	_ensure_loaded()
	return _motifs.keys()


func _ready() -> void:
	_ensure_loaded()


func _ensure_loaded() -> void:
	if _loaded:
		return
	# Set before the read, not after: a mirror that cannot be read is a
	# permanent condition, and retrying it on every trigger match would put file
	# I/O on the resolution path this catalog exists to keep off it.
	_loaded = true
	var path := "%s/motifs/shipped.json" % ContractLoader.contract_dir()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("motif_catalog: cannot read %s" % path)
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("motif_catalog: %s is not a JSON object" % path)
		return
	_motifs = parsed
