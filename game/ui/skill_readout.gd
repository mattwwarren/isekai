class_name SkillReadout
extends RefCounted

## How a held skill reads on screen (#782): its displayed percent, its Build row,
## the line that floats when it fires, and the notices a change to it earns.
##
## Purely presentational, like `EffectsSummary`, whose `summarize_skill` is the
## effects text here so a row, a fire line and a level-up card read a skill the
## same way. Every string is a number or a name taken from the ledger or a grant
## filled into a fixed template below: nothing here is generated (D-GEN), and it
## is the game speaking on its own screen (D-CARD).
##
## Evolution is the oracle's (D-PREDICT). The game only reads it back. An
## evolution reaches the ledger as an ordinary grant of a child whose last
## `lineage` id is the parent, and the parent is kept. A fuse (RFC 0015 B6) is a
## grant whose last two `lineage` ids are both parents, elder then younger, and
## it retires both. So the names here say "reached", "evolved into" and "fused
## into", and decide nothing.

## The width of one proficiency step: a notice fires at 25, 50, 75 and 100.
const STEP_PERCENT := 25
const MAX_STEP := 4
## A presentation echo of the oracle's `EVOLUTION_THRESHOLD = 75.0`
## (`oracle/isekai_oracle/domain/skill_progress.py`). The oracle is the source of
## what 75 means; if the two drift, that is a contract question, not a fix here.
const EVOLVE_READY_PERCENT := 75
const PERCENT_TEXT := "%d%%"
## The skill's name, then the step's band boundary (not the exact new percent,
## which the Build row shows): "Tide Step reached 50%".
const STEP_NOTICE := "%s reached %d%%"
## In place of `STEP_NOTICE` when the highest step reached is the
## `EVOLVE_READY_PERCENT` one and the skill has not evolved yet.
const EVOLVE_READY_NOTICE := "%s reached %d%% and can now evolve"
## The parent's name, then the child's: "Tide Step evolved into Riptide".
const EVOLVED_NOTICE := "%s evolved into %s"
## RFC 0015 B6: the elder parent's name, the younger's, then the fused child's.
## A fuse retires both parents, so this reads the pair, not one parent.
const FUSED_NOTICE := "%s and %s fused into %s"
## The skill's name, then its `EffectsSummary.summarize_skill` line.
const FIRE_LINE := "%s: %s"
## A row's effects text when the summary reads nothing.
const NO_EFFECTS := "no readable effects"
## The Armed screen's trigger line: the prefix, then one of the forms below.
const TRIGGER_PREFIX := "Trigger: "
const TRIGGER_THEN := " then "
const TRIGGER_UNRESOLVED := "none it can match"
const FREQUENCY_TRIGGER := "%s x%d"
const CONTEXT_TRIGGER := "%s, under a condition"
## The cost line on an Armed row, with the mana formatted as the effects line does.
const COST_TEXT := "Costs %s mana"
const NO_COST_TEXT := "No mana cost"
## Floated when a newly arrived skill is not in a body's armed list (RFC 0016 B2).
const UNARMED_NOTICE := "%s is held unarmed. Arm it on the Armed screen."
## The order a skill's fields read in on a build row and on a level-up card (RFC 0018 B2): the
## sigil, the name, the mana cost, then the mana-free effect line. Both surfaces read `listing`.
const LISTING_ORDER := ["sigil", "name", "cost", "effects"]
## The cost field's text: the mana as `EffectsSummary._number` formats it, then the word.
const MANA_TEXT := "%s mana"


## The displayed percent: `roundi`, half away from zero, the #784 rule on both
## sides of the link. `%.0f` would round a tie to even.
static func percent(skill: Dictionary) -> int:
	return roundi(float(skill.get("proficiency", 0.0)))


static func percent_text(skill: Dictionary) -> String:
	return PERCENT_TEXT % percent(skill)


## The card's effects line (`EffectsSummary.summarize_skill`), or `NO_EFFECTS`.
static func effects_text(skill: Dictionary) -> String:
	var summary := EffectsSummary.summarize_skill(skill)
	return NO_EFFECTS if summary.is_empty() else summary


## One `{id, name, percent_text, effects_text, sigil, cost, effects_line}` per skill `actor_id`
## holds, in ledger order: what a Build row shows. The first four keys are as they always were.
static func rows_for(actor_id: String) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for skill: Dictionary in SkillLedger.skills_for(actor_id):
		var listed := listing(skill)
		(
			rows
			. append(
				{
					"id": str(skill["id"]),
					"name": str(skill["name"]),
					"percent_text": percent_text(skill),
					"effects_text": effects_text(skill),
					"sigil": listed["sigil"],
					"cost": listed["cost"],
					"effects_line": listed["effects"],
				}
			)
		)
	return rows


## A skill's fields in `LISTING_ORDER`: `{sigil, name, cost, effects}`. `cost` is `"12 mana"`, or
## `""` for a free skill. `effects` is the effect line without the mana, or `""` when there is none.
static func listing(skill: Dictionary) -> Dictionary:
	var effects: Variant = skill.get("effects", [])
	var line := EffectsSummary.summarize(effects as Array) if effects is Array else ""
	return {
		"sigil": SkillSigil.compose(skill),
		"name": str(skill.get("name", "")),
		"cost": mana_text(skill),
		"effects": line,
	}


## The skill's mana cost as `MANA_TEXT`, or `""` when it costs nothing.
static func mana_text(skill: Dictionary) -> String:
	var mana := EffectInterpreter._mana_cost(skill)
	return MANA_TEXT % EffectsSummary._number(mana) if mana > 0.0 else ""


## The skill's trigger in plain words, read off its motif document: sequence and
## social join their steps with " then ", frequency reads "<verb> x<count>",
## context reads "<verb>, under a condition". A motif id with no document is a
## skill that never fires, and reads `TRIGGER_UNRESOLVED`.
static func trigger_text(skill: Dictionary) -> String:
	var doc := MotifCatalog.document_for(str(skill.get("trigger", "")))
	if doc.is_empty():
		return TRIGGER_PREFIX + TRIGGER_UNRESOLVED
	var pattern: Dictionary = doc.get("pattern", {})
	match str(doc.get("kind", "")):
		"sequence", "social":
			var verbs := PackedStringArray()
			for step: Variant in pattern.get("steps", []) as Array:
				verbs.append(str((step as Dictionary).get("verb", "")))
			return TRIGGER_PREFIX + TRIGGER_THEN.join(verbs)
		"frequency":
			var count := int(pattern.get("count", 1))
			return TRIGGER_PREFIX + FREQUENCY_TRIGGER % [str(pattern.get("verb", "")), count]
		"context":
			return TRIGGER_PREFIX + CONTEXT_TRIGGER % str(pattern.get("verb", ""))
	return TRIGGER_PREFIX + TRIGGER_UNRESOLVED


## The cost line: `COST_TEXT` with the mana as `EffectsSummary._number` formats
## it, or `NO_COST_TEXT` when the skill costs nothing. Shares the formatter with
## the effects line, so a fractional cost reads the same on both.
static func cost_text(skill: Dictionary) -> String:
	var mana := EffectInterpreter._mana_cost(skill)
	return COST_TEXT % EffectsSummary._number(mana) if mana > 0.0 else NO_COST_TEXT


## Every skill `actor_id` holds, as the Armed screen lists them: the armed ones
## first, in `armed_ids` order and numbered from 1, then the unarmed in ledger
## order with `order` 0. An armed id the body no longer holds is skipped. Each
## row is `{id, name, percent_text, trigger_text, effects_text, cost_text, armed,
## order}`; `effects_text` is the summary without the mana, which `cost_text` gives.
static func armed_rows(actor_id: String, armed_ids: Array) -> Array[Dictionary]:
	var held := SkillLedger.skills_for(actor_id)
	var rows: Array[Dictionary] = []
	for skill_id: Variant in armed_ids:
		var skill := find_skill(held, str(skill_id))
		if not skill.is_empty():
			rows.append(_armed_row(skill, rows.size() + 1, true))
	for skill: Dictionary in held:
		if not armed_ids.has(str(skill["id"])):
			rows.append(_armed_row(skill, 0, false))
	return rows


static func _armed_row(skill: Dictionary, order: int, armed: bool) -> Dictionary:
	var effects: Variant = skill.get("effects", [])
	var summary := EffectsSummary.summarize(effects as Array) if effects is Array else ""
	return {
		"id": str(skill["id"]),
		"name": str(skill["name"]),
		"percent_text": percent_text(skill),
		"trigger_text": trigger_text(skill),
		"effects_text": NO_EFFECTS if summary.is_empty() else summary,
		"cost_text": cost_text(skill),
		"armed": armed,
		"order": order,
	}


## Whether `skill_id` is held unarmed: `armed_ids` is a body's armed list (never
## null for a body with a hand) and it does not name the skill. A null list is a
## body with no hand, which is never unarmed.
static func held_unarmed(armed_ids: Variant, skill_id: String) -> bool:
	return armed_ids is Array and not (armed_ids as Array).has(skill_id)


## What floats over a body when `skill` fires: `FIRE_LINE`, or the bare name when
## the skill has no readable effects and no cost.
static func fire_line(skill: Dictionary) -> String:
	var name := str(skill.get("name", ""))
	var summary := EffectsSummary.summarize_skill(skill)
	return name if summary.is_empty() else FIRE_LINE % [name, summary]


## The entry in `skills` with id `skill_id`, or `{}`.
static func find_skill(skills: Array, skill_id: String) -> Dictionary:
	for skill: Dictionary in skills:
		if str(skill.get("id", "")) == skill_id:
			return skill
	return {}


## Which whole step a displayed percent sits in, 0 below 25 and at most
## `MAX_STEP`.
static func step_of(displayed_percent: int) -> int:
	return clampi(floori(displayed_percent / float(STEP_PERCENT)), 0, MAX_STEP)


## The notices one body's ledger change earns, from its previous entries
## (`before`) to its current ones (`after`), both ledger-ordered arrays of skill
## dictionaries. `settled` is a set (id to `true`, only key presence is read) of
## the ids the watcher has held long enough to trust; anything else is silent.
##
## - A skill held in both whose step rose gets one line, for the highest step it
##   reached, however many it jumped. A fall gets nothing. The 75 step says
##   "can now evolve" unless a skill in `before` already evolved from it.
## - A new skill whose `lineage` ends in an id held in `before`, that is settled
##   and still held in `after`, is that parent's evolution. Any other new skill
##   gets nothing.
## - A new skill whose last two `lineage` ids were both held in `before` and
##   neither is held in `after`, is a fusion of that pair (the grant retired
##   them). It reads as `FUSED_NOTICE` when both parents are settled, and is
##   silent otherwise: it never falls through to the evolved reading.
##
## Step lines first, then evolutions, each in ledger order.
static func notices_between(before: Array, after: Array, settled: Dictionary) -> Array[String]:
	var lines: Array[String] = []
	var evolutions: Array[String] = []
	for skill: Dictionary in after:
		var skill_id := str(skill["id"])
		var previous := find_skill(before, skill_id)
		if previous.is_empty():
			var arrival := _arrival_line(skill, before, after, settled)
			if not arrival.is_empty():
				evolutions.append(arrival)
			continue
		if not settled.has(skill_id):
			continue
		var reached := step_of(percent(skill))
		if reached > step_of(percent(previous)):
			lines.append(_step_line(skill, reached, before))
	lines.append_array(evolutions)
	return lines


static func _step_line(skill: Dictionary, step: int, before: Array) -> String:
	var boundary := step * STEP_PERCENT
	if boundary == EVOLVE_READY_PERCENT and not _has_evolved(str(skill["id"]), before):
		return EVOLVE_READY_NOTICE % [skill["name"], boundary]
	return STEP_NOTICE % [skill["name"], boundary]


## The id `skill` evolved from: the last of its `lineage`, oldest first in the
## contract, or "" for a first-generation skill.
static func _parent_id(skill: Dictionary) -> String:
	var lineage: Variant = skill.get("lineage", [])
	if not lineage is Array or (lineage as Array).is_empty():
		return ""
	return str((lineage as Array).back())


## The line a new skill earns on arrival, or `""` for none. A structural fuse
## (`_fused_pair`) reads as `FUSED_NOTICE` only when both parents are settled,
## and is silent otherwise. It never falls through to the evolved reading, which
## would say "evolved into" about a parent the grant retired. Anything else reads
## as an evolution when its parent is settled and still held in `after`: an
## evolution keeps its parent, so a parent that left in the same scan is a
## retire, not an evolution.
static func _arrival_line(
	skill: Dictionary, before: Array, after: Array, settled: Dictionary
) -> String:
	var pair := _fused_pair(skill, before, after)
	if not pair.is_empty():
		for parent: Dictionary in pair:
			if not settled.has(str(parent["id"])):
				return ""
		return FUSED_NOTICE % [pair[0]["name"], pair[1]["name"], skill["name"]]
	var parent := _held_parent(skill, before)
	if (
		parent.is_empty()
		or not settled.has(str(parent["id"]))
		or find_skill(after, str(parent["id"])).is_empty()
	):
		return ""
	return EVOLVED_NOTICE % [parent["name"], skill["name"]]


## The two parents `skill` fused from, elder then younger: `[]` unless both
## were held in `before` and neither is held in `after`. Structural only; whether
## the parents were settled is the caller's question.
static func _fused_pair(skill: Dictionary, before: Array, after: Array) -> Array:
	var lineage: Variant = skill.get("lineage", [])
	if not lineage is Array or (lineage as Array).size() < 2:
		return []
	var ids: Array = lineage
	var pair: Array = []
	for parent_id: String in [str(ids[ids.size() - 2]), str(ids.back())]:
		var held := find_skill(before, parent_id)
		if held.is_empty() or not find_skill(after, parent_id).is_empty():
			return []
		pair.append(held)
	return pair


## The parent `skill` evolved from, when it is held in `before`; `{}` otherwise.
static func _held_parent(skill: Dictionary, before: Array) -> Dictionary:
	var parent_id := _parent_id(skill)
	return {} if parent_id.is_empty() else find_skill(before, parent_id)


## Whether a skill in `before` already evolved from `skill_id`. The oracle
## evolves a skill once (`skill_service.py`, `evolved_at`), so a skill climbing
## back to 75 after a drain says plain "reached 75%" rather than promise an
## evolution the oracle will not grant again. Read off `before`, so a step to 75
## and the evolution landing in the same scan still say "can now evolve" first.
static func _has_evolved(skill_id: String, before: Array) -> bool:
	for other: Dictionary in before:
		if _parent_id(other) == skill_id:
			return true
	return false
