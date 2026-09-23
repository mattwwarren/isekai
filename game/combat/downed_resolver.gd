class_name DownedResolver
extends RefCounted

## What one downed panel option costs and whether it lands (D-DOWNED).
##
## Stateless and built per resolution, like `RedRoll` — every entry point is
## static and takes the `RandomNumberGenerator` it draws from, so
## `TurnBasedCombat` owns the seeding and what each outcome does to the world,
## and this owns only the price and the roll.
##
## Kept apart from `RedRoll` on purpose: D-RED spends mana and D-DOWNED spends the
## `hp_max` ceiling, two independently tuned systems over different resources.

const STRUGGLE := "struggle"
const AGGRESS := "aggress"
const ESCAPE := "escape"
const CALL_OUT := "call_out"
## The contract's closed set, in the contract's order
## (`common.json#/$defs/downed_option`). The number keys and the touch buttons
## are laid out in this order, so key N is always the same option on every
## surface (D-INPUT).
const OPTIONS: Array[String] = [STRUGGLE, AGGRESS, ESCAPE, CALL_OUT]

const SUCCESS := "success"
const FAIL := "fail"


static func is_option(option: String) -> bool:
	return OPTIONS.has(option)


## What `option` takes off the ceiling. Callers check `is_option` first; an
## unknown name has no price.
static func cost_for(option: String, params: DownedPanelParams) -> float:
	return float(params.get("%s_cost" % option))


static func can_afford(option: String, hp_max: float, params: DownedPanelParams) -> bool:
	return is_option(option) and cost_for(option, params) <= hp_max


## Whether any option is payable at `hp_max`. False is D-DEATH's trigger: the
## authority never opens a panel with no available answer.
static func can_afford_any(hp_max: float, params: DownedPanelParams) -> bool:
	for option: String in OPTIONS:
		if can_afford(option, hp_max, params):
			return true
	return false


## The odds `option` lands. Call out is never rolled — its landing is the
## caller's own `ember_paid` decision, not a chance (D-EMBER).
static func chance_for(option: String, params: DownedPanelParams) -> float:
	if option == CALL_OUT:
		return 0.0
	return float(params.get("%s_chance" % option))


## `{"outcome": String, "cost": float, "hp_max": float, "ends_downed": bool}`,
## where `hp_max` is the ceiling after the spend. A stable seam: later tickets
## (turn order answering a call-out) build on this shape.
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
	ember_paid: bool = false
) -> Dictionary:
	var cost := cost_for(option, params)
	var after := maxf(0.0, hp_max - cost)
	var landed := ember_paid if option == CALL_OUT else rng.randf() < chance_for(option, params)
	return {
		"outcome": SUCCESS if landed else FAIL,
		"cost": cost,
		"hp_max": after,
		"ends_downed": (option == STRUGGLE or option == CALL_OUT) and landed and after > 0.0,
	}
