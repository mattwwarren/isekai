class_name DownedKeepRow
extends RefCounted

## A downed body's keep row (D-KEEP, RFC 0011 (proposed) B1b): the skills a let
## go names, in the order the player named them, and whether it buys one more
## slot. Both surfaces hold one — the downed panel and the touch controls — and
## present it; the rules live here and in `DownedKeep` beside it, so neither
## surface carries one of its own (D-INPUT). Local state only: it reads the
## body's slots entry and its ledger, never waits on the oracle (D-AUTH), and the
## authority checks whatever it sends again in `TurnBasedCombat._let_go`.
##
## The row is shown once the body holds more than one slot or a buy is on offer.
## Shown, it is the only source of the let-go list; hidden, the payer row names
## the keep exactly as it always has (`DownedKeep.named_by_payer`). Nothing here
## names a skill for the body: an empty row is a let go that keeps nothing.
##
## Entries are Dictionaries with both keys always present, like
## `DownedResolver.entry_for`, so a skill whose id is "buy" is never the buy
## toggle and no entry ever equals a payer-row entry (#348).

## The status line both surfaces show while the row is shown, in the plain UI
## register (D-CARD), like `RunSlots.PRICE_LINE`.
const STATUS_LINE := "keeping: %s"
const STATUS_NOTHING := "keeping nothing"

const _KIND := "keep"
const _SKILL_ID := "skill_id"
const _SKILL := "skill"
const _BUY := "buy"

## The named skill ids, in the order they were named.
var ids := PackedStringArray()
## Whether the let go buys one more slot (`held + 1` names, paid from the rest).
var buy := false

var _owned: Array = []
var _held := RunSlots.DEFAULT_HELD
var _unlocked := false
var _price := 0.0
var _offered := false


static func skill_entry(skill_id: String) -> Dictionary:
	return {_KIND: _SKILL, _SKILL_ID: skill_id}


static func buy_entry() -> Dictionary:
	return {_KIND: _BUY, _SKILL_ID: ""}


## Reads `slots` (a `RunSlots` entry, empty for one held, locked) and `owned`
## (the body's ledger entries), then settles the state against them: a hidden row
## names nothing, a buy no longer possible is dropped (R1), a skill no longer
## owned is dropped, and the names past the cap are trimmed. A pure function of
## its inputs and the current names, so calling it every frame never drifts.
func sync(slots: Dictionary, owned: Array) -> void:
	_owned = owned.duplicate()
	_held = int(slots.get(RunSlots.HELD_KEY, RunSlots.DEFAULT_HELD))
	_unlocked = bool(slots.get(RunSlots.UNLOCKED_KEY, false))
	_price = float(slots.get(RunSlots.NEXT_PRICE_KEY, 0.0))
	_offered = DownedKeep.buy_possible(_owned, _held, _unlocked, _price)
	if not shown():
		ids = PackedStringArray()
		buy = false
		return
	if buy and not _offered:
		buy = false
	var kept := PackedStringArray()
	for skill_id: String in ids:
		if _owns(skill_id):
			kept.append(skill_id)
	ids = kept
	_trim()


## `sync` from the same sources the authority reads in `_let_go`: the body's
## slots entry on its run and its ledger. No arena reads as no slots object.
func sync_for(player: PlayerActor) -> void:
	if player == null:
		sync({}, [])
		return
	var arena := Arena.containing(player)
	var slots := (
		{} if arena == null else RunSlots.entry_for(arena.run_state.body_slots, player.actor_id)
	)
	sync(slots, SkillLedger.skills_for(player.actor_id))


func shown() -> bool:
	return _held > 1 or _offered


func reset() -> void:
	ids = PackedStringArray()
	buy = false
	_owned = []
	_held = RunSlots.DEFAULT_HELD
	_unlocked = false
	_price = 0.0
	_offered = false


## The row's entries: every owned skill in the ledger's order, then the buy when
## it is on offer. With `limit` above zero the buy keeps its place and the
## skills past the rest are left off. Empty while hidden.
func entries(limit := 0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not shown():
		return out
	var room := -1
	if limit > 0:
		room = limit - 1 if _offered else limit
	for skill: Dictionary in _owned:
		if room >= 0 and out.size() >= room:
			break
		var skill_id := String(skill.get("id", ""))
		if not skill_id.is_empty():
			out.append(skill_entry(skill_id))
	if _offered:
		out.append(buy_entry())
	return out


func toggle(entry: Dictionary) -> bool:
	if entry == buy_entry():
		return toggle_buy()
	var skill_id := String(entry.get(_SKILL_ID, ""))
	if entry != skill_entry(skill_id):
		return false
	return toggle_skill(skill_id)


## Names `skill_id`, or un-names it when it is already named. A new name needs a
## shown row, a skill the body owns, and room under the cap.
func toggle_skill(skill_id: String) -> bool:
	var index := ids.find(skill_id)
	if index >= 0:
		ids.remove_at(index)
		return true
	if not shown() or skill_id.is_empty() or not _owns(skill_id) or ids.size() >= _cap():
		return false
	ids.append(skill_id)
	return true


## Turns the buy on, which lifts the cap by one, only while it is on offer.
## Turning it off keeps the first `held` names in the order they were named.
func toggle_buy() -> bool:
	if buy:
		buy = false
		_trim()
		return true
	if not _offered:
		return false
	buy = true
	return true


func is_on(entry: Dictionary) -> bool:
	if entry == buy_entry():
		return buy
	return order_of(entry) > 0


## Where `entry` sits in the click order, from 1, or 0 when it is not named.
func order_of(entry: Dictionary) -> int:
	if entry == buy_entry():
		return 0
	return ids.find(String(entry.get(_SKILL_ID, ""))) + 1


## The one display-name lookup shared by both downed surfaces and this row.
## Ledger entries fall back to their id when an older or plain entry has no name.
static func name_for(owned: Array, skill_id: String) -> String:
	for skill: Dictionary in owned:
		if String(skill.get("id", "")) == skill_id:
			return String(skill.get("name", skill_id))
	return skill_id


## The skill's name from the body's ledger, or its id when the ledger names none.
func name_of(entry: Dictionary) -> String:
	var skill_id := String(entry.get(_SKILL_ID, ""))
	return name_for(_owned, skill_id)


func named() -> PackedStringArray:
	return ids.duplicate()


## What the row keeps, by name in click order, or that it keeps nothing. Read
## from the names alone, so a shown row with no skills still says so.
func status_line() -> String:
	if ids.is_empty():
		return STATUS_NOTHING
	var names := PackedStringArray()
	for skill_id: String in ids:
		names.append(name_of(skill_entry(skill_id)))
	return STATUS_LINE % ", ".join(names)


## The list a surface sends with `option`: hidden, what the payer row names;
## shown, the row's names for a let go and nothing for any other option.
func list_for(option: String, payer_skill_id: String) -> PackedStringArray:
	if not shown():
		return DownedKeep.named_by_payer(option, payer_skill_id)
	if option != DownedResolver.LET_GO:
		return PackedStringArray()
	return named()


func bought_for(option: String) -> bool:
	return shown() and buy and option == DownedResolver.LET_GO


## Whether the authority would accept the let go the row would send. A surface
## draws let go disabled, and sends nothing, while this is false: the authority
## refuses silently and the body would sit downed with no feedback.
func can_let_go() -> bool:
	return not shown() or DownedKeep.accepts(ids, _owned, _held, _unlocked, _price, buy)


func price() -> float:
	return _price


func _cap() -> int:
	return _held + (1 if buy else 0)


func _owns(skill_id: String) -> bool:
	for skill: Dictionary in _owned:
		if String(skill.get("id", "")) == skill_id:
			return true
	return false


func _trim() -> void:
	if ids.size() > _cap():
		ids = ids.slice(0, _cap())
