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
				"%s chains into %s within %dms"
				% [
					String(effect.get("from", "?")),
					String(effect.get("to", "?")),
					int(effect.get("window_ms", 0)),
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
## no phrase saying so.
static func _duration_suffix(duration: Variant) -> String:
	if duration is String:
		return " while held" if String(duration) == "while" else ""
	return " for %dms" % int(duration) if int(duration) > 0 else ""


## A leaf predicate spelled out; the nested `all`/`any`/`not` trees named as
## conditional and left at that. A menu line is not the place to render a
## predicate tree, and the grammar allows arbitrary depth.
static func _condition_clause(when: Dictionary) -> String:
	if not when.has("field"):
		return "conditional"
	return "%s %s %s" % [String(when["field"]), String(when.get("op", "")), str(when.get("value"))]


static func _number(value: float) -> String:
	if is_equal_approx(value, float(roundi(value))):
		return "%d" % roundi(value)
	return "%.2f" % value
