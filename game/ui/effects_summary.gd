class_name EffectsSummary
extends RefCounted

## Plain-register lines for a generated skill's `effects`, so an oracle candidate
## can be offered on the level-up menu without the player reading JSON (#142).
##
## Purely presentational, and deliberately a second reading of the Effect
## grammar rather than a share of `EffectInterpreter`'s: nothing here decides
## whether an effect applies, so a phrasing that drifts cannot weaken D-GEN's
## validation gate.
##
## RFC 0018 A3 (D-PLAIN): every clause is a sentence. It is sentence case and
## verb-led, opens with "When <condition>," when a condition applies, and clauses
## join with ". " and no trailing period. A `mul` reads as a percentage change,
## never "Multiplies ... by 1.15" and never "x1.15". The condition wording lives
## in `ConditionText`; the stat wording lives in `name_for` below. Both read the
## glossary's "Effect lines, stat names and status wording" section.
##
## The `chain`, `convert` and `aura` forms are applied since RFC 0015 B5 (#984),
## so their clauses read plainly and promise only what the game delivers. Card
## text stays free of `[ ] { } "` (#660).
##
## The five forms are `contract/schema/effect.json`'s `oneOf`. A
## `simple_effect` is the one with no `form` key at all, which is what tells it
## apart from `chain`, `convert`, `aura` and `shape`.

## What a `shape` reads as when its verb or damage type is missing or not
## text. A real offer never gets here (the link validates the schema); it keeps
## a partial effect from blanking the line, the bug a target-less shape had.
const SHAPE_FALLBACK := "Marks the tiles around where it lands"
## The width of a `last_verbs` triple: an alias of the contract's width, so
## the two cannot drift. `test_effects_summary.gd` guards the alias and pins
## the width to `event.json`.
const VERB_TRIPLE_LEN := ContractLoader.LAST_VERBS_LEN
## Between a skill's effects and its mana cost on one card line.
const MANA_SEPARATOR := "  •  "
## Between two clauses of one line.
const CLAUSE_JOIN := ". "

## Contract stat names that are not a verb's stat, as the glossary's Names table
## holds them. A `verb.<v>.<stat>` target composes its verb with the stat word.
const NAMES := {
	"attr.str": "Strength",
	"attr.dex": "Dexterity",
	"attr.wis": "Wisdom",
	"attr.cha": "Charisma",
	"attr.con": "Constitution",
	"attr.lck": "Luck",
	"cost": "cost",
	"range": "reach",
	"cooldown_turns": "cooldown",
	"power": "power",
	"resource.mana.max": "max mana",
	"resource.body.max": "max body",
	"resource.hp.max": "max HP",
	"resource.hp.regen": "HP regeneration",
	"resource.will.max": "max will",
	"resource.will.regen": "will regeneration",
	"hp": "HP",
	"will": "will",
}


static func summarize(effects: Array) -> String:
	var clauses: Array[String] = []
	for effect: Dictionary in effects:
		var clause := _clause(effect)
		if not clause.is_empty():
			clauses.append(clause)
	return CLAUSE_JOIN.join(clauses)


## What a card says about a whole skill: its effects, then its mana cost (#771).
## The cost shows only when the interpreter's cost accessor returns above zero:
## `{}` and `{"mana": 0}` read the same, as it treats them.
## A skill with no readable effects and no cost gives "".
static func summarize_skill(skill: Dictionary) -> String:
	var parts: Array[String] = []
	var effects: Variant = skill.get("effects", [])
	var effects_line := summarize(effects as Array) if effects is Array else ""
	if not effects_line.is_empty():
		parts.append(effects_line)
	var mana := EffectInterpreter._mana_cost(skill)
	if mana > 0.0:
		parts.append("%s mana" % _number(mana))
	return MANA_SEPARATOR.join(parts)


## The plain reading of an Effect `when`, for a menu line. Delegates to
## `ConditionText`, which falls back to "certain conditions hold" for a
## predicate it cannot read.
static func condition_text(cond: Variant) -> String:
	return ConditionText.text(cond)


## The plain name of a contract target or stat id, or "" when it has none.
## `verb.<v>.<stat>` reads as "<v> <stat>" ("dodge cooldown"); the bare stat keys
## and the resource and attribute ids read from `NAMES`. The glossary's Names
## table is compared row for row against this function.
static func name_for(id: String) -> String:
	if NAMES.has(id):
		return String(NAMES[id])
	var parts := id.split(".")
	if parts.size() == 3 and parts[0] == "verb" and NAMES.has(parts[2]):
		return "%s %s" % [parts[1], NAMES[parts[2]]]
	return ""


static func _clause(effect: Dictionary) -> String:
	match String(effect.get("form", "")):
		"chain":
			return _chain_clause(effect)
		"convert":
			return _convert_clause(effect)
		"aura":
			return _aura_clause(effect)
		"shape":
			return _shape_clause(effect)
	return _simple_clause(effect)


static func _chain_clause(effect: Dictionary) -> String:
	return (
		"%s chains into %s within %s"
		% [
			_sentence(String(effect.get("from", "?"))),
			String(effect.get("to", "?")),
			_turns(int(effect.get("window_turns", 0))),
		]
	)


## Names the resource each side reads as ("Turns will into HP at a rate of
## 0.35"). A side with no name drops the clause rather than printing its id.
static func _convert_clause(effect: Dictionary) -> String:
	var from_name := name_for(String(effect.get("from", "")))
	var to_name := name_for(String(effect.get("to", "")))
	if from_name.is_empty() or to_name.is_empty():
		return ""
	return (
		"Turns %s into %s at a rate of %s"
		% [
			from_name,
			to_name,
			_number(float(effect.get("ratio", 0.0))),
		]
	)


## Radius in pixels, and the disposition change: a positive delta makes the
## bodies around it more hostile, a negative one friendlier. The aura is an
## additive change, not a multiplier, so it names no percentage.
static func _aura_clause(effect: Dictionary) -> String:
	var radius := _number(float(effect.get("radius", 0.0)))
	var delta := float(effect.get("disposition_delta", 0.0))
	var change := "leaves every enemy and NPC within %s pixels unchanged" % radius
	if delta > 0.0:
		change = (
			"makes every enemy and NPC within %s pixels %s more hostile" % [radius, _number(delta)]
		)
	elif delta < 0.0:
		change = (
			"makes every enemy and NPC within %s pixels %s friendlier" % [radius, _number(-delta)]
		)
	return _with_lead(effect.get("when", null), change)


## Names the verb a shape rides and the damage type it marks, and no figures:
## radius, intensity and duration are tuning, not what the effect is (D-VITALS
## has no stat screen). A damage type is a closed tag, so the line avoids
## "magic", "element" and "spell" (D-TRUTH). Verb and type print as stored, like
## `chain`'s `from` and `to`; a field that is not a non-empty String is not
## printed, so no `null` or dump reaches the menu.
static func _shape_clause(effect: Dictionary) -> String:
	var verb: Variant = effect.get("verb")
	var damage_type: Variant = effect.get("damage_type")
	if not (verb is String and damage_type is String):
		return SHAPE_FALLBACK
	if String(verb).is_empty() or String(damage_type).is_empty():
		return SHAPE_FALLBACK
	return "%s marks the tiles around it with %s" % [_sentence(String(verb)), String(damage_type)]


static func _simple_clause(effect: Dictionary) -> String:
	var target := String(effect.get("target", ""))
	var stat := name_for(target)
	if stat.is_empty():
		return ""
	var phrase := _verb_phrase(
		String(effect.get("op", "")), target, stat, float(effect.get("value", 0.0))
	)
	if phrase.is_empty():
		return ""
	phrase += _duration_suffix(effect.get("duration", "instant"))
	return _with_lead(effect.get("when", null), phrase)


## The verb-led core of a simple clause, in lower case. `add` is a signed
## change, `set` a new value, and `mul` a percentage change of the stat.
static func _verb_phrase(op: String, target: String, stat: String, value: float) -> String:
	match op:
		"add":
			if value > 0.0:
				return "increases %s by %s" % [stat, _amount(target, value)]
			if value < 0.0:
				return "reduces %s by %s" % [stat, _amount(target, -value)]
			return "leaves %s unchanged" % stat
		"set":
			return "sets %s to %s" % [stat, _amount(target, value)]
		"mul":
			return _multiplier_phrase(stat, value)
	return ""


## A multiplier reads as the percentage it changes the stat by: 1.15 is "15%",
## 0.85 is "15%" the other way, and 0 is "100%". The rounding is whole percents,
## with one decimal only when a whole percent would show 0%. A negative value
## has no percentage reading (A7), so it reads "changes X". The same rule serves
## every duration, so the instant, "while held" and "for N turns" forms agree.
static func _multiplier_phrase(stat: String, value: float) -> String:
	if value < 0.0:
		return "changes %s" % stat
	if value == 1.0:
		return "leaves %s unchanged" % stat
	var verb := "increases" if value > 1.0 else "reduces"
	var percent := absf(value - 1.0) * 100.0
	var shown := ""
	if roundi(percent) > 0:
		shown = "%d%%" % roundi(percent)
	else:
		var tenth := snappedf(percent, 0.1)
		if tenth == 0.0:
			return "leaves %s unchanged" % stat
		shown = "%.1f%%" % tenth
	return "%s %s by %s" % [verb, stat, shown]


## A count of the stat's own unit: a cooldown reads in turns, anything else as
## a bare number.
static func _amount(target: String, value: float) -> String:
	if target.ends_with(".cooldown_turns"):
		return _turns(roundi(value))
	return _number(value)


## "instant" reads as no qualifier at all: an effect that simply happens needs
## no phrase saying so. A timed duration is `{"turns": n}` (RFC 0012 A6).
static func _duration_suffix(duration: Variant) -> String:
	if duration is String:
		return " while held" if String(duration) == "while" else ""
	if duration is Dictionary:
		return " for %s" % _turns(int((duration as Dictionary).get("turns", 0)))
	return ""


## "When <condition>, <phrase>" for a condition, and the sentence-cased phrase
## for none. A `when` that is not a predicate tree is no condition at all.
static func _with_lead(when: Variant, phrase: String) -> String:
	if when is Dictionary:
		return "%s, %s" % [ConditionText.lead(when), phrase]
	return _sentence(phrase)


## Whole turns of the acting body's own: "1 turn", otherwise "N turns".
static func _turns(count: int) -> String:
	return "1 turn" if count == 1 else "%d turns" % count


static func _sentence(text: String) -> String:
	return text.substr(0, 1).to_upper() + text.substr(1)


static func _number(value: float) -> String:
	if is_equal_approx(value, float(roundi(value))):
		return "%d" % roundi(value)
	return "%.2f" % value
