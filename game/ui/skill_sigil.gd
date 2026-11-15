class_name SkillSigil
extends RefCounted

## The sigil a skill carries (RFC 0018 B2, proposal D-MARKS, not yet in ARCHITECTURE.md): the
## trigger's verb marks in step order, a modifier mark for a count or condition trigger, and the
## frame of the skill's first effect form. This is the one composer. It is a function of the
## skill document and the two read-only catalogues it names, so every surface reads a skill the
## same way and no surface restates the verb or form lists (D-VERBS).
##
## A trigger that cannot be drawn in full (no document, an unknown kind, no steps, or a step verb
## with no mark of its own) composes the catalogue's fallback mark instead, whole-sigil, so a
## partial sigil never misstates what fires the skill. The fallback keeps its effect form's frame.
##
## The composer makes no request. It reads the skill it is given, `MotifCatalog`, `MarkCatalog` and
## `ContractLoader`, and nothing else (the sweep in `test_skill_sigil.gd` holds it to that).

const SIMPLE := "simple"
const FALLBACK := "fallback"
const COUNT := "count"
const CONDITION := "condition"


## Every frame key: the simple effect (which carries no `form`), then each form the contract names.
static func forms() -> Array:
	var all: Array = [SIMPLE]
	all.append_array(ContractLoader.effect_forms())
	return all


## The sigil for `skill`: `{frame, marks, modifier, count, fallback}`. `marks` is never empty.
static func compose(skill: Dictionary) -> Dictionary:
	var frame := _frame_of(skill)
	var resolved := _resolve(MotifCatalog.document_for(str(skill.get("trigger", ""))))
	if resolved.is_empty():
		return {"frame": frame, "marks": [FALLBACK], "modifier": "", "count": 0, "fallback": true}
	return {
		"frame": frame,
		"marks": resolved["marks"],
		"modifier": resolved["modifier"],
		"count": resolved["count"],
		"fallback": false,
	}


## The equality key for a sigil: its frame, its marks in order and its modifier. Two sigils draw
## alike exactly when their signatures match.
static func signature(sigil: Dictionary) -> String:
	return (
		"%s|%s|%s"
		% [
			str(sigil.get("frame", "")),
			",".join(sigil.get("marks", []) as Array),
			str(sigil.get("modifier", "")),
		]
	)


## Whether `doc` is a skill document: it names a trigger and carries an effects array.
static func is_skill(doc: Dictionary) -> bool:
	return doc.has("trigger") and doc.get("effects") is Array


## The frame of the skill's first effect form. A missing, empty or malformed effects array, a
## first effect that is not a dictionary, or an unknown form gives the simple frame.
static func _frame_of(skill: Dictionary) -> String:
	var effects: Variant = skill.get("effects", [])
	if not effects is Array or (effects as Array).is_empty():
		return SIMPLE
	var first: Variant = (effects as Array)[0]
	if not first is Dictionary:
		return SIMPLE
	var form := str((first as Dictionary).get("form", SIMPLE))
	return form if forms().has(form) else SIMPLE


## The drawable parts of a trigger document, or `{}` when it cannot be drawn in full.
static func _resolve(doc: Dictionary) -> Dictionary:
	if doc.is_empty():
		return {}
	var pattern: Dictionary = doc.get("pattern", {})
	var verbs: Array[String] = []
	var modifier := ""
	var count := 0
	match str(doc.get("kind", "")):
		"sequence", "social":
			for step: Variant in pattern.get("steps", []) as Array:
				verbs.append(str((step as Dictionary).get("verb", "")))
		"frequency":
			verbs.append(str(pattern.get("verb", "")))
			modifier = COUNT
			count = int(pattern.get("count", 0))
		"context":
			verbs.append(str(pattern.get("verb", "")))
			modifier = CONDITION
		_:
			return {}
	if verbs.is_empty():
		return {}
	for verb: String in verbs:
		if not MarkCatalog.has_mark(verb):
			return {}
	if not modifier.is_empty() and not MarkCatalog.has_mark(modifier):
		return {}
	return {"marks": verbs, "modifier": modifier, "count": count}
