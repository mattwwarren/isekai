class_name RecordRumors
extends RefCounted

## The offline mirror's record rumors (RFC 0010 D-MEMORY, B3): the previous wiped run, as
## `LocalRecord` remembers it, appended to a floor's pool as `about: player`
## rumors. The twin of the oracle's `mint_record_rumors`
## (`oracle/isekai_oracle/floors/rumors.py`): the same strings under the same
## names, the same ids, the same slot order, and deaths read only from the
## floor's own entry. `test_offline_record_parity.py` holds the strings and caps
## to the oracle's.
##
## Applied by `FloorLoader` to bundled and generated documents alike, after
## either is read and before it is validated. At rotation zero the document is
## returned untouched, byte for byte. The rotation is stamped even on floors
## without a lost persona, which carry no new record rumors (RFC 0019 A3).
## Offline mints four of the six strings:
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
## The offline mirror keeps this many rumors in the carrier's pocket at most.
const PERSONA_RUMOR_CAP := 2

const _SLOT_DEATH := "death"
const _SLOT_RITE := "rite"
const _SLOT_DEPTH := "depth"


## Stamps the rotation on a copy of `doc` and mints only what its lost persona can carry.
## Keeps the base pool and continues its ids as `rumor:{floor}:{index}`.
static func overlay(doc: Dictionary, record: LocalRecord) -> Dictionary:
	if record == null or record.rotation <= 0:
		return doc
	var out := doc.duplicate(true)
	out["rotation"] = record.rotation
	var carrier := _lost_on_floor(out.get("personas"))
	if carrier.is_empty():
		return out
	var pool: Array = out.get("rumors", [])
	var held: Array = carrier["rumors"]
	var room := mini(RUMOR_COUNT_MAX - pool.size(), PERSONA_RUMOR_CAP - held.size())
	if room <= 0:
		return out
	var floor := int(out.get("floor", 0))
	for slot: Dictionary in _candidates(record.previous, floor).slice(0, room):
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
		if not held.has(rumor_id):
			held.append(rumor_id)
	out["rumors"] = pool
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


## Offline floors may carry a lost persona in their document but never create one here.
static func _lost_on_floor(personas: Variant) -> Dictionary:
	if personas is Array:
		for entry: Variant in personas:
			if not entry is Dictionary:
				continue
			if (
				entry.get("kind") == "lost"
				and entry.get("retired") != true
				and entry.get("rumors") is Array
			):
				return entry
	return {}
