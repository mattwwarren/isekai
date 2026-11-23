class_name RunSlots
extends RefCounted

## A body's skill slots (RFC 0011 B2): how many skills it keeps
## through a death, whether it may buy one more, and what that costs. The oracle
## owns the numbers and sends them as a refresh's `slots` for one body; the
## authority stores them on `RunState.body_slots` (`actor_id -> entry`), which
## owns the run snapshot, so a joining peer's build screen reads its own body's
## entry from the same sync every other per-body run dictionary rides (D-JOIN,
## D-BODY). This holds only the rules, like `RunBottom`, and is static like
## `DownedResolver`: every entry point takes the dictionary it reads or writes.
##
## Absent means one held, locked: the default before any `slots` object
## arrives (offline, or an oracle before A2), and after a death that keeps
## nothing, which ends the body and its slots with it. The game never offers a
## buy here; the authority accepts one only through `DownedKeep`, and never
## writes the entry for it: the oracle's next `slots` does.

const HELD_KEY := ContractLinkChecks.SLOTS_HELD_FIELD
const UNLOCKED_KEY := ContractLinkChecks.SLOTS_UNLOCKED_FIELD
const NEXT_PRICE_KEY := ContractLinkChecks.SLOTS_NEXT_PRICE_FIELD
## A body starts with one slot.
const DEFAULT_HELD := 1
## The contract's own reading of `next_price`: meaningful only while `held` is
## below this. The price itself is tuning, owned by the oracle, not contract.
const SOFT_MAX_HELD := 5
## The build screen's copy, in the plain register (not the world's voice). A
## capacity ("can keep"), not a past event: `held` is how many skills the body
## may keep if it dies. One form per number, like `StatusReadout.states_text`.
const HELD_LINE_ONE := "If you die, you can keep %d skill"
const HELD_LINE_MANY := "If you die, you can keep %d skills"
const PRICE_LINE := "One more costs %.0f proficiency, taken from the skills you do not keep"


## Stores a typed copy of `slots` for `actor_id`. JSON hands every number over
## as a float, so the entry is normalised before it is compared. Returns true
## when the stored entry changed, false when an identical one was already there.
static func store(by_actor: Dictionary, actor_id: String, slots: Dictionary) -> bool:
	var entry := {
		HELD_KEY: maxi(DEFAULT_HELD, int(slots.get(HELD_KEY, DEFAULT_HELD))),
		UNLOCKED_KEY: bool(slots.get(UNLOCKED_KEY, false)),
		NEXT_PRICE_KEY: maxf(0.0, float(slots.get(NEXT_PRICE_KEY, 0.0))),
	}
	if has_entry(by_actor, actor_id) and _entry(by_actor, actor_id) == entry:
		return false
	by_actor[actor_id] = entry
	return true


## A body that ends ends its slots: back to absent, one held, locked.
static func clear(by_actor: Dictionary, actor_id: String) -> void:
	by_actor.erase(actor_id)


static func has_entry(by_actor: Dictionary, actor_id: String) -> bool:
	return by_actor.get(actor_id) is Dictionary


## `actor_id`'s entry for a surface to read (RFC 0011 B1b): empty when
## absent (one held, locked), else a copy, so a surface can never write the
## stored entry.
static func entry_for(by_actor: Dictionary, actor_id: String) -> Dictionary:
	return _entry(by_actor, actor_id).duplicate()


static func held_for(by_actor: Dictionary, actor_id: String) -> int:
	return int(_entry(by_actor, actor_id).get(HELD_KEY, DEFAULT_HELD))


static func unlocked_for(by_actor: Dictionary, actor_id: String) -> bool:
	return bool(_entry(by_actor, actor_id).get(UNLOCKED_KEY, false))


static func next_price_for(by_actor: Dictionary, actor_id: String) -> float:
	return float(_entry(by_actor, actor_id).get(NEXT_PRICE_KEY, 0.0))


## Whether `entry`'s next price means anything: only once buying is unlocked and
## the body holds fewer than `SOFT_MAX_HELD` (the contract's description, R1).
static func price_shown(entry: Dictionary) -> bool:
	return (
		bool(entry.get(UNLOCKED_KEY, false))
		and int(entry.get(HELD_KEY, DEFAULT_HELD)) < SOFT_MAX_HELD
	)


## The held-slot line for `held`: "skill" at one, "skills" otherwise.
static func held_line(held: int) -> String:
	return (HELD_LINE_ONE if held == 1 else HELD_LINE_MANY) % held


## The build screen's lines for one body: none before a `slots` object arrives,
## else the held count and, when `price_shown`, the next price.
static func build_lines(by_actor: Dictionary, actor_id: String) -> Array[String]:
	var lines: Array[String] = []
	if not has_entry(by_actor, actor_id):
		return lines
	var entry := _entry(by_actor, actor_id)
	lines.append(held_line(int(entry.get(HELD_KEY, DEFAULT_HELD))))
	if price_shown(entry):
		lines.append(PRICE_LINE % float(entry.get(NEXT_PRICE_KEY, 0.0)))
	return lines


static func _entry(by_actor: Dictionary, actor_id: String) -> Dictionary:
	var entry: Variant = by_actor.get(actor_id)
	return entry as Dictionary if entry is Dictionary else {}
