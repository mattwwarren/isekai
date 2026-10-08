class_name RecordRumors
extends RefCounted

## The offline mirror's record rumors (RFC 0010 D-MEMORY (proposed;
## ARCHITECTURE.md entry pending #538), B3): the previous wiped run, as
## `LocalRecord` remembers it, appended to a floor's pool as `about: player`
## rumors. The twin of the oracle's `mint_record_rumors`
## (`oracle/isekai_oracle/floors/rumors.py`): the same strings under the same
## names, the same ids, the same slot order, and deaths read only from the
## floor's own entry. `test_offline_record_parity.py` holds the strings and caps
## to the oracle's.
##
## Applied by `FloorLoader` to bundled and generated documents alike, after
## either is read and before it is validated. At rotation zero the document is
## returned untouched, byte for byte. Offline mints four of the six strings:
## Depth, Rite, and a death either unsaid (a player landed a blow) or unblamed.
## Blamed and Bravest need a persona killer and a bravest, which the offline
## record never holds.
##
## The Rite is picked from the sorted names on a string hash keyed by the
## rumor's id, not Python's `random.Random`, so parity is identical strings and
## ids rather than an identical pick.

## The operator's wording, byte for byte as `rumors.py` has it.
const RECORD_TEMPLATE_DEPTH := "The last descender got as far as floor {n}"
const RECORD_TEMPLATE_RITE := "The ones below named the last descender {rite}"
const RECORD_TEMPLATE_DEATH_BLAMED := "{victim} died on floor {n}, and {killer} is blamed"
const RECORD_TEMPLATE_DEATH_UNSAID := "{victim} died on floor {n}, and nobody has said who"
const RECORD_TEMPLATE_DEATH_UNBLAMED := "{victim} died on floor {n}"
const RECORD_TEMPLATE_BRAVEST_BESTED := "{name}, the bravest on floor {n}, was bested"

## Every record rumor's subject: the record's own label, never an actor id.
const PLAYER_SUBJECT := "player"
const RECORD_ABOUT := "player"
## The key the Rite pick hashes, with the floor and the rumor's id.
const RECORD_RITE_KIND := "record-rite"
## A pool never grows past this (`curves.RUMOR_COUNT_MAX`).
const RUMOR_COUNT_MAX := 6
## A persona holds at most this many rumors in all (`MAX_RUMORS_PER_PERSONA`).
const PERSONA_RUMOR_CAP := 2

const _SLOT_DEATH := "death"
const _SLOT_RITE := "rite"
const _SLOT_DEPTH := "depth"


## `doc` with `record`'s rumors appended, or `doc` itself when there is nothing
## to remember (no record, or rotation zero). Never edits `doc`. The base pool is
## kept whole and the new ids continue after it, `rumor:{floor}:{index}`, up to
## `RUMOR_COUNT_MAX` in all.
static func overlay(doc: Dictionary, record: LocalRecord) -> Dictionary:
	if record == null or record.rotation <= 0:
		return doc
	var out := doc.duplicate(true)
	out["rotation"] = record.rotation
	var floor := int(out.get("floor", 0))
	var pool: Array = out.get("rumors", [])
	var candidates := _candidates(record.previous, floor)
	var minted := mini(candidates.size(), maxi(0, RUMOR_COUNT_MAX - pool.size()))
	var added: Array[String] = []
	for slot: Dictionary in candidates.slice(0, minted):
		var rumor_id := "rumor:%d:%d" % [floor, pool.size()]
		(
			pool
			. append(
				{
					"id": rumor_id,
					"about": RECORD_ABOUT,
					"subject": PLAYER_SUBJECT,
					"text": _text(slot, floor, rumor_id),
				}
			)
		)
		added.append(rumor_id)
	out["rumors"] = pool
	_attach(out.get("personas", []), added)
	return out


## What the record could say on `floor`, highest priority first, as
## `_record_candidates` orders it: the first death on this floor, one Rite, the
## depth, then the floor's remaining deaths. Deaths come from this floor's own
## entry and no other, sorted by persona id.
static func _candidates(previous: Dictionary, floor: int) -> Array[Dictionary]:
	var deaths: Array[Dictionary] = []
	var entry: Variant = (previous.get("floors", {}) as Dictionary).get(str(floor))
	var killed: Dictionary = (entry as Dictionary).get("killed", {}) if entry is Dictionary else {}
	var ids := killed.keys()
	ids.sort()
	for persona_id: Variant in ids:
		var death: Dictionary = killed[persona_id]
		deaths.append(
			{"slot": _SLOT_DEATH, "victim": death["name"], "killers": death.get("killers", [])}
		)
	var slots: Array[Dictionary] = []
	slots.append_array(deaths.slice(0, 1))
	var rites: Array = previous.get("rites", [])
	if not rites.is_empty():
		slots.append({"slot": _SLOT_RITE, "rites": rites})
	slots.append({"slot": _SLOT_DEPTH, "deepest": int(previous.get("deepest", 0))})
	slots.append_array(deaths.slice(1))
	return slots


static func _text(slot: Dictionary, floor: int, rumor_id: String) -> String:
	match slot["slot"]:
		_SLOT_DEATH:
			var killers: Array = slot["killers"]
			var template := (
				RECORD_TEMPLATE_DEATH_UNSAID
				if killers.has(LocalRecord.KILLER_PLAYER)
				else RECORD_TEMPLATE_DEATH_UNBLAMED
			)
			return template.format({"victim": slot["victim"], "n": floor})
		_SLOT_RITE:
			var names: Array = (slot["rites"] as Array).duplicate()
			names.sort()
			var key := "%s:%d:%s" % [RECORD_RITE_KIND, floor, rumor_id]
			var pick: String = names[LocalFloorGenerator.seed_for_world(key) % names.size()]
			return RECORD_TEMPLATE_RITE.format({"rite": pick})
	var deepest := clampi(int(slot["deepest"]), 0, LocalRecord.DEEPEST_MAX)
	return RECORD_TEMPLATE_DEPTH.format({"n": deepest})


## Hands the added rumors to the floor's personas, so one can be told (the only
## way a rumor is reached). One cursor over `added` walks the personas in
## document order; each persona takes at most one try per added id, skips an id
## it already holds, and stops at `PERSONA_RUMOR_CAP` held in all.
static func _attach(personas: Array, added: Array[String]) -> void:
	if added.is_empty():
		return
	var cursor := 0
	for entry: Variant in personas:
		if not entry is Dictionary:
			continue
		var persona: Dictionary = entry
		var held: Array = persona.get("rumors", [])
		var tries := 0
		while held.size() < PERSONA_RUMOR_CAP and tries < added.size():
			var rumor_id := added[cursor % added.size()]
			cursor += 1
			tries += 1
			if not held.has(rumor_id):
				held.append(rumor_id)
		persona["rumors"] = held
