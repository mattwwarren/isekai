class_name SkillRowReadout
extends RefCounted

## The arithmetic and copy behind the skill row (RFC 0018 H3, #1087): which skills show, their
## cost text, whether the body can carry each one, the reason a dim one cannot fire, and the
## header. Static and pure, shaped like `PoolReadout`, so the suite pins it without a scene.
##
## The list is the one the interpreter fires from (`EffectInterpreter.select_fired`): the armed
## set in armed order, or every held skill for a body with no hand (`ArmedHand.fireable`). The
## row never runs trigger matching; it lists what can fire, not what will fire next press.

const HEADER := "Skills"
const MORE_TEXT := "Skills +%d"
const FREE_TEXT := "free"
const REASON_TEXT := "%s needs %s mana and you have %d."
const COST_CHIP := "SkillCostChip"


## The skills the row lists for `actor`, as `EffectInterpreter.select_fired` reads them. A body
## the interpreter never applies skills to (an enemy, an NPC) lists none.
static func entries(actor: Actor) -> Array:
	if actor == null or not EffectInterpreter.may_apply_skills(actor.actor_id):
		return []
	return ArmedHand.fireable(actor, SkillLedger.skills_for(actor.actor_id))


## The mana a skill costs, as the interpreter gates it (`_mana_cost`).
static func cost_of(skill: Dictionary) -> float:
	return EffectInterpreter._mana_cost(skill)


## A costed skill shows its number; a free one shows `FREE_TEXT`.
static func cost_text(skill: Dictionary) -> String:
	var cost := cost_of(skill)
	return FREE_TEXT if cost <= 0.0 else EffectsSummary._number(cost)


## True when the body's mana can carry the skill on its own. A free skill is always carried, so it
## is never dim (the interpreter never gates it off either). The test is `>=`, as `can_spend` is.
static func affordable(cost: float, mana_current: float) -> bool:
	return cost <= 0.0 or mana_current >= cost


## The line a dim skill shows when someone asks why it cannot fire.
static func reason(skill: Dictionary, mana_current: float) -> String:
	return (
		REASON_TEXT
		% [
			str(skill.get("name", "")),
			EffectsSummary._number(cost_of(skill)),
			PoolReadout.shown_current(mana_current),
		]
	)


## The ids of the last `fresh` fired skills in the replicated ring, oldest first. A count past the
## ring is the whole ring; zero or less is nothing.
static func fresh_ids(ring: PackedStringArray, fresh: int) -> Array:
	if fresh <= 0 or ring.is_empty():
		return []
	var take := mini(fresh, ring.size())
	return Array(ring.slice(ring.size() - take))


## The header: the caption, and past the display cap the count that does not fit.
static func header_text(count: int) -> String:
	if count <= UITokens.SKILL_ROW_MAX_SHOWN:
		return HEADER
	return MORE_TEXT % (count - UITokens.SKILL_ROW_MAX_SHOWN)
