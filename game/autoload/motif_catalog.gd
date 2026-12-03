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
## Model-mined motifs are not in that file. The oracle sends a mined motif's
## document with the grant that names it (`grant.motif`, capability
## `mined_motif`), and `OracleLink.receive_frame` registers it here
## (`register_mined`) before the skill is applied. A registered document lives
## for the process: a mined id's document never changes, `SkillLedger.clear`
## empties the registry, and it is never in `motif_ids()`, which stays the
## shipped ids only because the floor generator picks a miniboss motif from it
## with a seeded rng. A registration is refused unless the id begins `mined:`
## and is not a shipped id, so a frame can never shadow a shipped motif.

## The prefix the oracle's miner puts on every model-mined motif id.
const MINED_ID_PREFIX := "mined:"

## Invalidate reads of the last pending press even when a replayed grant
## replaces its motif document without replacing the skill ledger.
var mined_revision := 0
var _motifs: Dictionary = {}
var _loaded := false
var _mined: Dictionary = {}


## The full motif document for `motif_id`, or an empty dictionary when neither a
## shipped motif nor a registered mined one carries that id. Shipped first.
## Empty is the caller's cue to fold nothing — an unresolvable trigger is a
## skill that never fires, not an error.
func document_for(motif_id: String) -> Dictionary:
	_ensure_loaded()
	if _motifs.has(motif_id):
		return _motifs[motif_id]
	return _mined.get(motif_id, {})


## The shipped motif ids only, in file order; a registered mined id is never here.
func motif_ids() -> Array:
	_ensure_loaded()
	return _motifs.keys()


## Keeps a copy of the mined motif document `doc` (already held to the contract
## by the frame that carried it) and returns true, or refuses it and returns
## false. The shipped-id guard is only as strong as the shipped file having
## loaded: a mirror that cannot be read leaves no shipped id to collide with.
## A second registration of the same id replaces the first.
func register_mined(doc: Dictionary) -> bool:
	_ensure_loaded()
	var motif_id := str(doc.get("id", ""))
	var refusal := ""
	if not motif_id.begins_with(MINED_ID_PREFIX):
		refusal = "not a mined: id"
	elif _motifs.has(motif_id):
		refusal = "collides with a shipped trigger"
	if not refusal.is_empty():
		push_error("motif_catalog: refused runtime motif %s: %s" % [motif_id, refusal])
		return false
	_mined[motif_id] = doc.duplicate(true)
	mined_revision += 1
	return true


## Forgets every registered mined document; the shipped ones stay.
func clear_mined() -> void:
	_mined = {}
	mined_revision += 1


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
	var parsed: Variant = ContractLoader.read_json(path)
	if parsed == null:
		push_error("motif_catalog: cannot read %s" % path)
		return
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("motif_catalog: %s is not a JSON object" % path)
		return
	_motifs = parsed
