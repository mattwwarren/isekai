class_name DownedResult
extends RefCounted

## The last downed-panel action's result, as plain data and as the one line the
## panel shows for it (RFC 0015 D3, #988). The authority builds the entry with
## `make` right after the roll; every peer reads the same replicated entry and
## renders it with `line`, so authority and client read identical text (D-AUTH).
## Plain register, no rule of its own (D-CARD): the roll and the costs are
## `DownedResolver`'s, and this only names what happened (D-DOWNED).
##
## The label table is this file's own sentence-case copy. The button label
## (`option_label`) is the same sentence case, so the panel and the line agree.

const _LABELS := {
	"struggle": "Struggle",
	"aggress": "Aggress",
	"escape": "Escape",
	"call_out": "Call out",
}
const _KEYS := ["n", "option", "outcome", "paid_with", "cost", "skill", "ember"]


## A fresh entry, never mutated in place: `serial` is the body's attempt count,
## so two identical fails still differ and re-send on change.
static func make(
	serial: int,
	option: String,
	result: Dictionary,
	paid_with: String,
	skill_name: String,
	ember_paid: bool
) -> Dictionary:
	return {
		"n": serial,
		"option": option,
		"outcome": str(result.get("outcome", "")),
		"paid_with": paid_with,
		"cost": float(result.get("cost", 0.0)),
		"skill": skill_name,
		"ember": ember_paid,
	}


## The result sentence, or "" for an empty, malformed or unknown entry.
static func line(entry: Dictionary) -> String:
	for key: String in _KEYS:
		if not entry.has(key):
			return ""
	var label := str(_LABELS.get(str(entry["option"]), ""))
	if label.is_empty():
		return ""
	var verdict := _verdict(str(entry["outcome"]))
	if verdict.is_empty():
		return ""
	var paid_phrase := _paid_phrase(entry)
	if paid_phrase.is_empty():
		return ""
	return "%s %s. Paid %s." % [label, verdict, paid_phrase]


static func _verdict(outcome: String) -> String:
	match outcome:
		DownedResolver.SUCCESS:
			return "landed"
		DownedResolver.FAIL:
			return "failed"
	return ""


## The payer part, then " and an ember" when one was spent. A payer that rounds
## to nothing reads "nothing", or just the ember when one was spent.
static func _paid_phrase(entry: Dictionary) -> String:
	var paid_with := str(entry["paid_with"])
	if not (
		[
			ContractLinkChecks.PAID_WITH_DEFAULT,
			ContractLinkChecks.PAID_WITH_SKILL,
			ContractLinkChecks.PAID_WITH_SCAR,
		]
		. has(paid_with)
	):
		return ""
	var payer := _payer_part(entry)
	var ember := bool(entry["ember"])
	if payer.is_empty():
		return "an ember" if ember else "nothing"
	return payer + (" and an ember" if ember else "")


## The button label for one downed option, in sentence case ("Call out",
## "Let go"). It is the panel's own copy. `line()` reads `_LABELS` instead, and
## `let_go` is absent from `_LABELS` on purpose: its result line is "".
static func option_label(option: String) -> String:
	var words := option.replace("_", " ")
	return words.substr(0, 1).to_upper() + words.substr(1)


static func _payer_part(entry: Dictionary) -> String:
	var paid_with := str(entry["paid_with"])
	match paid_with:
		ContractLinkChecks.PAID_WITH_SCAR:
			return "a scar"
		ContractLinkChecks.PAID_WITH_DEFAULT:
			var amount := roundi(float(entry["cost"]))
			return "" if amount <= 0 else "%d max HP" % amount
		ContractLinkChecks.PAID_WITH_SKILL:
			var amount := roundi(float(entry["cost"]))
			if amount <= 0:
				return ""
			var skill := str(entry["skill"])
			return "%d %s proficiency" % [amount, skill if not skill.is_empty() else "skill"]
	return ""
