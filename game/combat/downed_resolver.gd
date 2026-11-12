class_name DownedResolver
extends RefCounted

## What one downed panel option costs and whether it lands (D-DOWNED), and what
## each payer the body can choose charges for it (D-SACRIFICE, RFC 0007 B2).
##
## Stateless and built per resolution, like `RedRoll` — every entry point is
## static and takes the `RandomNumberGenerator` it draws from, so
## `TurnBasedCombat` owns the seeding and what each outcome does to the world,
## and this owns only the price and the roll.
##
## Kept apart from `RedRoll` on purpose: D-RED spends mana and D-DOWNED spends
## what the body gives up — the `hp_max` ceiling, a skill's proficiency or a
## scar — two independently tuned systems over different resources.

const STRUGGLE := "struggle"
const AGGRESS := "aggress"
const ESCAPE := "escape"
const CALL_OUT := "call_out"
## The fifth answer (D-DEATH, RFC 0007 B3): the body names one skill it keeps, or
## none, and dies. It pays nothing, so no payer prices it and it never keeps a
## panel open — `can_afford_source` is false for it by design.
const LET_GO := "let_go"
## The contract's closed set, in the contract's order
## (`common.json#/$defs/downed_option`). The number keys and the touch buttons
## are laid out in this order, so key N is always the same option on every
## surface (D-INPUT).
const OPTIONS: Array[String] = [STRUGGLE, AGGRESS, ESCAPE, CALL_OUT, LET_GO]

## The payers a body chooses between (`common.json#/$defs/paid_with`), the
## ceiling first because it is the default.
const SOURCES: Array[String] = [
	ContractLinkChecks.PAID_WITH_DEFAULT,
	ContractLinkChecks.PAID_WITH_SKILL,
	ContractLinkChecks.PAID_WITH_SCAR,
]
## A scar is counted, not measured: every option it pays costs one.
const SCAR_COST := 1.0

const SUCCESS := "success"
const FAIL := "fail"
const AGGRESS_STAND_RNG_TAG := "aggress_stand"


static func aggress_stand_rng_key(actor_id: String, attempt: int) -> String:
	return "%s|%s|%d" % [actor_id, AGGRESS_STAND_RNG_TAG, attempt]


static func is_option(option: String) -> bool:
	return OPTIONS.has(option)


static func is_source(source: String) -> bool:
	return SOURCES.has(source)


## The source picker's one flat list (D-SACRIFICE): the ceiling, a scar, then
## each skill id given, in the order given — every skill the body holds, since
## the same row names what a let go keeps. Whether a named skill can pay is
## `can_afford_source`'s `skill_available`, not membership here. Each entry is an
## `entry_for` pair, so a skill whose id happens to read "scar" stays a skill.
static func source_entries(skill_ids: Array[String]) -> Array[Dictionary]:
	var entries: Array[Dictionary] = [
		entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
		entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	]
	for skill_id: String in skill_ids:
		entries.append(entry_for(ContractLinkChecks.PAID_WITH_SKILL, skill_id))
	return entries


## One `source_entries` entry: the payer (`common.json#/$defs/paid_with`) and,
## for a skill, its bare id — empty for the ceiling and a scar. Both keys are
## always present, so two entries compare equal exactly when they name the same
## payer, and nothing about an id can pass for a payer.
static func entry_for(source: String, skill_id := "") -> Dictionary:
	return {"source": source, "skill_id": skill_id}


## Which payer a `source_entries` entry is.
static func source_of_entry(entry: Dictionary) -> String:
	return String(entry.get("source", ""))


## The bare skill id a `source_entries` entry names, or empty when it is not a
## skill.
static func skill_id_of_entry(entry: Dictionary) -> String:
	return String(entry.get("skill_id", ""))


## What `option` takes off the ceiling. Callers check `is_option` first; an
## unknown name has no price. Let go is free, and has no params field to read.
static func cost_for(option: String, params: DownedPanelParams) -> float:
	if option == LET_GO:
		return 0.0
	return float(params.get("%s_cost" % option))


## What `option` takes off the paying skill's proficiency.
static func skill_cost_for(option: String, params: DownedPanelParams) -> float:
	if option == LET_GO:
		return 0.0
	return float(params.get("%s_skill_cost" % option))


## What `option` costs `source`, in that payer's own units: ceiling HP,
## proficiency points, or a count of scars — the units `panel_resolved.cost`
## reports in.
static func cost_for_source(option: String, source: String, params: DownedPanelParams) -> float:
	match source:
		ContractLinkChecks.PAID_WITH_SKILL:
			return skill_cost_for(option, params)
		ContractLinkChecks.PAID_WITH_SCAR:
			return SCAR_COST
	return cost_for(option, params)


static func can_afford(option: String, hp_max: float, params: DownedPanelParams) -> bool:
	return is_option(option) and cost_for(option, params) <= hp_max


## Whether `source` can pay for `option`. The ceiling must cover the price; a
## skill or a scar pays whenever the body still has one to give, which is the
## caller's to say — any proficiency left pays, and the spend stops at zero.
##
## Always false for let go: it is not paid for, so it can never be the answer
## that keeps a panel open (D-DEATH) — `can_afford_any` asks only whether one of
## the four paid options is still reachable.
##
## Aggress is aimed back at whoever downed the body, so it is also false when
## `downer_targetable` says nobody is left to hit (RFC 0015 D2). That is the
## caller's to say, from `GameOverFlow.living_downer`; omitted, it reads true,
## the answer every caller got before the gate.
static func can_afford_source(
	option: String,
	source: String,
	hp_max: float,
	params: DownedPanelParams,
	skill_available: bool = false,
	scar_available: bool = false,
	downer_targetable: bool = true,
) -> bool:
	if not is_option(option) or option == LET_GO:
		return false
	if option == AGGRESS and not downer_targetable:
		return false
	match source:
		ContractLinkChecks.PAID_WITH_DEFAULT:
			return can_afford(option, hp_max, params)
		ContractLinkChecks.PAID_WITH_SKILL:
			return skill_available
		ContractLinkChecks.PAID_WITH_SCAR:
			return scar_available
	return false


## Whether any payer can cover `option`.
static func can_afford_any_source(
	option: String,
	hp_max: float,
	params: DownedPanelParams,
	skill_available: bool = false,
	scar_available: bool = false,
	downer_targetable: bool = true,
) -> bool:
	for source: String in SOURCES:
		if can_afford_source(
			option, source, hp_max, params, skill_available, scar_available, downer_targetable
		):
			return true
	return false


## Whether any option is payable by any payer. False is D-DEATH's trigger: the
## authority never opens a panel with no available answer. A body whose downer is
## gone has lost aggress as an answer, so it can fall through on that alone.
static func can_afford_any(
	hp_max: float,
	params: DownedPanelParams,
	skill_available: bool = false,
	scar_available: bool = false,
	downer_targetable: bool = true,
) -> bool:
	for option: String in OPTIONS:
		if can_afford_any_source(
			option, hp_max, params, skill_available, scar_available, downer_targetable
		):
			return true
	return false


## Struggle's chance after D-RATCHET (RFC 0007 B4): each downing at or past
## ratchet_engage_at lowers struggle_chance by ratchet_step, never below
## ratchet_floor. downing_ordinal is 1 on a body's first downing this run.
static func struggle_chance_for(downing_ordinal: int, params: DownedPanelParams) -> float:
	var engaged_steps := maxi(0, downing_ordinal - params.ratchet_engage_at + 1)
	var lowered := params.struggle_chance - float(engaged_steps) * params.ratchet_step
	return maxf(params.ratchet_floor, lowered)


## Every downing costs will on its own, rising by downing_will_cost_step per
## downing past the first and never past downing_will_cost_cap (D-RATCHET,
## RFC 0007 settle-on-review 6, #376) -- no verb involved, unlike every other
## will cost in the game.
static func downing_will_cost_for(downing_ordinal: int, params: DownedPanelParams) -> float:
	var steps := maxi(0, downing_ordinal - 1)
	var raw := params.downing_will_cost_base + float(steps) * params.downing_will_cost_step
	return minf(params.downing_will_cost_cap, raw)


## The odds a downing's own will cost hijacks the body instead of killing it,
## once it empties the will bar (D-RATCHET). Configured flat, unlike
## struggle's ratchet -- the ordinal already shaped the will cost that got here.
static func hijack_chance_for(params: DownedPanelParams) -> float:
	return params.downing_break_hijack_chance


## The death-vs-hijack roll itself, drawn from the caller's own seeded stream
## (D-RATCHET) -- the same "caller owns the RNG, this owns the odds" split
## every other roll here keeps.
static func rolls_hijack(rng: RandomNumberGenerator, params: DownedPanelParams) -> bool:
	return rng.randf() < hijack_chance_for(params)


## The death-stand roll after a landed aggress kills the body's downer
## (D-STAND, RFC 0015). Caller owns the RNG, this owns the odds. A ceiling spent
## to zero cannot stand, the same rule `ends_downed` applies to struggle.
static func rolls_aggress_stand(rng: RandomNumberGenerator, params: DownedPanelParams) -> bool:
	return rng.randf() < params.aggress_stand_chance


## The HP a body stood up by an aggress kill gets: `share` of the ceiling it
## has now, capped at that ceiling (D-STAND, RFC 0015). Zero means no stand.
static func aggress_stand_hp_for(hp_max: float, params: DownedPanelParams) -> float:
	return minf(hp_max, hp_max * params.aggress_stand_share)


## The odds `option` lands. Call out is never rolled — its landing is the
## caller's own `ember_paid` decision, not a chance (D-EMBER). Struggle alone
## is ratcheted by `downing_ordinal` (D-RATCHET, RFC 0007 B4).
static func chance_for(
	option: String, params: DownedPanelParams, downing_ordinal: int = 1
) -> float:
	if option == CALL_OUT:
		return 0.0
	if option == STRUGGLE:
		return struggle_chance_for(downing_ordinal, params)
	return float(params.get("%s_chance" % option))


## `{"outcome": String, "cost": float, "hp_max": float, "ends_downed": bool}`,
## where `cost` is in `source`'s own units and `hp_max` is the ceiling after the
## spend. A stable seam: later tickets (turn order answering a call-out) build on
## this shape.
##
## Only a ceiling payment is taken off `hp_max` here. A skill payment leaves the
## ceiling alone, and a scar's cut is the caller's to apply through `RunState`
## before this call, so `hp_max` already carries it.
##
## Call out consumes no draw whether or not an ember pays it, the same "no draw
## for a roll that cannot land" rule `RedRoll.rolls_onset` keeps, so a replay's
## later draws do not shift with `ember_paid`. Its landing is the caller's own
## decision (`ember_paid`, D-EMBER), never a roll. A struggle or call-out that
## lands on a ceiling spent to zero cannot stand the body up — there is no HP
## left to stand with.
static func resolve(
	option: String,
	hp_max: float,
	params: DownedPanelParams,
	rng: RandomNumberGenerator,
	ember_paid: bool = false,
	source: String = ContractLinkChecks.PAID_WITH_DEFAULT,
	downing_ordinal: int = 1,
) -> Dictionary:
	var cost := cost_for_source(option, source, params)
	var after := hp_max
	if source == ContractLinkChecks.PAID_WITH_DEFAULT:
		after = maxf(0.0, hp_max - cost)
	var landed := (
		ember_paid
		if option == CALL_OUT
		else rng.randf() < chance_for(option, params, downing_ordinal)
	)
	return {
		"outcome": SUCCESS if landed else FAIL,
		"cost": cost,
		"hp_max": after,
		"ends_downed": (option == STRUGGLE or option == CALL_OUT) and landed and after > 0.0,
	}
