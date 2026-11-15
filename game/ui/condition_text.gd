class_name ConditionText
extends RefCounted

## The plain reading of an Effect `when` predicate (RFC 0018 A3, D-PLAIN):
## "When X", "Unless X", "A and B", "A or B", and "(X) is not true" for a
## nested `not`. Every condition literal lives in this file's tables, and
## `docs/glossary.md`'s "Effect lines, stat names and status wording" section
## carries the same words. A drift test compares the two, so a wording change
## edits the glossary row, one table entry here and the pinned test literal.
##
## Pure and static. A predicate it cannot read gives the fallback phrase, never
## a dump of the tree (D-VITALS: no raw field names reach a screen).

## Contract field to its subject and unit. `unit` is a glossary word: "%"
## attaches to the number, "pixels" and "ms" follow a space, "none" adds nothing.
const FIELDS := {
	"hp_pct": {"say": "your HP", "unit": "%"},
	"mana_pct": {"say": "your mana", "unit": "%"},
	"exhaustion": {"say": "your exhaustion state", "unit": "none"},
	"distance": {"say": "the distance to the target", "unit": "pixels"},
	"enemies_in_range": {"say": "the number of enemies in range", "unit": "none"},
	"ms_since_last_verb": {"say": "the time since your last verb", "unit": "ms"},
	"telegraph_tier": {"say": "the tier of the enemy's tell", "unit": "none"},
	"floor": {"say": "the floor number", "unit": "none"},
	"target_kind": {"say": "the target", "unit": "none"},
	"last_verbs": {"say": "your last three verbs", "unit": "none"},
	"target_will_pct": {"say": "the target's will", "unit": "%"},
	"social_break": {"say": "the target", "unit": "none"},
	"red": {"say": "the verb's red roll", "unit": "none"},
	"infused_type": {"say": "your infusion", "unit": "none"},
	"streak": {"say": "your streak", "unit": "none"},
	"terrain": {"say": "the ground under you", "unit": "none"},
	"last_damage_type": {"say": "the type of the last hit", "unit": "none"},
	"opponents_in_reach": {"say": "the number of enemies in reach", "unit": "none"},
}

## Comparison operator to its phrase.
const OPS := {
	"lt": "is below",
	"le": "is at most",
	"gt": "is above",
	"ge": "is at least",
	"eq": "is",
	"ne": "is not",
	"in": "is",
}

## Every fixed word the renderer prints, keyed as the glossary's Words table
## keys them.
const WORDS := {
	"lead:when": "When",
	"lead:unless": "Unless",
	"join:all": "and",
	"join:any": "or",
	"join:list": "or",
	"not:nested": "is not true",
	"fallback": "certain conditions hold",
	"unknown": "unknown",
	"verb:any": "anything",
	"verb:then": "then",
	"last_verbs:is": "were",
	"terrain:is": "is marked with",
	"terrain:is_not": "is not marked with",
	"exhaustion:high": "you are exhausted",
	"exhaustion:low": "you are not exhausted",
	"target_kind:hostile": "an enemy",
	"target_kind:neutral": "an NPC",
	"target_kind:friendly": "an ally",
	"target_kind:none": "absent",
	"social_break:none": "the target has not broken",
	"social_break:any": "the target has broken",
	"red:none": "the verb did not roll in the red",
	"red:rolled": "the verb rolled in the red",
}

const LAST_VERBS_ANY := "_"
const BREAK_STATES: Array[String] = ["yield", "flee", "extract", "betray", "follow"]


## "When X" (or "Unless X" for a `not` heading the condition), for an effect
## clause's lead. Always non-empty for a predicate tree.
static func lead(cond: Variant) -> String:
	if not (cond is Dictionary):
		return ""
	var tree := cond as Dictionary
	if tree.has("not") and tree.size() == 1:
		return "%s %s" % [WORDS["lead:unless"], _or_fallback(_render(tree["not"], false))]
	return "%s %s" % [WORDS["lead:when"], _or_fallback(_render(tree, false))]


## The predicate on its own, with no lead. Always non-empty.
static func text(cond: Variant) -> String:
	return _or_fallback(_render(cond, false))


static func _or_fallback(body: String) -> String:
	return body if not body.is_empty() else WORDS["fallback"]


## The phrase for one predicate node, or "" when it cannot be read. A compound
## is all-or-nothing: one unreadable child makes the whole compound "".
static func _render(cond: Variant, nested: bool) -> String:
	if not (cond is Dictionary):
		return ""
	var tree := cond as Dictionary
	if tree.has("field"):
		return _leaf(tree)
	if tree.size() != 1:
		return ""
	if tree.has("all"):
		return _compound(tree["all"], WORDS["join:all"], nested)
	if tree.has("any"):
		return _compound(tree["any"], WORDS["join:any"], nested)
	if tree.has("not"):
		var inner := _render(tree["not"], false)
		return "" if inner.is_empty() else "(%s) %s" % [inner, WORDS["not:nested"]]
	return ""


static func _compound(items: Variant, joiner: String, nested: bool) -> String:
	if not (items is Array) or (items as Array).is_empty():
		return ""
	var parts: Array[String] = []
	for item: Variant in items:
		var part := _render(item, true)
		if part.is_empty():
			return ""
		parts.append(part)
	var body := ""
	for index: int in parts.size():
		if index > 0:
			body += " %s " % joiner
		body += parts[index]
	return "(%s)" % body if nested and parts.size() >= 2 else body


static func _leaf(leaf: Dictionary) -> String:
	if not (leaf.has("field") and leaf.has("op") and leaf.has("value")):
		return ""
	var field: Variant = leaf["field"]
	var op: Variant = leaf["op"]
	if not (field is String and op is String):
		return ""
	if not (FIELDS.has(field) and OPS.has(op)):
		return ""
	return _field_phrase(String(field), String(op), leaf["value"])


static func _field_phrase(field: String, op: String, value: Variant) -> String:
	match field:
		"exhaustion":
			return WORDS["exhaustion:low"] if op in ["lt", "le", "ne"] else WORDS["exhaustion:high"]
		"terrain":
			return _terrain_phrase(op, value)
		"red":
			return _red_phrase(op, value)
		"social_break":
			return _social_phrase(op, value)
		"last_verbs":
			return _verbs_phrase(op, value)
	var object := _value_text(field, value)
	if object.is_empty():
		return ""
	return "%s %s %s" % [FIELDS[field]["say"], OPS[op], object]


static func _terrain_phrase(op: String, value: Variant) -> String:
	if not (op in ["eq", "in", "ne"]):
		return ""
	var object := _value_text("terrain", value)
	if object.is_empty():
		return ""
	var marked: String = WORDS["terrain:is_not"] if op == "ne" else WORDS["terrain:is"]
	return "%s %s %s" % [FIELDS["terrain"]["say"], marked, object]


## `red` is a roll that either happened or did not; a `red_roll` object is not
## a plain reading and gives "".
static func _red_phrase(op: String, value: Variant) -> String:
	if value != null:
		return ""
	if op == "eq":
		return WORDS["red:none"]
	if op == "ne":
		return WORDS["red:rolled"]
	return ""


static func _social_phrase(op: String, value: Variant) -> String:
	if value == null:
		if op == "eq":
			return WORDS["social_break:none"]
		if op == "ne":
			return WORDS["social_break:any"]
		return ""
	var states: Array = value if value is Array else [value]
	if states.is_empty() or not (op in ["eq", "in", "ne"]):
		return ""
	var phrases: Array[String] = []
	for state: Variant in states:
		if not (state is String) or not (String(state) in BREAK_STATES):
			return ""
		phrases.append(SocialParams.state_phrase(String(state)))
	return "the target %s %s" % ["is not" if op == "ne" else "is", _list_text(phrases)]


## `last_verbs` compares a verb triple, or a list of alternative triples. A
## flat triple is one sequence; a list of triples is joined with "or".
static func _verbs_phrase(op: String, value: Variant) -> String:
	if not (op in ["eq", "in", "ne"]) or not (value is Array):
		return ""
	var sequences := _verb_sequences(value as Array)
	if sequences.is_empty():
		return ""
	var copula := "%s not" % WORDS["last_verbs:is"] if op == "ne" else WORDS["last_verbs:is"]
	return (
		"%s %s %s"
		% [FIELDS["last_verbs"]["say"], copula, (" %s " % WORDS["join:any"]).join(sequences)]
	)


static func _verb_sequences(value: Array) -> Array[String]:
	var sequences: Array[String] = []
	if value.is_empty():
		return sequences
	if value.all(_is_verb_entry):
		var flat := _verb_sequence(value)
		if not flat.is_empty():
			sequences.append(flat)
		return sequences
	for triple: Variant in value:
		if not (triple is Array):
			sequences.clear()
			return sequences
		var sequence := _verb_sequence(triple as Array)
		if sequence.is_empty():
			sequences.clear()
			return sequences
		sequences.append(sequence)
	return sequences


static func _verb_sequence(triple: Array) -> String:
	if triple.size() != ContractLoader.LAST_VERBS_LEN or not triple.all(_is_verb_entry):
		return ""
	var verbs: Array[String] = []
	for entry: Variant in triple:
		verbs.append(WORDS["verb:any"] if entry == null else String(entry))
	return (" %s " % WORDS["verb:then"]).join(verbs)


static func _is_verb_entry(entry: Variant) -> bool:
	return entry == null or entry is String


## A leaf's value as the words it reads as. A list reads "a, b or c". Returns
## "" for a value the field cannot print, so the leaf falls back.
static func _value_text(field: String, value: Variant) -> String:
	if value is Array:
		var items: Array[String] = []
		for item: Variant in value:
			var text := _scalar_text(field, item)
			if text.is_empty():
				return ""
			items.append(text)
		return _list_text(items)
	return _scalar_text(field, value)


static func _list_text(items: Array[String]) -> String:
	if items.is_empty():
		return ""
	if items.size() == 1:
		return items[0]
	var head := ""
	for index: int in items.size() - 1:
		if index > 0:
			head += ", "
		head += items[index]
	return "%s %s %s" % [head, WORDS["join:list"], items[-1]]


static func _scalar_text(field: String, value: Variant) -> String:
	if field == "target_kind":
		return String(WORDS.get("target_kind:%s" % str(value), ""))
	if field == "target_will_pct" and value == null:
		return WORDS["unknown"]
	if value is String:
		return String(value)
	if value is int or value is float:
		return "%s%s" % [EffectsSummary._number(float(value)), _unit(field)]
	return ""


static func _unit(field: String) -> String:
	match String(FIELDS[field]["unit"]):
		"%":
			return "%"
		"pixels":
			return " pixels"
		"ms":
			return " ms"
	return ""
