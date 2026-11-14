class_name FullRunLedger
extends RefCounted

## Seeds the body's skill ledger from a recorded oracle export (RFC 0016 T1, #1025).
##
## Production grants arrive from the oracle over the link (`OracleLink`, the
## grant path at `oracle_link.gd:480-496`, then `apply_proficiencies` at
## `:518-520`). A measurement run has no oracle, so it seeds the same two doors
## from a file: grants first, then the entry-level proficiencies. The file is the
## export's own shape: `{actor, exported_at, source, skills: [{id, motif_id,
## granted_at, proficiency, skill}], mined_motifs: [{motif_id, status, document}]}`.
## Extra top-level keys (such as `_note`) are ignored.
##
## Production code cannot use the test helpers (`ContractFixtures`,
## `LedgerSupport`), which take a `GdUnitTestSuite`, so this is the thin
## composition the bot needs. Both entry points return an error string, "" on
## success. They validate everything before they mutate anything, so a bad file
## seeds nothing.

const ACTIVE := "active"


## Seeds `actor_id` from the export at `path` (a `res://` or absolute path).
static func seed_from_file(actor_id: String, path: String) -> String:
	var doc: Variant = ContractLoader.read_json(path)
	if doc == null:
		return "unreadable:%s" % path
	if not doc is Dictionary:
		return "not-an-object:%s" % path
	return seed_from_doc(actor_id, doc)


## Seeds `actor_id` from an already-parsed export document.
static func seed_from_doc(actor_id: String, doc: Dictionary) -> String:
	var skills_v: Variant = doc.get("skills")
	if not skills_v is Array:
		return "shape:skills-not-an-array"
	var motifs_v: Variant = doc.get("mined_motifs", [])
	if not motifs_v is Array:
		return "shape:mined_motifs-not-an-array"
	var skills: Array = skills_v
	var motifs: Array = motifs_v

	var error := _validate(skills, motifs)
	if not error.is_empty():
		return error

	for motif_v: Variant in motifs:
		var motif: Dictionary = motif_v
		if str(motif["status"]) != ACTIVE:
			continue
		if not MotifCatalog.register_mined(motif["document"]):
			return "invalid-motif:%s:refused" % str(motif["motif_id"])
	var proficiencies: Array = []
	for entry_v: Variant in skills:
		var entry: Dictionary = entry_v
		SkillLedger.apply_grant(actor_id, entry["skill"])
		proficiencies.append({"id": str(entry["id"]), "proficiency": float(entry["proficiency"])})
	SkillLedger.apply_proficiencies(actor_id, proficiencies)

	for entry_v: Variant in skills:
		var entry: Dictionary = entry_v
		if not SkillLedger.has_skill_for(actor_id, str(entry["id"])):
			return "not-granted:%s" % str(entry["id"])
	return ""


## Every check that runs before any mutation. Returns the first error, or "".
static func _validate(skills: Array, motifs: Array) -> String:
	var active_motifs := {}
	for motif_v: Variant in motifs:
		if not motif_v is Dictionary:
			return "shape:motif-not-an-object"
		var motif: Dictionary = motif_v
		if not (
			motif.get("motif_id") is String
			and motif.get("status") is String
			and motif.get("document") is Dictionary
		):
			return "shape:motif-fields"
		var motif_id := str(motif["motif_id"])
		if str(motif["status"]) != ACTIVE:
			continue
		var document: Dictionary = motif["document"]
		if (
			str(document.get("id", "")) != motif_id
			or not motif_id.begins_with(MotifCatalog.MINED_ID_PREFIX)
		):
			return "invalid-motif:%s:id-mismatch-or-not-mined" % motif_id
		var motif_errors: Array = ContractLoader.validate("motif", document)
		if not motif_errors.is_empty():
			return "invalid-motif:%s:%s" % [motif_id, str(motif_errors[0])]
		active_motifs[motif_id] = true

	for entry_v: Variant in skills:
		if not entry_v is Dictionary:
			return "shape:skill-entry-not-an-object"
		var entry: Dictionary = entry_v
		if not (
			entry.get("id") is String
			and entry.get("motif_id") is String
			and (entry.get("proficiency") is float or entry.get("proficiency") is int)
			and entry.get("skill") is Dictionary
		):
			return "shape:skill-entry-fields"
		var entry_id := str(entry["id"])
		var skill: Dictionary = entry["skill"]
		if (
			str(skill.get("id", "")) != entry_id
			or str(skill.get("trigger", "")) != str(entry["motif_id"])
		):
			return "shape:entry-mismatch:%s" % entry_id
		var skill_errors: Array = ContractLoader.validate("skill", skill)
		if not skill_errors.is_empty():
			return "invalid-skill:%s:%s" % [entry_id, str(skill_errors[0])]
		var trigger := str(skill["trigger"])
		if trigger.begins_with(MotifCatalog.MINED_ID_PREFIX):
			if not active_motifs.has(trigger):
				return "unresolved-trigger:%s:%s" % [entry_id, trigger]
		elif MotifCatalog.document_for(trigger).is_empty():
			return "unresolved-trigger:%s:%s" % [entry_id, trigger]
	return ""
