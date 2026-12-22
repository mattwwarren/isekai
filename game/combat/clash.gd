class_name Clash
extends RefCounted

## The odds that a struck body reacts, and the draw of one reaction (RFC 0020
## S1). D-CLASH and D-ODDS are that RFC's proposals, not yet in
## `ARCHITECTURE.md`. Nothing calls this module yet.
##
## Stateless, like `RedRoll`: every entry point is static, and the caller owns
## the `RandomNumberGenerator` and its seed (D-WALL).
##
## D-ODDS: a chance is a base rate times twice the gap curve, held to `CEILING`.
## Twice the gap is exactly 1.0 between equals, so a base rate is the chance
## between equals.
##
## S2 moves `PAIRS` into a contract table with golden vectors, and A2 writes the
## oracle's twin (D-SPLIT).

const NONE := "none"
const DODGE := VerbParams.DODGE
const BLOCK := VerbParams.BLOCK
const COUNTER := "counter"
## The draw order over one sample; `NONE` takes the remainder.
const REACTIONS: Array[String] = [DODGE, BLOCK, COUNTER]

## Not `Attack.OPPOSITION_FACTOR`: that is damage tuning (D-OPPOSE), and a
## retune of it must not move what a base rate means here.
const GAP_FACTOR := 2.0
## The most any one reaction's chance can be. No row below reaches it; it guards
## a retune.
const CEILING := 0.9

## reaction -> [the target's attribute, the striker's attribute]
const PAIRS := {
	DODGE: [ActorAttributes.DEX, ActorAttributes.DEX],
	BLOCK: [ActorAttributes.CON, ActorAttributes.STR],
	COUNTER: [ActorAttributes.STR, ActorAttributes.DEX],
}

## Each archetype's chances between equals. Starting values, retuned from E1's
## report. A row sums to at most 0.5: the gap at most doubles it, so the chances
## never sum past 1.0 and need no normalising, which would let a stronger target
## lose a chance.
const BASE_RATES := {
	"husk": {DODGE: 0.03, BLOCK: 0.05, COUNTER: 0.07},
	"pikeman": {DODGE: 0.03, BLOCK: 0.08, COUNTER: 0.04},
	"censer-bearer": {DODGE: 0.04, BLOCK: 0.07, COUNTER: 0.04},
	"kennel-hound": {DODGE: 0.08, BLOCK: 0.02, COUNTER: 0.05},
	"stitched-choir": {DODGE: 0.07, BLOCK: 0.03, COUNTER: 0.05},
	"lamp-thief": {DODGE: 0.09, BLOCK: 0.02, COUNTER: 0.04},
	"the-bravest": {DODGE: 0.09, BLOCK: 0.09, COUNTER: 0.12},
	"the-warden": {DODGE: 0.08, BLOCK: 0.22, COUNTER: 0.15},
	"the-choirmaster": {DODGE: 0.20, BLOCK: 0.10, COUNTER: 0.15},
	"the-first-descender": {DODGE: 0.13, BLOCK: 0.12, COUNTER: 0.20},
	"the-kennel-master": {DODGE: 0.22, BLOCK: 0.08, COUNTER: 0.15},
}
## For a body with no row of its own, such as an NPC.
const DEFAULT_BASE_RATES := {DODGE: 0.05, BLOCK: 0.05, COUNTER: 0.05}


## `archetype`'s row, or the default, as a copy the caller may edit.
static func base_rates(archetype: String) -> Dictionary:
	return BASE_RATES.get(archetype, DEFAULT_BASE_RATES).duplicate()


## One reaction's chance, in [0, `CEILING`]. The factor comes first, so it is
## exactly `base_rate` between equals. A non-finite base rate is reported and
## never reacts; a non-finite attribute reads as equals (`GapCurve.gap`).
static func chance(base_rate: float, target_value: float, striker_value: float) -> float:
	if not is_finite(base_rate):
		push_error("clash: chance needs a finite base rate, got %s" % base_rate)
		return 0.0
	var factor := GAP_FACTOR * GapCurve.gap(target_value, striker_value)
	return clampf(base_rate * factor, 0.0, CEILING)


## `{dodge, block, counter, none}` for `striker`'s blow on `target`, summing to
## 1.0. Attributes are read live, so a timed modifier moves the odds.
static func chances(archetype: String, target: Actor, striker: Actor) -> Dictionary:
	var rates := base_rates(archetype)
	var odds := {}
	var total := 0.0
	for reaction: String in REACTIONS:
		var pair: Array = PAIRS[reaction]
		var odd := chance(
			float(rates[reaction]),
			ActorAttributes.effective(target, pair[0]),
			ActorAttributes.effective(striker, pair[1])
		)
		odds[reaction] = odd
		total += odd
	odds[NONE] = 1.0 - total
	return odds


## The outcome `sample` in [0, 1] lands on, walking `REACTIONS` in order. A
## reaction `odds` does not name has no chance, and `odds[NONE]` is not read:
## none is whatever the reactions leave.
static func pick(odds: Dictionary, sample: float) -> String:
	var total := 0.0
	for reaction: String in REACTIONS:
		total += float(odds.get(reaction, 0.0))
		if sample < total:
			return reaction
	return NONE


## One reaction drawn from `rng`. Always consumes exactly one sample, so the
## stream position never depends on the odds.
static func draw(odds: Dictionary, rng: RandomNumberGenerator) -> String:
	return pick(odds, rng.randf())
