class_name EffectsSummary
extends RefCounted

## One readable line for a generated skill's `effects`, so an oracle candidate
## can be offered on the level-up menu without the player reading JSON (#142).
##
## Purely presentational, and deliberately a second reading of the Effect
## grammar rather than a share of `EffectInterpreter`'s: nothing here decides
## whether an effect applies, so a phrasing that drifts cannot weaken D-GEN's
## validation gate.
##
## One exception to "nothing here decides whether an effect applies" (#771): the
## `chain`, `convert` and `aura` forms are schema-valid but unapplied, per the
## `effect_interpreter.gd` header (A4), so a card must not promise them. Their
## clauses end in `NOT_APPLIED_SUFFIX`. That is a second reading of the same
## header, not a share of its code, and it is dropped when the game starts
## applying a form. It is parenthetical, with no brackets, because the card text
## is checked free of `[ ] { } "` (#660).
##
## The five forms are `contract/schema/effect.json`'s `oneOf`. A
## `simple_effect` is the one with no `form` key at all, which is what tells it
## apart from `chain`, `convert`, `aura` and `shape`.

const CONDITIONAL := "conditional"
## What a `shape` reads as when its verb or damage type is missing or not
## text. A real offer never gets here (the link validates the schema); it keeps
## a partial effect from blanking the line, the bug a target-less shape had.
const SHAPE_FALLBACK := "marks the tiles around where it lands"
## A `null` entry in a `last_verbs` triple: any verb at that position.
const ANY_VERB := "_"
const VERB_SEQUENCE_JOIN := " > "
const ALTERNATIVE_JOIN := " or "
## The width of a `last_verbs` triple: an alias of the contract's width, so
## the two cannot drift. `test_effects_summary.gd` guards the alias and pins
## the width to `event.json`.
const VERB_TRIPLE_LEN := ContractLoader.LAST_VERBS_LEN
## Ends the clause of a form the game does not apply yet (#771).
const NOT_APPLIED_SUFFIX := " (not applied yet)"
## Between a skill's effects and its mana cost on one card line.
const MANA_SEPARATOR := "  •  "
## The optional skill-cost field in the contract's `costs` object.
const MANA_FIELD := "mana"


static func summarize(effects: Array) -> String:
	var clauses: Array[String] = []
	for effect: Dictionary in effects:
		var clause := _clause(effect)
		if not clause.is_empty():
			clauses.append(clause)
	return ", ".join(clauses)


## What a card says about a whole skill: its effects, then its mana cost (#771).
## The cost shows only when `costs.mana` is a number above zero: `{}` and
## `{"mana": 0}` read the same, as `EffectInterpreter._mana_cost` treats them.
## A skill with no readable effects and no cost gives "".
static func summarize_skill(skill: Dictionary) -> String:
	var parts: Array[String] = []
	var effects: Variant = skill.get("effects", [])
	var effects_line := summarize(effects as Array) if effects is Array else ""
	if not effects_line.is_empty():
		parts.append(effects_line)
	var costs: Variant = skill.get("costs", {})
	if costs is Dictionary:
		var mana: Variant = (costs as Dictionary).get(MANA_FIELD, 0)
		if (mana is float or mana is int) and float(mana) > 0.0:
			parts.append("%s mana" % _number(float(mana)))
	return MANA_SEPARATOR.join(parts)


static func _clause(effect: Dictionary) -> String:
	match String(effect.get("form", "")):
		"chain":
			return _unapplied(
				(
					"%s chains into %s within %s"
					% [
						String(effect.get("from", "?")),
						String(effect.get("to", "?")),
						_turns(int(effect.get("window_turns", 0))),
					]
				)
			)
		"convert":
			return _unapplied(
				(
					"turns %s into %s at %s"
					% [
						String(effect.get("from", "?")),
						String(effect.get("to", "?")),
						_number(float(effect.get("ratio", 0.0))),
					]
				)
			)
		"aura":
			return _unapplied(
				(
					"aura within %s shifts disposition by %s"
					% [
						_number(float(effect.get("radius", 0.0))),
						_number(float(effect.get("disposition_delta", 0.0))),
					]
				)
			)
		"shape":
			return _shape_clause(effect)
	return _simple_clause(effect)


## A clause for a form the game does not apply yet, marked as such (#771).
static func _unapplied(clause: String) -> String:
	return clause + NOT_APPLIED_SUFFIX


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
	return "%s marks the tiles around it with %s" % [String(verb), String(damage_type)]


static func _simple_clause(effect: Dictionary) -> String:
	var target := String(effect.get("target", ""))
	if target.is_empty():
		return ""
	var value := float(effect.get("value", 0.0))
	var phrase := target
	match String(effect.get("op", "")):
		"add":
			phrase = "%s %s%s" % [target, "+" if value >= 0.0 else "", _number(value)]
		"mul":
			phrase = "%s x%s" % [target, _number(value)]
		"set":
			phrase = "%s = %s" % [target, _number(value)]
	phrase += _duration_suffix(effect.get("duration", "instant"))
	var when: Variant = effect.get("when", null)
	if when is Dictionary:
		phrase += " (%s)" % _condition_clause(when as Dictionary)
	return phrase


## "instant" reads as no qualifier at all: an effect that simply happens needs
## no phrase saying so. A timed duration is `{"turns": n}` (RFC 0012 A6).
static func _duration_suffix(duration: Variant) -> String:
	if duration is String:
		return " while held" if String(duration) == "while" else ""
	if duration is Dictionary:
		return " for %s" % _turns(int((duration as Dictionary).get("turns", 0)))
	return ""


## Whole turns of the acting body's own: "1 turn", otherwise "N turns".
static func _turns(count: int) -> String:
	return "1 turn" if count == 1 else "%d turns" % count


## A leaf predicate spelled out; the nested `all`/`any`/`not` trees named as
## conditional and left at that. A menu line is not the place to render a
## predicate tree, and the grammar allows arbitrary depth.
##
## A leaf's `value` renders only when it reads as plain text: a scalar, or a
## `last_verbs` verb sequence (`dodge > strike > _`). Anything else, and the
## empty string, whose blank clause would read worse than the word, falls back
## to "conditional" rather than leaking a list or dictionary dump (#660).
static func _condition_clause(when: Dictionary) -> String:
	if not when.has("field"):
		return CONDITIONAL
	var field := String(when["field"])
	var value := _condition_value(field, when.get("value"))
	if value.is_empty():
		return CONDITIONAL
	return "%s %s %s" % [field, String(when.get("op", "")), value]


## The readable form of a leaf's `value`, or "" when it has none.
static func _condition_value(field: String, value: Variant) -> String:
	match typeof(value):
		TYPE_STRING, TYPE_INT, TYPE_FLOAT, TYPE_BOOL:
			return str(value)
		TYPE_ARRAY:
			if field == ContractLoader.LAST_VERBS_FIELD:
				return _verb_alternatives(value as Array)
	return ""


## `last_verbs` `eq` compares the whole list, so its value is one flat triple;
## `in` takes a list of triples. The model may also nest a single triple under
## `eq`, so both shapes read. All-or-nothing: one malformed alternative makes
## the whole value unrenderable, never a partial rendering of the valid ones.
static func _verb_alternatives(value: Array) -> String:
	if value.is_empty():
		return ""
	if value.all(_is_verb_entry):
		return _verb_sequence(value)
	if not value.all(func(item: Variant) -> bool: return item is Array):
		return ""
	var sequences: Array[String] = []
	for triple: Array in value:
		var sequence := _verb_sequence(triple)
		if sequence.is_empty():
			return ""
		sequences.append(sequence)
	return ALTERNATIVE_JOIN.join(sequences)


## One triple as `a > b > _`, `_` standing for a `null` (any verb) entry.
static func _verb_sequence(triple: Array) -> String:
	if triple.size() != VERB_TRIPLE_LEN or not triple.all(_is_verb_entry):
		return ""
	var verbs: Array[String] = []
	for entry: Variant in triple:
		verbs.append(ANY_VERB if entry == null else String(entry))
	return VERB_SEQUENCE_JOIN.join(verbs)


static func _is_verb_entry(entry: Variant) -> bool:
	return entry == null or entry is String


static func _number(value: float) -> String:
	if is_equal_approx(value, float(roundi(value))):
		return "%d" % roundi(value)
	return "%.2f" % value
