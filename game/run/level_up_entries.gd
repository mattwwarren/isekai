class_name LevelUpEntries
extends RefCounted

## The evolve and fuse entries on the oracle's level-up menu (RFC 0015 B6,
## proposal D-EVOLVEPICK / D-FUSE, not yet in ARCHITECTURE.md). Stateless and
## static, like `LevelUpPickHolds`: it builds the entry pseudo-choices, answers
## whether a pick names a listed entry, and matches a granted child to the pick
## that asked for it. `RunLevelUp` and `LevelUpScreen` hold the state.

const KIND_EVOLVE := ContractLinkChecks.OFFER_EVOLVE_FIELD
const KIND_FUSE := ContractLinkChecks.OFFER_FUSE_FIELD
const ENTRY_EVOLVE_ID := "entry:evolve"
const ENTRY_FUSE_ID := "entry:fuse"

# Copy (plain register, D-CARD). Verbatim; the suite pins these strings.
const LABEL_EVOLVE := "Evolve a skill"
const LABEL_FUSE := "Fuse two skills"
const HEADING_EVOLVE := "Choose a skill to evolve"
const HEADING_FUSE := "Choose two skills to fuse"
const LABEL_BACK := "Back"
const PAIR_FORMAT := "%s + %s"
const STATUS_FORGING := "The oracle is forging your new skill…"


## Candidates first, then the evolve entry, then the fuse entry, each present
## only when its key is non-empty in `entries` (the `{evolve?, fuse?}` dictionary
## from `offer_received`).
static func merge(candidates: Array, entries: Dictionary) -> Array:
	var merged := candidates.duplicate()
	var evolve: Array = entries.get(KIND_EVOLVE, [])
	if not evolve.is_empty():
		merged.append(
			{"id": ENTRY_EVOLVE_ID, "entry": KIND_EVOLVE, "skill_ids": evolve.duplicate()}
		)
	var fuse: Array = entries.get(KIND_FUSE, [])
	if not fuse.is_empty():
		merged.append({"id": ENTRY_FUSE_ID, "entry": KIND_FUSE, "pairs": fuse.duplicate(true)})
	return merged


## The `presented_entries` shape: both keys always present, each empty when its
## entry is absent, pairs in the offered (elder-first) order.
static func listed(choices: Array) -> Dictionary:
	var result := {KIND_EVOLVE: [], KIND_FUSE: []}
	for choice: Dictionary in choices:
		if choice.get("entry", "") == KIND_EVOLVE:
			result[KIND_EVOLVE] = choice.get("skill_ids", []).duplicate()
		elif choice.get("entry", "") == KIND_FUSE:
			result[KIND_FUSE] = choice.get("pairs", []).duplicate(true)
	return result


## The second-pick options for one entry choice: one per evolvable skill, or one
## per offered pair. `names` maps skill id to display name; an unknown id labels
## as the id itself. Each option is `{id, label, ids}`; `id` is a button key and
## is never sent on the wire.
static func options(entry: Dictionary, names: Dictionary) -> Array:
	var result: Array = []
	if entry.get("entry", "") == KIND_EVOLVE:
		for skill_id: String in entry.get("skill_ids", []):
			(
				result
				. append(
					{
						"id": "%s|%s" % [KIND_EVOLVE, skill_id],
						"label": str(names.get(skill_id, skill_id)),
						"ids": [skill_id],
					}
				)
			)
	elif entry.get("entry", "") == KIND_FUSE:
		for pair: Array in entry.get("pairs", []):
			var first := str(pair[0])
			var second := str(pair[1])
			(
				result
				. append(
					{
						"id": "%s|%s|%s" % [KIND_FUSE, first, second],
						"label":
						(
							PAIR_FORMAT
							% [str(names.get(first, first)), str(names.get(second, second))]
						),
						"ids": [first, second],
					}
				)
			)
	return result


static func is_entry(choice: Dictionary) -> bool:
	return choice.get("entry", "") == KIND_EVOLVE or choice.get("entry", "") == KIND_FUSE


static func only_entries(choices: Array) -> bool:
	if choices.is_empty():
		return false
	for choice: Dictionary in choices:
		if not is_entry(choice):
			return false
	return true


## The shape rules a pick must meet before any lookup: an exact kind, Strings
## only (the peer's `ids` is an untyped Array), arity one for evolve, two
## distinct for fuse.
static func well_formed(kind: String, ids: Array) -> bool:
	for id: Variant in ids:
		if typeof(id) != TYPE_STRING or (id as String).is_empty():
			return false
	if kind == KIND_EVOLVE:
		return ids.size() == 1
	if kind == KIND_FUSE:
		return ids.size() == 2 and ids[0] != ids[1]
	return false


## Whether a pick is one the authority listed. `{}` lists nothing. A fuse pair
## must match a listed pair in order, so a reversed pair is refused.
static func is_listed(listed: Dictionary, kind: String, ids: Array) -> bool:
	if kind == KIND_EVOLVE:
		return ids.size() == 1 and listed.get(KIND_EVOLVE, []).has(ids[0])
	if kind == KIND_FUSE:
		for pair: Array in listed.get(KIND_FUSE, []):
			if pair.size() == 2 and pair[0] == ids[0] and pair[1] == ids[1]:
				return true
	return false


## The `offer_choice` payload fragment for one pick, named with the contract
## consts so the one-outcome rule lives in `ContractLinkChecks`' vocabulary.
static func choice_frame(kind: String, ids: Array) -> Dictionary:
	if kind == KIND_EVOLVE:
		return {ContractLinkChecks.OFFER_CHOICE_EVOLVE_ID_FIELD: ids[0]}
	return {ContractLinkChecks.OFFER_CHOICE_FUSE_IDS_FIELD: ids.duplicate()}


## Whether a granted skill is the child the pending entry pick asked for. An
## evolved child ends its lineage with the picked id; a fused child ends it with
## the two parents, elder then younger (fixture 138).
static func grant_completes(entry: Dictionary, skill: Dictionary) -> bool:
	var ids: Array = entry.get("ids", [])
	var lineage: Array = skill.get("lineage", [])
	if entry.get("kind", "") == KIND_EVOLVE:
		return ids.size() == 1 and not lineage.is_empty() and lineage.back() == ids[0]
	if entry.get("kind", "") == KIND_FUSE:
		return (
			ids.size() == 2
			and lineage.size() >= 2
			and lineage[lineage.size() - 2] == ids[0]
			and lineage.back() == ids[1]
		)
	return false


## The one refusal log line for a dropped entry pick. `kind` and `ids` are
## peer-supplied, so they are truncated and escaped.
static func refusal_line(kind: String, ids: Array, sender_id: int) -> String:
	var shown: Array = []
	for id: Variant in ids:
		shown.append(str(id).left(64).c_escape())
	return (
		"entry_pick_refused kind=%s ids=%s sender=%d"
		% [kind.left(16).c_escape(), ",".join(shown), sender_id]
	)
