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
## The four shapes are `contract/schema/effect.json`'s `oneOf`. A
## `simple_effect` is the one with no `form` key at all, which is what tells it
## apart from `chain`, `convert` and `aura`.

const CONDITIONAL := "conditional"
## A `null` entry in a `last_verbs` triple: any verb at that position.
const ANY_VERB := "_"
const VERB_SEQUENCE_JOIN := " > "
const ALTERNATIVE_JOIN := " or "
## The width of a `last_verbs` triple: an alias of the contract's width, so
## the two cannot drift. `test_effects_summary.gd` guards the alias and pins
## the width to `event.json`.
const VERB_TRIPLE_LEN := ContractLoader.LAST_VERBS_LEN


static func summarize(effects: Array) -> String:
	var clauses: Array[String] = []
	for effect: Dictionary in effects:
		var clause := _clause(effect)
		if not clause.is_empty():
			clauses.append(clause)
	return ", ".join(clauses)


static func _clause(effect: Dictionary) -> String:
	match String(effect.get("form", "")):
		"chain":
			return (
				"%s chains into %s within %s"
				% [
					String(effect.get("from", "?")),
					String(effect.get("to", "?")),
					_turns(int(effect.get("window_turns", 0))),
				]
			)
		"convert":
			return (
				"turns %s into %s at %s"
				% [
					String(effect.get("from", "?")),
					String(effect.get("to", "?")),
					_number(float(effect.get("ratio", 0.0))),
				]
			)
		"aura":
			return (
				"aura within %s shifts disposition by %s"
				% [
					_number(float(effect.get("radius", 0.0))),
					_number(float(effect.get("disposition_delta", 0.0))),
				]
			)
	return _simple_clause(effect)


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
