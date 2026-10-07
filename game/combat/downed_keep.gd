class_name DownedKeep
extends RefCounted

## What a let go may keep (D-DEATH, RFC 0011 (proposed) B1a): the list of skills
## a dying body names, checked against its slots — how many it holds, whether it
## may buy one more, and what that costs, paid from the skills it does not name.
##
## Static and value-taking, like `DownedResolver` beside it and `RunSlots`:
## `TurnBasedCombat._let_go` reads the body's `slots` entry and ledger and hands
## them over, so this never touches `RunState` and owns only the rules. Whether
## each named skill is the body's own is `PlayerActor.can_keep_skills`, checked
## after these.

## The contract's own cap on `kept_skills`, whatever the slots say.
const MAX_KEPT := ContractLinkChecks.MAX_KEPT_SKILLS
## A body holding this many may not buy another (the contract's reading of
## `next_price`).
const SOFT_MAX_HELD := RunSlots.SOFT_MAX_HELD


## Whether `named` is a keep the authority honours. The cap comes first, before
## any other work, then repeats. Unbought, a body names at most the `held` it
## has. Bought, it names exactly one more, buying must be `unlocked`, `held` must
## be under the soft maximum, and the skills it leaves unnamed in `owned` (ledger
## entries) must sum to `next_price`. An empty list unbought keeps nothing.
static func accepts(
	named: PackedStringArray,
	owned: Array,
	held: int,
	unlocked: bool,
	next_price: float,
	bought: bool,
) -> bool:
	if named.size() > MAX_KEPT:
		return false
	for index: int in named.size():
		if named.find(named[index], index + 1) >= 0:
			return false
	if not bought:
		return named.size() <= held
	return (
		unlocked
		and held < SOFT_MAX_HELD
		and named.size() == held + 1
		and unnamed_proficiency(named, owned) >= next_price
	)


## Whether any keep could buy one more slot (RFC 0011 (proposed) B1b): buying
## must mean something (`RunSlots.price_shown`), the body must own more skills
## than it holds, and the best case — every skill but the `held + 1` least
## proficient left unnamed — must cover `next_price`. A surface offers the buy
## only when this holds: asked of an empty selection instead, it would offer
## buys no selection can satisfy. True exactly when some `held + 1` names make
## `accepts(..., true)` true.
static func buy_possible(owned: Array, held: int, unlocked: bool, next_price: float) -> bool:
	if not RunSlots.price_shown({RunSlots.UNLOCKED_KEY: unlocked, RunSlots.HELD_KEY: held}):
		return false
	if owned.size() <= held:
		return false
	var proficiencies: Array[float] = []
	for entry: Dictionary in owned:
		proficiencies.append(maxf(0.0, float(entry.get("proficiency", 0.0))))
	proficiencies.sort()
	var best := 0.0
	for index: int in range(held + 1, proficiencies.size()):
		best += proficiencies[index]
	return best >= next_price


## What a buy is paid from: the proficiency of every skill in `owned` that
## `named` leaves out. A negative or missing proficiency counts as nothing.
static func unnamed_proficiency(named: PackedStringArray, owned: Array) -> float:
	var total := 0.0
	for entry: Dictionary in owned:
		if named.has(String(entry.get("id", ""))):
			continue
		total += maxf(0.0, float(entry.get("proficiency", 0.0)))
	return total


## The list a surface sends for the option it asks with while its keep row is
## hidden (`DownedKeepRow.list_for`): a let go names the skill parked on the
## payer row, and every other option names nothing.
static func named_by_payer(option: String, skill_id: String) -> PackedStringArray:
	if option != DownedResolver.LET_GO or skill_id.is_empty():
		return PackedStringArray()
	return PackedStringArray([skill_id])
